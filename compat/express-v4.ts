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
import {
  type BodyParserFactory,
  configureFastPrototypes,
  createFastJson,
  createFastSetHeader,
  type ExpressApp,
  type ExpressReq,
  type ExpressRes,
  type ExpressRouter,
  installFastRouter,
  type ProtoJsonFn,
  type ProtoSetFn,
  tryFastHandle,
  wrapBodyParser,
} from './express-fast.ts'

type RouterCreator = (options?: { caseSensitive?: boolean; strict?: boolean }) => ExpressRouter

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
const protoSet = (resProto as { set: ProtoSetFn }).set

const protoJson = (resProto as { json: ProtoJsonFn }).json
const protoSend = (resProto as { send: unknown }).send
const fastSetHeader = createFastSetHeader(protoSet)
const fastJson = createFastJson(protoJson, protoSend, fastSetHeader)

function noop(): void {}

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
  const app = rawApp as unknown as ExpressApp & { lazyrouter(): void }
  mixin(app, EventEmitter.prototype, false)
  if (typeof app.on !== 'function') {
    attachFallbackEmitter(app)
  }
  mixin(app, proto, false)
  configureFastPrototypes(app, reqProto, resProto, fastSetHeader, fastJson)
  app.enabled = function enabled(this: ExpressApp, name: string): boolean {
    return Boolean(this.settings[name])
  }
  app.disabled = function disabled(this: ExpressApp, name: string): boolean {
    return !this.settings[name]
  }
  // Override lazyrouter so middleware.init(this) does not form an app -> _router -> stack -> app cycle.
  // Also skip mounting express/lib/middleware/query because app.request.query is now lazy & memoized.
  app.lazyrouter = function lazyrouter(this: ExpressApp) {
    if (!this._router) {
      this._router = makeRouter({
        caseSensitive: Boolean(this.settings['case sensitive routing']),
        strict: Boolean(this.settings['strict routing']),
      })
    }
  }
  installFastRouter(app)
  app.handle = function handle(
    this: ExpressApp,
    req: ExpressReq,
    res: ExpressRes,
    callback?: unknown,
  ) {
    const settings = this.settings
    if (settings ? settings['x-powered-by'] : this.enabled('x-powered-by')) {
      res.setHeader('X-Powered-By', 'Express')
    }
    res.req = req
    req.app = this
    res.app = this
    Object.setPrototypeOf(req, this.request)
    Object.setPrototypeOf(res, this.response)
    let doneFn = typeof callback === 'function' ? (callback as (err?: unknown) => void) : null
    const getDone = (): ((err?: unknown) => void) => {
      if (!doneFn) {
        doneFn = (err?: unknown) => {
          finalhandler(req, res, {
            env: (settings ? settings.env : this.get('env')) as string | undefined,
            onerror: noop,
          })(err)
        }
      }
      return doneFn
    }
    const runFallback = (err?: unknown): void => {
      if (err !== undefined) {
        getDone()(err)
        return
      }
      const router = this._router
      if (!router) {
        getDone()()
        return
      }
      router.handle(req, res, getDone())
    }
    if (this === app && tryFastHandle(this, req, res, runFallback)) {
      return
    }
    runFallback()
  }
  app.init()
  app._jexDefaultEtagFn = app.settings['etag fn']
  app._jexDefaultQueryFn = app.settings['query parser fn']
  return app
}

const jsonParser = wrapBodyParser(bodyParser.json as BodyParserFactory, true)
const rawParser = wrapBodyParser(bodyParser.raw as BodyParserFactory, true)
const textParser = wrapBodyParser(bodyParser.text as BodyParserFactory, true)

const urlencodedParser = wrapBodyParser(bodyParser.urlencoded as BodyParserFactory, true)

const factory = createApplication as unknown as ExpressV4Factory
factory.application = proto
factory.request = reqProto
factory.response = resProto
factory.Route = Route
factory.Router = Router
factory.json = jsonParser
factory.query = query
factory.raw = rawParser
factory.static = serveStatic
factory.text = textParser
factory.urlencoded = urlencodedParser

export const application = proto
export const request = reqProto
export const response = resProto
export { query, Route, Router }
export const json = jsonParser
export const raw = rawParser
export { serveStatic as static }
export const text = textParser
export const urlencoded = urlencodedParser
export default createApplication
