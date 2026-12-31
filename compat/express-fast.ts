import { Buffer } from 'node:buffer'

export interface ParsedUrlLike { _raw?: unknown; query?: string | null }
export interface ExpressReq {
  app?: ExpressApp; url?: string; originalUrl?: string; baseUrl?: string; method?: string
  fresh?: boolean; headers?: Record<string, unknown>; params?: Record<string, string>
  query?: unknown; body?: unknown; _hasBody?: boolean; _parsedUrl?: ParsedUrlLike
  destroyed?: boolean; aborted?: boolean; complete?: boolean; readableEnded?: boolean
  [key: string]: unknown
}
export interface ExpressRes {
  req?: ExpressReq; app?: ExpressApp; statusCode?: number; locals?: Record<string, unknown>
  send?: unknown; set?: unknown; header?: unknown; json?: unknown
  status(code: number): ExpressRes; getHeader(name: string): unknown
  setHeader(name: string, value: string | string[]): void
  removeHeader(name: string): void; end(chunk?: unknown, encoding?: string): void
  [key: string]: unknown
}
export interface ExpressRouter { handle(req: ExpressReq, res: ExpressRes, done: unknown): void }
export type NextFn = (err?: unknown) => void
export type MiddlewareFn = (req: ExpressReq, res: ExpressRes, next: NextFn) => void
export type ErrorMiddlewareFn = (err: unknown, req: ExpressReq, res: ExpressRes, next: NextFn) => unknown
export type BodyParserFactory = (options?: unknown) => MiddlewareFn
export type ProtoSetFn = (this: ExpressRes, ...args: unknown[]) => ExpressRes
export type ProtoJsonFn = (this: ExpressRes, obj: unknown) => ExpressRes
type EtagFn = (chunk: string | Buffer, encoding?: string) => string | undefined
type QueryParseFn = (s: string | null | undefined) => unknown
type MethodFn = (path: unknown, ...handlers: unknown[]) => unknown

export interface ExpressApp {
  (req: ExpressReq, res: ExpressRes, next?: unknown): void
  init(): void
  get(name: string, ...handlers: unknown[]): unknown
  post?: MethodFn; put?: MethodFn; delete?: MethodFn; patch?: MethodFn
  head?: MethodFn; options?: MethodFn; use?: (...args: unknown[]) => unknown
  param?: (...args: unknown[]) => unknown
  enabled(name: string): boolean; disabled(name: string): boolean
  handle(req: ExpressReq, res: ExpressRes, callback?: unknown): void
  on?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  once?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  off?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  addListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  removeListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  emit?: (ev: string, ...args: unknown[]) => boolean
  settings: Record<string, unknown>; request: object; response: object
  router?: ExpressRouter; _router?: ExpressRouter
  _jexDefaultEtagFn?: unknown; _jexDefaultQueryFn?: unknown; _jexFastState?: FastState
}

interface FastMiddleware {
  kind: 'global' | 'prefix'; order: number; fn: MiddlewareFn
  prefix: string; prefixSlash: string; lowerPrefix: string; lowerPrefixSlash: string
}
interface FastErrorMiddleware {
  kind: 'global' | 'prefix'; order: number; fn: ErrorMiddlewareFn
  prefix: string; prefixSlash: string; lowerPrefix: string; lowerPrefixSlash: string
}
interface FastSegment { lit: string; param: string | null }
interface FastRoute { order: number; handlers: MiddlewareFn[]; segments: FastSegment[] | null; exactPath: string }
interface FastState {
  disabled: boolean; hasErrorHandler: boolean; seq: number; middlewares: FastMiddleware[]
  errorMiddlewares: FastErrorMiddleware[]
  staticRoutes: Map<string, Map<string, FastRoute>>; paramRoutes: Map<string, FastRoute[]>
}

const ETAG_CACHE_MAX = 64
const ETAG_MAX_BODY_LEN = 512
const QUERY_CACHE_MAX = 64
const QUERY_MAX_STR_LEN = 128
const ROUTE_METHODS = ['get', 'post', 'put', 'delete', 'patch', 'head', 'options'] as const
const EMPTY_PARAMS: Record<string, string> = Object.freeze({})
function hasComplexRouteChar(p: string): boolean {
  const bad = '*?()[]+{}\\'
  for (let i = 0; i < p.length; i++) if (bad.indexOf(p[i]) !== -1) return true
  return false
}
const etagCache = new Map<string, string>()
const queryCache = new Map<string, Record<string, unknown>>()

