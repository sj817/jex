// Acyclic Pure-ARC Koa 3 runtime (shared core for Koa 2). Zero cycles:
// app -> mw; ctx -> { app, req, res, request, response, cookies, state }; req/res/cookies -> req/res/app.

import { Buffer } from 'node:buffer'
import { EventEmitter } from 'node:events'
import http, { type IncomingMessage, type Server, type ServerResponse } from 'node:http'

type Rec = Record<string, unknown>
type Box = Record<string, Rec>
type MBox = Record<string, Record<string, (...a: unknown[]) => unknown>>
type Req = IncomingMessage
type Res = ServerResponse
type Sock = { encrypted?: boolean; writable?: boolean } | null
type ListenServer = { listen(...a: unknown[]): Server }
export type KoaMode = 2 | 3
export type KoaNext = () => Promise<void>
export type KoaMiddleware = (ctx: KoaContext, next: KoaNext) => unknown
type Mw = KoaMiddleware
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

const MIME: Record<string, string> = Object.fromEntries(
  'json:application/json; charset=utf-8|html:text/html; charset=utf-8|htm:text/html; charset=utf-8|text:text/plain; charset=utf-8|txt:text/plain; charset=utf-8|xml:application/xml|css:text/css; charset=utf-8|js:text/javascript; charset=utf-8|bin:application/octet-stream|png:image/png|jpg:image/jpeg|jpeg:image/jpeg|svg:image/svg+xml|pdf:application/pdf|urlencoded:application/x-www-form-urlencoded'
    .split('|')
    .map((p) => p.split(':') as [string, string]),
)
const HTML_ESC = ['&amp;', '&lt;', '&gt;', '&quot;', '&#39;']
const CLEAR_H = ['Content-Type', 'Content-Length', 'Transfer-Encoding']
const statusText = (c: number) => http.STATUS_CODES[c] ?? String(c)
const isEmpty = (c: number) => (c >= 100 && c < 200) || c === 204 || c === 205 || c === 304
const isStream = (v: unknown): v is { pipe(d: Res): unknown } =>
  v !== null && typeof v === 'object' && typeof (v as { pipe?: unknown }).pipe === 'function'
const isBuf = (v: unknown): v is Uint8Array => Buffer.isBuffer(v) || v instanceof Uint8Array
const bl = (s: string) => Buffer.byteLength(s)
const rq = (r: Rec) => r.req as Req
const q = (r: Rec) => r._req as Req
const rs = (r: Rec) => r.res as Res
const ap = (r: Rec) => r._app as Application
const toArr = (v: unknown) => (Array.isArray(v) ? v.map(String) : [String(v)])
const head = (v: unknown, sep = ';') =>
  String(v ?? '')
    .split(sep, 1)[0]
    .trim()
