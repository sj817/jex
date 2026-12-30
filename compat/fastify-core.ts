// Acyclic Pure-ARC Fastify 4 & 5 core: types, routing, JSON Schema validation, body parsing,
// logger, and completely decoupled FastifyRequest & FastifyReply (zero cross-references).

import { Buffer } from 'node:buffer'
import http, { type IncomingMessage, type ServerResponse } from 'node:http'

export type Rec = Record<string, unknown>
export type HeaderVal = string | string[]
export type HeaderMap = Record<string, HeaderVal | undefined>
export type HookName =
  'onRequest' | 'preParsing' | 'preValidation' | 'preHandler' | 'onSend' | 'onResponse' | 'onError'
export const HOOK_NAMES: readonly HookName[] = [
  'onRequest',
  'preParsing',
  'preValidation',
  'preHandler',
  'onSend',
  'onResponse',
  'onError',
]
export type FastifyLogger = Record<
  'info' | 'warn' | 'error' | 'debug' | 'trace' | 'fatal',
  (...a: unknown[]) => void
> & { child(bindings?: Rec): FastifyLogger }
export type FastifyOptions = {
  logger?: boolean | FastifyLogger
  ignoreTrailingSlash?: boolean
  caseSensitive?: boolean
  routerOptions?: { ignoreTrailingSlash?: boolean; caseSensitive?: boolean }
  bodyLimit?: number
  requestIdHeader?: string | false
  genReqId?: (req: unknown) => string
}
export type ResolvedOptions = Omit<
  Required<FastifyOptions>,
  'logger' | 'routerOptions' | 'genReqId'
> & { logger: boolean; genReqId?: (req: unknown) => string }
export type JsonSchema = {
  type?: string | readonly string[]
  required?: readonly string[]
  properties?: Record<string, JsonSchema>
  minLength?: number
  maxLength?: number
  minimum?: number
  maximum?: number
  enum?: readonly unknown[]
  items?: JsonSchema
  additionalProperties?: boolean | JsonSchema
}
export type RouteSchema = Partial<
  Record<'body' | 'querystring' | 'params' | 'headers', JsonSchema>
> & {
  response?: Record<string, JsonSchema>
}
export type ValidationIssue = { instancePath: string; keyword: string; message: string }
export type FastifyError = Error & {
  statusCode?: number
  code?: string
  validation?: ValidationIssue[]
}
export type HookFn = (...args: unknown[]) => unknown
export type RouteHandler = (request: FastifyRequest, reply: FastifyReply) => unknown
export type ErrorHandler = (e: FastifyError, req: FastifyRequest, reply: FastifyReply) => unknown
export type NotFoundHandler = (request: FastifyRequest, reply: FastifyReply) => unknown
export type HookInput = HookFn | readonly HookFn[]
export type RouteHookName = 'preParsing' | 'preValidation' | 'preHandler' | 'onSend' | 'onResponse'
export type RouteShorthandOptions = Partial<Record<RouteHookName, HookInput>> & {
  schema?: RouteSchema
}
export type RouteOptions = RouteShorthandOptions & {
  method: string | readonly string[]
  url: string
  handler: RouteHandler
}
export type ListenOptions = { port?: number; host?: string }
export type InjectOptions = {
  method?: string
  url?: string
  path?: string
  query?: Record<string, string | number | boolean | readonly string[]>
  headers?: Record<string, string | string[] | number | undefined>
  payload?: unknown
  body?: unknown
  remoteAddress?: string
}
export type InjectResponse = {
  statusCode: number
  statusMessage: string
  headers: Record<string, HeaderVal>
  body: string
  payload: string
  rawPayload: Buffer
  json<T = unknown>(): T
}
export type HookBuckets = Record<HookName, HookFn[]>
export type RouteHookSet = Record<RouteHookName, HookFn[]>
export type ScopeConfig = {
  prefix: string
  hooks: HookBuckets
  decorators: Rec
  reqDecorators: Rec
  replyDecorators: Rec
  errorHandler: ErrorHandler | null
  notFoundHandler: NotFoundHandler | null
}
export type RouteSegment = { kind: 'static' | 'param' | 'wildcard'; value: string }
export type RouteRecord = {
  method: string
  url: string
  segments: RouteSegment[]
  schema?: RouteSchema
  routeHooks: RouteHookSet
  handler: RouteHandler
  scope: ScopeConfig
}
export type PendingPlugin = {
  parentScope: ScopeConfig
  plugin: (instance: unknown, opts: Rec, done?: (err?: Error) => void) => unknown
  opts: Rec
}
export type FastifyRoot = {
  options: ResolvedOptions
  routes: RouteRecord[]
  scopes: ScopeConfig[]
  rootScope: ScopeConfig
  pending: PendingPlugin[]
  reqSeq: number
  log: FastifyLogger
}
export type InjectRawReq = {
  method: string
  url: string
  headers: HeaderMap
  socket: { remoteAddress: string }
}
export type InjectRawRes = { statusCode: number; headers: Record<string, HeaderVal>; body: Buffer }

