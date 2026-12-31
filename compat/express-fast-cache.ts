import { Buffer } from 'node:buffer'
import {
  type BodyParserFactory,
  ETAG_CACHE_MAX,
  ETAG_MAX_BODY_LEN,
  type EtagFn,
  type ExpressApp,
  type ExpressReq,
  type ExpressRes,
  type MiddlewareFn,
  type NextFn,
  type ProtoJsonFn,
  type ProtoSetFn,
  QUERY_CACHE_MAX,
  QUERY_MAX_STR_LEN,
  type QueryParseFn,
} from './express-fast-types.ts'

const etagCache = new Map<string, string>()

const queryCache = new Map<string, Record<string, unknown>>()

let lastQueryReq: ExpressReq | null = null
let lastQueryFn: unknown
let lastQueryRaw: string | null = null

let lastQueryObj: unknown

function evictAndSet<V>(cache: Map<string, V>, key: string, val: V, max: number): void {
  if (cache.size >= max) {
    const oldest = cache.keys().next().value
    if (oldest !== undefined) {
      cache.delete(oldest)
    }
  }
  cache.set(key, val)
}

function isPlainObject(val: unknown): val is Record<string, unknown> {
  if (typeof val !== 'object' || val === null || Array.isArray(val)) {
    return false
  }

  const p = Object.getPrototypeOf(val)
  return p === Object.prototype || p === null
}

function cloneShallowQuery(src: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = Object.create(Object.getPrototypeOf(src))
  for (const k of Object.keys(src)) {
    const v = src[k]
    if (isPlainObject(v)) {
      const inner: Record<string, unknown> = Object.create(Object.getPrototypeOf(v))
      for (const ik of Object.keys(v)) {
        inner[ik] = v[ik]
      }
      out[k] = inner
    } else {
      out[k] = v
    }
  }
  return out
}

function isCacheableQuery(val: unknown): val is Record<string, unknown> {
  if (!isPlainObject(val)) {
    return false
  }
  for (const k of Object.keys(val)) {
    const v = val[k]
    if (v === null || typeof v !== 'object') {
      continue
    }
    if (!isPlainObject(v)) {
      return false
    }
    for (const ik of Object.keys(v)) {
      if (v[ik] !== null && typeof v[ik] === 'object') {
        return false
      }
    }
  }
  return true
}

function extractQueryString(req: ExpressReq): string | null | undefined {
  const url = req.url
  const parsed = req._parsedUrl
  if (parsed && parsed._raw === url) {
    return parsed.query
  }
  if (typeof url !== 'string') {
    return null
  }

  const qIdx = url.indexOf('?')
  if (qIdx === -1) {
    return null
  }
  const hashIdx = url.indexOf('#', qIdx + 1)
  return hashIdx === -1 ? url.slice(qIdx + 1) : url.slice(qIdx + 1, hashIdx)
}

function setLastQuery(req: ExpressReq, fn: unknown, raw: string | null, obj: unknown): void {
  lastQueryReq = req
  lastQueryFn = fn
  lastQueryRaw = raw
  lastQueryObj = obj
}

export function getMemoizedQuery(this: ExpressReq): unknown {
  const appRef = this.app
  const queryparse = (
    appRef?.settings ? appRef.settings['query parser fn'] : appRef?.get('query parser fn')
  ) as QueryParseFn | undefined
  if (!queryparse) {
    if (lastQueryReq === this && lastQueryFn === null) {
      return lastQueryObj
    }
    const empty: Record<string, unknown> = Object.create(null)
    setLastQuery(this, null, null, empty)
    return empty
  }

  const qsStr = extractQueryString(this) ?? null
  if (lastQueryReq === this && lastQueryFn === queryparse && lastQueryRaw === qsStr) {
    return lastQueryObj
  }

  const isDefault = appRef !== undefined && queryparse === appRef._jexDefaultQueryFn
  if (isDefault && qsStr !== null && qsStr.length > 0 && qsStr.length <= QUERY_MAX_STR_LEN) {
    const cached = queryCache.get(qsStr)
    if (cached !== undefined) {
      const cloned = cloneShallowQuery(cached)
      setLastQuery(this, queryparse, qsStr, cloned)
      return cloned
    }
    const parsed = queryparse(qsStr)
    if (isCacheableQuery(parsed)) {
      evictAndSet(queryCache, qsStr, cloneShallowQuery(parsed), QUERY_CACHE_MAX)
    }
    setLastQuery(this, queryparse, qsStr, parsed)
    return parsed
  }
  const val = queryparse(qsStr)
  setLastQuery(this, queryparse, qsStr, val)
  return val
}

