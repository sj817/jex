import { Buffer } from 'node:buffer'
import { createHmac, scryptSync, timingSafeEqual } from 'node:crypto'
import type { JwtPayload } from './types.ts'

const PASSWORD_SALT = 'jex-conduit-scrypt-salt-v1'
const JWT_HEADER_B64 = toBase64Url(Buffer.from('{"alg":"HS256","typ":"JWT"}', 'utf8'))

function toBase64Url(buf: Buffer): string {
  return buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '')
}

function fromBase64Url(input: string): Buffer {
  let normalized = input.replace(/-/g, '+').replace(/_/g, '/')
  const rem = normalized.length % 4
  if (rem === 2) normalized += '=='
  else if (rem === 3) normalized += '='
  return Buffer.from(normalized, 'base64')
}

function hmacSha256Base64Url(data: string, secret: string): string {
  const digest = createHmac('sha256', secret).update(data).digest()
  return toBase64Url(digest)
}

export function hashPassword(password: string): string {
  const derived = scryptSync(password, PASSWORD_SALT, 32)
  return toBase64Url(derived)
}

export function verifyPassword(password: string, storedHash: string): boolean {
  const expected = fromBase64Url(storedHash)
  const actual = scryptSync(password, PASSWORD_SALT, 32)
  if (expected.length !== actual.length) return false
  return timingSafeEqual(expected, actual)
}

export function signJwt(
  claims: { readonly sub: number; readonly username: string; readonly email: string },
  secret: string,
  ttlSeconds: number,
  nowSec = Math.floor(Date.now() / 1000),
): string {
  const payload: JwtPayload = {
    sub: claims.sub,
    username: claims.username,
    email: claims.email,
    iat: nowSec,
    exp: nowSec + ttlSeconds,
  }
  const payloadB64 = toBase64Url(Buffer.from(JSON.stringify(payload), 'utf8'))
  const signingInput = JWT_HEADER_B64 + '.' + payloadB64
  const sig = hmacSha256Base64Url(signingInput, secret)
  return signingInput + '.' + sig
}

export function verifyJwt(
  token: string,
  secret: string,
  nowSec = Math.floor(Date.now() / 1000),
): JwtPayload | null {
  const parts = token.split('.')
  if (parts.length !== 3) return null
  const headerB64 = parts[0]
  const payloadB64 = parts[1]
  const sigB64 = parts[2]
  if (headerB64 !== JWT_HEADER_B64 || !payloadB64 || !sigB64) return null
  const expectedSig = hmacSha256Base64Url(headerB64 + '.' + payloadB64, secret)
  const a = Buffer.from(expectedSig, 'utf8')
  const b = Buffer.from(sigB64, 'utf8')
  if (a.length !== b.length || !timingSafeEqual(a, b)) return null
  let parsed: unknown
  try {
    parsed = JSON.parse(fromBase64Url(payloadB64).toString('utf8'))
  } catch {
    return null
  }
  if (typeof parsed !== 'object' || parsed === null) return null
  const obj = parsed as Record<string, unknown>
  if (
    typeof obj.sub !== 'number' ||
    typeof obj.username !== 'string' ||
    typeof obj.email !== 'string' ||
    typeof obj.iat !== 'number' ||
    typeof obj.exp !== 'number'
  ) {
    return null
  }
  if (obj.exp < nowSec) return null
  return {
    sub: obj.sub,
    username: obj.username,
    email: obj.email,
    iat: obj.iat,
    exp: obj.exp,
  }
}