export const statusText = (code: number): string => http.STATUS_CODES[code] ?? 'Unknown'

export function createFastifyError(
  statusCode: number,
  message: string,
  code?: string,
  validation?: ValidationIssue[],
): FastifyError {
  const err = new Error(message) as FastifyError
  err.statusCode = statusCode
  if (code !== undefined) err.code = code
  if (validation !== undefined) err.validation = validation
  return err
}

export function normalizeError(err: unknown): FastifyError {
  if (err instanceof Error) {
    const fe = err as FastifyError
    if (typeof fe.statusCode !== 'number' || fe.statusCode < 400 || fe.statusCode > 599) {
      const st = (fe as unknown as Rec).status
      fe.statusCode = typeof st === 'number' && st >= 400 && st <= 599 ? st : 500
    }
    return fe
  }
  return createFastifyError(500, typeof err === 'string' ? err : String(err))
}

export function createLogger(enabled: boolean): FastifyLogger {
  const emit =
    (lvl: string) =>
    (...args: unknown[]) => {
      if (!enabled) return
      const fn =
        lvl === 'error' || lvl === 'fatal'
          ? console.error
          : lvl === 'warn'
            ? console.warn
            : console.log
      fn(`[fastify:${lvl}]`, ...args)
    }
  const out = { child: () => createLogger(enabled) } as FastifyLogger
  for (const l of ['info', 'warn', 'error', 'debug', 'trace', 'fatal'] as const) out[l] = emit(l)
  return out
}

export function resolveOptions(opts: FastifyOptions = {}) {
  const log =
    opts.logger && typeof opts.logger === 'object'
      ? opts.logger
      : createLogger(opts.logger === true)
  const resolved: ResolvedOptions = {
    logger: Boolean(opts.logger),
    ignoreTrailingSlash: Boolean(
      opts.ignoreTrailingSlash ?? opts.routerOptions?.ignoreTrailingSlash ?? false,
    ),
    caseSensitive: opts.caseSensitive ?? opts.routerOptions?.caseSensitive ?? true,
    bodyLimit: typeof opts.bodyLimit === 'number' && opts.bodyLimit > 0 ? opts.bodyLimit : 1048576,
    requestIdHeader: opts.requestIdHeader === undefined ? 'request-id' : opts.requestIdHeader,
    genReqId: opts.genReqId,
  }
  return { resolved, log }
}

export function joinPrefix(prefix: string, url: string): string {
  const p = prefix ? (prefix.startsWith('/') ? prefix : `/${prefix}`).replace(/\/+$/, '') : ''
  const u = url ? (url.startsWith('/') ? url : `/${url}`) : '/'
  return !p ? u : u === '/' ? p : `${p}${u}`
}