let lastQueryReq: ExpressReq | null = null
let lastQueryFn: unknown
let lastQueryRaw: string | null = null
let lastQueryObj: unknown

function evictAndSet<V>(cache: Map<string, V>, key: string, val: V, max: number): void {
  if (cache.size >= max) {
    const oldest = cache.keys().next().value
    if (oldest !== undefined) cache.delete(oldest)
  }
  cache.set(key, val)
}

function isPlainObject(val: unknown): val is Record<string, unknown> {
  if (typeof val !== 'object' || val === null || Array.isArray(val)) return false
  const p = Object.getPrototypeOf(val)
  return p === Object.prototype || p === null
}

function cloneShallowQuery(src: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = Object.create(Object.getPrototypeOf(src))
  for (const k of Object.keys(src)) {
    const v = src[k]
    if (isPlainObject(v)) {
      const inner: Record<string, unknown> = Object.create(Object.getPrototypeOf(v))
      for (const ik of Object.keys(v)) inner[ik] = v[ik]
      out[k] = inner
    } else out[k] = v
  }
  return out
}

function isCacheableQuery(val: unknown): val is Record<string, unknown> {
  if (!isPlainObject(val)) return false
  for (const k of Object.keys(val)) {
    const v = val[k]
    if (v === null || typeof v !== 'object') continue
    if (!isPlainObject(v)) return false
    for (const ik of Object.keys(v)) if (v[ik] !== null && typeof v[ik] === 'object') return false
  }
  return true
}

function extractQueryString(req: ExpressReq): string | null | undefined {
  const url = req.url
  const parsed = req._parsedUrl
  if (parsed && parsed._raw === url) return parsed.query
  if (typeof url !== 'string') return null
  const qIdx = url.indexOf('?')
  if (qIdx === -1) return null
  const hashIdx = url.indexOf('#', qIdx + 1)
  return hashIdx === -1 ? url.slice(qIdx + 1) : url.slice(qIdx + 1, hashIdx)
}

function setLastQuery(req: ExpressReq, fn: unknown, raw: string | null, obj: unknown): void {
  lastQueryReq = req; lastQueryFn = fn; lastQueryRaw = raw; lastQueryObj = obj
}

export function getMemoizedQuery(this: ExpressReq): unknown {
  const appRef = this.app
  const queryparse = (
    appRef?.settings ? appRef.settings['query parser fn'] : appRef?.get('query parser fn')
  ) as QueryParseFn | undefined
  if (!queryparse) {
    if (lastQueryReq === this && lastQueryFn === null) return lastQueryObj
    const empty: Record<string, unknown> = Object.create(null)
    setLastQuery(this, null, null, empty)
    return empty
  }
  const qsStr = extractQueryString(this) ?? null
  if (lastQueryReq === this && lastQueryFn === queryparse && lastQueryRaw === qsStr) return lastQueryObj
  const isDefault = appRef !== undefined && queryparse === appRef._jexDefaultQueryFn
  if (isDefault && qsStr !== null && qsStr.length > 0 && qsStr.length <= QUERY_MAX_STR_LEN) {
    const cached = queryCache.get(qsStr)
    if (cached !== undefined) {
      const cloned = cloneShallowQuery(cached)
      setLastQuery(this, queryparse, qsStr, cloned)
      return cloned
    }
    const parsed = queryparse(qsStr)
    if (isCacheableQuery(parsed)) evictAndSet(queryCache, qsStr, cloneShallowQuery(parsed), QUERY_CACHE_MAX)
    setLastQuery(this, queryparse, qsStr, parsed)
    return parsed
  }
  const val = queryparse(qsStr)
  setLastQuery(this, queryparse, qsStr, val)
  return val
}

function utf8ByteLength(str: string): number {
  for (let i = 0; i < str.length; i++) {
    if (str.charCodeAt(i) >= 0x80) return Buffer.byteLength(str, 'utf8')
  }
  return str.length
}

