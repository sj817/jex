import { Buffer } from 'node:buffer'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { FastifyInstance } from './fastify.ts'
import * as C from './fastify-core.ts'

export type FastifyPlugin<Opts extends C.Rec = C.Rec> = (
  instance: FastifyInstance,
  opts: Opts,
  done?: (err?: Error) => void,
) => unknown

export type ShorthandArg = C.RouteShorthandOptions | C.RouteHandler

export type ListenCb = (err: Error | null, address: string) => void
export type RequestInput = {
  method: string
  url: string
  headers?: C.HeaderMap
  rawReq: IncomingMessage | C.InjectRawReq
  rawRes: ServerResponse | C.InjectRawRes
  injectRes?: C.InjectRawRes
  ip?: string
  protocol: string
  preloadedBody?: Buffer
}

export function makeScope(prefix: string, parent?: C.ScopeConfig): C.ScopeConfig {
  const hooks = {} as C.HookBuckets
  for (const name of C.HOOK_NAMES) {
    hooks[name] = parent ? parent.hooks[name].slice() : []
  }
  return {
    prefix: parent ? C.joinPrefix(parent.prefix, prefix) : prefix,
    hooks,
    decorators: parent ? { ...parent.decorators } : {},
    reqDecorators: parent ? { ...parent.reqDecorators } : {},
    replyDecorators: parent ? { ...parent.replyDecorators } : {},
    _hasReqDec: parent?._hasReqDec ?? false,
    _hasReplyDec: parent?._hasReplyDec ?? false,
    _ctx: parent ? { ...parent._ctx } : {},
    errorHandler: parent?.errorHandler ?? null,
    notFoundHandler: parent?.notFoundHandler ?? null,
  }
}

export const toHooks = (v?: C.HookInput): C.HookFn[] => {
  if (!v) {
    return []
  }
  return Array.isArray(v) ? (v as readonly C.HookFn[]).slice() : [v as C.HookFn]
}

export const isThenable = (v: unknown): v is PromiseLike<unknown> =>
  v instanceof Promise ||
  (v !== null &&
    (typeof v === 'object' || typeof v === 'function') &&
    typeof (v as { then?: unknown }).then === 'function')

export function invokeCbAware(
  fn: (...a: unknown[]) => unknown,
  ctx: C.Rec | undefined,
  args: readonly unknown[],
): Promise<unknown> {
  if (fn.length <= args.length) {
    try {
      return Promise.resolve(fn.apply(ctx, args as unknown[]))
    } catch (e) {
      return Promise.reject(e)
    }
  }
  return new Promise<unknown>((resolve, reject) => {
    let settled = false
    const done = (err?: unknown, val?: unknown) => {
      if (settled) {
        return
      }
      settled = true
      if (err) {
        reject(err)
      } else {
        resolve(val)
      }
    }
    try {
      const ret = fn.apply(ctx, [...args, done])
      if (isThenable(ret)) {
        Promise.resolve(ret).then((v) => done(undefined, v), done)
      }
    } catch (err) {
      done(err)
    }
  })
}

export async function flushPending(
  root: C.FastifyRoot,
  FastifyInstanceCtor: new (root: C.FastifyRoot, scope: C.ScopeConfig) => FastifyInstance,
): Promise<void> {
  while (root.pending.length > 0) {
    const item = root.pending.shift()
    if (!item) {
      break
    }
    const sub = typeof item.opts.prefix === 'string' ? item.opts.prefix : ''
    const childScope = makeScope(sub, item.parentScope)
    root.scopes.push(childScope)
    const child = new FastifyInstanceCtor(root, childScope)
    const tail = root.pending.splice(0, root.pending.length)
    await invokeCbAware(item.plugin as (...a: unknown[]) => unknown, undefined, [child, item.opts])
    if (root.pending.length > 0) {
      await flushPending(root, FastifyInstanceCtor)
    }
    if (tail.length > 0) {
      root.pending.push(...tail)
    }
  }
}

