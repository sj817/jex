import { Hono } from 'hono'
import type { AppConfig } from '../config.ts'
import { optionalAuth, requireAuth } from '../middleware/auth.ts'
import type { ArticlesRepo } from '../repos/articles-repo.ts'
import type { CommentsRepo } from '../repos/comments-repo.ts'
import {
  articleQuerySchema,
  commentSchema,
  createArticleSchema,
  validateJson,
  validateQuery,
} from '../schemas.ts'
import { type AppEnv, HttpError } from '../types.ts'

export function createArticlesRoutes(
  articlesRepo: ArticlesRepo,
  commentsRepo: CommentsRepo,
  config: AppConfig,
): Hono<AppEnv> {
  const app = new Hono<AppEnv>()
  const optAuth = optionalAuth(config.jwtSecret)
  const auth = requireAuth(config.jwtSecret)

  app.get('/articles', optAuth, (c) => {
    const query = validateQuery(c, articleQuerySchema)
    const limit = Math.min(query.limit ?? config.defaultLimit, config.maxLimit)
    const offset = query.offset ?? 0
    const viewer = c.get('user')
    const data = articlesRepo.list({
      tag: query.tag,
      author: query.author,
      limit,
      offset,
      viewerId: viewer ? viewer.sub : null,
    })
    return c.json(data, 200)
  })

  app.post('/articles', auth, async (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const data = await validateJson(c, createArticleSchema)
    const article = articlesRepo.create({
      title: data.article.title,
      description: data.article.description,
      body: data.article.body,
      tagList: data.article.tagList ?? [],
      authorId: current.sub,
    })
    return c.json({ article }, 201)
  })

  app.get('/articles/:slug', optAuth, (c) => {
    const slug = c.req.param('slug')
    const viewer = c.get('user')
    const article = articlesRepo.findBySlug(slug, viewer ? viewer.sub : null)
    if (!article) throw new HttpError(404, 'article not found')
    return c.json({ article }, 200)
  })

  app.post('/articles/:slug/favorite', auth, (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const article = articlesRepo.favorite(c.req.param('slug'), current.sub)
    if (!article) throw new HttpError(404, 'article not found')
    return c.json({ article }, 200)
  })

  app.delete('/articles/:slug/favorite', auth, (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const article = articlesRepo.unfavorite(c.req.param('slug'), current.sub)
    if (!article) throw new HttpError(404, 'article not found')
    return c.json({ article }, 200)
  })

  app.post('/articles/:slug/comments', auth, async (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const articleId = articlesRepo.findArticleIdBySlug(c.req.param('slug'))
    if (articleId === null) throw new HttpError(404, 'article not found')
    const data = await validateJson(c, commentSchema)
    const comment = commentsRepo.create(articleId, current.sub, data.comment.body)
    return c.json({ comment }, 201)
  })

  app.get('/articles/:slug/comments', (c) => {
    const articleId = articlesRepo.findArticleIdBySlug(c.req.param('slug'))
    if (articleId === null) throw new HttpError(404, 'article not found')
    const comments = commentsRepo.listByArticle(articleId)
    return c.json({ comments }, 200)
  })

  app.delete('/articles/:slug/comments/:id', auth, (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const articleId = articlesRepo.findArticleIdBySlug(c.req.param('slug'))
    if (articleId === null) throw new HttpError(404, 'article not found')
    const commentId = Number.parseInt(c.req.param('id'), 10)
    if (!Number.isFinite(commentId) || commentId <= 0) {
      throw new HttpError(400, 'invalid comment id')
    }
    const status = commentsRepo.deleteWithOwnerCheck(articleId, commentId, current.sub)
    if (status === 'not_found') throw new HttpError(404, 'comment not found')
    if (status === 'forbidden') throw new HttpError(403, 'not comment author')
    return c.json({ deleted: true, id: commentId }, 200)
  })

  app.get('/tags', (c) => {
    return c.json({ tags: commentsRepo.listTags() }, 200)
  })

  return app
}
