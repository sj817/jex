import { Buffer } from 'node:buffer'
import http, { type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import * as C from './fastify-core.ts'
import {
  finalizePayload,
  findNotFoundScope,
  getMerged,
  handleError,
  invokeCbAware,
  isThenable,
  type RequestInput,
  resolveReqId,
  runHooks,
  runRoutePipeline,
} from './fastify-pipeline.ts'

export function flushReplyOut(
  input: RequestInput,
  method: string,
  reply: C.FastifyReply,
  payload: string | Buffer,
) {
  const code = reply._statusCode

  const empty = method === 'HEAD' || code === 204 || code === 304
  const isStr = typeof payload === 'string'

  const len = isStr ? C.fastByteLength(payload) : payload.byteLength
  const hdrs = reply._headers

  const needCl =
    code !== 204 && code !== 304 && (!reply._hasHeaders || !Object.hasOwn(hdrs, 'content-length'))
  if (input.injectRes) {
    if (needCl) {
      hdrs['content-length'] = String(len)
    }
    input.injectRes.statusCode = code
    input.injectRes.headers = { ...hdrs }
    if (empty) {
      input.injectRes.body = C.EMPTY_BUF
    } else if (isStr) {
      input.injectRes.body = Buffer.from(payload, 'utf8')
    } else {
      input.injectRes.body = payload
    }
    return
  }
  const res = input.rawRes as ServerResponse
  res.statusCode = code
  if (reply._hasHeaders) {
    for (const k in hdrs) {
      res.setHeader(k, hdrs[k])
    }
  }
  if (needCl) {
    res.setHeader('content-length', String(len))
  }
  res.end(empty ? undefined : payload)
}

export function fastOut(inp: RequestInput, m: string, r: C.FastifyReply, out: unknown): void {
  if (r._hijacked) {
    return
  }
  let body: string | Buffer
  if (out == null) {
    body = C.EMPTY_BUF
  } else if (typeof out === 'string' || Buffer.isBuffer(out)) {
    body = out
  } else if (out instanceof Uint8Array) {
    body = Buffer.from(out)
  } else {
    body = JSON.stringify(out)
  }
  flushReplyOut(inp, m, r, body)
}

export async function fastErr(
  e: unknown,
  sc: C.ScopeConfig,
  q: C.FastifyRequest,
  r: C.FastifyReply,
  c: C.Rec,
  inp: RequestInput,
  m: string,
  rt: C.RouteRecord,
): Promise<void> {
  await handleError(e, sc, q, r, c)
  if (!r._hijacked) {
    flushReplyOut(inp, m, r, await finalizePayload(sc, rt, q, r, c))
  }
}

export function fastFinish(
  v: unknown,
  sc: C.ScopeConfig,
  rt: C.RouteRecord,
  q: C.FastifyRequest,
  r: C.FastifyReply,
  c: C.Rec,
  inp: RequestInput,
  m: string,
  os?: C.HookFn,
): void {
  if (!r._sent && !r._hijacked && v !== r) {
    r.send(v)
  }
  if (r._hijacked) {
    return
  }

  const ser = C.serializePayload(r, r._payload)
  if (!os) {
    fastOut(inp, m, r, ser)
    return
  }
  try {
    const nx = os.call(c, q, r, ser)
    if (isThenable(nx)) {
      Promise.resolve(nx).then(
        (x) => fastOut(inp, m, r, x !== undefined && x !== r ? x : ser),
        (e) => fastErr(e, sc, q, r, c, inp, m, rt),
      )
    } else {
      fastOut(inp, m, r, nx !== undefined && nx !== r ? nx : ser)
    }
  } catch (e) {
    fastErr(e, sc, q, r, c, inp, m, rt)
  }
}

export function executeRequest(root: C.FastifyRoot, input: RequestInput): Promise<void> | void {
  const qIdx = input.url.indexOf('?')
  const pathname = qIdx === -1 ? input.url || '/' : input.url.slice(0, qIdx) || '/'

  const qs = qIdx === -1 ? '' : input.url.slice(qIdx + 1)
  const matched = C.matchRoute(root.routes, input.method, pathname, root.options)

  const route = matched?.route ?? null

  const scope = route ? route.scope : findNotFoundScope(root, pathname)
  const method = input.method.toUpperCase()

  const routerPath = route ? route.url : pathname
  const req = new C.FastifyRequest(
    method,
    input.url || '/',
    routerPath,
    route ? route.routeOptions : { method, url: routerPath },
    matched?.params ?? {},
    qs ? C.parseQueryString(qs) : {},
    input.protocol,
    input.rawReq,
    root.log,
    input.headers,
    input.headers ? resolveReqId(root, input.headers, input.rawReq) : undefined,
    input.ip,
    input.headers ? C.headerString(input.headers, 'host').replace(/:\d+$/, '') : undefined,
    input.headers ? undefined : root,
  )

  const reply = new C.FastifyReply(input.rawRes, root.log)
  if (scope._hasReqDec) {
    Object.assign(req, scope.reqDecorators)
  }
  if (scope._hasReplyDec) {
    Object.assign(reply, scope.replyDecorators)
  }
  const ctx: C.Rec = scope._ctx

  const bodiless =
    (method === 'GET' || method === 'HEAD') &&
    (input.rawReq as { _hasBody?: boolean })._hasBody === false
  if (
    route &&
    bodiless &&
    input.preloadedBody === undefined &&
    !route.schema &&
    !scope.hooks.onRequest.length
  ) {
    const m = getMerged(route)
    if (
      !m.preParsing.length &&
      !m.preValidation.length &&
      !m.preHandler.length &&
      !m.onResponse.length &&
      (m.onSend.length === 0 || (m.onSend.length === 1 && m.onSend[0].length <= 3))
    ) {
      const os = m.onSend[0]
      try {
        const ret = route.handler.call(ctx, req, reply)
        if (isThenable(ret)) {
          Promise.resolve(ret).then(
            (v) => fastFinish(v, scope, route, req, reply, ctx, input, method, os),
            (e) => fastErr(e, scope, req, reply, ctx, input, method, route),
          )
        } else {
          fastFinish(ret, scope, route, req, reply, ctx, input, method, os)
        }
        return
      } catch (e) {
        fastErr(e, scope, req, reply, ctx, input, method, route)
        return
      }
    }
  }
  return executeRequestSlow(root, input, route, scope, method, req, reply, ctx)
}

export async function executeRequestSlow(
  root: C.FastifyRoot,
  input: RequestInput,
  route: C.RouteRecord | null,
  scope: C.ScopeConfig,
  method: string,
  req: C.FastifyRequest,
  reply: C.FastifyReply,
  ctx: C.Rec,
): Promise<void> {
  try {
    const onReq = scope.hooks.onRequest
    if (!onReq.length || !(await runHooks(onReq, req, reply, ctx))) {
      if (!route && scope.notFoundHandler) {
        const nf = await Promise.resolve(scope.notFoundHandler.call(ctx, req, reply))
        if (!reply._sent && !reply._hijacked && nf !== reply) {
          reply.send(nf)
        }
      } else if (!route) {
        reply.code(404).send({
          message: `Route ${req.method}:${req.url} not found`,
          error: 'Not Found',
          statusCode: 404,
        })
      } else {
        const bodiless =
          (method === 'GET' || method === 'HEAD') &&
          (input.rawReq as { _hasBody?: boolean })._hasBody === false
        const raw =
          input.preloadedBody ??
          (bodiless
            ? C.EMPTY_BUF
            : await C.readRawBody(input.rawReq as IncomingMessage, root.options.bodyLimit))
        await runRoutePipeline(route, req, reply, raw, ctx)
      }
    }
  } catch (err) {
    await handleError(err, scope, req, reply, ctx)
  }
  if (!reply._hijacked) {
    flushReplyOut(input, method, reply, await finalizePayload(scope, route, req, reply, ctx))
  }
  const onResp = route ? getMerged(route).onResponse : scope.hooks.onResponse
  for (const fn of onResp) {
    try {
      await invokeCbAware(fn, ctx, [req, reply])
    } catch {}
  }
}

export function createHttpServer(root: C.FastifyRoot): Server {
  return http.createServer((req: IncomingMessage, res: ServerResponse) => {
    void executeRequest(root, {
      method: req.method || 'GET',
      url: req.url || '/',
      rawReq: req,
      rawRes: res,
      protocol: 'http',
    })
  })
}

export function buildInjectInput(optsOrUrl: string | C.InjectOptions) {
  const opts: C.InjectOptions = typeof optsOrUrl === 'string' ? { url: optsOrUrl } : optsOrUrl

  let url = opts.url || opts.path || '/'
  if (!url.startsWith('/')) {
    url = `/${url}`
  }
  if (opts.query) {
    const usp = new URLSearchParams()
    for (const [k, v] of Object.entries(opts.query)) {
      for (const item of Array.isArray(v) ? v : [v]) {
        usp.append(k, String(item))
      }
    }
    if (usp.size) {
      url += `${url.includes('?') ? '&' : '?'}${usp.toString()}`
    }
  }
  const headers: C.HeaderMap = {}
  for (const [k, v] of Object.entries(opts.headers ?? {})) {
    if (v !== undefined) {
      headers[k.toLowerCase()] = Array.isArray(v) ? v : String(v)
    }
  }

  const raw = opts.payload !== undefined ? opts.payload : opts.body
  let body: Buffer = Buffer.alloc(0)
  if (Buffer.isBuffer(raw) || raw instanceof Uint8Array) {
    body = Buffer.isBuffer(raw) ? raw : Buffer.from(raw)
  } else if (typeof raw === 'string') {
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