function getCachedEtag(etagFn: EtagFn, defaultWeakEtagFn: unknown, body: string): string | undefined {
  if (etagFn === defaultWeakEtagFn && body.length <= ETAG_MAX_BODY_LEN) {
    const cached = etagCache.get(body)
    if (cached !== undefined) return cached
    const tag = etagFn(body, 'utf8')
    if (tag) evictAndSet(etagCache, body, tag, ETAG_CACHE_MAX)
    return tag
  }
  return etagFn(body, 'utf8')
}

export function createFastSetHeader(protoSet: ProtoSetFn): ProtoSetFn {
  return function fastSetHeader(this: ExpressRes, field: unknown, val?: unknown): ExpressRes {
    if (typeof field !== 'string' || val === undefined || Array.isArray(val)) {
      return val === undefined ? protoSet.call(this, field) : protoSet.call(this, field, val)
    }
    let value = String(val)
    if (field === 'Content-Type' || field === 'content-type' || field.toLowerCase() === 'content-type') {
      if (value === 'application/json') value = 'application/json; charset=utf-8'
      else if (
        value !== 'application/json; charset=utf-8' &&
        value !== 'text/html; charset=utf-8' &&
        value !== 'text/plain; charset=utf-8'
      ) return protoSet.call(this, field, val)
    }
    this.setHeader(field, value)
    return this
  }
}

export function createFastJson(
  protoJson: ProtoJsonFn,
  protoSend: unknown,
  fastSetHeader: ProtoSetFn,
): ProtoJsonFn {
  return function fastJson(this: ExpressRes, obj: unknown): ExpressRes {
    const appRef = this.app
    const settings = appRef?.settings
    if (
      !settings || this.send !== protoSend || this.set !== fastSetHeader ||
      settings['json escape'] || settings['json replacer'] || settings['json spaces'] ||
      this.getHeader('Content-Type')
    ) return protoJson.call(this, obj)
    const body = JSON.stringify(obj)
    if (body === undefined) return protoJson.call(this, obj)
    this.setHeader('Content-Type', 'application/json; charset=utf-8')
    const etagFn = settings['etag fn'] as EtagFn | undefined
    const generateETag = !this.getHeader('ETag') && typeof etagFn === 'function'
    if (!this.getHeader('Transfer-Encoding')) this.setHeader('Content-Length', String(utf8ByteLength(body)))
    if (generateETag) {
      const tag = getCachedEtag(etagFn, appRef._jexDefaultEtagFn, body)
      if (tag) this.setHeader('ETag', tag)
    }
    const req = this.req
    if (req?.fresh) this.status(304)
    const code = this.statusCode
    if (code === 204 || code === 304) {
      this.removeHeader('Content-Type'); this.removeHeader('Content-Length'); this.removeHeader('Transfer-Encoding')
      this.end(''); return this
    }
    if (code === 205) {
      this.setHeader('Content-Length', '0'); this.removeHeader('Transfer-Encoding')
      this.end(''); return this
    }
    if (req?.method === 'HEAD') this.end()
    else this.end(body)
    return this
  }
}

export function configureFastPrototypes(
  app: ExpressApp,
  reqProto: object,
  resProto: object,
  fastSetHeader: ProtoSetFn,
  fastJson: ProtoJsonFn,
): void {
  app.request = Object.create(reqProto)
  Object.defineProperty(app.request, 'next', { configurable: true, get: () => undefined, set() {} })
  Object.defineProperty(app.request, 'fresh', { configurable: true, get: () => false })
  Object.defineProperty(app.request, 'query', {
    configurable: true, enumerable: true, get: getMemoizedQuery,
    set(this: ExpressReq, val: unknown) {
      Object.defineProperty(this, 'query', { value: val, writable: true, enumerable: true, configurable: true })
    },
  })
  const resObj = Object.create(resProto) as ExpressRes
  Object.defineProperty(resObj, 'locals', {
    configurable: true, enumerable: true,
    get(this: ExpressRes) {
      const locals: Record<string, unknown> = Object.create(null)
      Object.defineProperty(this, 'locals', { value: locals, writable: true, enumerable: true, configurable: true })
      return locals
    },
    set(this: ExpressRes, val: Record<string, unknown>) {
      Object.defineProperty(this, 'locals', { value: val, writable: true, enumerable: true, configurable: true })
    },
  })
  resObj.set = fastSetHeader; resObj.header = fastSetHeader; resObj.json = fastJson
  app.response = resObj
}

