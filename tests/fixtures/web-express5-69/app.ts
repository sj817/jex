import express from 'express'
import type { TodoStore } from './db.ts'

export class HttpError extends Error {
  readonly status: number
  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

export function createApp(store: TodoStore): express.Express {
  const app = express()
  app.use(express.json())

  app.get('/health', (_req, res) => {
    res.json({ ok: true, service: 'web-express5-69' })
  })

  app.get('/boom', (_req, _res, next) => {
    next(new HttpError(500, 'boom-500'))
  })

  const requireAuth: express.RequestHandler = (req, res, next) => {
    const authHeader = req.headers.authorization
    let token = ''
    if (typeof authHeader === 'string' && authHeader.startsWith('Bearer ')) {
      token = authHeader.slice(7).trim()
    } else if (typeof req.headers['x-api-token'] === 'string') {
      token = req.headers['x-api-token'].trim()
    }
    if (!store.verifyToken(token)) {
      res.status(401).json({ error: 'unauthorized' })
      return
    }
    next()
  }

  const todos = express.Router()
  todos.use(requireAuth)

  todos.get('/', (_req, res) => {
    res.json({ items: store.list() })
  })

  todos.post('/', (req, res) => {
    const body = req.body as { title?: unknown } | undefined
    if (!body || typeof body.title !== 'string' || body.title.trim().length === 0) {
      res.status(400).json({ error: 'title is required' })
      return
    }
    const created = store.create(body.title.trim())
    res.status(201).json(created)
  })

  todos.patch('/:id', (req, res) => {
    const id = Number(req.params.id)
    if (!Number.isInteger(id) || id <= 0) {
      res.status(400).json({ error: 'invalid id' })
      return
    }
    const body = (req.body ?? {}) as { title?: unknown; done?: unknown }
    const title = typeof body.title === 'string' ? body.title.trim() : undefined
    const done = typeof body.done === 'boolean' ? body.done : undefined
    const updated = store.update(id, title, done)
    if (!updated) {
      res.status(404).json({ error: 'not found' })
      return
    }
    res.json(updated)
  })

  todos.delete('/:id', (req, res) => {
    const id = Number(req.params.id)
    if (!Number.isInteger(id) || id <= 0) {
      res.status(400).json({ error: 'invalid id' })
      return
    }
    if (!store.remove(id)) {
      res.status(404).json({ error: 'not found' })
      return
    }
    res.json({ deleted: true, id })
  })

  app.use('/api/todos', todos)

  app.use(
    (err: Error, _req: express.Request, res: express.Response, _next: express.NextFunction) => {
      const status = err instanceof HttpError ? err.status : 500
      res.status(status).json({ error: err.message })
    },
  )

  return app
}