function utf8ByteLength(str: string): number {
  for (let i = 0; i < str.length; i++) {
    if (str.charCodeAt(i) >= 0x80) {
      return Buffer.byteLength(str, 'utf8')
    }
  }
  return str.length
}

function getCachedEtag(
  etagFn: EtagFn,
  defaultWeakEtagFn: unknown,
  body: string,
): string | undefined {
  if (etagFn === defaultWeakEtagFn && body.length <= ETAG_MAX_BODY_LEN) {
    const cached = etagCache.get(body)
    if (cached !== undefined) {
      return cached
    }
    const tag = etagFn(body, 'utf8')
    if (tag) {
      evictAndSet(etagCache, body, tag, ETAG_CACHE_MAX)
    }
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
    if (
      field === 'Content-Type' ||
      field === 'content-type' ||
      field.toLowerCase() === 'content-type'
    ) {
      if (value === 'application/json') {
        value = 'application/json; charset=utf-8'
      } else if (
        value !== 'application/json; charset=utf-8' &&
        value !== 'text/html; charset=utf-8' &&
        value !== 'text/plain; charset=utf-8'
      ) {
        return protoSet.call(this, field, val)
      }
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
      !settings ||
      this.send !== protoSend ||
      this.set !== fastSetHeader ||
      settings['json escape'] ||
      settings['json replacer'] ||
      settings['json spaces'] ||
      this.getHeader('Content-Type')
    ) {
      return protoJson.call(this, obj)
    }

    const body = JSON.stringify(obj)
    if (body === undefined) {
      return protoJson.call(this, obj)
    }
    this.setHeader('Content-Type', 'application/json; charset=utf-8')
    const etagFn = settings['etag fn'] as EtagFn | undefined
    const generateETag = !this.getHeader('ETag') && typeof etagFn === 'function'
    if (!this.getHeader('Transfer-Encoding')) {
      this.setHeader('Content-Length', String(utf8ByteLength(body)))
    }
    if (generateETag) {
      const tag = getCachedEtag(etagFn, appRef._jexDefaultEtagFn, body)
      if (tag) {
        this.setHeader('ETag', tag)
      }
    }
    const req = this.req
    if (req?.fresh) {
      this.status(304)
    }
    const code = this.statusCode
    if (code === 204 || code === 304) {
      this.removeHeader('Content-Type')
      this.removeHeader('Content-Length')
      this.removeHeader('Transfer-Encoding')
      this.end('')
      return this
    }
    if (code === 205) {
      this.setHeader('Content-Length', '0')
      this.removeHeader('Transfer-Encoding')
      this.end('')
      return this
    }
    if (req?.method === 'HEAD') {
      this.end()
    } else {
      this.end(body)
    }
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
    configurable: true,
    enumerable: true,
    get: getMemoizedQuery,
    set(this: ExpressReq, val: unknown) {
      Object.defineProperty(this, 'query', {
        value: val,
        writable: true,
        enumerable: true,
        configurable: true,
      })
    },
  })
  const resObj = Object.create(resProto) as ExpressRes
  Object.defineProperty(resObj, 'locals', {
    configurable: true,
    enumerable: true,
    get(this: ExpressRes) {
      const locals: Record<string, unknown> = Object.create(null)
      Object.defineProperty(this, 'locals', {
        value: locals,
        writable: true,
        enumerable: true,
        configurable: true,
      })
      return locals
    },
    set(this: ExpressRes, val: Record<string, unknown>) {
      Object.defineProperty(this, 'locals', {
        value: val,
        writable: true,
        enumerable: true,
        configurable: true,
      })
    },
  })
  resObj.set = fastSetHeader
  resObj.header = fastSetHeader
  resObj.json = fastJson
  app.response = resObj
}

function assignEmptyBody(req: ExpressReq, isV4: boolean): void {
  if (isV4) {
    if (req.body === undefined) {
      req.body = {}
    }
  } else if (!('body' in req)) {
    req.body = undefined
  }
}

export function wrapBodyParser(factoryFn: BodyParserFactory, isV4: boolean): BodyParserFactory {
  return function wrappedBodyParser(options?: unknown): MiddlewareFn {
    const parser = factoryFn(options)
    return function bodyParserFast(req: ExpressReq, res: ExpressRes, next: NextFn): void {
      const method = req.method
      if ((method === 'GET' || method === 'HEAD') && req._hasBody === false) {
        assignEmptyBody(req, isV4)
        next()
        return
      }
      if (req._hasBody === undefined) {
        const h = req.headers
        if (h && h['transfer-encoding'] === undefined && h['content-length'] === undefined) {
          if (isV4 || (!req.destroyed && !req.aborted && !req.complete && !req.readableEnded)) {
            assignEmptyBody(req, isV4)
          }
          next()
          return
        }
      }
      parser(req, res, next)
    }
  }
}