function assignEmptyBody(req: ExpressReq, isV4: boolean): void {
  if (isV4) { if (req.body === undefined) req.body = {} }
  else if (!('body' in req)) req.body = undefined
}

export function wrapBodyParser(factoryFn: BodyParserFactory, isV4: boolean): BodyParserFactory {
  return function wrappedBodyParser(options?: unknown): MiddlewareFn {
    const parser = factoryFn(options)
    return function bodyParserFast(req: ExpressReq, res: ExpressRes, next: NextFn): void {
      const method = req.method
      if ((method === 'GET' || method === 'HEAD') && req._hasBody === false) {
        assignEmptyBody(req, isV4); next(); return
      }
      if (req._hasBody === undefined) {
        const h = req.headers
        if (h && h['transfer-encoding'] === undefined && h['content-length'] === undefined) {
          if (isV4 || (!req.destroyed && !req.aborted && !req.complete && !req.readableEnded)) {
            assignEmptyBody(req, isV4)
          }
          next(); return
        }
      }
      parser(req, res, next)
    }
  }
}

function stripTrailingSlash(p: string): string {
  return p.length > 1 && p.charCodeAt(p.length - 1) === 47 ? p.slice(0, -1) : p
}

function normalizePath(p: string, strict: boolean, caseSensitive: boolean): string {
  const s = strict ? p : stripTrailingSlash(p)
  return caseSensitive ? s : s.toLowerCase()
}

function compileFastRoute(
  path: string, order: number, handlers: MiddlewareFn[], strict: boolean, caseSensitive: boolean,
): FastRoute | null {
  if (!path.startsWith('/') || hasComplexRouteChar(path)) return null
  const norm = normalizePath(path, strict, caseSensitive)
  if (path.indexOf(':') === -1) return { order, handlers, segments: null, exactPath: norm }
  const rawSegs = norm.slice(1).split('/')
  const origSegs = (strict ? path : stripTrailingSlash(path)).slice(1).split('/')
  const segments: FastSegment[] = []
  for (let i = 0; i < rawSegs.length; i++) {
    const origSeg = origSegs[i]
    if (origSeg.startsWith(':')) {
      const name = origSeg.slice(1)
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) return null
      segments.push({ lit: '', param: name })
    } else segments.push({ lit: rawSegs[i], param: null })
  }
  return { order, handlers, segments, exactPath: norm }
}

function matchParamRoute(route: FastRoute, pathname: string, caseSensitive: boolean): Record<string, string> | 'URI_ERROR' | null {
  const segs = route.segments
  if (!segs) return null
  let pos = 1
  const len = pathname.length
  const params: Record<string, string> = {}
  for (let i = 0; i < segs.length; i++) {
    if (pos > len) return null
    const nextSlash = pathname.indexOf('/', pos)
    const end = nextSlash === -1 ? len : nextSlash
    const rawSeg = pathname.slice(pos, end)
    const spec = segs[i]
    if (spec.param !== null) {
      if (rawSeg.length === 0) return null
      if (rawSeg.indexOf('%') !== -1) {
        try { params[spec.param] = decodeURIComponent(rawSeg) } catch { return 'URI_ERROR' }
      } else params[spec.param] = rawSeg
    } else if ((caseSensitive ? rawSeg : rawSeg.toLowerCase()) !== spec.lit) return null
    pos = nextSlash === -1 ? len + 1 : nextSlash + 1
  }
  return pos <= len ? null : params
}

function matchesPrefix(
  pathname: string, mw: FastMiddleware | FastErrorMiddleware, caseSensitive: boolean,
): boolean {
  if (caseSensitive) return pathname === mw.prefix || pathname.startsWith(mw.prefixSlash)
  const lower = pathname.toLowerCase()
  return lower === mw.lowerPrefix || lower.startsWith(mw.lowerPrefixSlash)
}

function flattenHandlers(args: unknown[]): MiddlewareFn[] | null {
  const out: MiddlewareFn[] = []
  for (const arg of args) {
    if (typeof arg === 'function') out.push(arg as MiddlewareFn)
    else if (Array.isArray(arg)) {
      const nested = flattenHandlers(arg)
      if (!nested) return null
      for (const fn of nested) out.push(fn)
    } else return null
  }
  return out
}

