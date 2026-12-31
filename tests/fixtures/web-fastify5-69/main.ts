import Fastify from 'fastify'
import { openItemStore } from './db.ts'
import { createItemRoutes } from './routes.ts'
import type { HttpCodedError } from './types.ts'

const API_KEY = 'secret-fst5-69'

async function runSelfCheck(): Promise<void> {
  const store = openItemStore(':memory:')
  const app = Fastify({ logger: false })

  app.setErrorHandler((err: HttpCodedError, _req, reply) => {
    const status = typeof err.statusCode === 'number' && err.statusCode >= 400 ? err.statusCode : 500
    reply.code(status).send({ ok: false, error: err.message })
  })

  app.addHook('onRequest', async (req, reply) => {
    reply.header('x-app-stack', 'fastify5-sqlite-69')
    if (req.url.startsWith('/api/') && req.headers['x-api-key'] !== API_KEY) {
      reply.code(401).send({ ok: false, error: 'unauthorized' })
    }
  })

  app.register(createItemRoutes(store), { prefix: '/api' })

  await app.listen({ port: 0, host: '127.0.0.1' })
  const addr = app.server.address() as { port: number }
  const base = `http://127.0.0.1:${String(addr.port)}`
  const authHeaders = { 'x-api-key': API_KEY }
  const jsonHeaders = { 'x-api-key': API_KEY, 'content-type': 'application/json' }

  try {
    const unauth = await fetch(`${base}/api/items`)
    const createdA = await fetch(`${base}/api/items`, {
      method: 'POST',
      headers: jsonHeaders,
      body: JSON.stringify({ title: 'alpha' }),
    })
    const createdB = await fetch(`${base}/api/items`, {
      method: 'POST',
      headers: jsonHeaders,
      body: JSON.stringify({ title: 'beta' }),
    })
    const badReq = await fetch(`${base}/api/items`, {
      method: 'POST',
      headers: jsonHeaders,
      body: JSON.stringify({}),
    })
    const listRes = await fetch(`${base}/api/items?limit=1`, { headers: authHeaders })
    const getRes = await fetch(`${base}/api/items/2`, { headers: authHeaders })
    const delRes = await fetch(`${base}/api/items/1`, { method: 'DELETE', headers: authHeaders })
    const missRes = await fetch(`${base}/api/items/1`, { headers: authHeaders })

    const report = {
      unauth: [unauth.status, unauth.headers.get('x-app-stack'), await unauth.json()],
      createdA: [createdA.status, createdA.headers.get('x-app-stack'), await createdA.json()],
      createdB: [createdB.status, await createdB.json()],
      badReq: [badReq.status, await badReq.json()],
      list: [listRes.status, await listRes.json()],
      get: [getRes.status, await getRes.json()],
      del: [delRes.status, await delRes.json()],
      miss: [missRes.status, await missRes.json()],
    }
    console.log(JSON.stringify(report))
  } finally {
    await app.close()
    store.close()
  }
}

await runSelfCheck()
