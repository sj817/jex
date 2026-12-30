// Acyclic Pure-ARC Koa 2 runtime delegating to the shared acyclic Koa core.
// Preserves Koa 2 semantics: ctx.origin === `${protocol}://${host}`, ctx.redirect('back', alt),
// legacy ctx.throw(msg, status) arg order, ENOENT -> 404, and no ctx.back() method.

import {
  type CookieOptions,
  compose,
  HttpError,
  Application as KoaBase,
  type KoaContext,
  type KoaMiddleware,
  type KoaNext,
  type KoaOptions,
} from './koa-v3.ts'

export class Application extends KoaBase {
  static override readonly HttpError = HttpError

  constructor(options?: KoaOptions) {
    super(options, 2)
  }
}

export type { CookieOptions, KoaContext, KoaMiddleware, KoaNext, KoaOptions }
export { compose, HttpError }
export default Application