function recordUse(state: FastState, args: unknown[]): void {
  if (state.disabled || args.length === 0) return
  let offset = 0
  let prefix = '/'
  const first = args[0]
  if (typeof first === 'string') { prefix = first; offset = 1 }
  else if (first instanceof RegExp || Array.isArray(first)) { state.disabled = true; return }
  const handlers = flattenHandlers(args.slice(offset))
  if (!handlers || handlers.length === 0) { state.disabled = true; return }
  const isGlobal = prefix === '/'
  const normPrefix = stripTrailingSlash(prefix)
  const lowerPrefix = normPrefix.toLowerCase()
  for (const fn of handlers) {
    const prefixSlash = isGlobal ? '/' : `${normPrefix}/`
    const lowerPrefixSlash = isGlobal ? '/' : `${lowerPrefix}/`
    if (fn.length === 4) {
      state.hasErrorHandler = true
      state.errorMiddlewares.push({
        kind: isGlobal ? 'global' : 'prefix', order: state.seq++,
        fn: fn as unknown as ErrorMiddlewareFn,
        prefix: normPrefix, prefixSlash, lowerPrefix, lowerPrefixSlash,
      })
      continue
    }
    if (fn.length > 4) { state.disabled = true; return }
    state.middlewares.push({
      kind: isGlobal ? 'global' : 'prefix', order: state.seq++, fn,
      prefix: normPrefix, prefixSlash, lowerPrefix, lowerPrefixSlash,
    })
  }
}

function recordRoute(app: ExpressApp, state: FastState, method: string, args: unknown[]): void {
  if (state.disabled || args.length < 2) return
  const path = args[0]
  if (typeof path !== 'string') { state.disabled = true; return }
  const handlers = flattenHandlers(args.slice(1))
  if (!handlers || handlers.length === 0 || handlers.some((fn) => fn.length >= 4)) {
    state.disabled = true; return
  }
  const compiled = compileFastRoute(
    path, state.seq++, handlers,
    Boolean(app.settings['strict routing']),
    Boolean(app.settings['case sensitive routing']),
  )
  if (!compiled) { state.disabled = true; return }
  const upper = method.toUpperCase()
  if (compiled.segments === null) {
    let byPath = state.staticRoutes.get(upper)
    if (!byPath) { byPath = new Map(); state.staticRoutes.set(upper, byPath) }
    if (!byPath.has(compiled.exactPath)) byPath.set(compiled.exactPath, compiled)
  } else {
    let list = state.paramRoutes.get(upper)
    if (!list) { list = []; state.paramRoutes.set(upper, list) }
    list.push(compiled)
  }
}

export function installFastRouter(app: ExpressApp): void {
  const state: FastState = {
    disabled: false, hasErrorHandler: false, seq: 0, middlewares: [], errorMiddlewares: [],
    staticRoutes: new Map(), paramRoutes: new Map(),
  }
  app._jexFastState = state
  const origUse = app.use
  if (typeof origUse === 'function') {
    app.use = function fastUse(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app) recordUse(state, args)
      return origUse.apply(this, args)
    }
  }
  const origParam = app.param
  if (typeof origParam === 'function') {
    app.param = function fastParam(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app) state.disabled = true
      return origParam.apply(this, args)
    }
  }
  for (const m of ROUTE_METHODS) {
    const orig = app[m]
    if (typeof orig !== 'function') continue
    app[m] = function fastRouteMethod(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app && (m !== 'get' || args.length >= 2)) recordRoute(app, state, m, args)
      return (orig as (...a: unknown[]) => unknown).apply(this, args)
    }
  }
}

