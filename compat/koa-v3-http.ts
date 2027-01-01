// Acyclic Pure-ARC Koa 3 runtime (shared core for Koa 2). Zero cycles:
// app -> mw; ctx -> { app, req, res, request, response, cookies, state }; req/res/cookies -> req/res/app.

import { Buffer } from 'node:buffer'
import http, { type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import type { Application } from './koa-v3.ts'

export type Rec = Record<string, unknown>

export type Box = Record<string, Rec>
export type MBox = Record<string, Record<string, (...a: unknown[]) => unknown>>
export type Req = IncomingMessage
export type Res = ServerResponse
export type Sock = { encrypted?: boolean; writable?: boolean } | null
export type ListenServer = { listen(...a: unknown[]): Server }
export type KoaMode = 2 | 3
export type KoaNext = () => Promise<void>
export type KoaMiddleware = (ctx: KoaContext, next: KoaNext) => unknown
export type Mw = KoaMiddleware
export type KoaCompose = (m: readonly Mw[]) => (c: KoaContext, n?: KoaNext) => Promise<void>
export type CookieOptions = Record<string, unknown>
export type KoaOptions = {
  env?: string
  keys?: string[]
  proxy?: boolean
  subdomainOffset?: number
  silent?: boolean
  compose?: KoaCompose
}

export type KoaContext = Rec & {
  app: Application
  req: Req
  res: Res
  request: Rec
  response: Rec
  state: Rec
  status: number
  body: unknown
  onerror(e: unknown): void
}

export const MIME: Record<string, string> = Object.fromEntries(
  'json:application/json; charset=utf-8|html:text/html; charset=utf-8|htm:text/html; charset=utf-8|text:text/plain; charset=utf-8|txt:text/plain; charset=utf-8|xml:application/xml|css:text/css; charset=utf-8|js:text/javascript; charset=utf-8|bin:application/octet-stream|png:image/png|jpg:image/jpeg|jpeg:image/jpeg|svg:image/svg+xml|pdf:application/pdf|urlencoded:application/x-www-form-urlencoded'
    .split('|')
    .map((p) => p.split(':') as [string, string]),
)
export const HTML_ESC = ['&amp;', '&lt;', '&gt;', '&quot;', '&#39;']
export const CLEAR_H = ['Content-Type', 'Content-Length', 'Transfer-Encoding']

export const statusText = (c: number) => http.STATUS_CODES[c] ?? String(c)
export const isEmpty = (c: number) => (c >= 100 && c < 200) || c === 204 || c === 205 || c === 304
export const isStream = (v: unknown): v is { pipe(d: Res): unknown } =>
  v !== null && typeof v === 'object' && typeof (v as { pipe?: unknown }).pipe === 'function'
export const isBuf = (v: unknown): v is Uint8Array => Buffer.isBuffer(v) || v instanceof Uint8Array
export const bl = (s: string) => Buffer.byteLength(s)
export const rq = (r: Rec) => r.req as Req
export const q = (r: Rec) => r._req as Req
export const rs = (r: Rec) => r.res as Res
export const ap = (r: Rec) => r._app as Application
export const toArr = (v: unknown) => (Array.isArray(v) ? v.map(String) : [String(v)])
export const head = (v: unknown, sep = ';') =>
  String(v ?? '')
    .split(sep, 1)[0]
    .trim()
export const escHtml = (s: string) => s.replace(/[&<>"']/g, (c) => HTML_ESC['&<>"\''.indexOf(c)])
export const hdr = (req: Req, f: string): string => {
  const k = f.toLowerCase()
  const h = req.headers
  const v = k === 'referer' || k === 'referrer' ? (h.referrer ?? h.referer) : h[k]
  if (Array.isArray(v)) {
    return v.join(', ')
  }
  return typeof v === 'string' ? v : ''
}

export const getProto = (req: Req, p: boolean) => {
  const fp = p && /^https\b/i.test(hdr(req, 'x-forwarded-proto').trim())
  return (req.socket as Sock)?.encrypted || fp ? 'https' : 'http'
}

export const getHost = (req: Req, proxy: boolean) =>
  head((proxy && hdr(req, 'x-forwarded-host')) || hdr(req, 'host'), ',')
export class HttpError extends Error {
  override name = 'HttpError'
  status: number
  statusCode: number
  expose: boolean
  headers?: Record<string, string | string[]>
  constructor(status = 500, message?: string) {
    const code = Number.isInteger(status) && status >= 400 && status < 600 ? status : 500
    super(message || statusText(code))
    this.status = this.statusCode = code
    this.expose = code < 500
  }
}

export const nonErr = (v: unknown) => new HttpError(500, `non-error thrown: ${String(v)}`)

export const isHttpError = (e: unknown): e is HttpError => {
  if (!(e instanceof Error)) {
    return false
  }
  const r = e as unknown as Rec
  return typeof r.expose === 'boolean' && typeof r.status === 'number' && r.status === r.statusCode
}

export function buildHttpError(mode: KoaMode, args: readonly unknown[]): HttpError {
  let status = 500
  let msg: string | undefined
  let err: HttpError | undefined
  let props: Rec | undefined
  for (let i = 0; i < args.length; i++) {
    const a = args[i]
    if (a instanceof Error) {
      err = a as HttpError
      status = Number(err.status ?? err.statusCode ?? status)
    } else if (typeof a === 'number' && (i === 0 || mode === 2)) {
      status = a
    } else if (typeof a === 'string') {
      msg = a
    } else if (a && typeof a === 'object') {
      props = a as Rec
    }
  }
  const code = Number.isInteger(status) && status >= 400 && status < 600 ? status : 500
  const meta = { status: code, statusCode: code, expose: code < 500 }
  const out = Object.assign(err ?? new HttpError(code, msg), props, meta)
  if (msg && err) {
    out.message = msg
  }
  return out
}

export const createHttpError = (...args: unknown[]) => buildHttpError(3, args)
type Step = { stack: readonly Mw[]; ctx: KoaContext; next?: KoaNext; i: number }
function runStep(s: Step, idx: number): Promise<void> {
  if (idx <= s.i) {
    return Promise.reject(new Error('next() called multiple times'))
  }
  s.i = idx
  const fn = idx === s.stack.length ? s.next : s.stack[idx]
  if (!fn) {
    return Promise.resolve()
  }
  try {
    return Promise.resolve(fn(s.ctx, () => runStep(s, idx + 1))).then(() => undefined)
  } catch (err) {
    return Promise.reject(err)
  }
}

const callMw = (fn: Mw, c: KoaContext, n: KoaNext): Promise<void> => {
  try {
    return Promise.resolve(fn(c, n)).then(() => undefined)
  } catch (e) {
    return Promise.reject(e)
  }
}

const singleNext = (next?: KoaNext): KoaNext => {
  let d = false
  return () => {
    if (d) {
      return Promise.reject(new Error('next() called multiple times'))
    }
    d = true
    return Promise.resolve(next?.())
  }
}

export function compose(mw: readonly Mw[]) {
  if (!Array.isArray(mw) || mw.some((f) => typeof f !== 'function')) {
    throw new TypeError('Middleware must be composed of functions!')
  }
  const stack = mw.slice()
  if (stack.length === 1) {
    const f0 = stack[0]
    return (ctx: KoaContext, next?: KoaNext) => callMw(f0, ctx, singleNext(next))
  }
  if (stack.length === 2) {
    const [f0, f1] = stack
    return (ctx: KoaContext, next?: KoaNext) => {
      let called = false
      return callMw(f0, ctx, () => {
        if (called) {
          return Promise.reject(new Error('next() called multiple times'))
        }
        called = true
        return callMw(f1, ctx, singleNext(next))
      })
    }
  }
  return (ctx: KoaContext, next?: KoaNext) => runStep({ stack, ctx, next, i: -1 }, 0)
}

export function resolveMime(input: string): string {
  if (Object.hasOwn(MIME, input)) {
    return MIME[input]
  }
  const raw = input.trim()
  const k = raw.replace(/^\./, '').toLowerCase()
  if (!raw || (!MIME[k] && !raw.includes('/'))) {
    return ''
  }
  const utf8 = !raw.includes(';') && (k.startsWith('text/') || k === 'application/json')
  return MIME[k] ?? (utf8 ? `${raw}; charset=utf-8` : raw)
}

export function backRef(req: Req, proxy: boolean): string | undefined {
  const ref = hdr(req, 'referrer')
  const host = getHost(req, proxy)
  try {
    const base = ref && host ? new URL(`${getProto(req, proxy)}://${host}`) : null
    return base && new URL(ref, base).origin === base.origin ? ref : undefined
  } catch {
    return
  }
}

export function matchTypes(actual: string, types: readonly (string | string[])[]): string | false {
  if (!actual) {
    return false
  }
  const flat = types.flatMap((t) => (Array.isArray(t) ? t : [t]))
  if (!flat.length) {
    return actual
  }
  const lowA = head(actual).toLowerCase()
  for (const c of flat) {
    const k = c.trim().replace(/^\./, '').toLowerCase()
    const tgt = head(MIME[k] ?? c.trim().toLowerCase())
    if (tgt === '*/*' || tgt === lowA) {
      return c
    }
    if (tgt.endsWith('/*') && lowA.startsWith(tgt.slice(0, -1))) {
      return lowA
    }
    if (tgt.startsWith('+') && lowA.endsWith(tgt)) {
      return lowA
    }
  }
  return false
}

export function makeCookies(req: Req, res: Res) {
  return {
    get(name: string): string | undefined {
      const list = hdr(req, 'cookie').split(';')
      const m = list.find((p) => head(p, '=') === name)
      return m ? m.slice(m.indexOf('=') + 1).trim() : undefined
    },
    set(this: Rec, name: string, value?: string | null, o: CookieOptions = {}) {
      const v = value ?? ''
      let exp = !v ? new Date(0) : (o.expires as Date | undefined)
      if (v && typeof o.maxAge === 'number') {
        exp = new Date(Date.now() + o.maxAge)
      }
      const ss = o.sameSite === true ? 'strict' : String(o.sameSite || '').toLowerCase()
      let line = `${name}=${v}`
      if (o.path !== false && o.path !== '') {
        line += `; path=${String(o.path ?? '/')}`
      }
      if (exp) {
        line += `; expires=${exp.toUTCString()}`
      }
      if (o.domain) {
        line += `; domain=${String(o.domain)}`
      }
      if (ss) {
        line += `; samesite=${ss}`
      }
      if (o.secure) {
        line += '; secure'
      }
      if (o.httpOnly !== false) {
        line += '; httponly'
      }
      const prev = res.getHeader('Set-Cookie')
      const keep = (c: string) => !o.overwrite || !c.startsWith(`${name}=`)
      res.setHeader('Set-Cookie', [...(prev ? toArr(prev).filter(keep) : []), line])
      return this
    },
  }
}

export type GetMap<T> = Record<string, (s: T) => unknown>
export type SetMap<T> = Record<string, (s: T, v: unknown) => void>
export type FnMap<T> = Record<string, (s: T, ...a: unknown[]) => unknown>
export function defFn<T>(p: Rec, fns: FnMap<T>) {
  for (const [k, fn] of Object.entries(fns)) {
    p[k] = function (this: T, ...a: unknown[]) {
      return fn(this, ...a)
    }
  }
}

export function defAcc<T>(p: Rec, gs: GetMap<T>, ss?: SetMap<T>) {
  for (const [k, g] of Object.entries(gs)) {
    const s = ss?.[k]
    const d: PropertyDescriptor = {
      configurable: true,
      get(this: T) {
        return g(this)
      },
    }
    if (s) {
      d.set = function (this: T, v: unknown) {
        s(this, v)
      }
    }
    Object.defineProperty(p, k, d)
  }
}

export function delegate(p: Rec, tgt: string, spec: string): void {
  const gs: GetMap<Box> = {}
  const ss: SetMap<Box> = {}
  for (const tok of spec.split(' ')) {
    const [alias, raw] = tok.includes(':') ? tok.split(':') : [tok.replace(/\*|\(\)$/, ''), tok]
    const k = raw.replace(/\*|\(\)$/, '')
    if (raw.endsWith('()')) {
      p[alias] = function (this: MBox, ...a: unknown[]) {
        return this[tgt][k](...a)
      }
    } else {
      gs[alias] = (s) => s[tgt][k]
      if (raw.endsWith('*')) {
        ss[alias] = (s, v) => {
          s[tgt][k] = v
        }
      }
    }
  }
  defAcc(p, gs, ss)
}

export function putQ(out: Record<string, string | string[]>, k: string, v: string): void {
  const p = Object.hasOwn(out, k) ? out[k] : undefined
  if (p === undefined) {
    out[k] = v
  } else if (Array.isArray(p)) {
    out[k] = [...p, v]
  } else {
    out[k] = [p, v]
  }
}

export function parseQs(qs: string): Record<string, string | string[]> {
  const out: Record<string, string | string[]> = {}
  if (!qs) {
    return out
  }
  if (qs.indexOf('%') === -1 && qs.indexOf('+') === -1) {
    for (let s = 0, len = qs.length; s <= len; ) {
      let a = qs.indexOf('&', s)
      if (a === -1) {
        a = len
      }
      if (a > s) {
        const eq = qs.indexOf('=', s)
        if (eq === -1 || eq > a) {
          putQ(out, qs.slice(s, a), '')
        } else {
          putQ(out, qs.slice(s, eq), qs.slice(eq + 1, a))
        }
      }
      if (a === len) {
        break
      }
      s = a + 1
    }
    return out
  }
  for (const [k, v] of new URLSearchParams(qs)) {
    putQ(out, k, v)
  }
  return out
}

export const fullUrl = (r: Rec, fb = '') => {
  const o = String(r.originalUrl)
  return /^https?:\/\//i.test(o) ? o : `${String(r.protocol)}://${String(r.host) || fb}${o}`
}
