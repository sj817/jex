import type { FastifyReply, FastifyRequest } from './fastify-http.ts'
// Acyclic Pure-ARC Fastify 4 & 5 core: types, routing, JSON Schema validation, body parsing,
// logger, and completely decoupled FastifyRequest & FastifyReply (zero cross-references).

import { Buffer } from 'node:buffer'
import http from 'node:http'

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
  _hasReqDec: boolean
  _hasReplyDec: boolean
  _ctx: Rec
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
  routeOptions: { method: string; url: string; schema?: RouteSchema }
  merged?: Record<RouteHookName, HookFn[]>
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

export const EMPTY_BUF = Buffer.alloc(0)
export const statusText = (code: number): string => http.STATUS_CODES[code] ?? 'Unknown'
export function fastByteLength(s: string): number {
  for (let i = 0; i < s.length; i++) {
    if (s.charCodeAt(i) >= 128) {
      return Buffer.byteLength(s)
    }
  }
  return s.length
}

export function createFastifyError(
  statusCode: number,
  message: string,
  code?: string,
  validation?: ValidationIssue[],
): FastifyError {
  const err = new Error(message) as FastifyError
  err.statusCode = statusCode
  if (code !== undefined) {
    err.code = code
  }
  if (validation !== undefined) {
    err.validation = validation
  }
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
      if (!enabled) {
        return
      }
      let fn = console.log
      if (lvl === 'error' || lvl === 'fatal') {
        fn = console.error
      } else if (lvl === 'warn') {
        fn = console.warn
      }
      fn(`[fastify:${lvl}]`, ...args)
    }
  const out = { child: () => createLogger(enabled) } as FastifyLogger
  for (const l of ['info', 'warn', 'error', 'debug', 'trace', 'fatal'] as const) {
    out[l] = emit(l)
  }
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
  let u = '/'
  if (url) {
    u = url.startsWith('/') ? url : `/${url}`
  }
  if (!p) {
    return u
  }
  return u === '/' ? p : `${p}${u}`
}