function findFastRoute(
  state: FastState, method: string, pathname: string, strict: boolean, caseSensitive: boolean,
): { route: FastRoute; params: Record<string, string> } | 'URI_ERROR' | null {
  const lookup = method === 'HEAD' ? 'GET' : method
  const normPath = normalizePath(pathname, strict, caseSensitive)
  const staticHit =
    (method === 'HEAD' ? state.staticRoutes.get('HEAD')?.get(normPath) : undefined) ??
    state.staticRoutes.get(lookup)?.get(normPath)
  const paramList = method === 'HEAD'
    ? (state.paramRoutes.get('HEAD') ?? state.paramRoutes.get('GET'))
    : state.paramRoutes.get(lookup)
  const cleanPath = strict ? pathname : stripTrailingSlash(pathname)
  if (paramList) {
    for (let i = 0; i < paramList.length; i++) {
      const candidate = paramList[i]
      if (staticHit && candidate.order > staticHit.order) break
      const res = matchParamRoute(candidate, cleanPath, caseSensitive)
      if (res === 'URI_ERROR') return 'URI_ERROR'
      if (res !== null) return { route: candidate, params: res }
    }
  }
  return staticHit ? { route: staticHit, params: EMPTY_PARAMS } : null
}

function isPromiseLike(val: unknown): val is PromiseLike<unknown> {
  return (typeof val === 'object' || typeof val === 'function') && val !== null &&
    typeof (val as { then?: unknown }).then === 'function'
}

export function tryFastHandle(
  app: ExpressApp, req: ExpressReq, res: ExpressRes, fallback: (err?: unknown) => void,
): boolean {
  const state = app._jexFastState
  if (!state || state.disabled) return false
  const method = req.method
  const rawUrl = req.url
  if (typeof method !== 'string' || typeof rawUrl !== 'string' || rawUrl.charCodeAt(0) !== 47) return false
  const qIdx = rawUrl.indexOf('?')
  const pathname = qIdx === -1 ? rawUrl : rawUrl.slice(0, qIdx)
  const strict = Boolean(app.settings['strict routing'])
  const caseSensitive = Boolean(app.settings['case sensitive routing'])
  const match = findFastRoute(state, method, pathname, strict, caseSensitive)
  if (!match || match === 'URI_ERROR') return false
  const { route, params } = match
  const middlewares = state.middlewares
  for (let i = 0; i < middlewares.length; i++) {
    const mw = middlewares[i]
    if (mw.order >= route.order) break
    if (mw.kind === 'prefix' && matchesPrefix(pathname, mw, caseSensitive)) return false
  }
  req.originalUrl = req.originalUrl ?? rawUrl
  req.baseUrl = ''
  req.params = params
  const handlers = route.handlers
  const errorMiddlewares = state.errorMiddlewares
  let mwIdx = 0
  let hIdx = 0
  let errMwIdx = 0
  let lastOrder = -1
  let minErrOrder = -1
  const nextErr: NextFn = (e?: unknown) => {
    if (e === undefined) { next(); return }
    while (errMwIdx < errorMiddlewares.length) {
      const emw = errorMiddlewares[errMwIdx++]
      if (emw.order <= minErrOrder) continue
      if (emw.kind === 'prefix' && !matchesPrefix(pathname, emw, caseSensitive)) continue
      try {
        const ret: unknown = emw.fn(e, req, res, nextErr)
        if (isPromiseLike(ret)) ret.then(undefined, (asyncErr: unknown) => { nextErr(asyncErr) })
      } catch (syncErr) { nextErr(syncErr) }
      return
    }
    fallback(e)
  }
  const dispatchErr = (e: unknown): void => {
    if (minErrOrder < lastOrder) minErrOrder = lastOrder
    nextErr(e)
  }
  const next: NextFn = (err?: unknown) => {
    if (err !== undefined) { dispatchErr(err); return }
    while (mwIdx < middlewares.length) {
      const mw = middlewares[mwIdx++]
      if (mw.order >= route.order) { mwIdx = middlewares.length; break }
      if (mw.kind === 'global') {
        lastOrder = mw.order
        try {
          const ret: unknown = mw.fn(req, res, next)
          if (isPromiseLike(ret)) ret.then(undefined, dispatchErr)
        } catch (syncErr) { dispatchErr(syncErr) }
        return
      }
    }
    if (hIdx < handlers.length) {
      lastOrder = route.order
      try {
        const ret: unknown = handlers[hIdx++](req, res, next)
        if (isPromiseLike(ret)) ret.then(undefined, dispatchErr)
      } catch (syncErr) { dispatchErr(syncErr) }
      return
    }
    fallback()
  }
  next()
  return true
}
