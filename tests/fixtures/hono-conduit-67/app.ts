import type { DatabaseSync } from 'node:sqlite'
import { Hono } from 'hono'
import { cors } from 'hono/cors'
import { type AppConfig, DEFAULT_CONFIG } from './config.ts'
import { hashPassword } from './crypto-jwt.ts'
import { openDatabase } from './db/connection.ts'
import { runMigrations } from './db/migrations.ts'
import { etagMiddleware, handleAppError, httpMetaMiddleware } from './middleware/http-meta.ts'
import { ArticlesRepo } from './repos/articles-repo.ts'
import { CommentsRepo } from './repos/comments-repo.ts'
import { UsersRepo } from './repos/users-repo.ts'
import { createArticlesRoutes } from './routes/articles-routes.ts'
import { createUsersRoutes } from './routes/users-routes.ts'
import type { AppEnv } from './types.ts'

export interface AppInstance {
  readonly app: Hono<AppEnv>
  readonly db: DatabaseSync
  readonly config: AppConfig
  readonly usersRepo: UsersRepo
  readonly articlesRepo: ArticlesRepo
  readonly commentsRepo: CommentsRepo
}

export function createApp(overrides: Partial<AppConfig> = {}): AppInstance {
  const config: AppConfig = {
    port: overrides.port ?? DEFAULT_CONFIG.port,
    dbPath: overrides.dbPath ?? DEFAULT_CONFIG.dbPath,
    jwtSecret: overrides.jwtSecret ?? DEFAULT_CONFIG.jwtSecret,
    jwtTtlSeconds: overrides.jwtTtlSeconds ?? DEFAULT_CONFIG.jwtTtlSeconds,
    defaultLimit: overrides.defaultLimit ?? DEFAULT_CONFIG.defaultLimit,
    maxLimit: overrides.maxLimit ?? DEFAULT_CONFIG.maxLimit,
    runtimeHeader: overrides.runtimeHeader ?? DEFAULT_CONFIG.runtimeHeader,
  }
  const db = openDatabase(config.dbPath)
  runMigrations(db)
  const usersRepo = new UsersRepo(db)
  const articlesRepo = new ArticlesRepo(db)
  const commentsRepo = new CommentsRepo(db)

  const app = new Hono<AppEnv>()
  app.onError(handleAppError)
  app.use('*', cors())
  app.use('*', httpMetaMiddleware(config.runtimeHeader))
  app.use('/api/*', etagMiddleware())

  app.get('/health', (c) => c.json({ ok: true, runtime: config.runtimeHeader }, 200))
  app.route('/api', createUsersRoutes(usersRepo, config))
  app.route('/api', createArticlesRoutes(articlesRepo, commentsRepo, config))

  return { app, db, config, usersRepo, articlesRepo, commentsRepo }
}

export function seedBenchmarkData(instance: AppInstance): void {
  const author = instance.usersRepo.create(
    'seed_author',
    'seed@jex.dev',
    hashPassword('seed-password-67'),
  )
  instance.articlesRepo.create({
    title: 'Zero-Shim Native Compilation with Zig',
    description: 'How Jex lowers TypeScript directly to native code.',
    body: 'Real Hono, Zod, node:sqlite, and node:crypto running natively without shims.',
    tagList: ['zig', 'typescript', 'native'],
    authorId: author.id,
  })
  instance.articlesRepo.create({
    title: 'Fast Regex Literals in Native Backends',
    description: 'Peephole lowering for regex test, exec, replace, split, and search.',
    body: 'Zero-allocation ASCII scanning and stateful lastIndex support.',
    tagList: ['zig', 'regex', 'hono'],
    authorId: author.id,
  })
  instance.articlesRepo.create({
    title: 'SQLite Foreign Keys and Transactions',
    description: 'Prepared StatementSync repositories with manual BEGIN/COMMIT/ROLLBACK.',
    body: 'Cascading deletes and normalized tag associations keep data consistent.',
    tagList: ['sqlite', 'backend'],
    authorId: author.id,
  })
}
