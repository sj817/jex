import type { Server } from 'node:http'
// Acyclic Pure-ARC Fastify 4 & 5 compatibility layer.
// Strict unidirectional DAG:
//   FastifyInstance -> _root (routes, pending, options, rootScope, scopes)
//   FastifyInstance -> _scope (hooks, decorators, handlers)
//   FastifyInstance -> _server -> requestListener -> _root (NEVER Instance or Server)
//   FastifyRequest and FastifyReply NEVER reference each other, FastifyInstance, or FastifyRoot.

import * as C from './fastify-core.ts'

export * from './fastify-core.ts'

import {
  type FastifyPlugin,
  flushPending,
  type ListenCb,
  makeScope,
  type ShorthandArg,
  toHooks,
} from './fastify-pipeline.ts'

export type { FastifyPlugin } from './fastify-pipeline.ts'

import { buildInjectInput, createHttpServer, executeRequest } from './fastify-exec.ts'

export class FastifyInstance {
  private readonly _root: C.FastifyRoot
  private readonly _scope: C.ScopeConfig
  private _server: Server | null = null
  private _closed = false
  readonly log: C.FastifyLogger

  constructor(root: C.FastifyRoot, scope: C.ScopeConfig) {
    this._root = root
    this._scope = scope
    this.log = root.log
    Object.assign(this, scope.decorators)
  }

  get server(): Server | null {
    if (!this._server && !this._closed) {
      this._server = createHttpServer(this._root)
    }

    return this._server
  }
  get prefix(): string {
    return this._scope.prefix
  }
  route(opts: C.RouteOptions): this {
    const fullUrl = C.joinPrefix(this._scope.prefix, opts.url)
    const segments = C.compileRoute(fullUrl, this._root.options)
    const routeHooks: C.RouteHookSet = {
      preParsing: toHooks(opts.preParsing),
      preValidation: toHooks(opts.preValidation),
      preHandler: toHooks(opts.preHandler),
      onSend: toHooks(opts.onSend),
      onResponse: toHooks(opts.onResponse),
    }
    for (const m of Array.isArray(opts.method) ? opts.method : [opts.method]) {
      const up = m.toUpperCase()
      this._root.routes.push({
        method: up,
        url: fullUrl,
        segments,
        schema: opts.schema,
        routeHooks,
        handler: opts.handler,
        scope: this._scope,
        routeOptions: { method: up, url: fullUrl, schema: opts.schema },
      })
    }

    return this
  }
  private addMethod(method: string, url: string, a: ShorthandArg, b?: C.RouteHandler): this {
    const handler = typeof a === 'function' ? a : b
    if (typeof handler !== 'function') {
      throw new TypeError('Route handler must be a function')
    }
    return this.route({ ...(typeof a === 'function' ? {} : a), method, url, handler })
  }
  get(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('GET', url, a, b)
  }
  post(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('POST', url, a, b)
  }
  put(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('PUT', url, a, b)
  }

  delete(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('DELETE', url, a, b)
  }
  patch(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('PATCH', url, a, b)
  }
  head(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('HEAD', url, a, b)
  }
  options(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('OPTIONS', url, a, b)
  }
  all(url: string, a: ShorthandArg, b?: C.RouteHandler) {
    return this.addMethod('*', url, a, b)
  }

  register<Opts extends C.Rec = C.Rec>(plugin: FastifyPlugin<Opts>, opts?: Opts): this {
    this._root.pending.push({
      parentScope: this._scope,
      plugin: plugin as (instance: unknown, opts: C.Rec, done?: (err?: Error) => void) => unknown,
      opts: opts ? { ...opts } : {},
    })
    return this
  }
  async ready(cb?: (err?: Error | null) => void): Promise<this> {
    try {
      await flushPending(this._root, FastifyInstance)
      cb?.(null)
    } catch (err) {
      const e = C.normalizeError(err)
      if (!cb) {
        throw e
      }
      cb(e)
    }

    return this
  }
  addHook(name: C.HookName, fn: C.HookFn): this {
    this._scope.hooks[name].push(fn)
    for (const r of this._root.routes) {
      r.merged = undefined
    }
    return this
  }

