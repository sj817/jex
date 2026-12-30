// Acyclic Pure-ARC Fastify 4 & 5 compatibility layer.
// Strict unidirectional DAG:
//   FastifyInstance -> _root (routes, pending, options, rootScope, scopes)
//   FastifyInstance -> _scope (hooks, decorators, handlers)
//   FastifyInstance -> _server -> requestListener -> _root (NEVER Instance or Server)
//   FastifyRequest and FastifyReply NEVER reference each other, FastifyInstance, or FastifyRoot.

import { Buffer } from 'node:buffer'
import http, { type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import * as C from './fastify-core.ts'

export * from './fastify-core.ts'

export type FastifyPlugin<Opts extends C.Rec = C.Rec> = (
  instance: FastifyInstance,
  opts: Opts,
  done?: (err?: Error) => void,
) => unknown

type ShorthandArg = C.RouteShorthandOptions | C.RouteHandler
type ListenCb = (err: Error | null, address: string) => void
type RequestInput = {
  method: string
  url: string
  headers: C.HeaderMap
  rawReq: IncomingMessage | C.InjectRawReq
  rawRes: ServerResponse | C.InjectRawRes
  injectRes?: C.InjectRawRes
  ip: string
  protocol: string
  preloadedBody?: Buffer
}

function makeScope(prefix: string, parent?: C.ScopeConfig): C.ScopeConfig {
  const hooks = {} as C.HookBuckets
  for (const name of C.HOOK_NAMES) hooks[name] = parent ? parent.hooks[name].slice() : []
  return {
    prefix: parent ? C.joinPrefix(parent.prefix, prefix) : prefix,
    hooks,
    decorators: parent ? { ...parent.decorators } : {},
    reqDecorators: parent ? { ...parent.reqDecorators } : {},
    replyDecorators: parent ? { ...parent.replyDecorators } : {},
    errorHandler: parent?.errorHandler ?? null,
    notFoundHandler: parent?.notFoundHandler ?? null,
  }
}

const toHooks = (v?: C.HookInput): C.HookFn[] =>
  !v ? [] : Array.isArray(v) ? (v as readonly C.HookFn[]).slice() : [v as C.HookFn]

const isThenable = (v: unknown): v is PromiseLike<unknown> =>
  v !== null &&
  (typeof v === 'object' || typeof v === 'function') &&
  typeof (v as { then?: unknown }).then === 'function'

function invokeCbAware(
  fn: (...a: unknown[]) => unknown,
  ctx: C.Rec | undefined,
  args: readonly unknown[],
): Promise<unknown> {
  if (fn.length <= args.length)
    return Promise.resolve().then(() => fn.apply(ctx, args as unknown[]))
  return new Promise<unknown>((resolve, reject) => {
    let settled = false
    const done = (err?: unknown, val?: unknown) => {
      if (settled) return
      settled = true
      if (err) reject(err)
      else resolve(val)
    }
    try {
      const ret = fn.apply(ctx, [...args, done])
      if (isThenable(ret)) Promise.resolve(ret).then((v) => done(undefined, v), done)
    } catch (err) {
      done(err)
    }
  })
}

async function flushPending(root: C.FastifyRoot): Promise<void> {
  while (root.pending.length > 0) {
    const item = root.pending.shift()
    if (!item) break
    const sub = typeof item.opts.prefix === 'string' ? item.opts.prefix : ''
    const childScope = makeScope(sub, item.parentScope)
    root.scopes.push(childScope)
    const child = new FastifyInstance(root, childScope)
    const tail = root.pending.splice(0, root.pending.length)
    await invokeCbAware(item.plugin as (...a: unknown[]) => unknown, undefined, [child, item.opts])
    if (root.pending.length > 0) await flushPending(root)
    if (tail.length > 0) root.pending.push(...tail)
  }
}

async function runHooks(
  hooks: readonly C.HookFn[],
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<boolean> {
  for (const fn of hooks) {
    await invokeCbAware(fn, ctx, [req, reply])
    if (reply._sent || reply._hijacked) return true
  }
  return false
}

async function runPayloadHooks(
  hooks: readonly C.HookFn[],
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  initial: unknown,
  ctx: C.Rec,
): Promise<unknown> {
  let cur = initial
  for (const fn of hooks) {
    const next = await invokeCbAware(fn, ctx, [req, reply, cur])
    if (next !== undefined && next !== reply) cur = next
    if (reply._hijacked) break
  }
  return cur
}

async function runRoutePipeline(
  route: C.RouteRecord,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  rawBody: Buffer,
  ctx: C.Rec,
): Promise<void> {
  const { scope, routeHooks: rh, schema: sc } = route
  const preP = [...scope.hooks.preParsing, ...rh.preParsing]
  const raw = preP.length ? await runPayloadHooks(preP, req, reply, rawBody, ctx) : rawBody
  if (reply._sent || reply._hijacked) return
  req.body = Buffer.isBuffer(raw)
    ? C.parseBody(raw, C.headerString(req.headers, 'content-type'))
    : raw
  if (await runHooks([...scope.hooks.preValidation, ...rh.preValidation], req, reply, ctx)) return
  if (sc?.params) C.validateSection('params', sc.params, req.params, true)
  if (sc?.querystring) C.validateSection('querystring', sc.querystring, req.query, true)
  if (sc?.headers) C.validateSection('headers', sc.headers, req.headers, true)
  if (sc?.body) C.validateSection('body', sc.body, req.body, false)
  if (await runHooks([...scope.hooks.preHandler, ...rh.preHandler], req, reply, ctx)) return
  const res = await Promise.resolve(route.handler.call(ctx, req, reply))
  if (!reply._sent && !reply._hijacked && res !== reply) reply.send(res)
}

function sendErrorJson(reply: C.FastifyReply, err: unknown): void {
  const fe = C.normalizeError(err)
  const code = fe.statusCode ?? 500
  const body: C.Rec = { statusCode: code, error: C.statusText(code), message: fe.message }
  if (fe.code) body.code = fe.code
  reply.code(code).send(body)
}

async function handleError(
  err: unknown,
  scope: C.ScopeConfig,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<void> {
  const fe = C.normalizeError(err)
  for (const fn of scope.hooks.onError) {
    try {
      await invokeCbAware(fn, ctx, [req, reply, fe])
    } catch {}
  }
  if (!scope.errorHandler) return sendErrorJson(reply, fe)
  reply._sent = false
  reply._hasPayload = false
  reply._statusCode = fe.statusCode ?? 500
  try {
    const res = await Promise.resolve(scope.errorHandler.call(ctx, fe, req, reply))
    if (!reply._sent && !reply._hijacked && res !== reply) reply.send(res)
  } catch (innerErr) {
    sendErrorJson(reply, innerErr)
  }
}

async function finalizePayload(
  scope: C.ScopeConfig,
  route: C.RouteRecord | null,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<Buffer> {
  const onSend = route ? [...scope.hooks.onSend, ...route.routeHooks.onSend] : scope.hooks.onSend
  let out: unknown = C.serializePayload(reply, reply._payload)
  if (onSend.length) out = await runPayloadHooks(onSend, req, reply, out, ctx)
  if (out == null) return Buffer.alloc(0)
  if (Buffer.isBuffer(out) || out instanceof Uint8Array)
    return Buffer.isBuffer(out) ? out : Buffer.from(out)
  return Buffer.from(typeof out === 'string' ? out : JSON.stringify(out), 'utf8')
}

function findNotFoundScope(root: C.FastifyRoot, pathname: string): C.ScopeConfig {
  let best = root.rootScope
  for (const sc of root.scopes) {
    const p = sc.prefix
    if (p && sc.notFoundHandler && p.length >= best.prefix.length) {
      if (pathname === p || pathname.startsWith(`${p}/`)) best = sc
    }
  }
  return best
}

function resolveReqId(root: C.FastifyRoot, headers: C.HeaderMap, rawReq: unknown): string {
  if (root.options.genReqId) return String(root.options.genReqId(rawReq))
  const h = root.options.requestIdHeader
    ? C.headerString(headers, root.options.requestIdHeader)
    : ''
  return h || `req-${++root.reqSeq}`
}

function flushReplyOut(input: RequestInput, method: string, reply: C.FastifyReply, buf: Buffer) {
  const code = reply._statusCode
  const empty = method === 'HEAD' || code === 204 || code === 304
  if (code !== 204 && code !== 304 && !reply.hasHeader('content-length'))
    reply.header('content-length', String(buf.byteLength))
  if (input.injectRes) {
    input.injectRes.statusCode = code
    input.injectRes.headers = { ...reply._headers }
    input.injectRes.body = empty ? Buffer.alloc(0) : buf
    return
  }
  const res = input.rawRes as ServerResponse
  res.statusCode = code
  for (const [k, v] of Object.entries(reply._headers)) res.setHeader(k, v)
  res.end(empty ? undefined : buf)
}

async function executeRequest(root: C.FastifyRoot, input: RequestInput): Promise<void> {
  const qIdx = input.url.indexOf('?')
  const pathname = qIdx === -1 ? input.url || '/' : input.url.slice(0, qIdx) || '/'
  const qs = qIdx === -1 ? '' : input.url.slice(qIdx + 1)
  const matched = C.matchRoute(root.routes, input.method, pathname, root.options)
  const route = matched?.route ?? null
  const scope = route ? route.scope : findNotFoundScope(root, pathname)
  const method = input.method.toUpperCase()
  const routerPath = route ? route.url : pathname
  const req = new C.FastifyRequest({
    method,
    url: input.url || '/',
    routerPath,
    routeOptions: { method: route?.method ?? method, url: routerPath, schema: route?.schema },
    params: matched?.params ?? {},
    query: C.parseQueryString(qs),
    headers: input.headers,
    id: resolveReqId(root, input.headers, input.rawReq),
    ip: input.ip,
    hostname: C.headerString(input.headers, 'host').replace(/:\d+$/, ''),
    protocol: input.protocol,
    raw: input.rawReq,
    log: root.log,
  })
  const reply = new C.FastifyReply(input.rawRes, root.log)
  Object.assign(req, scope.reqDecorators)
  Object.assign(reply, scope.replyDecorators)
  const ctx: C.Rec = { ...scope.decorators, log: root.log }
  try {
    if (!(await runHooks(scope.hooks.onRequest, req, reply, ctx))) {
      if (!route && scope.notFoundHandler) {
        const nf = await Promise.resolve(scope.notFoundHandler.call(ctx, req, reply))
        if (!reply._sent && !reply._hijacked && nf !== reply) reply.send(nf)
      } else if (!route) {
        reply.code(404).send({
          message: `Route ${req.method}:${req.url} not found`,
          error: 'Not Found',
          statusCode: 404,
        })
      } else {
        const raw =
          input.preloadedBody ??
          (await C.readRawBody(input.rawReq as IncomingMessage, root.options.bodyLimit))
        await runRoutePipeline(route, req, reply, raw, ctx)
      }
    }
  } catch (err) {
    await handleError(err, scope, req, reply, ctx)
  }
  if (!reply._hijacked)
    flushReplyOut(input, method, reply, await finalizePayload(scope, route, req, reply, ctx))
  const onResp = route
    ? [...scope.hooks.onResponse, ...route.routeHooks.onResponse]
    : scope.hooks.onResponse
  for (const fn of onResp) {
    try {
      await invokeCbAware(fn, ctx, [req, reply])
    } catch {}
  }
}

function createHttpServer(root: C.FastifyRoot): Server {
  return http.createServer((req: IncomingMessage, res: ServerResponse) => {
    const headers: C.HeaderMap = {}
    for (const [k, v] of Object.entries(req.headers)) headers[k.toLowerCase()] = v
    const sock = req.socket as { remoteAddress?: string; encrypted?: boolean } | undefined
    void executeRequest(root, {
      method: req.method || 'GET',
      url: req.url || '/',
      headers,
      rawReq: req,
      rawRes: res,
      ip: sock?.remoteAddress || '127.0.0.1',
      protocol: sock?.encrypted ? 'https' : 'http',
    })
  })
}

function buildInjectInput(optsOrUrl: string | C.InjectOptions) {
  const opts: C.InjectOptions = typeof optsOrUrl === 'string' ? { url: optsOrUrl } : optsOrUrl
  let url = opts.url || opts.path || '/'
  if (!url.startsWith('/')) url = `/${url}`
  if (opts.query) {
    const usp = new URLSearchParams()
    for (const [k, v] of Object.entries(opts.query))
      for (const item of Array.isArray(v) ? v : [v]) usp.append(k, String(item))
    if (usp.size) url += `${url.includes('?') ? '&' : '?'}${usp.toString()}`
  }
  const headers: C.HeaderMap = {}
  for (const [k, v] of Object.entries(opts.headers ?? {}))
    if (v !== undefined) headers[k.toLowerCase()] = Array.isArray(v) ? v : String(v)
  const raw = opts.payload !== undefined ? opts.payload : opts.body
  let body: Buffer = Buffer.alloc(0)
  if (Buffer.isBuffer(raw) || raw instanceof Uint8Array)
    body = Buffer.isBuffer(raw) ? raw : Buffer.from(raw)
  else if (typeof raw === 'string') {
    body = Buffer.from(raw, 'utf8')
    headers['content-type'] ??= 'text/plain'
  } else if (raw !== undefined && raw !== null) {
    body = Buffer.from(JSON.stringify(raw), 'utf8')
    headers['content-type'] ??= 'application/json'
  }
  return {
    method: (opts.method || 'GET').toUpperCase(),
    url,
    headers,
    body,
    ip: opts.remoteAddress || '127.0.0.1',
  }
}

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
    if (!this._server && !this._closed) this._server = createHttpServer(this._root)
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
      this._root.routes.push({
        method: m.toUpperCase(),
        url: fullUrl,
        segments,
        schema: opts.schema,
        routeHooks,
        handler: opts.handler,
        scope: this._scope,
      })
    }
    return this
  }
  private addMethod(method: string, url: string, a: ShorthandArg, b?: C.RouteHandler): this {
    const handler = typeof a === 'function' ? a : b
    if (typeof handler !== 'function') throw new TypeError('Route handler must be a function')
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
      await flushPending(this._root)
      cb?.(null)
    } catch (err) {
      const e = C.normalizeError(err)
      if (!cb) throw e
      cb(e)
    }
    return this
  }
  addHook(name: C.HookName, fn: C.HookFn): this {
    this._scope.hooks[name].push(fn)
    return this
  }
  decorate(name: string, value: unknown): this {
    this._scope.decorators[name] = value
    ;(this as unknown as C.Rec)[name] = value
    return this
  }
  hasDecorator(name: string): boolean {
    return Object.hasOwn(this._scope.decorators, name)
  }
  decorateRequest(name: string, value: unknown): this {
    this._scope.reqDecorators[name] = value
    return this
  }
  hasRequestDecorator(name: string): boolean {
    return Object.hasOwn(this._scope.reqDecorators, name)
  }
  decorateReply(name: string, value: unknown): this {
    this._scope.replyDecorators[name] = value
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
      if (!this._server) this._server = createHttpServer(this._root)
      const srv = this._server
      await new Promise<void>((resolve) => {
        srv.listen(port, host, () => resolve())
      })
      const addr = srv.address()
      const formatted =
        typeof addr === 'string'
          ? addr
          : addr
            ? `http://${addr.family === 'IPv6' ? `[${addr.address}]` : addr.address}:${addr.port}`
            : `http://${host}:${port}`
      callback?.(null, formatted)
      return formatted
    } catch (err) {
      const e = C.normalizeError(err)
      if (!callback) throw e
      callback(e, '')
      return ''
    }
  }
  close(cb?: () => void): Promise<void> {
    this._closed = true
    const srv = this._server
    this._server = null
    this._root.pending.length = 0
    if (!srv?.listening) return Promise.resolve(cb?.())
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
  return new FastifyInstance(
    { options: resolved, routes: [], scopes: [], rootScope, pending: [], reqSeq: 0, log },
    rootScope,
  )
}

export const Fastify = fastify
export default fastify
