import { Hono } from 'hono'
import { basicAuth } from 'hono/basic-auth'
import { bearerAuth } from 'hono/bearer-auth'
import { bodyLimit } from 'hono/body-limit'
import { cors } from 'hono/cors'
import { etag } from 'hono/etag'
import { logger } from 'hono/logger'
import { prettyJSON } from 'hono/pretty-json'
import { requestId } from 'hono/request-id'
import { secureHeaders } from 'hono/secure-headers'
import { timing } from 'hono/timing'
import type { GatewayEnv } from './types.ts'

export interface GatewayBundle {
  readonly app: Hono<GatewayEnv>
  readonly logs: string[]
}

export function createGateway(): GatewayBundle {
  const logs: string[] = []
  const app = new Hono<GatewayEnv>()

  app.use('*', cors({ origin: 'https://example.com' }))
  app.use(
    '*',
    logger((message) => {
      logs.push(message)
    }),
  )
  app.use('*', timing())
  app.use('*', requestId({ headerName: 'X-Request-Id' }))
  app.use('*', secureHeaders())
  app.use('*', prettyJSON({ space: 2 }))
  app.use('/api/*', bodyLimit({ maxSize: 128 }))
  app.use('/api/etag', etag())
  app.use('/bearer/*', bearerAuth({ token: 'secret-token-68' }))
  app.use('/basic/*', basicAuth({ username: 'admin', password: 'pw-68' }))

  app.get('/api/ping', (c) =>
    c.json({ ok: true, id: c.get('requestId'), service: 'npm-matrix-68' }),
  )
  app.get('/api/etag', (c) =>
    c.json({ ok: true, resource: 'etag-68', version: 1 }),
  )
  app.post('/api/echo', async (c) => {
    const body = await c.req.text()
    return c.json({ ok: true, size: body.length })
  })
  app.get('/bearer/ok', (c) =>
    c.json({ ok: true, auth: 'bearer', id: c.get('requestId') }),
  )
  app.get('/basic/ok', (c) =>
    c.json({ ok: true, auth: 'basic', id: c.get('requestId') }),
  )

  return { app, logs }
}
