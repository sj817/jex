import type { DatabaseSync, StatementSync } from 'node:sqlite'
import { inTransaction } from '../db/connection.ts'
import type { ArticleView } from '../types.ts'

interface RawArticleRow {
  id: number
  slug: string
  title: string
  description: string
  body: string
  author_username: string
  author_bio: string
  author_image: string
  favorites_count: number
  favorited: number
}

interface RawTagRow {
  name: string
}

export interface CreateArticleInput {
  readonly title: string
  readonly description: string
  readonly body: string
  readonly tagList: readonly string[]
  readonly authorId: number
}

export interface ListArticlesFilter {
  readonly tag?: string
  readonly author?: string
  readonly limit: number
  readonly offset: number
  readonly viewerId: number | null
}

function makeSlug(title: string): string {
  return title
    .toLowerCase()
    .trim()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'article'
}

export class ArticlesRepo {
  private readonly db: DatabaseSync
  private readonly insertArticleStmt: StatementSync
  private readonly insertTagStmt: StatementSync
  private readonly findTagStmt: StatementSync
  private readonly linkTagStmt: StatementSync
  private readonly articleTagsStmt: StatementSync
  private readonly findIdBySlugStmt: StatementSync
  private readonly addFavStmt: StatementSync
  private readonly delFavStmt: StatementSync

  constructor(db: DatabaseSync) {
    this.db = db
    this.insertArticleStmt = db.prepare(
      'INSERT INTO articles (slug, title, description, body, author_id) VALUES (?, ?, ?, ?, ?)',
    )
    this.insertTagStmt = db.prepare('INSERT OR IGNORE INTO tags (name) VALUES (?)')
    this.findTagStmt = db.prepare('SELECT id FROM tags WHERE name = ?')
    this.linkTagStmt = db.prepare(
      'INSERT OR IGNORE INTO article_tags (article_id, tag_id) VALUES (?, ?)',
    )
    this.articleTagsStmt = db.prepare(
      'SELECT t.name FROM tags t INNER JOIN article_tags at ON at.tag_id = t.id WHERE at.article_id = ? ORDER BY t.name ASC',
    )
    this.findIdBySlugStmt = db.prepare('SELECT id FROM articles WHERE slug = ?')
    this.addFavStmt = db.prepare(
      'INSERT OR IGNORE INTO favorites (user_id, article_id) VALUES (?, ?)',
    )
    this.delFavStmt = db.prepare('DELETE FROM favorites WHERE user_id = ? AND article_id = ?')
  }

  private uniqueSlug(title: string): string {
    const base = makeSlug(title)
    if (!this.findIdBySlugStmt.get(base)) return base
    let n = 2
    while (this.findIdBySlugStmt.get(base + '-' + n)) n++
    return base + '-' + n
  }

  private hydrate(row: RawArticleRow): ArticleView {
    const tagRows = this.articleTagsStmt.all(row.id) as unknown as RawTagRow[]
    return {
      slug: row.slug,
      title: row.title,
      description: row.description,
      body: row.body,
      tagList: tagRows.map((t) => t.name),
      favorited: row.favorited > 0,
      favoritesCount: Number(row.favorites_count),
      author: {
        username: row.author_username,
        bio: row.author_bio,
        image: row.author_image,
      },
    }
  }

  create(input: CreateArticleInput): ArticleView {
    const slug = inTransaction(this.db, () => {
      const nextSlug = this.uniqueSlug(input.title)
      const res = this.insertArticleStmt.run(
        nextSlug,
        input.title,
        input.description,
        input.body,
        input.authorId,
      )
      const articleId = Number(res.lastInsertRowid)
      const seen = new Set<string>()
      for (const rawTag of input.tagList) {
        const tag = rawTag.trim().toLowerCase()
        if (!tag || seen.has(tag)) continue
        seen.add(tag)
        this.insertTagStmt.run(tag)
        const tagRow = this.findTagStmt.get(tag) as { id: number } | undefined
        if (tagRow) this.linkTagStmt.run(articleId, tagRow.id)
      }
      return nextSlug
    })
    const created = this.findBySlug(slug, input.authorId)
    if (!created) throw new Error('failed to load created article')
    return created
  }

  findArticleIdBySlug(slug: string): number | null {
    const row = this.findIdBySlugStmt.get(slug) as { id: number } | undefined
    return row ? Number(row.id) : null
  }

  findBySlug(slug: string, viewerId: number | null): ArticleView | null {
    const vid = viewerId ?? -1
    const stmt = this.db.prepare(
      [
        'SELECT a.id, a.slug, a.title, a.description, a.body,',
        '  u.username AS author_username, u.bio AS author_bio, u.image AS author_image,',
        '  (SELECT COUNT(*) FROM favorites f WHERE f.article_id = a.id) AS favorites_count,',
        '  (SELECT COUNT(*) FROM favorites f WHERE f.article_id = a.id AND f.user_id = ?) AS favorited',
        'FROM articles a',
        'INNER JOIN users u ON u.id = a.author_id',
        'WHERE a.slug = ?',
      ].join(' '),
    )
    const row = stmt.get(vid, slug) as unknown as RawArticleRow | undefined
    return row ? this.hydrate(row) : null
  }

  list(filter: ListArticlesFilter): { articles: ArticleView[]; articlesCount: number } {
    const vid = filter.viewerId ?? -1
    const where: string[] = []
    const params: (string | number)[] = []
    if (filter.tag) {
      where.push(
        'EXISTS (SELECT 1 FROM article_tags at INNER JOIN tags t ON t.id = at.tag_id WHERE at.article_id = a.id AND t.name = ?)',
      )
      params.push(filter.tag.toLowerCase())
    }
    if (filter.author) {
      where.push('u.username = ?')
      params.push(filter.author)
    }
    const whereSql = where.length > 0 ? 'WHERE ' + where.join(' AND ') : ''
    const sql = [
      'SELECT a.id, a.slug, a.title, a.description, a.body,',
      '  u.username AS author_username, u.bio AS author_bio, u.image AS author_image,',
      '  (SELECT COUNT(*) FROM favorites f WHERE f.article_id = a.id) AS favorites_count,',
      '  (SELECT COUNT(*) FROM favorites f WHERE f.article_id = a.id AND f.user_id = ?) AS favorited',
      'FROM articles a',
      'INNER JOIN users u ON u.id = a.author_id',
      whereSql,
      'ORDER BY a.id ASC',
      'LIMIT ? OFFSET ?',
    ].join(' ')
    const rows = this.db.prepare(sql).all(vid, ...params, filter.limit, filter.offset) as unknown as RawArticleRow[]
    const countSql = 'SELECT COUNT(*) AS cnt FROM articles a INNER JOIN users u ON u.id = a.author_id ' + whereSql
    const countRow = this.db.prepare(countSql).get(...params) as unknown as { cnt: number }
    return {
      articles: rows.map((row) => this.hydrate(row)),
      articlesCount: Number(countRow.cnt),
    }
  }

  favorite(slug: string, userId: number): ArticleView | null {
    const articleId = this.findArticleIdBySlug(slug)
    if (articleId === null) return null
    this.addFavStmt.run(userId, articleId)
    return this.findBySlug(slug, userId)
  }

  unfavorite(slug: string, userId: number): ArticleView | null {
    const articleId = this.findArticleIdBySlug(slug)
    if (articleId === null) return null
    this.delFavStmt.run(userId, articleId)
    return this.findBySlug(slug, userId)
  }
}