  decorate(name: string, value: unknown): this {
    this._scope.decorators[name] = value
    this._scope._ctx[name] = value
    ;(this as unknown as C.Rec)[name] = value
    return this
  }
  hasDecorator(name: string): boolean {
    return Object.hasOwn(this._scope.decorators, name)
  }
  decorateRequest(name: string, value: unknown): this {
    this._scope.reqDecorators[name] = value
    this._scope._hasReqDec = true
    return this
  }
  hasRequestDecorator(name: string): boolean {
    return Object.hasOwn(this._scope.reqDecorators, name)
  }
  decorateReply(name: string, value: unknown): this {
    this._scope.replyDecorators[name] = value
    this._scope._hasReplyDec = true
    return this
  }

  hasReplyDecorator(name: string): boolean {
    return Object.hasOwn(this._scope.replyDecorators, name)
  }
  setErrorHandler(fn: C.ErrorHandler): this {
    this._scope.errorHandler = fn
    return this
  }
  setNotFoundHandler(fn: C.NotFoundHandler): this {
    this._scope.notFoundHandler = fn
    return this
  }
  async inject(optsOrUrl: string | C.InjectOptions): Promise<C.InjectResponse> {
    await this.ready()
    const p = buildInjectInput(optsOrUrl)
    const rawRes: C.InjectRawRes = { statusCode: 200, headers: {}, body: Buffer.alloc(0) }
    await executeRequest(this._root, {
      ...p,
      rawReq: { method: p.method, url: p.url, headers: p.headers, socket: { remoteAddress: p.ip } },
      rawRes,
      injectRes: rawRes,
      protocol: 'http',
      preloadedBody: p.body,
    })
    const text = rawRes.body.toString('utf8')
    return {
      statusCode: rawRes.statusCode,
      statusMessage: C.statusText(rawRes.statusCode),
      headers: { ...rawRes.headers },
      body: text,
      payload: text,
      rawPayload: rawRes.body,
      json: <T = unknown>() => JSON.parse(text) as T,
    }
  }
  async listen(a?: C.ListenOptions | number, b?: string | ListenCb, c?: ListenCb): Promise<string> {
    const isNum = typeof a === 'number'
    const obj = !isNum && a && typeof a === 'object' ? a : null
    const port = isNum ? a : (obj?.port ?? 0)
    const host = isNum && typeof b === 'string' ? b : (obj?.host ?? 'localhost')
    const callback = typeof b === 'function' ? b : c
    try {
      await this.ready()
      this._closed = false
      if (!this._server) {
        this._server = createHttpServer(this._root)
      }
      const srv = this._server
      await new Promise<void>((resolve) => {
        srv.listen(port, host, () => resolve())
      })
      const addr = srv.address()
      let formatted = `http://${host}:${port}`
      if (typeof addr === 'string') {
        formatted = addr
      } else if (addr) {
        const ip = addr.family === 'IPv6' ? `[${addr.address}]` : addr.address
        formatted = `http://${ip}:${addr.port}`
      }
      callback?.(null, formatted)
      return formatted
    } catch (err) {
      const e = C.normalizeError(err)
      if (!callback) {
        throw e
      }
      callback(e, '')
      return ''
    }
  }
  close(cb?: () => void): Promise<void> {
    this._closed = true
    const srv = this._server
    this._server = null
    this._root.pending.length = 0
    if (!srv?.listening) {
      return Promise.resolve(cb?.())
    }
    return new Promise<void>((resolve) =>
      srv.close(() => {
        cb?.()
        resolve()
      }),
    )
  }
}

export function fastify(opts?: C.FastifyOptions): FastifyInstance {
  const { resolved, log } = C.resolveOptions(opts)
  const rootScope = makeScope('')
  rootScope._ctx = { log }
  return new FastifyInstance(
    { options: resolved, routes: [], scopes: [], rootScope, pending: [], reqSeq: 0, log },
    rootScope,
  )
}

export const Fastify = fastify
export default fastify
