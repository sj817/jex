import { EventEmitter } from 'node:events'
import bodyParser from 'body-parser'
import proto from 'express/lib/application'
import reqProto from 'express/lib/request'
import resProto from 'express/lib/response'
import finalhandler from 'finalhandler'
import mixin from 'merge-descriptors'
import Router from 'router'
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
  const app: ExpressApp = (req: ExpressReq, res: ExpressRes, next?: unknown) => {
    app.handle(req, res, next)
  }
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
  installFastRouter(app)

  let cachedRouter: ExpressRouter | null = null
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
      let router: ExpressRouter | undefined
      if (this === app) {
        if (!cachedRouter) {
          cachedRouter = this.router ?? null
        }
        router = cachedRouter ?? undefined
      } else {
        router = this.router
      }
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

const jsonParser = wrapBodyParser(bodyParser.json as BodyParserFactory, false)
const rawParser = wrapBodyParser(bodyParser.raw as BodyParserFactory, false)
const textParser = wrapBodyParser(bodyParser.text as BodyParserFactory, false)
const urlencodedParser = wrapBodyParser(bodyParser.urlencoded as BodyParserFactory, false)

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
