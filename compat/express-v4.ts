import { EventEmitter } from 'node:events'
import bodyParser from 'body-parser'
import proto from 'express/lib/application'
import query from 'express/lib/middleware/query'
import reqProto from 'express/lib/request'
import resProto from 'express/lib/response'
import Router from 'express/lib/router'
import Route from 'express/lib/router/route'
import finalhandler from 'finalhandler'
import mixin from 'merge-descriptors'
import serveStatic from 'serve-static'

interface ExpressReq {
  app?: unknown
  [key: string]: unknown
}

interface ExpressRes {
  req?: unknown
  app?: unknown
  locals?: Record<string, unknown>
  setHeader(name: string, value: string): void
  [key: string]: unknown
}

interface ExpressRouter {
  use(fn: unknown): void
  handle(req: ExpressReq, res: ExpressRes, done: unknown): void
}

type RouterCreator = (options?: { caseSensitive?: boolean; strict?: boolean }) => ExpressRouter

interface ExpressApp {
  (req: ExpressReq, res: ExpressRes, next?: unknown): void
  init(): void
  lazyrouter(): void
  get(name: string): unknown
  enabled(name: string): boolean
  handle(req: ExpressReq, res: ExpressRes, callback?: unknown): void
  on?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  once?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  off?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  addListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  removeListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  emit?: (ev: string, ...args: unknown[]) => boolean
  request: object
  response: object
  _router?: ExpressRouter
}

interface ExpressV4Factory {
  (): ExpressApp
  application: unknown
  request: unknown
  response: unknown
  Route: unknown
  Router: unknown
  json: unknown
  query: unknown
  raw: unknown
  static: unknown
  text: unknown
  urlencoded: unknown
}

const makeRouter = Router as unknown as RouterCreator
const makeQuery = query as unknown as (fn: unknown) => unknown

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
  app.emit = (ev: string, ...args: unknown[]) => ee.emit(ev, ...args)
}

function createApplication(): ExpressApp {
  const rawApp = (req: ExpressReq, res: ExpressRes, next?: unknown): void => {
    ;(rawApp as unknown as ExpressApp).handle(req, res, next)
  }
  const app = rawApp as unknown as ExpressApp
  mixin(app, EventEmitter.prototype, false)
  if (typeof app.on !== 'function') attachFallbackEmitter(app)
  mixin(app, proto, false)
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
  app.response = Object.create(resProto)
  // Override lazyrouter so middleware.init(this) does not form an app -> _router -> stack -> app cycle.
  app.lazyrouter = function lazyrouter(this: ExpressApp) {
    if (!this._router) {
      const r = makeRouter({
        caseSensitive: this.enabled('case sensitive routing'),
        strict: this.enabled('strict routing'),
      })
      r.use(makeQuery(this.get('query parser fn')))
      this._router = r
    }
  }
  app.handle = function handle(
    this: ExpressApp,
    req: ExpressReq,
    res: ExpressRes,
    callback?: unknown,
  ) {
    const done =
      typeof callback === 'function'
        ? (callback as (err?: unknown) => void)
        : (finalhandler(req, res, {
            env: this.get('env'),
            onerror() {},
          }) as (err?: unknown) => void)
    if (!this._router) {
      done()
      return
    }
    if (this.enabled('x-powered-by')) res.setHeader('X-Powered-By', 'Express')
    res.req = req
    req.app = this
    res.app = this
    Object.setPrototypeOf(req, this.request)
    Object.setPrototypeOf(res, this.response)
    if (!res.locals) res.locals = Object.create(null)
    this._router.handle(req, res, done)
  }
  app.init()
  return app
}

const factory = createApplication as unknown as ExpressV4Factory
factory.application = proto
factory.request = reqProto
factory.response = resProto
factory.Route = Route
factory.Router = Router
factory.json = bodyParser.json
factory.query = query
factory.raw = bodyParser.raw
factory.static = serveStatic
factory.text = bodyParser.text
factory.urlencoded = bodyParser.urlencoded

export const application = proto
export const request = reqProto
export const response = resProto
export { query, Route, Router }
export const json = bodyParser.json
export const raw = bodyParser.raw
export { serveStatic as static }
export const text = bodyParser.text
export const urlencoded = bodyParser.urlencoded
export default createApplication
