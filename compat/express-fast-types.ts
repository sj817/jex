import type { Buffer } from 'node:buffer'

export interface ParsedUrlLike {
  _raw?: unknown
  query?: string | null
}

export interface ExpressReq {
  app?: ExpressApp
  url?: string
  originalUrl?: string
  baseUrl?: string
  method?: string
  fresh?: boolean
  headers?: Record<string, unknown>
  params?: Record<string, string>
  query?: unknown
  body?: unknown
  _hasBody?: boolean
  _parsedUrl?: ParsedUrlLike
  destroyed?: boolean
  aborted?: boolean
  complete?: boolean
  readableEnded?: boolean
  [key: string]: unknown
}

export interface ExpressRes {
  req?: ExpressReq
  app?: ExpressApp
  statusCode?: number
  locals?: Record<string, unknown>
  send?: unknown
  set?: unknown
  header?: unknown
  json?: unknown
  status(code: number): ExpressRes
  getHeader(name: string): unknown
  setHeader(name: string, value: string | string[]): void
  removeHeader(name: string): void
  end(chunk?: unknown, encoding?: string): void
  [key: string]: unknown
}

export interface ExpressRouter {
  handle(req: ExpressReq, res: ExpressRes, done: unknown): void
}

export type NextFn = (err?: unknown) => void
export type MiddlewareFn = (req: ExpressReq, res: ExpressRes, next: NextFn) => void
export type ErrorMiddlewareFn = (
  err: unknown,
  req: ExpressReq,
  res: ExpressRes,
  next: NextFn,
) => unknown
export type BodyParserFactory = (options?: unknown) => MiddlewareFn
export type ProtoSetFn = (this: ExpressRes, ...args: unknown[]) => ExpressRes
export type ProtoJsonFn = (this: ExpressRes, obj: unknown) => ExpressRes
export type EtagFn = (chunk: string | Buffer, encoding?: string) => string | undefined
export type QueryParseFn = (s: string | null | undefined) => unknown
export type MethodFn = (path: unknown, ...handlers: unknown[]) => unknown

export interface ExpressApp {
  (req: ExpressReq, res: ExpressRes, next?: unknown): void
  init(): void
  get(name: string, ...handlers: unknown[]): unknown
  post?: MethodFn
  put?: MethodFn
  delete?: MethodFn
  patch?: MethodFn
  head?: MethodFn
  options?: MethodFn
  use?: (...args: unknown[]) => unknown
  param?: (...args: unknown[]) => unknown
  enabled(name: string): boolean
  disabled(name: string): boolean
  handle(req: ExpressReq, res: ExpressRes, callback?: unknown): void
  on?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  once?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  off?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  addListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  removeListener?: (ev: string, fn: (...args: unknown[]) => void) => unknown
  emit?: (ev: string, ...args: unknown[]) => boolean
  settings: Record<string, unknown>
  request: object
  response: object
  router?: ExpressRouter
  _router?: ExpressRouter
  _jexDefaultEtagFn?: unknown
  _jexDefaultQueryFn?: unknown
  _jexFastState?: FastState
}

export interface FastMiddleware {
  kind: 'global' | 'prefix'
  order: number
  fn: MiddlewareFn
  prefix: string
  prefixSlash: string
  lowerPrefix: string
  lowerPrefixSlash: string
}

export interface FastErrorMiddleware {
  kind: 'global' | 'prefix'
  order: number
  fn: ErrorMiddlewareFn
  prefix: string
  prefixSlash: string
  lowerPrefix: string
  lowerPrefixSlash: string
}

export interface FastSegment {
  lit: string
  param: string | null
}

export interface FastRoute {
  order: number
  handlers: MiddlewareFn[]
  segments: FastSegment[] | null
  exactPath: string
}

export interface FastState {
  disabled: boolean
  hasErrorHandler: boolean
  seq: number
  middlewares: FastMiddleware[]
  errorMiddlewares: FastErrorMiddleware[]
  staticRoutes: Map<string, Map<string, FastRoute>>
  paramRoutes: Map<string, FastRoute[]>
}

export const ETAG_CACHE_MAX = 64
export const ETAG_MAX_BODY_LEN = 512
export const QUERY_CACHE_MAX = 64
export const QUERY_MAX_STR_LEN = 128
export const ROUTE_METHODS = ['get', 'post', 'put', 'delete', 'patch', 'head', 'options'] as const
export const EMPTY_PARAMS: Record<string, string> = Object.freeze({})
export function hasComplexRouteChar(p: string): boolean {
  const bad = '*?()[]+{}\\'
  for (let i = 0; i < p.length; i++) {
    if (bad.indexOf(p[i]) !== -1) {
      return true
    }
  }
  return false
}
