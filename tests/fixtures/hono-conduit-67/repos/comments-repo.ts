import type { DatabaseSync, StatementSync } from 'node:sqlite'
import type { CommentView } from '../types.ts'

interface RawCommentRow {
  id: number
  body: string
  author_username: string
  author_bio: string
  author_image: string
}

interface RawCommentOwnerRow {
  id: number
  author_id: number
  article_id: number
}

interface RawTagRow {
  name: string
}

function mapCommentRow(row: RawCommentRow): CommentView {
  return {
    id: Number(row.id),
    body: row.body,
    author: {
      username: row.author_username,
      bio: row.author_bio,
      image: row.author_image,
    },
  }
}

export class CommentsRepo {
  private readonly insertStmt: StatementSync
  private readonly findByIdStmt: StatementSync
  private readonly listByArticleStmt: StatementSync
  private readonly findOwnerStmt: StatementSync
  private readonly deleteStmt: StatementSync
  private readonly listTagsStmt: StatementSync

  constructor(db: DatabaseSync) {
    this.insertStmt = db.prepare(
      'INSERT INTO comments (article_id, author_id, body) VALUES (?, ?, ?)',
    )
    this.findByIdStmt = db.prepare(
      [
        'SELECT c.id, c.body, u.username AS author_username, u.bio AS author_bio, u.image AS author_image',
        'FROM comments c INNER JOIN users u ON u.id = c.author_id',
        'WHERE c.id = ?',
      ].join(' '),
    )
    this.listByArticleStmt = db.prepare(
      [
        'SELECT c.id, c.body, u.username AS author_username, u.bio AS author_bio, u.image AS author_image',
        'FROM comments c INNER JOIN users u ON u.id = c.author_id',
        'WHERE c.article_id = ? ORDER BY c.id ASC',
      ].join(' '),
    )
    this.findOwnerStmt = db.prepare(
      'SELECT id, author_id, article_id FROM comments WHERE id = ?',
    )
    this.deleteStmt = db.prepare('DELETE FROM comments WHERE id = ?')
    this.listTagsStmt = db.prepare(
      [
        'SELECT t.name, COUNT(at.article_id) AS freq',
        'FROM tags t LEFT JOIN article_tags at ON at.tag_id = t.id',
        'GROUP BY t.id ORDER BY freq DESC, t.name ASC',
      ].join(' '),
    )
  }

  create(articleId: number, authorId: number, body: string): CommentView {
    const res = this.insertStmt.run(articleId, authorId, body)
    const row = this.findByIdStmt.get(Number(res.lastInsertRowid)) as unknown as RawCommentRow
    return mapCommentRow(row)
  }

  listByArticle(articleId: number): CommentView[] {
    const rows = this.listByArticleStmt.all(articleId) as unknown as RawCommentRow[]
    return rows.map(mapCommentRow)
  }

  deleteWithOwnerCheck(
    articleId: number,
    commentId: number,
    actorId: number,
  ): 'deleted' | 'not_found' | 'forbidden' {
    const row = this.findOwnerStmt.get(commentId) as unknown as RawCommentOwnerRow | undefined
    if (!row || Number(row.article_id) !== articleId) return 'not_found'
    if (Number(row.author_id) !== actorId) return 'forbidden'
    this.deleteStmt.run(commentId)
    return 'deleted'
  }

  listTags(): string[] {
    const rows = this.listTagsStmt.all() as unknown as RawTagRow[]
    return rows.map((r) => r.name)
  }
}
