import { Buffer } from 'node:buffer'
import { EventEmitter } from 'node:events'
import bodyParser from 'body-parser'
import proto from 'express/lib/application'
import reqProto from 'express/lib/request'
import resProto from 'express/lib/response'
import finalhandler from 'finalhandler'
import mixin from 'merge-descriptors'
import Router from 'router'
import serveStatic from 'serve-static'

interface ParsedUrlLike {
  _raw?: unknown
  query?: string | null
}

interface ExpressReq {
  app?: ExpressApp
  url?: string
  method?: string
  fresh?: boolean
  _parsedUrl?: ParsedUrlLike
  _jexQuery?: unknown
  _jexQueryFn?: unknown
  _jexQueryStr?: string | null
  [key: string]: unknown
}

interface ExpressRes {
  req?: ExpressReq
  app?: ExpressApp
  statusCode?: number
  locals?: Record<string, unknown>
  send?: unknown
  set?: unknown
  status(code: number): ExpressRes
  getHeader(name: string): unknown
  setHeader(name: string, value: string | string[]): void
  removeHeader(name: string): void
  end(chunk?: unknown, encoding?: string): void
  [key: string]: unknown
}

interface ExpressRouter {
  handle(req: ExpressReq, res: ExpressRes, done: unknown): void
}

interface ExpressApp {
  (req: ExpressReq, res: ExpressRes, next?: unknown): void
  init(): void
  get(name: string): unknown
  enabled(name: string): boolean
  disabled(name: string): boolean
  handle(req: ExpressReq, res: ExpressRes, callback?: unknown): void
  on?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  once?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  off?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  addListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  removeListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  emit?: (ev: string, ...args: unknown[]) => boolean
  settings: Record<string, unknown>
  request: object
  response: object
  router: ExpressRouter
}

interface ExpressFactory {
  (): ExpressApp
  application: unknown
  request: unknown
  response: unknown
  Route: unknown
  Router: unknown
  json: unknown
  raw: unknown
  static: unknown
  text: unknown
  urlencoded: unknown
}

const protoSet = (resProto as { set: (this: ExpressRes, ...args: unknown[]) => ExpressRes }).set
const protoJson = (resProto as { json: (this: ExpressRes, obj: unknown) => ExpressRes }).json
const protoSend = (resProto as { send: unknown }).send

function noop(): void {}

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

function getMemoizedQuery(this: ExpressReq): unknown {
  const appRef = this.app
  const queryparse = (
    appRef?.settings ? appRef.settings['query parser fn'] : appRef?.get('query parser fn')
  ) as ((s: string | null | undefined) => unknown) | undefined
  if (!queryparse) {
    if (this._jexQueryFn === null && this._jexQuery !== undefined) return this._jexQuery
    const empty: Record<string, unknown> = Object.create(null)
    this._jexQueryFn = null
    this._jexQueryStr = null
    this._jexQuery = empty
    return empty
  }
  const qsStr = extractQueryString(this) ?? null
  if (
    this._jexQuery !== undefined &&
    this._jexQueryFn === queryparse &&
    this._jexQueryStr === qsStr
  ) {
    return this._jexQuery
  }
  const val = queryparse(qsStr)
  this._jexQueryFn = queryparse
  this._jexQueryStr = qsStr
  this._jexQuery = val
  return val
}

