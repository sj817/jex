import type { MiddlewareHandler } from 'hono'
import { verifyJwt } from '../crypto-jwt.ts'
import { type AppEnv, HttpError } from '../types.ts'

function extractToken(header: string | undefined): string | null {
  if (!header) return null
  const trimmed = header.trim()
  if (trimmed.startsWith('Token ')) return trimmed.slice(6).trim() || null
  if (trimmed.startsWith('Bearer ')) return trimmed.slice(7).trim() || null
  return null
}

export function optionalAuth(jwtSecret: string): MiddlewareHandler<AppEnv> {
  return async (c, next) => {
    const token = extractToken(c.req.header('authorization'))
    const payload = token ? verifyJwt(token, jwtSecret) : null
    c.set('user', payload)
    await next()
  }
}

export function requireAuth(jwtSecret: string): MiddlewareHandler<AppEnv> {
  return async (c, next) => {
    const token = extractToken(c.req.header('authorization'))
    const payload = token ? verifyJwt(token, jwtSecret) : null
    if (!payload) throw new HttpError(401, 'authentication required')
    c.set('user', payload)
    await next()
  }
}