export function compileRoute(url: string, opts: ResolvedOptions): RouteSegment[] {
  let norm = url || '/'
  if (opts.ignoreTrailingSlash && norm.length > 1 && norm.endsWith('/')) norm = norm.slice(0, -1)
  if (!opts.caseSensitive) norm = norm.toLowerCase()
  if (norm === '/') return []
  const segs: RouteSegment[] = []
  for (const part of norm.slice(1).split('/')) {
    if (part === '*') {
      segs.push({ kind: 'wildcard', value: '*' })
      break
    }
    segs.push(
      part.startsWith(':') && part.length > 1
        ? { kind: 'param', value: part.slice(1) }
        : { kind: 'static', value: part },
    )
  }
  return segs
}

function matchSegments(
  segs: readonly RouteSegment[],
  rawParts: readonly string[],
  normParts: readonly string[],
): Record<string, string> | null {
  const params: Record<string, string> = {}
  for (let i = 0; i < segs.length; i++) {
    const seg = segs[i]
    if (seg.kind === 'wildcard') {
      params['*'] = decodeURIComponent(rawParts.slice(i).join('/'))
      return params
    }
    if (i >= normParts.length) return null
    if (seg.kind === 'param') params[seg.value] = decodeURIComponent(rawParts[i])
    else if (seg.value !== normParts[i]) return null
  }
  return segs.length === normParts.length ? params : null
}

export function matchRoute(
  routes: readonly RouteRecord[],
  method: string,
  pathname: string,
  opts: ResolvedOptions,
): { route: RouteRecord; params: Record<string, string> } | null {
  const upper = method.toUpperCase()
  const rawTrim =
    opts.ignoreTrailingSlash && pathname.length > 1 && pathname.endsWith('/')
      ? pathname.slice(0, -1)
      : pathname || '/'
  const norm = opts.caseSensitive ? rawTrim : rawTrim.toLowerCase()
  const rawParts = rawTrim === '/' ? [] : rawTrim.slice(1).split('/')
  const normParts = norm === '/' ? [] : norm.slice(1).split('/')
  let fallback: { route: RouteRecord; params: Record<string, string> } | null = null
  for (const route of routes) {
    const exact = route.method === upper
    if (!exact && !(upper === 'HEAD' && route.method === 'GET') && route.method !== '*') continue
    const params = matchSegments(route.segments, rawParts, normParts)
    if (!params) continue
    if (exact) return { route, params }
    if (!fallback) fallback = { route, params }
  }
  return fallback
}

export function parseQueryString(qs: string): Record<string, HeaderVal> {
  const out: Record<string, HeaderVal> = {}
  if (!qs) return out
  for (const [k, v] of new URLSearchParams(qs)) {
    const prev = Object.hasOwn(out, k) ? out[k] : undefined
    out[k] = prev === undefined ? v : Array.isArray(prev) ? [...prev, v] : [prev, v]
  }
  return out
}

function coercePrimitive(val: unknown, types: readonly string[]): unknown {
  if (typeof val !== 'string') return val
  if (types.includes('integer') || types.includes('number')) {
    const n = Number(val)
    if (val.trim() !== '' && !Number.isNaN(n)) return n
  }
  if (types.includes('boolean')) return val === 'true' ? true : val === 'false' ? false : val
  return val
}

function matchesType(val: unknown, t: string): boolean {
  if (t === 'string' || t === 'boolean') return typeof val === t
  if (t === 'number') return typeof val === 'number' && !Number.isNaN(val)
  if (t === 'integer') return typeof val === 'number' && Number.isInteger(val)
  if (t === 'null') return val === null
  if (t === 'array') return Array.isArray(val)
  return t === 'object' ? val !== null && typeof val === 'object' && !Array.isArray(val) : true
}

const pushIssue = (issues: ValidationIssue[], path: string, keyword: string, message: string) =>
  issues.push({ instancePath: path, keyword, message })

