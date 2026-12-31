// Acyclic Pure-ARC Koa 3 runtime (shared core for Koa 2). Zero cycles:
// app -> mw; ctx -> { app, req, res, request, response, cookies, state }; req/res/cookies -> req/res/app.

import { EventEmitter } from 'node:events'
import http, { type Server } from 'node:http'
import { ctxProtos, reqProto, resProto, respond } from './koa-v3-ctx.ts'
import {
  compose,
  createHttpError,
  HttpError,
  isHttpError,
  type KoaCompose,
  type KoaContext,
  type KoaMode,
  type KoaNext,
  type KoaOptions,
  type ListenServer,
  type Mw,
  nonErr,
  type Rec,
  type Req,
  type Res,
} from './koa-v3-http.ts'

export {
  buildHttpError,
  type CookieOptions,
  compose,
  createHttpError,
  HttpError,
  isHttpError,
  type KoaCompose,
  type KoaContext,
  type KoaMiddleware,
  type KoaMode,
  type KoaNext,
  type KoaOptions,
} from './koa-v3-http.ts'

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

    if (opts.keys) {
      this.keys = opts.keys
    }

    this._compose = opts.compose || compose
    this._mode = mode
  }
  use(fn: Mw): this {
    if (typeof fn !== 'function') {
      throw new TypeError('middleware must be a function!')
    }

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
    request.req = req
    request.originalUrl = u
    request._app = this
    request._mode = m
    const response = Object.create(resProto) as Rec
    response.res = res
    response._req = req
    response._app = this
    response._mode = m
    const ctx = Object.create(ctxProtos[m]) as KoaContext
    ctx.app = this
    ctx.req = req
    ctx.res = res
    ctx._mode = m
    ctx.originalUrl = u
    ctx.respond = true
    ctx.request = request
    ctx.response = response
    for (const _ in this.context) {
      Object.assign(ctx, this.context)
      break
    }

    return ctx
  }
  handleRequest(ctx: KoaContext, fn: (c: KoaContext, n?: KoaNext) => Promise<void>) {
    ctx.res.statusCode = 404
    const m = this._mode
    const fail = (e: unknown) => ctx.onerror(e == null && m === 3 ? nonErr(e) : e)
    return fn(ctx).then(() => respond(ctx, m), fail)
  }
  onerror(err: HttpError): void {
    if (!(err instanceof Error)) {
      throw new TypeError(`non-error thrown: ${String(err)}`)
    }

    if (err.status !== 404 && !err.expose && !this.silent) {
      console.error(`\n${(err.stack || err.toString()).replace(/^/gm, '  ')}\n`)
    }
  }
}

export default Application