function fastSetHeader(this: ExpressRes, field: unknown, val?: unknown): ExpressRes {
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

function fastJson(this: ExpressRes, obj: unknown): ExpressRes {
  const settings = this.app?.settings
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
  if (body === undefined) return protoJson.call(this, obj)
  this.setHeader('Content-Type', 'application/json; charset=utf-8')
  const etagFn = settings['etag fn'] as
    | ((chunk: string | Buffer, encoding?: string) => string | undefined)
    | undefined
  const generateETag = !this.getHeader('ETag') && typeof etagFn === 'function'
  let chunk: string | Buffer = body
  let encoding: string | undefined = 'utf8'
  let len: number
  if (!generateETag && body.length < 1000) {
    len = Buffer.byteLength(body, 'utf8')
  } else {
    chunk = Buffer.from(body, 'utf8')
    encoding = undefined
    len = chunk.length
  }
  if (!this.getHeader('Transfer-Encoding')) this.setHeader('Content-Length', String(len))
  if (generateETag) {
    const tag = etagFn(chunk, encoding)
    if (tag) this.setHeader('ETag', tag)
  }
  const req = this.req
  if (req?.fresh) this.status(304)
  const code = this.statusCode
  if (code === 204 || code === 304) {
    this.removeHeader('Content-Type')
    this.removeHeader('Content-Length')
    this.removeHeader('Transfer-Encoding')
    chunk = ''
  } else if (code === 205) {
    this.setHeader('Content-Length', '0')
    this.removeHeader('Transfer-Encoding')
    chunk = ''
  }
  if (req?.method === 'HEAD') this.end()
  else this.end(chunk, encoding)
  return this
}

function configurePrototypes(app: ExpressApp): void {
  app.request = Object.create(reqProto)
  // Acyclic ARC accessors: avoid req.next -> next -> done -> req and req.res <-> res.req cycles.
  Object.defineProperty(app.request, 'next', {
    configurable: true,
    get() {
      return undefined
    },
    set() {},
  })
  Object.defineProperty(app.request, 'fresh', {
    configurable: true,
    get() {
      return false
    },
  })
  // Memoize req.query per (rawQuery, queryParserFn) to avoid repeated qs.parse calls.
  Object.defineProperty(app.request, 'query', {
    configurable: true,
    enumerable: true,
    get: getMemoizedQuery,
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

function attachFallbackEmitter(app: ExpressApp): void {
  const ee = new EventEmitter()
  app.on = function (ev: string, fn: (...args: unknown[]) => void) {
    ee.on(ev, fn)
    return this
  }
  app.once = function (ev: string, fn: (...args: unknown[]) => void) {
    ee.once(ev, fn)
    return this
  }
  app.off = function (ev: string, fn: (...args: unknown[]) => void) {
    ee.off(ev, fn)
    return this
  }
  app.addListener = app.on
  app.removeListener = app.off
  app.emit = function (ev: string, ...args: unknown[]) {
    return ee.emit(ev, ...args)
  }
}

function createApplication(): ExpressApp {
  const app: ExpressApp = function (req: ExpressReq, res: ExpressRes, next?: unknown) {
    app.handle(req, res, next)
  }
  mixin(app, EventEmitter.prototype, false)
  if (typeof app.on !== 'function') attachFallbackEmitter(app)
  mixin(app, proto, false)
  configurePrototypes(app)
  app.enabled = function enabled(this: ExpressApp, name: string): boolean {
    return Boolean(this.settings[name])
  }
  app.disabled = function disabled(this: ExpressApp, name: string): boolean {
    return !this.settings[name]
  }
  let cachedRouter: ExpressRouter | null = null
  app.handle = function handle(
    this: ExpressApp,
    req: ExpressReq,
    res: ExpressRes,
    callback?: unknown,
  ) {
    const appRef = this
    const settings = this.settings
    const done =
      callback ||
      function defaultDone(err?: unknown) {
        finalhandler(req, res, {
          env: (settings ? settings.env : appRef.get('env')) as string | undefined,
          onerror: noop,
        })(err)
      }
    if (settings ? settings['x-powered-by'] : this.enabled('x-powered-by')) {
      res.setHeader('X-Powered-By', 'Express')
    }
    res.req = req
    req.app = this
    res.app = this
    Object.setPrototypeOf(req, this.request)
    Object.setPrototypeOf(res, this.response)
    let router: ExpressRouter
    if (this === app) {
      if (!cachedRouter) cachedRouter = this.router
      router = cachedRouter
    } else {
      router = this.router
    }
    router.handle(req, res, done)
  }
  app.init()
  return app
}

type MiddlewareFn = (req: ExpressReq, res: ExpressRes, next: () => void) => void
type BodyParserFactory = (options?: unknown) => MiddlewareFn

function wrapBodyParser(factoryFn: BodyParserFactory): BodyParserFactory {
  return function wrappedBodyParser(options?: unknown): MiddlewareFn {
    const parser = factoryFn(options)
    return function bodyParserFast(req: ExpressReq, res: ExpressRes, next: () => void): void {
      const headers = req.headers as Record<string, unknown> | undefined
      if (
        headers &&
        headers['transfer-encoding'] === undefined &&
        headers['content-length'] === undefined
      ) {
        if (!req.destroyed && !req.aborted && !req.complete && !req.readableEnded) {
          if (!('body' in req)) req.body = undefined
        }
        next()
        return
      }
      parser(req, res, next)
    }
  }
}

const jsonParser = wrapBodyParser(bodyParser.json as BodyParserFactory)
const rawParser = wrapBodyParser(bodyParser.raw as BodyParserFactory)
const textParser = wrapBodyParser(bodyParser.text as BodyParserFactory)
const urlencodedParser = wrapBodyParser(bodyParser.urlencoded as BodyParserFactory)

const factory = createApplication as unknown as ExpressFactory
factory.application = proto
factory.request = reqProto
factory.response = resProto
factory.Route = Router.Route
factory.Router = Router
factory.json = jsonParser
factory.raw = rawParser
factory.static = serveStatic
factory.text = textParser
factory.urlencoded = urlencodedParser

export const application = proto
export const request = reqProto
export const response = resProto
export const Route = Router.Route
export { Router }
export const json = jsonParser
export const raw = rawParser
export { serveStatic as static }
export const text = textParser
export const urlencoded = urlencodedParser
export default createApplication
