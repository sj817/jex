import { parseCookie, parseSetCookie, stringifyCookie, stringifySetCookie } from 'cookie'
import cors from 'cors'
import mime from 'mime-types'
import type { CorsCheckResult, WebStdlibSummary } from './types.ts'

interface MockReq {
  readonly method: string
  readonly headers: Record<string, string>
}

interface MockRes {
  setHeader(key: string, value: string | string[]): void
  getHeader(key: string): string | undefined
  statusCode: number
  end(): void
}

function runCorsRequest(
  mw: (req: MockReq, res: MockRes, next: () => void) => void,
  method: string,
  origin: string,
): CorsCheckResult {
  const headers: Record<string, string> = {}
  let ended = false
  let status = 200
  const req: MockReq = { method, headers: { origin } }
  const res: MockRes = {
    setHeader(key: string, value: string | string[]): void {
      headers[key.toLowerCase()] = Array.isArray(value) ? value.join(', ') : String(value)
    },
    getHeader(key: string): string | undefined {
      return headers[key.toLowerCase()]
    },
    get statusCode(): number {
      return status
    },
    set statusCode(next: number) {
      status = next
    },
    end(): void {
      ended = true
    },
  }
  mw(req, res, () => {})
  return {
    status,
    ended,
    acao: headers['access-control-allow-origin'] ?? null,
    vary: headers.vary ?? null,
  }
}

export function runWebStdlibSuite(): WebStdlibSummary {
  const parsed = parseCookie('session=abc%20123; theme=dark; lang=zh-TW')
  const cookieHeader = stringifyCookie({ session: 'abc 123', theme: 'dark' })
  const setCookie = stringifySetCookie({
    name: 'session',
    value: 'abc 123',
    httpOnly: true,
    secure: true,
    sameSite: 'lax',
    path: '/',
    maxAge: 3600,
  })
  const reparsed = parseSetCookie(setCookie)
  const cookieOk =
    parsed.session === 'abc 123' &&
    parsed.theme === 'dark' &&
    cookieHeader === 'session=abc%20123; theme=dark' &&
    reparsed.name === 'session' &&
    reparsed.httpOnly === true

  const jsonMime = mime.lookup('config.json')
  const pngMime = mime.lookup('/assets/logo.png')
  const htmlType = mime.contentType('index.html')
  const cssExt = mime.extension('text/css')
  const mimeOk =
    jsonMime === 'application/json' &&
    pngMime === 'image/png' &&
    htmlType === 'text/html; charset=utf-8' &&
    cssExt === 'css'

  const allowlist = new Set(['https://app.example.com', 'https://admin.example.com'])
  const mw = cors({
    origin: (origin: string | undefined, cb: (err: Error | null, allow?: boolean) => void) => {
      if (!origin || allowlist.has(origin)) {
        cb(null, true)
      } else {
        cb(null, false)
      }
    },
    methods: ['GET', 'POST', 'OPTIONS'],
    credentials: true,
  }) as (req: MockReq, res: MockRes, next: () => void) => void

  const allowedCors = runCorsRequest(mw, 'GET', 'https://app.example.com')
  const preflightCors = runCorsRequest(mw, 'OPTIONS', 'https://admin.example.com')
  const deniedCors = runCorsRequest(mw, 'GET', 'https://evil.example.com')
  const corsOk =
    allowedCors.acao === 'https://app.example.com' &&
    preflightCors.status === 204 &&
    preflightCors.ended &&
    deniedCors.acao === null

  return {
    cookieOk,
    mimeOk,
    corsOk,
    parsedCookie: JSON.stringify(parsed),
    setCookie,
    contentType: String(htmlType),
    allowedCors,
    preflightCors,
    deniedCors,
  }
}
