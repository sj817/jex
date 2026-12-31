import { createHash } from 'node:crypto'
import type { Context, MiddlewareHandler } from 'hono'
import { type AppEnv, HttpError } from '../types.ts'

export function httpMetaMiddleware(runtimeHeader: string): MiddlewareHandler<AppEnv> {
  let seq = 0
  return async (c, next) => {
    seq++
    c.set('requestId', 'req-' + seq)
    c.header('x-runtime', runtimeHeader)
    await next()
  }
}

export function etagMiddleware(): MiddlewareHandler<AppEnv> {
  return async (c, next) => {
    const ifNoneMatch = c.req.header('if-none-match') ?? ''
    await next()
    if (c.req.method !== 'GET' || !c.res.ok) return
    const body = await c.res.text()
    const hash = createHash('sha256').update(body).digest('hex').slice(0, 16)
    const etag = '"' + hash + '"'
    if (ifNoneMatch === '*' || ifNoneMatch === etag) {
      const headers = new Headers()
      headers.set('etag', etag)
      c.res = new Response(null, { status: 304, headers })
      return
    }
    const headers = new Headers(c.res.headers)
    headers.set('etag', etag)
    c.res = new Response(body, { status: c.res.status, headers })
  }
}

export function handleAppError(err: Error, c: Context<AppEnv>): Response {
  if (err instanceof HttpError) {
    const status = err.status as 400 | 401 | 403 | 404 | 409 | 422 | 500
    return c.json({ errors: { body: err.errors } }, status)
  }
  return c.json({ errors: { body: [err.message || 'internal server error'] } }, 500)
}
