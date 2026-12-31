import { Buffer } from 'node:buffer'
import { createHash, timingSafeEqual } from 'node:crypto'
import type { IncomingMessage } from 'node:http'
import { HttpError, type KoaContextLike, type KoaMiddleware, type KoaNext } from './types.ts'

export function errorBoundary(): KoaMiddleware {
  return async (ctx: KoaContextLike, next: KoaNext): Promise<void> => {
    try {
      await next()
    } catch (err: unknown) {
      ctx.set('x-error-caught', 'true')
      if (err instanceof HttpError) {
        ctx.status = err.status
        ctx.body = { error: err.message }
        return
      }
      const message = err instanceof Error ? err.message : 'internal error'
      ctx.status = 500
      ctx.body = { error: message }
    }
  }
}

export function auditHeaders(runtimeTag: string): KoaMiddleware {
  let seq = 0
  return async (ctx: KoaContextLike, next: KoaNext): Promise<void> => {
    seq++
    const trace: string[] = ['audit:in']
    ctx.state.requestId = 'koa-' + seq
    ctx.state.onionTrace = trace
    ctx.set('x-runtime', runtimeTag)
    ctx.set('x-request-id', ctx.state.requestId)
    await next()
    trace.push('audit:out')
    ctx.set('x-onion-trace', trace.join('>'))
  }
}

function sha256Buf(text: string): Buffer {
  return createHash('sha256').update(text).digest()
}

export function requireToken(expectedToken: string): KoaMiddleware {
  const expectedDigest = sha256Buf(expectedToken)
  return async (ctx: KoaContextLike, next: KoaNext): Promise<void> => {
    const trace = ctx.state.onionTrace ?? []
    trace.push('auth:in')
    const raw = ctx.headers.authorization
    const header = typeof raw === 'string' ? raw : ''
    if (!header.startsWith('Bearer ')) {
      throw new HttpError(401, 'missing bearer token')
    }
    const providedDigest = sha256Buf(header.slice(7))
    if (!timingSafeEqual(expectedDigest, providedDigest)) {
      throw new HttpError(401, 'invalid bearer token')
    }
    ctx.state.user = 'koa_admin'
    await next()
    trace.push('auth:out')
  }
}

export function readJsonBody(req: IncomingMessage): Promise<Record<string, unknown>> {
  return new Promise<Record<string, unknown>>((resolve, reject) => {
    const chunks: Buffer[] = []
    req.on('data', (chunk: Buffer | string) => {
      chunks.push(typeof chunk === 'string' ? Buffer.from(chunk, 'utf8') : chunk)
    })
    req.on('end', () => {
      const text = Buffer.concat(chunks).toString('utf8')
      try {
        const parsed = JSON.parse(text) as unknown
        if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
          reject(new HttpError(400, 'body must be a JSON object'))
          return
        }
        resolve(parsed as Record<string, unknown>)
      } catch {
        reject(new HttpError(400, 'invalid JSON body'))
      }
    })
    req.on('error', (err: Error) => reject(err))
  })
}