function validateObject(
  schema: JsonSchema,
  obj: Rec,
  path: string,
  coerce: boolean,
  issues: ValidationIssue[],
): void {
  for (const key of schema.required ?? []) {
    if (!Object.hasOwn(obj, key) || obj[key] === undefined)
      pushIssue(issues, path, 'required', `must have required property '${key}'`)
  }
  const props = schema.properties ?? {}
  for (const [k, ps] of Object.entries(props)) {
    if (Object.hasOwn(obj, k) && obj[k] !== undefined)
      obj[k] = validateNode(ps, obj[k], `${path}/${k}`, coerce, issues)
  }
  if (schema.additionalProperties === undefined) return
  for (const k of Object.keys(obj)) {
    if (Object.hasOwn(props, k)) continue
    if (schema.additionalProperties === false)
      pushIssue(issues, path, 'additionalProperties', `must NOT have additional property '${k}'`)
    else if (typeof schema.additionalProperties === 'object')
      obj[k] = validateNode(schema.additionalProperties, obj[k], `${path}/${k}`, coerce, issues)
  }
}

function validateNode(
  schema: JsonSchema,
  rawVal: unknown,
  path: string,
  coerce: boolean,
  issues: ValidationIssue[],
): unknown {
  let val = rawVal
  const types = schema.type ? (Array.isArray(schema.type) ? schema.type : [schema.type]) : null
  if (types && coerce) val = coercePrimitive(val, types)
  if (types && !types.some((t) => matchesType(val, t))) {
    pushIssue(issues, path, 'type', `must be ${types.join(' or ')}`)
    return val
  }
  if (schema.enum && !schema.enum.some((item) => item === val))
    pushIssue(issues, path, 'enum', 'must be equal to one of the allowed values')
  if (typeof val === 'string') {
    if (schema.minLength !== undefined && val.length < schema.minLength)
      pushIssue(
        issues,
        path,
        'minLength',
        `must NOT have fewer than ${schema.minLength} characters`,
      )
    if (schema.maxLength !== undefined && val.length > schema.maxLength)
      pushIssue(issues, path, 'maxLength', `must NOT have more than ${schema.maxLength} characters`)
  } else if (typeof val === 'number') {
    if (schema.minimum !== undefined && val < schema.minimum)
      pushIssue(issues, path, 'minimum', `must be >= ${schema.minimum}`)
    if (schema.maximum !== undefined && val > schema.maximum)
      pushIssue(issues, path, 'maximum', `must be <= ${schema.maximum}`)
  } else if (Array.isArray(val) && schema.items) {
    for (let i = 0; i < val.length; i++)
      val[i] = validateNode(schema.items, val[i], `${path}/${i}`, coerce, issues)
  } else if (val !== null && typeof val === 'object' && !Array.isArray(val)) {
    validateObject(schema, val as Rec, path, coerce, issues)
  }
  return val
}

export function validateSection(
  section: 'body' | 'querystring' | 'params' | 'headers',
  schema: JsonSchema,
  value: unknown,
  coerce: boolean,
): void {
  const issues: ValidationIssue[] = []
  validateNode(schema, value, '', coerce, issues)
  if (issues.length > 0) {
    const first = issues[0]
    const prefix = first.instancePath ? `${section}${first.instancePath}` : section
    throw createFastifyError(400, `${prefix} ${first.message}`, 'FST_ERR_VALIDATION', issues)
  }
}

export function readRawBody(raw: IncomingMessage, bodyLimit: number): Promise<Buffer> {
  return new Promise<Buffer>((resolve, reject) => {
    const chunks: Buffer[] = []
    let total = 0
    let done = false
    const finish = (err?: FastifyError) => {
      if (done) return
      done = true
      if (err) reject(err)
      else resolve(chunks.length ? Buffer.concat(chunks) : Buffer.alloc(0))
    }
    raw.on('data', (chunk: unknown) => {
      if (done) return
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), 'utf8')
      total += buf.byteLength
      if (total > bodyLimit)
        finish(createFastifyError(413, 'Request body is too large', 'FST_ERR_CTP_BODY_TOO_LARGE'))
      else chunks.push(buf)
    })
    raw.on('end', () => finish())
    raw.on('error', (err: unknown) => finish(normalizeError(err)))
  })
}

