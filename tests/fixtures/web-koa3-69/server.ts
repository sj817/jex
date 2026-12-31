import type { Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import Router from '@koa/router'
import Koa from 'koa'
import { NotesRepo } from './db.ts'
import { auditHeaders, errorBoundary, readJsonBody, requireToken } from './middleware.ts'
import { HttpError, type KoaContextLike, type KoaNext } from './types.ts'

const API_TOKEN = 'jex-koa3-secret-token'

let activeServer: Server | null = null
let activeRepo: NotesRepo | null = null

function closeActive(): void {
  const srv = activeServer
  const repo = activeRepo
  activeServer = null
  activeRepo = null
  if (srv) {
    srv.close(() => {
      if (repo) repo.close()
    })
  } else if (repo) {
    repo.close()
  }
}

function parseNoteId(raw: string): number {
  const id = Number.parseInt(raw, 10)
  if (!Number.isFinite(id) || id <= 0) {
    throw new HttpError(400, 'invalid note id')
  }
  return id
}

function createKoaApp(repo: NotesRepo): Koa {
  const app = new Koa()
  const router = new Router()
  const auth = requireToken(API_TOKEN)

  app.use(errorBoundary() as unknown as Koa.Middleware)
  app.use(auditHeaders('jex-koa3') as unknown as Koa.Middleware)

  app.use(async (ctx: Koa.Context, next: KoaNext) => {
    ctx.set('connection', 'close')
    await next()
  })

  router.get('/health', (ctx: KoaContextLike) => {
    ctx.status = 200
    ctx.body = { ok: true, framework: 'koa3' }
  })

  router.get('/api/notes', (ctx: KoaContextLike) => {
    const notes = repo.list()
    ctx.status = 200
    ctx.body = { notes, count: notes.length }
  })

  router.get('/api/notes/:id', (ctx: KoaContextLike) => {
    const note = repo.getById(parseNoteId(ctx.params.id))
    if (!note) throw new HttpError(404, 'note not found')
    ctx.status = 200
    ctx.body = { note }
  })

  router.post('/api/notes', auth as unknown as Router.Middleware, async (ctx: KoaContextLike) => {
    const body = await readJsonBody(ctx.req)
    const title = typeof body.title === 'string' ? body.title.trim() : ''
    const content = typeof body.body === 'string' ? body.body.trim() : ''
    if (!title || !content) throw new HttpError(400, 'title and body required')
    const note = repo.create(title, content, ctx.state.user ?? 'unknown')
    ctx.status = 201
    ctx.body = { note }
  })

  router.put('/api/notes/:id', auth as unknown as Router.Middleware, async (ctx: KoaContextLike) => {
    const id = parseNoteId(ctx.params.id)
    const body = await readJsonBody(ctx.req)
    const title = typeof body.title === 'string' ? body.title.trim() : ''
    const content = typeof body.body === 'string' ? body.body.trim() : ''
    if (!title || !content) throw new HttpError(400, 'title and body required')
    const note = repo.update(id, title, content)
    if (!note) throw new HttpError(404, 'note not found')
    ctx.status = 200
    ctx.body = { note }
  })

  router.delete('/api/notes/:id', auth as unknown as Router.Middleware, (ctx: KoaContextLike) => {
    const id = parseNoteId(ctx.params.id)
    if (!repo.remove(id)) throw new HttpError(404, 'note not found')
    ctx.status = 200
    ctx.body = { deleted: true, id }
  })

  router.get('/api/boom', () => {
    throw new Error('simulated onion crash')
  })

  router.get('/__shutdown', (ctx: KoaContextLike) => {
    ctx.status = 200
    ctx.body = { stopped: true }
    setImmediate(() => {
      closeActive()
    })
  })

  app.use(router.routes() as unknown as Koa.Middleware)
  app.use(router.allowedMethods() as unknown as Koa.Middleware)
  return app
}

async function reqJson(
  base: string,
  method: string,
  urlPath: string,
  opts: { token?: string; body?: unknown } = {},
): Promise<{ status: number; headers: Headers; text: string }> {
  const headers: Record<string, string> = {}
  if (opts.token) headers.authorization = 'Bearer ' + opts.token
  if (opts.body !== undefined) headers['content-type'] = 'application/json'
  const res = await fetch(base + urlPath, {
    method,
    headers,
    body: opts.body !== undefined ? JSON.stringify(opts.body) : undefined,
  })
  return { status: res.status, headers: res.headers, text: await res.text() }
}

async function main(): Promise<void> {
  const repo = new NotesRepo(':memory:')
  const app = createKoaApp(repo)
  let listeningPort = 0
  await new Promise<void>((resolve) => {
    const srv = app.listen(0, '127.0.0.1', () => {
      const addr = srv.address() as AddressInfo
      listeningPort = addr.port
      resolve()
    })
    activeServer = srv
    activeRepo = repo
  })
  const base = 'http://127.0.0.1:' + listeningPort
  try {
    const health = await reqJson(base, 'GET', '/health')
    const unauth = await reqJson(base, 'POST', '/api/notes', {
      body: { title: 'Blocked', body: 'No token' },
    })
    const c1 = await reqJson(base, 'POST', '/api/notes', {
      token: API_TOKEN,
      body: { title: 'Onion Layer', body: 'Koa 3 async middleware' },
    })
    const c1Json = JSON.parse(c1.text) as { note: { id: number; author: string } }
    const c2 = await reqJson(base, 'POST', '/api/notes', {
      token: API_TOKEN,
      body: { title: 'SQLite CRUD', body: 'Prepared statements' },
    })
    const c2Json = JSON.parse(c2.text) as { note: { id: number } }
    const list1 = await reqJson(base, 'GET', '/api/notes')
    const list1Json = JSON.parse(list1.text) as { count: number }
    const getOne = await reqJson(base, 'GET', '/api/notes/' + c1Json.note.id)
    const getMiss = await reqJson(base, 'GET', '/api/notes/999')
    const upd = await reqJson(base, 'PUT', '/api/notes/' + c1Json.note.id, {
      token: API_TOKEN,
      body: { title: 'Onion Layer v2', body: 'Updated content' },
    })
    const updJson = JSON.parse(upd.text) as { note: { title: string } }
    const del = await reqJson(base, 'DELETE', '/api/notes/' + c2Json.note.id, { token: API_TOKEN })
    const list2 = await reqJson(base, 'GET', '/api/notes')
    const list2Json = JSON.parse(list2.text) as { count: number }
    const boom = await reqJson(base, 'GET', '/api/boom')
    const stop = await reqJson(base, 'GET', '/__shutdown')
    console.log(
      JSON.stringify({
        healthStatus: health.status,
        runtime: health.headers.get('x-runtime'),
        unauthStatus: unauth.status,
        unauthCaught: unauth.headers.get('x-error-caught'),
        create1Status: c1.status,
        create1Author: c1Json.note.author,
        onionTrace: c1.headers.get('x-onion-trace'),
        listBefore: list1Json.count,
        getOneStatus: getOne.status,
        getMissStatus: getMiss.status,
        updateTitle: updJson.note.title,
        deleteStatus: del.status,
        listAfter: list2Json.count,
        boomStatus: boom.status,
        boomCaught: boom.headers.get('x-error-caught'),
        shutdownStatus: stop.status,
      }),
    )
  } finally {
    closeActive()
  }
}

main()