export async function runHooks(
  hooks: readonly C.HookFn[],
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<boolean> {
  for (const fn of hooks) {
    await invokeCbAware(fn, ctx, [req, reply])
    if (reply._sent || reply._hijacked) {
      return true
    }
  }
  return false
}

export async function runPayloadHooks(
  hooks: readonly C.HookFn[],
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  initial: unknown,
  ctx: C.Rec,
): Promise<unknown> {
  let cur = initial
  for (const fn of hooks) {
    const next = await invokeCbAware(fn, ctx, [req, reply, cur])
    if (next !== undefined && next !== reply) {
      cur = next
    }
    if (reply._hijacked) {
      break
    }
  }
  return cur
}

export function getMerged(route: C.RouteRecord): Record<C.RouteHookName, C.HookFn[]> {
  if (!route.merged) {
    const sh = route.scope.hooks
    const rh = route.routeHooks
    route.merged = {
      preParsing: rh.preParsing.length ? [...sh.preParsing, ...rh.preParsing] : sh.preParsing,
      preValidation: rh.preValidation.length
        ? [...sh.preValidation, ...rh.preValidation]
        : sh.preValidation,
      preHandler: rh.preHandler.length ? [...sh.preHandler, ...rh.preHandler] : sh.preHandler,
      onSend: rh.onSend.length ? [...sh.onSend, ...rh.onSend] : sh.onSend,
      onResponse: rh.onResponse.length ? [...sh.onResponse, ...rh.onResponse] : sh.onResponse,
    }
  }
  return route.merged
}

export async function runRoutePipeline(
  route: C.RouteRecord,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  rawBody: Buffer,
  ctx: C.Rec,
): Promise<void> {
  const m = getMerged(route)

  const sc = route.schema
  const raw = m.preParsing.length
    ? await runPayloadHooks(m.preParsing, req, reply, rawBody, ctx)
    : rawBody
  if (reply._sent || reply._hijacked) {
    return
  }
  if (Buffer.isBuffer(raw)) {
    if (raw.byteLength) {
      req.body = C.parseBody(raw, C.headerString(req.headers, 'content-type'))
    } else {
      req.body = undefined
    }
  } else {
    req.body = raw
  }
  if (m.preValidation.length && (await runHooks(m.preValidation, req, reply, ctx))) {
    return
  }
  if (sc?.params) {
    C.validateSection('params', sc.params, req.params, true)
  }
  if (sc?.querystring) {
    C.validateSection('querystring', sc.querystring, req.query, true)
  }
  if (sc?.headers) {
    C.validateSection('headers', sc.headers, req.headers, true)
  }
  if (sc?.body) {
    C.validateSection('body', sc.body, req.body, false)
  }
  if (m.preHandler.length && (await runHooks(m.preHandler, req, reply, ctx))) {
    return
  }

  const res = await Promise.resolve(route.handler.call(ctx, req, reply))
  if (!reply._sent && !reply._hijacked && res !== reply) {
    reply.send(res)
  }
}

export function sendErrorJson(reply: C.FastifyReply, err: unknown): void {
  const fe = C.normalizeError(err)
  const code = fe.statusCode ?? 500

  const body: C.Rec = { statusCode: code, error: C.statusText(code), message: fe.message }
  if (fe.code) {
    body.code = fe.code
  }
  reply.code(code).send(body)
}

export async function handleError(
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
  if (!scope.errorHandler) {
    return sendErrorJson(reply, fe)
  }
  reply._sent = false
  reply._hasPayload = false
  reply._statusCode = fe.statusCode ?? 500
  try {
    const res = await Promise.resolve(scope.errorHandler.call(ctx, fe, req, reply))
    if (!reply._sent && !reply._hijacked && res !== reply) {
      reply.send(res)
    }
  } catch (innerErr) {
    sendErrorJson(reply, innerErr)
  }
}

export async function finalizePayload(
  scope: C.ScopeConfig,
  route: C.RouteRecord | null,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<string | Buffer> {
  const onSend = route ? getMerged(route).onSend : scope.hooks.onSend
  let out: unknown = C.serializePayload(reply, reply._payload)
  if (onSend.length) {
    out = await runPayloadHooks(onSend, req, reply, out, ctx)
  }
  if (out == null) {
    return C.EMPTY_BUF
  }
  if (typeof out === 'string') {
    return out
  }
  if (Buffer.isBuffer(out) || out instanceof Uint8Array) {
    return Buffer.isBuffer(out) ? out : Buffer.from(out)
  }
  return JSON.stringify(out)
}

export function findNotFoundScope(root: C.FastifyRoot, pathname: string): C.ScopeConfig {
  let best = root.rootScope
  for (const sc of root.scopes) {
    const p = sc.prefix
    if (p && sc.notFoundHandler && p.length >= best.prefix.length) {
      if (pathname === p || pathname.startsWith(`${p}/`)) {
        best = sc
      }
    }
  }
  return best
}

export function resolveReqId(root: C.FastifyRoot, headers: C.HeaderMap, rawReq: unknown): string {
  if (root.options.genReqId) {
    return String(root.options.genReqId(rawReq))
  }
  const h = root.options.requestIdHeader
    ? C.headerString(headers, root.options.requestIdHeader)
    : ''
  return h || `req-${++root.reqSeq}`
}
