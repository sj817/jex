import { EventEmitter } from 'node:events'
import bodyParser from 'body-parser'
import proto from 'express/lib/application'
import reqProto from 'express/lib/request'
import resProto from 'express/lib/response'
import finalhandler from 'finalhandler'
import mixin from 'merge-descriptors'
import Router from 'router'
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
  handle(req: ExpressReq, res: ExpressRes, done: unknown): void
}

interface ExpressApp {
  (req: ExpressReq, res: ExpressRes, next?: unknown): void
  init(): void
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
  app.handle = function handle(
    this: ExpressApp,
    req: ExpressReq,
    res: ExpressRes,
    callback?: unknown,
  ) {
    const done =
      callback ||
      finalhandler(req, res, {
        env: this.get('env'),
        onerror() {},
      })
    if (this.enabled('x-powered-by')) res.setHeader('X-Powered-By', 'Express')
    res.req = req
    req.app = this
    res.app = this
    Object.setPrototypeOf(req, this.request)
    Object.setPrototypeOf(res, this.response)
    if (!res.locals) res.locals = Object.create(null)
    this.router.handle(req, res, done)
  }
  app.init()
  return app
}

const factory = createApplication as unknown as ExpressFactory
factory.application = proto
factory.request = reqProto
factory.response = resProto
factory.Route = Router.Route
factory.Router = Router
factory.json = bodyParser.json
factory.raw = bodyParser.raw
factory.static = serveStatic
factory.text = bodyParser.text
factory.urlencoded = bodyParser.urlencoded

export const application = proto
export const request = reqProto
export const response = resProto
export const Route = Router.Route
export { Router }
export const json = bodyParser.json
export const raw = bodyParser.raw
export { serveStatic as static }
export const text = bodyParser.text
export const urlencoded = bodyParser.urlencoded
export default createApplication