const escHtml = (s: string) => s.replace(/[&<>"']/g, (c) => HTML_ESC['&<>"\''.indexOf(c)])
const hdr = (req: Req, f: string): string => {
  const k = f.toLowerCase()
  const h = req.headers
  const v = k === 'referer' || k === 'referrer' ? (h.referrer ?? h.referer) : h[k]
  return Array.isArray(v) ? v.join(', ') : typeof v === 'string' ? v : ''
}
const getProto = (req: Req, p: boolean) => {
  const fp = p && /^https\b/i.test(hdr(req, 'x-forwarded-proto').trim())
  return (req.socket as Sock)?.encrypted || fp ? 'https' : 'http'
}
const getHost = (req: Req, proxy: boolean) =>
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
const nonErr = (v: unknown) => new HttpError(500, `non-error thrown: ${String(v)}`)
export const isHttpError = (e: unknown): e is HttpError => {
  if (!(e instanceof Error)) return false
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
    } else if (typeof a === 'number' && (i === 0 || mode === 2)) status = a
    else if (typeof a === 'string') msg = a
    else if (a && typeof a === 'object') props = a as Rec
  }
  const code = Number.isInteger(status) && status >= 400 && status < 600 ? status : 500
  const meta = { status: code, statusCode: code, expose: code < 500 }
  const out = Object.assign(err ?? new HttpError(code, msg), props, meta)
  if (msg && err) out.message = msg
  return out
}
export const createHttpError = (...args: unknown[]) => buildHttpError(3, args)
type Step = { stack: readonly Mw[]; ctx: KoaContext; next?: KoaNext; i: number }
function runStep(s: Step, idx: number): Promise<void> {
  if (idx <= s.i) return Promise.reject(new Error('next() called multiple times'))
  s.i = idx
  const fn = idx === s.stack.length ? s.next : s.stack[idx]
  if (!fn) return Promise.resolve()
  try {
    return Promise.resolve(fn(s.ctx, () => runStep(s, idx + 1))).then(() => undefined)
  } catch (err) {
    return Promise.reject(err)
  }
}
const callMw = (fn: Mw, c: KoaContext, n: KoaNext): Promise<void> => {
  try { return Promise.resolve(fn(c, n)).then(() => undefined) } catch (e) { return Promise.reject(e) }
}
const singleNext = (next?: KoaNext): KoaNext => {
  let d = false
  return () => (d ? Promise.reject(new Error('next() called multiple times')) : ((d = true), Promise.resolve(next?.())))
}
export function compose(mw: readonly Mw[]) {
  if (!Array.isArray(mw) || mw.some((f) => typeof f !== 'function'))
    throw new TypeError('Middleware must be composed of functions!')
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
        if (called) return Promise.reject(new Error('next() called multiple times'))
        called = true
        return callMw(f1, ctx, singleNext(next))
      })
    }
  }
  return (ctx: KoaContext, next?: KoaNext) => runStep({ stack, ctx, next, i: -1 }, 0)
}
function resolveMime(input: string): string {
  if (Object.hasOwn(MIME, input)) return MIME[input]
  const raw = input.trim()
  const k = raw.replace(/^\./, '').toLowerCase()
  if (!raw || (!MIME[k] && !raw.includes('/'))) return ''
  const utf8 = !raw.includes(';') && (k.startsWith('text/') || k === 'application/json')
  return MIME[k] ?? (utf8 ? `${raw}; charset=utf-8` : raw)
}
function backRef(req: Req, proxy: boolean): string | undefined {
  const ref = hdr(req, 'referrer')
  const host = getHost(req, proxy)
  try {
    const base = ref && host ? new URL(`${getProto(req, proxy)}://${host}`) : null
    return base && new URL(ref, base).origin === base.origin ? ref : undefined
  } catch {
    return
  }
}
function matchTypes(actual: string, types: readonly (string | string[])[]): string | false {
  if (!actual) return false
  const flat = types.flatMap((t) => (Array.isArray(t) ? t : [t]))
  if (!flat.length) return actual
  const lowA = head(actual).toLowerCase()
  for (const c of flat) {
    const k = c.trim().replace(/^\./, '').toLowerCase()
    const tgt = head(MIME[k] ?? c.trim().toLowerCase())
    if (tgt === '*/*' || tgt === lowA) return c
    if (tgt.endsWith('/*') && lowA.startsWith(tgt.slice(0, -1))) return lowA
    if (tgt.startsWith('+') && lowA.endsWith(tgt)) return lowA
  }
  return false
}
function makeCookies(req: Req, res: Res) {
  return {
    get(name: string): string | undefined {
      const list = hdr(req, 'cookie').split(';')
      const m = list.find((p) => head(p, '=') === name)
      return m ? m.slice(m.indexOf('=') + 1).trim() : undefined
    },
    set(this: Rec, name: string, value?: string | null, o: CookieOptions = {}) {
      const v = value ?? ''
      let exp = !v ? new Date(0) : (o.expires as Date | undefined)
      if (v && typeof o.maxAge === 'number') exp = new Date(Date.now() + o.maxAge)
      const ss = o.sameSite === true ? 'strict' : String(o.sameSite || '').toLowerCase()
      let line = `${name}=${v}`
      if (o.path !== false && o.path !== '') line += `; path=${String(o.path ?? '/')}`
      if (exp) line += `; expires=${exp.toUTCString()}`
      if (o.domain) line += `; domain=${String(o.domain)}`
      if (ss) line += `; samesite=${ss}`
      if (o.secure) line += '; secure'
      if (o.httpOnly !== false) line += '; httponly'
      const prev = res.getHeader('Set-Cookie')
      const keep = (c: string) => !o.overwrite || !c.startsWith(`${name}=`)
      res.setHeader('Set-Cookie', [...(prev ? toArr(prev).filter(keep) : []), line])
      return this
    },
  }
}
type GetMap<T> = Record<string, (s: T) => unknown>
type SetMap<T> = Record<string, (s: T, v: unknown) => void>
type FnMap<T> = Record<string, (s: T, ...a: unknown[]) => unknown>
function defFn<T>(p: Rec, fns: FnMap<T>) {
  for (const [k, fn] of Object.entries(fns))
    p[k] = function (this: T, ...a: unknown[]) {
      return fn(this, ...a)
    }
}
function defAcc<T>(p: Rec, gs: GetMap<T>, ss?: SetMap<T>) {
  for (const [k, g] of Object.entries(gs)) {
    const s = ss?.[k]
    const d: PropertyDescriptor = {
      configurable: true,
      get(this: T) {
        return g(this)
      },
    }
    if (s)
      d.set = function (this: T, v: unknown) {
        s(this, v)
      }
    Object.defineProperty(p, k, d)
  }
}
function delegate(p: Rec, tgt: string, spec: string): void {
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
      if (raw.endsWith('*')) ss[alias] = (s, v) => void (s[tgt][k] = v)
    }
  }
  defAcc(p, gs, ss)
}
function putQ(out: Record<string, string | string[]>, k: string, v: string): void {
  const p = Object.hasOwn(out, k) ? out[k] : undefined
  out[k] = p === undefined ? v : Array.isArray(p) ? [...p, v] : [p, v]
}
function parseQs(qs: string): Record<string, string | string[]> {
  const out: Record<string, string | string[]> = {}
  if (!qs) return out
  if (qs.indexOf('%') === -1 && qs.indexOf('+') === -1) {
    for (let s = 0, len = qs.length; s <= len; ) {
      let a = qs.indexOf('&', s)
      if (a === -1) a = len
      if (a > s) {
        const eq = qs.indexOf('=', s)
        if (eq === -1 || eq > a) putQ(out, qs.slice(s, a), '')
        else putQ(out, qs.slice(s, eq), qs.slice(eq + 1, a))
      }
      if (a === len) break
      s = a + 1
    }
    return out
  }
  for (const [k, v] of new URLSearchParams(qs)) putQ(out, k, v)
  return out
}
const fullUrl = (r: Rec, fb = '') => {
  const o = String(r.originalUrl)
  return /^https?:\/\//i.test(o) ? o : `${String(r.protocol)}://${String(r.host) || fb}${o}`
}
const reqProto: Rec = {}
defFn<Rec>(reqProto, {
  get: (r, f) => hdr(rq(r), String(f)),
  is: (r, ...t) => {
    const cl = hdr(rq(r), 'content-length')
    const has = hdr(rq(r), 'transfer-encoding') || (cl && !Number.isNaN(Number(cl)))
    return has ? matchTypes(String(r.type), t as (string | string[])[]) : null
  },
})
delegate(reqProto, 'req', 'header:headers headers* method* url* socket')
defAcc<Rec>(
  reqProto,
  {
    path: (r) => {
      const u = String(r.url || '/')
      const qi = u.indexOf('?')
      return qi < 0 ? u || '/' : u.slice(0, qi) || '/'
    },
    querystring: (r) => {
      const u = String(r.url || '/')
      const qi = u.indexOf('?')
      return qi === -1 ? '' : u.slice(qi + 1)
    },
    search: (r) => {
      const qs = r.querystring as string
      return qs ? `?${qs}` : ''
    },
    query: (r) => {
      const qs = r.querystring as string
      if (r._qStr === qs && r._qVal) return r._qVal
      return ((r._qStr = qs), (r._qVal = parseQs(qs)))
    },
    host: (r) => getHost(rq(r), ap(r).proxy),
    hostname: (r) => String(r.host).replace(/:\d+$|^\[|\]$/g, ''),
    protocol: (r) => getProto(rq(r), ap(r).proxy),
    secure: (r) => r.protocol === 'https',
    origin: (r) => (r._mode === 2 ? `${r.protocol}://${r.host}` : rq(r).headers.origin || null),
    href: (r) => fullUrl(r),
    URL: (r) => (r._urlObj ??= new URL(fullUrl(r, 'localhost'))),
    type: (r) => head(hdr(rq(r), 'content-type')),
    length: (r) => Number.parseInt(hdr(rq(r), 'content-length'), 10) || undefined,
  },
  {
    path: (r, v) => void (r.url = r.querystring ? `${v}?${r.querystring}` : String(v)),
    querystring: (r, v) => {
      const c = String(v).replace(/^\?/, '')
      const b = head(r.url || '/', '?') || '/'
      r.url = c ? `${b}?${c}` : b
    },
    search: (r, v) => void (r.querystring = String(v)),
  },
)
function setHdr(res: Res, field: string | Rec, val?: unknown): void {
  if (res.headersSent || !field) return
  const norm = (v: unknown) => (Array.isArray(v) ? v.map(String) : String(v))
  if (typeof field === 'string') res.setHeader(field, norm(val))
  else for (const [k, v] of Object.entries(field)) res.setHeader(k, norm(v))
  if (res.hasHeader('Transfer-Encoding')) res.removeHeader('Content-Length')
}
function doRedirect(r: Rec, url: string, alt?: string): void {
  const req = q(r)
  let tgt = r._mode === 2 && url === 'back' ? backRef(req, ap(r).proxy) || alt || '/' : url
  if (/^https?:\/\//i.test(tgt)) tgt = new URL(tgt).toString()
  rs(r).setHeader('Location', encodeURI(tgt))
  const st = rs(r).statusCode
  if (!((st >= 300 && st <= 303) || st === 305 || st === 307 || st === 308)) r.status = 302
  const acc = hdr(req, 'accept').toLowerCase()
  const html = acc.includes('text/html') || acc.includes('*/*') || !acc
  r.type = html ? MIME.html : MIME.text
  r.body = `Redirecting to ${html ? escHtml(tgt) : tgt}.`
}
function setResBody(r: Rec, val: unknown): void {
  const prev = r._body
  r._body = val
  const res = rs(r)
  if (val == null) {
    if (!isEmpty(res.statusCode)) r.status = 204
    if (val === null) r._explicitNullBody = true
    if (!res.headersSent) for (const h of CLEAR_H) res.removeHeader(h)
    return
  }
  if (!r._explicitStatus) r.status = 200
  const noType = !res.hasHeader('Content-Type')
  if (typeof val === 'string' || isBuf(val)) {
    if (noType) r.type = typeof val === 'string' ? (/^\s*</.test(val) ? 'html' : 'text') : 'bin'
    r.length = typeof val === 'string' ? bl(val) : val.byteLength
  } else if (isStream(val)) {
    if (prev != null && prev !== val && !res.headersSent) res.removeHeader('Content-Length')
    if (noType) r.type = 'bin'
  } else {
    if (!res.headersSent) res.removeHeader('Content-Length')
    if (r._mode === 2 || !r.type || !/\bjson\b/i.test(String(r.type))) r.type = 'json'
  }
}
function bodyLen(r: Rec): number | undefined {
  const cl = rs(r).getHeader('Content-Length')
  if (cl !== undefined) return Number.parseInt(String(cl), 10) || 0
  const b = r._body
  if (b == null || isStream(b)) return
  return typeof b === 'string' ? bl(b) : isBuf(b) ? b.byteLength : bl(JSON.stringify(b))
}
const isW = (s: Res) => !s.writableEnded && !s.finished && (s.socket as Sock)?.writable !== false
const RES_NATIVE = 'socket flushHeaders() get:getHeader() has:hasHeader() headerSent:headersSent'
const resProto: Rec = {}
defFn<Rec>(resProto, {
  remove: (r, f) => void (!rs(r).headersSent && rs(r).removeHeader(String(f))),
  is: (r, ...t) => matchTypes(String(r.type), t as (string | string[])[]),
  set: (r, f, v) => setHdr(rs(r), f as string | Rec, v),
  append: (r, f, v) => {
    const k = String(f)
    const p = rs(r).getHeader(k)
    setHdr(rs(r), k, p === undefined || p === '' ? v : [...toArr(p), ...toArr(v)])
  },
  redirect: (r, u, a) => doRedirect(r, String(u), a as string | undefined),
  back: (r, a) => doRedirect(r, backRef(q(r), ap(r).proxy) || String(a || '/')),
})
delegate(resProto, 'res', RES_NATIVE)
defAcc<Rec>(
  resProto,
  {
    header: (r) => rs(r).getHeaders(),
    headers: (r) => rs(r).getHeaders(),
    status: (r) => rs(r).statusCode,
    message: (r) => rs(r).statusMessage || statusText(rs(r).statusCode),
    body: (r) => r._body,
    length: bodyLen,
    writable: (r) => isW(rs(r)),
    type: (r) => head(rs(r).getHeader('Content-Type')),
  },
  {
    status: (r, v) => {
      const res = rs(r)
      const code = Number(v)
      if (res.headersSent) return
      if (!Number.isInteger(code) || code < 100 || code > 999)
        throw new RangeError(`invalid status code: ${code}`)
      r._explicitStatus = true
      res.statusCode = code
      if ((q(r).httpVersionMajor ?? 1) < 2 && (r._customMsg || (code !== 200 && code !== 201 && code !== 204 && code !== 404)))
        res.statusMessage = statusText(code)
      if (r._body != null && isEmpty(code)) r.body = null
    },
    message: (r, v) => {
      r._customMsg = true
      rs(r).statusMessage = String(v)
    },
    body: setResBody,
    length: (r, v) => {
      if (!rs(r).hasHeader('Transfer-Encoding')) rs(r).setHeader('Content-Length', String(v))
    },
    type: (r, v) => {
      const m = v ? resolveMime(String(v)) : ''
      if (m) rs(r).setHeader('Content-Type', m)
      else if (!rs(r).headersSent) rs(r).removeHeader('Content-Type')
    },
  },
)
function ctxOnError(this: KoaContext, err: unknown): void {
  if (err == null) return
  const e = err instanceof Error ? (err as HttpError) : nonErr(err)
  const sent = Boolean(this.headerSent || !this.writable)
  if (sent) (e as unknown as Rec).headerSent = true
  if (this.app.listenerCount('error') > 0) this.app.emit('error', e, this)
  else this.app.onerror(e)
  if (sent) return
  for (const h of this.res.getHeaderNames()) this.res.removeHeader(h)
  for (const [k, v] of Object.entries(e.headers ?? {})) {
    if (this._mode !== 3 || !/^content-(type|length)$/i.test(k)) setHdr(this.res, k, v)
  }
  const enoent = this._mode === 2 && (e as unknown as Rec).code === 'ENOENT'
  let code = enoent ? 404 : Number(e.status ?? e.statusCode)
  if (!Number.isInteger(code) || code < 100 || code > 999) code = 500
  const msg = e.expose ? e.message : statusText(code)
  this.status = e.status = code
  setHdr(this.res, { 'Content-Type': MIME.text, 'Content-Length': bl(msg) })
  this.res.end(msg)
}
const REQ_SPEC =
  'method* url* path* querystring* search* query header headers host hostname protocol secure origin href URL socket get() is()'
const RES_SPEC =
  'status* message* body* length* type* headerSent writable has() set() append() remove() flushHeaders() redirect()'
const CK_G: GetMap<KoaContext> = {
  cookies: (c) => (c._cookies ??= makeCookies(c.req, c.res)),
  state: (c) => (c._state ??= {}),
}
const CK_S: SetMap<KoaContext> = {
  cookies: (c, v) => void (c._cookies = v),
  state: (c, v) => void (c._state = v),
}
function makeCtxProto(includeBack: boolean): Rec {
  const p: Rec = { onerror: ctxOnError }
  defFn<KoaContext>(p, {
    throw: (c, ...a) => {
      throw buildHttpError(c._mode as KoaMode, a)
    },
    assert: (c, v, ...a) => {
      if (!v) throw buildHttpError(c._mode as KoaMode, a)
    },
  })
  defAcc(p, CK_G, CK_S)
  delegate(p, 'request', REQ_SPEC)
  delegate(p, 'response', includeBack ? `${RES_SPEC} back()` : RES_SPEC)
  return p
}
const ctxProtos: Record<KoaMode, Rec> = { 2: makeCtxProto(false), 3: makeCtxProto(true) }
function respond(ctx: KoaContext, mode: KoaMode): void {
  const res = ctx.res
  if (ctx.respond === false) return
  if (!ctx.writable) return void (mode === 3 && res.end())
  const code = ctx.status
  if (isEmpty(code)) return void ((ctx.body = null), res.end())
  if (ctx.method === 'HEAD') {
    if (!res.headersSent && !res.hasHeader('Content-Length') && Number.isInteger(ctx.length))
      ctx.length = ctx.length
    return void res.end()
  }
  const body = ctx.body
  if (body == null) {
    if (ctx.response._explicitNullBody) {
      for (const h of ['Content-Type', 'Transfer-Encoding']) res.removeHeader(h)
      if (mode === 3) ctx.length = 0
      return void res.end()
    }
    const txt = (ctx.req.httpVersionMajor ?? 1) >= 2 ? String(code) : String(ctx.message || code)
    if (!res.headersSent) setHdr(res, { 'Content-Type': MIME.text, 'Content-Length': bl(txt) })
    return void res.end(txt)
  }
  if (isBuf(body) || typeof body === 'string') return void res.end(body)
  if (isStream(body)) return void body.pipe(res)
  const out = JSON.stringify(body)
  if (!res.headersSent) ctx.length = bl(out)
  res.end(out)
}
export class Application extends EventEmitter {
  static readonly HttpError = HttpError
  static readonly createHttpError = createHttpError
  static readonly isHttpError = isHttpError
  proxy: boolean
  subdomainOffset: number
  env: string
  silent: boolean
  keys?: string[]
  middleware: Mw[] = []
  context: Rec = {}
  private readonly _compose: KoaCompose
  private readonly _mode: KoaMode
  constructor(opts: KoaOptions = {}, mode: KoaMode = 3) {
    super()
    this.proxy = Boolean(opts.proxy)
    this.subdomainOffset = opts.subdomainOffset ?? 2
    this.env = opts.env || process.env.NODE_ENV || 'development'
    this.silent = Boolean(opts.silent)
    if (opts.keys) this.keys = opts.keys
    this._compose = opts.compose || compose
    this._mode = mode
  }
  use(fn: Mw): this {
    if (typeof fn !== 'function') throw new TypeError('middleware must be a function!')
    this.middleware.push(fn)
    return this
  }
  callback() {
    const fn = this._compose(this.middleware)
    return (req: Req, res: Res) => this.handleRequest(this.createContext(req, res), fn)
  }
  listen(...args: unknown[]): Server {
    return (http.createServer(this.callback()) as unknown as ListenServer).listen(...args)
  }
  createContext(req: Req, res: Res): KoaContext {
    const m = this._mode
    const u = req.url || '/'
    const request = Object.create(reqProto) as Rec
    request.req = req; request.originalUrl = u; request._app = this; request._mode = m
    const response = Object.create(resProto) as Rec
    response.res = res; response._req = req; response._app = this; response._mode = m
    const ctx = Object.create(ctxProtos[m]) as KoaContext
    ctx.app = this; ctx.req = req; ctx.res = res; ctx._mode = m
    ctx.originalUrl = u; ctx.respond = true; ctx.request = request; ctx.response = response
    for (const _ in this.context) { Object.assign(ctx, this.context); break }
    return ctx
  }
  handleRequest(ctx: KoaContext, fn: (c: KoaContext, n?: KoaNext) => Promise<void>) {
    ctx.res.statusCode = 404
    const m = this._mode
    const fail = (e: unknown) => ctx.onerror(e == null && m === 3 ? nonErr(e) : e)
    return fn(ctx).then(() => respond(ctx, m), fail)
  }
  onerror(err: HttpError): void {
    if (!(err instanceof Error)) throw new TypeError(`non-error thrown: ${String(err)}`)
    if (err.status !== 404 && !err.expose && !this.silent)
      console.error(`\n${(err.stack || err.toString()).replace(/^/gm, '  ')}\n`)
  }
}
export default Application
