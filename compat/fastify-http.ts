// Acyclic Fastify 4 & 5 request/reply objects and payload serialization.
import { Buffer } from 'node:buffer'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type {
  FastifyLogger,
  HeaderMap,
  HeaderVal,
  InjectRawReq,
  InjectRawRes,
  Rec,
  RouteSchema,
} from './fastify-core.ts'

export function headerString(headers: HeaderMap, name: string): string {
  const v = headers[name.toLowerCase()]
  if (Array.isArray(v)) {
    return v.join(', ')
  }
  return typeof v === 'string' ? v : ''
}

export type ReqIdCtx = {
  reqSeq: number
  options: { requestIdHeader: string | false; genReqId?: (req: unknown) => string }
}

// Acyclic per-request object: NEVER references FastifyReply, FastifyInstance, or FastifyRoot.

export class FastifyRequest {
  method: string
  url: string
  routerPath: string
  routeOptions: { method: string; url: string; schema?: RouteSchema }
  params: Record<string, string>
  query: Record<string, HeaderVal>
  body: unknown = undefined
  protocol: string
  raw: IncomingMessage | InjectRawReq
  log: FastifyLogger
  _headers?: HeaderMap
  _id?: string
  _ip?: string
  _hostname?: string
  _idCtx?: ReqIdCtx

  constructor(
    method: string,
    url: string,
    routerPath: string,
    routeOptions: { method: string; url: string; schema?: RouteSchema },
    params: Record<string, string>,
    query: Record<string, HeaderVal>,
    protocol: string,
    raw: IncomingMessage | InjectRawReq,
    log: FastifyLogger,
    headers?: HeaderMap,
    id?: string,
    ip?: string,
    hostname?: string,
    idCtx?: ReqIdCtx,
  ) {
    this.method = method
    this.url = url
    this.routerPath = routerPath
    this.routeOptions = routeOptions
    this.params = params
    this.query = query
    this.protocol = protocol
    this.raw = raw
    this.log = log
    this._headers = headers
    this._id = id
    this._ip = ip
    this._hostname = hostname
    this._idCtx = idCtx
  }

  get headers(): HeaderMap {
    if (this._headers === undefined) {
      this._headers = (this.raw as IncomingMessage).headers
    }
    return this._headers
  }
  set headers(v: HeaderMap) {
    this._headers = v
  }
  get id(): string {
    if (this._id !== undefined) {
      return this._id
    }
    const ctx = this._idCtx
    if (!ctx) {
      this._id = ''
      return this._id
    }

    if (ctx.options.genReqId) {
      this._id = String(ctx.options.genReqId(this.raw))
      return this._id
    }
    const h = ctx.options.requestIdHeader
      ? headerString(this.headers, ctx.options.requestIdHeader)
      : ''
    this._id = h || `req-${++ctx.reqSeq}`
    return this._id
  }
  set id(v: string) {
    this._id = v
  }
  get ip(): string {
    if (this._ip === undefined) {
      this._ip =
        (this.raw.socket as { remoteAddress?: string } | undefined)?.remoteAddress || '127.0.0.1'
    }
    return this._ip
  }

  set ip(v: string) {
    this._ip = v
  }
  get hostname(): string {
    if (this._hostname === undefined) {
      this._hostname = headerString(this.headers, 'host').replace(/:\d+$/, '')
    }
    return this._hostname
  }
  set hostname(v: string) {
    this._hostname = v
  }
}

// Acyclic per-reply object: NEVER references FastifyRequest, FastifyInstance, or FastifyRoot.

export class FastifyReply {
  raw: ServerResponse | InjectRawRes
  log: FastifyLogger
  _statusCode = 200
  _headers: Record<string, HeaderVal> = {}
  _hasHeaders = false
  _sent = false
  _hijacked = false
  _payload: unknown = undefined
  _hasPayload = false
  _startTime = 0

  constructor(raw: ServerResponse | InjectRawRes, log: FastifyLogger) {
    this.raw = raw
    this.log = log
  }
  get statusCode(): number {
    return this._statusCode
  }

  set statusCode(code: number) {
    this._statusCode = code
  }
  get sent(): boolean {
    return this._sent
  }
  get elapsedTime(): number {
    return this._startTime ? Date.now() - this._startTime : 0
  }
  code(statusCode: number): this {
    this._statusCode = statusCode
    return this
  }
  status(statusCode: number): this {
    return this.code(statusCode)
  }
  header(key: string, value: unknown): this {
    this._hasHeaders = true
    this._headers[key.toLowerCase()] = Array.isArray(value) ? value.map(String) : String(value)
    return this
  }

  headers(values: Rec): this {
    for (const [k, v] of Object.entries(values)) {
      if (v !== undefined) {
        this.header(k, v)
      }
    }
    return this
  }
  getHeader(key: string): HeaderVal | undefined {
    return this._headers[key.toLowerCase()]
  }
  getHeaders(): Record<string, HeaderVal> {
    return { ...this._headers }
  }
  removeHeader(key: string): this {
    this._hasHeaders = true
    delete this._headers[key.toLowerCase()]
    return this
  }

  hasHeader(key: string): boolean {
    return this._hasHeaders && Object.hasOwn(this._headers, key.toLowerCase())
  }
  type(contentType: string): this {
    return this.header('content-type', contentType)
  }
  send(payload?: unknown): this {
    this._payload = payload
    this._hasPayload = true
    this._sent = true
    return this
  }
  redirect(urlOrCode: string | number, urlOrCode2?: string | number): this {
    const isNum = typeof urlOrCode === 'number'
    if (isNum) {
      this._statusCode = urlOrCode
    } else if (typeof urlOrCode2 === 'number') {
      this._statusCode = urlOrCode2
    } else {
      this._statusCode = 302
    }
    return this.header('location', isNum ? String(urlOrCode2 ?? '/') : urlOrCode).send(undefined)
  }
  hijack(): this {
    this._hijacked = true
    this._sent = true
    return this
  }
}

export function serializePayload(reply: FastifyReply, payload: unknown): string | Buffer | null {
  const code = reply._statusCode
  if (code === 204 || code === 304 || payload === undefined) {
    return null
  }

  if (Buffer.isBuffer(payload) || payload instanceof Uint8Array) {
    if (!reply.hasHeader('content-type')) {
      reply.type('application/octet-stream')
    }
    return Buffer.isBuffer(payload) ? payload : Buffer.from(payload)
  }
  if (typeof payload === 'string') {
    if (!reply.hasHeader('content-type')) {
      reply.type('text/plain; charset=utf-8')
    }
    return payload
  }
  if (!reply.hasHeader('content-type')) {
    reply.type('application/json; charset=utf-8')
  }
  return JSON.stringify(payload)
}