export function parseBody(buf: Buffer, contentType: string): unknown {
  if (!buf.byteLength) return undefined
  const mime = contentType.split(';', 1)[0].trim().toLowerCase()
  if (mime === 'application/json' || mime.endsWith('+json')) {
    try {
      return JSON.parse(buf.toString('utf8'))
    } catch {
      throw createFastifyError(400, 'Body is not valid JSON', 'FST_ERR_CTP_INVALID_JSON_BODY')
    }
  }
  return mime.startsWith('text/')
    ? buf.toString('utf8')
    : mime === 'application/x-www-form-urlencoded'
      ? parseQueryString(buf.toString('utf8'))
      : buf
}

export function headerString(headers: HeaderMap, name: string): string {
  const v = headers[name.toLowerCase()]
  return Array.isArray(v) ? v.join(', ') : typeof v === 'string' ? v : ''
}

// Acyclic per-request object: NEVER references FastifyReply, FastifyInstance, or FastifyRoot.
export class FastifyRequest {
  method!: string
  url!: string
  routerPath!: string
  routeOptions!: { method: string; url: string; schema?: RouteSchema }
  params!: Record<string, string>
  query!: Record<string, HeaderVal>
  headers!: HeaderMap
  body: unknown = undefined
  id!: string
  ip!: string
  hostname!: string
  protocol!: string
  raw!: IncomingMessage | InjectRawReq
  log!: FastifyLogger

  constructor(init: Omit<FastifyRequest, 'body'>) {
    Object.assign(this, init)
  }
}

// Acyclic per-reply object: NEVER references FastifyRequest, FastifyInstance, or FastifyRoot.
export class FastifyReply {
  raw: ServerResponse | InjectRawRes
  log: FastifyLogger
  _statusCode = 200
  _headers: Record<string, HeaderVal> = {}
  _sent = false
  _hijacked = false
  _payload: unknown = undefined
  _hasPayload = false
  _startTime: number

  constructor(raw: ServerResponse | InjectRawRes, log: FastifyLogger) {
    this.raw = raw
    this.log = log
    this._startTime = Date.now()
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
    return Date.now() - this._startTime
  }
  code(statusCode: number): this {
    this._statusCode = statusCode
    return this
  }
  status(statusCode: number): this {
    return this.code(statusCode)
  }
  header(key: string, value: unknown): this {
    this._headers[key.toLowerCase()] = Array.isArray(value) ? value.map(String) : String(value)
    return this
  }
  headers(values: Rec): this {
    for (const [k, v] of Object.entries(values)) if (v !== undefined) this.header(k, v)
    return this
  }
  getHeader(key: string): HeaderVal | undefined {
    return this._headers[key.toLowerCase()]
  }
  getHeaders(): Record<string, HeaderVal> {
    return { ...this._headers }
  }
  removeHeader(key: string): this {
    delete this._headers[key.toLowerCase()]
    return this
  }
  hasHeader(key: string): boolean {
    return Object.hasOwn(this._headers, key.toLowerCase())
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
    this._statusCode = isNum ? urlOrCode : typeof urlOrCode2 === 'number' ? urlOrCode2 : 302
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
  if (code === 204 || code === 304 || payload === undefined) return null
  if (Buffer.isBuffer(payload) || payload instanceof Uint8Array) {
    if (!reply.hasHeader('content-type')) reply.type('application/octet-stream')
    return Buffer.isBuffer(payload) ? payload : Buffer.from(payload)
  }
  if (typeof payload === 'string') {
    if (!reply.hasHeader('content-type')) reply.type('text/plain; charset=utf-8')
    return payload
  }
  if (!reply.hasHeader('content-type')) reply.type('application/json; charset=utf-8')
  return JSON.stringify(payload)
}
