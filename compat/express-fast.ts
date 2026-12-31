import {
  EMPTY_PARAMS,
  type ErrorMiddlewareFn,
  type ExpressApp,
  type ExpressReq,
  type ExpressRes,
  type FastErrorMiddleware,
  type FastMiddleware,
  type FastRoute,
  type FastSegment,
  type FastState,
  hasComplexRouteChar,
  type MiddlewareFn,
  type NextFn,
  ROUTE_METHODS,
} from './express-fast-types.ts'

export {
  configureFastPrototypes,
  createFastJson,
  createFastSetHeader,
  getMemoizedQuery,
  wrapBodyParser,
} from './express-fast-cache.ts'
export * from './express-fast-types.ts'

function stripTrailingSlash(p: string): string {
  return p.length > 1 && p.charCodeAt(p.length - 1) === 47 ? p.slice(0, -1) : p
}

function normalizePath(p: string, strict: boolean, caseSensitive: boolean): string {
  const s = strict ? p : stripTrailingSlash(p)
  return caseSensitive ? s : s.toLowerCase()
}

function compileFastRoute(
  path: string,
  order: number,
  handlers: MiddlewareFn[],
  strict: boolean,
  caseSensitive: boolean,
): FastRoute | null {
  if (!path.startsWith('/') || hasComplexRouteChar(path)) {
    return null
  }

  const norm = normalizePath(path, strict, caseSensitive)
  if (path.indexOf(':') === -1) {
    return { order, handlers, segments: null, exactPath: norm }
  }

  const rawSegs = norm.slice(1).split('/')
  const origSegs = (strict ? path : stripTrailingSlash(path)).slice(1).split('/')
  const segments: FastSegment[] = []
  for (let i = 0; i < rawSegs.length; i++) {
    const origSeg = origSegs[i]
    if (origSeg.startsWith(':')) {
      const name = origSeg.slice(1)
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) {
        return null
      }
      segments.push({ lit: '', param: name })
    } else {
      segments.push({ lit: rawSegs[i], param: null })
    }
  }
  return { order, handlers, segments, exactPath: norm }
}

function matchParamRoute(
  route: FastRoute,
  pathname: string,
  caseSensitive: boolean,
): Record<string, string> | 'URI_ERROR' | null {
  const segs = route.segments
  if (!segs) {
    return null
  }
  let pos = 1

  const len = pathname.length
  const params: Record<string, string> = {}
  for (let i = 0; i < segs.length; i++) {
    if (pos > len) {
      return null
    }
    const nextSlash = pathname.indexOf('/', pos)
    const end = nextSlash === -1 ? len : nextSlash
    const rawSeg = pathname.slice(pos, end)
    const spec = segs[i]
    if (spec.param !== null) {
      if (rawSeg.length === 0) {
        return null
      }
      if (rawSeg.indexOf('%') !== -1) {
        try {
          params[spec.param] = decodeURIComponent(rawSeg)
        } catch {
          return 'URI_ERROR'
        }
      } else {
        params[spec.param] = rawSeg
      }
    } else if ((caseSensitive ? rawSeg : rawSeg.toLowerCase()) !== spec.lit) {
      return null
    }
    pos = nextSlash === -1 ? len + 1 : nextSlash + 1
  }
  return pos <= len ? null : params
}

function matchesPrefix(
  pathname: string,
  mw: FastMiddleware | FastErrorMiddleware,
  caseSensitive: boolean,
): boolean {
  if (caseSensitive) {
    return pathname === mw.prefix || pathname.startsWith(mw.prefixSlash)
  }
  const lower = pathname.toLowerCase()
  return lower === mw.lowerPrefix || lower.startsWith(mw.lowerPrefixSlash)
}

function flattenHandlers(args: unknown[]): MiddlewareFn[] | null {
  const out: MiddlewareFn[] = []
  for (const arg of args) {
    if (typeof arg === 'function') {
      out.push(arg as MiddlewareFn)
    } else if (Array.isArray(arg)) {
      const nested = flattenHandlers(arg)
      if (!nested) {
        return null
      }
      for (const fn of nested) {
        out.push(fn)
      }
    } else {
      return null
    }
  }

  return out
}

function recordUse(state: FastState, args: unknown[]): void {
  if (state.disabled || args.length === 0) {
    return
  }

  let offset = 0
  let prefix = '/'
  const first = args[0]
  if (typeof first === 'string') {
    prefix = first
    offset = 1
  } else if (first instanceof RegExp || Array.isArray(first)) {
    state.disabled = true
    return
  }

  const handlers = flattenHandlers(args.slice(offset))
  if (!handlers || handlers.length === 0) {
    state.disabled = true
    return
  }
  const isGlobal = prefix === '/'
  const normPrefix = stripTrailingSlash(prefix)

  const lowerPrefix = normPrefix.toLowerCase()
  for (const fn of handlers) {
    const prefixSlash = isGlobal ? '/' : `${normPrefix}/`
    const lowerPrefixSlash = isGlobal ? '/' : `${lowerPrefix}/`
    if (fn.length === 4) {
      state.hasErrorHandler = true
      state.errorMiddlewares.push({
        kind: isGlobal ? 'global' : 'prefix',
        order: state.seq++,
        fn: fn as unknown as ErrorMiddlewareFn,
        prefix: normPrefix,
        prefixSlash,
        lowerPrefix,
        lowerPrefixSlash,
      })
      continue
    }
    if (fn.length > 4) {
      state.disabled = true
      return
    }
    state.middlewares.push({
      kind: isGlobal ? 'global' : 'prefix',
      order: state.seq++,
      fn,
      prefix: normPrefix,
      prefixSlash,
      lowerPrefix,
      lowerPrefixSlash,
    })
  }
}

function recordRoute(app: ExpressApp, state: FastState, method: string, args: unknown[]): void {
  if (state.disabled || args.length < 2) {
    return
  }
  const path = args[0]
  if (typeof path !== 'string') {
    state.disabled = true
    return
  }
  const handlers = flattenHandlers(args.slice(1))
  if (!handlers || handlers.length === 0 || handlers.some((fn) => fn.length >= 4)) {
    state.disabled = true
    return
  }
  const compiled = compileFastRoute(
    path,
    state.seq++,
    handlers,
    Boolean(app.settings['strict routing']),
    Boolean(app.settings['case sensitive routing']),
  )
  if (!compiled) {
    state.disabled = true
    return
  }

  const upper = method.toUpperCase()
  if (compiled.segments === null) {
    let byPath = state.staticRoutes.get(upper)
    if (!byPath) {
      byPath = new Map()
      state.staticRoutes.set(upper, byPath)
    }
    if (!byPath.has(compiled.exactPath)) {
      byPath.set(compiled.exactPath, compiled)
    }
  } else {
    let list = state.paramRoutes.get(upper)
    if (!list) {
      list = []
      state.paramRoutes.set(upper, list)
    }
    list.push(compiled)
  }
}

export function installFastRouter(app: ExpressApp): void {
  const state: FastState = {
    disabled: false,
    hasErrorHandler: false,
    seq: 0,
    middlewares: [],
    errorMiddlewares: [],
    staticRoutes: new Map(),
    paramRoutes: new Map(),
  }
  app._jexFastState = state
  const origUse = app.use
  if (typeof origUse === 'function') {
    app.use = function fastUse(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app) {
        recordUse(state, args)
      }
      return origUse.apply(this, args)
    }
  }

  const origParam = app.param
  if (typeof origParam === 'function') {
    app.param = function fastParam(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app) {
        state.disabled = true
      }
      return origParam.apply(this, args)
    }
  }
  for (const m of ROUTE_METHODS) {
    const orig = app[m]
    if (typeof orig !== 'function') {
      continue
    }
    app[m] = function fastRouteMethod(this: ExpressApp, ...args: unknown[]): unknown {
      if (this === app && (m !== 'get' || args.length >= 2)) {
        recordRoute(app, state, m, args)
      }
      return (orig as (...a: unknown[]) => unknown).apply(this, args)
    }
  }
}

function findFastRoute(
  state: FastState,
  method: string,
  pathname: string,
  strict: boolean,
  caseSensitive: boolean,
): { route: FastRoute; params: Record<string, string> } | 'URI_ERROR' | null {
  const lookup = method === 'HEAD' ? 'GET' : method

  const normPath = normalizePath(pathname, strict, caseSensitive)
  const staticHit =
    (method === 'HEAD' ? state.staticRoutes.get('HEAD')?.get(normPath) : undefined) ??
    state.staticRoutes.get(lookup)?.get(normPath)
  const paramList =
    method === 'HEAD'
      ? (state.paramRoutes.get('HEAD') ?? state.paramRoutes.get('GET'))
      : state.paramRoutes.get(lookup)

  const cleanPath = strict ? pathname : stripTrailingSlash(pathname)
  if (paramList) {
    for (let i = 0; i < paramList.length; i++) {
      const candidate = paramList[i]
      if (staticHit && candidate.order > staticHit.order) {
        break
      }
      const res = matchParamRoute(candidate, cleanPath, caseSensitive)
      if (res === 'URI_ERROR') {
        return 'URI_ERROR'
      }
      if (res !== null) {
        return { route: candidate, params: res }
      }
    }
  }
  return staticHit ? { route: staticHit, params: EMPTY_PARAMS } : null
}

function isPromiseLike(val: unknown): val is PromiseLike<unknown> {
  return (
    (typeof val === 'object' || typeof val === 'function') &&
    val !== null &&
    typeof (val as { then?: unknown }).then === 'function'
  )
}

export function tryFastHandle(
  app: ExpressApp,
  req: ExpressReq,
  res: ExpressRes,
  fallback: (err?: unknown) => void,
): boolean {
  const state = app._jexFastState
  if (!state || state.disabled) {
    return false
  }
  const method = req.method
  const rawUrl = req.url
  if (typeof method !== 'string' || typeof rawUrl !== 'string' || rawUrl.charCodeAt(0) !== 47) {
    return false
  }

  const qIdx = rawUrl.indexOf('?')
  const pathname = qIdx === -1 ? rawUrl : rawUrl.slice(0, qIdx)
  const strict = Boolean(app.settings['strict routing'])
  const caseSensitive = Boolean(app.settings['case sensitive routing'])

  const match = findFastRoute(state, method, pathname, strict, caseSensitive)
  if (!match || match === 'URI_ERROR') {
    return false
  }
  const { route, params } = match
  const middlewares = state.middlewares
  for (let i = 0; i < middlewares.length; i++) {
    const mw = middlewares[i]
    if (mw.order >= route.order) {
      break
    }

    if (mw.kind === 'prefix' && matchesPrefix(pathname, mw, caseSensitive)) {
      return false
    }
  }
  req.originalUrl = req.originalUrl ?? rawUrl
  req.baseUrl = ''
  req.params = params

  const handlers = route.handlers
  const errorMiddlewares = state.errorMiddlewares
  let mwIdx = 0

  let hIdx = 0
  let errMwIdx = 0
  let lastOrder = -1

  let minErrOrder = -1
  const nextErr: NextFn = (e?: unknown) => {
    if (e === undefined) {
      next()
      return
    }
    while (errMwIdx < errorMiddlewares.length) {
      const emw = errorMiddlewares[errMwIdx++]
      if (emw.order <= minErrOrder) {
        continue
      }
      if (emw.kind === 'prefix' && !matchesPrefix(pathname, emw, caseSensitive)) {
        continue
      }
      try {
        const ret: unknown = emw.fn(e, req, res, nextErr)
        if (isPromiseLike(ret)) {
          ret.then(undefined, (asyncErr: unknown) => {
            nextErr(asyncErr)
          })
        }
      } catch (syncErr) {
        nextErr(syncErr)
      }
      return
    }
    fallback(e)
  }
  const dispatchErr = (e: unknown): void => {
    if (minErrOrder < lastOrder) {
      minErrOrder = lastOrder
    }
    nextErr(e)
  }
  const next: NextFn = (err?: unknown) => {
    if (err !== undefined) {
      dispatchErr(err)
      return
    }
    while (mwIdx < middlewares.length) {
      const mw = middlewares[mwIdx++]
      if (mw.order >= route.order) {
        mwIdx = middlewares.length
        break
      }
      if (mw.kind === 'global') {
        lastOrder = mw.order
        try {
          const ret: unknown = mw.fn(req, res, next)
          if (isPromiseLike(ret)) {
            ret.then(undefined, dispatchErr)
          }
        } catch (syncErr) {
          dispatchErr(syncErr)
        }
        return
      }
    }
    if (hIdx < handlers.length) {
      lastOrder = route.order
      try {
        const ret: unknown = handlers[hIdx++](req, res, next)
        if (isPromiseLike(ret)) {
          ret.then(undefined, dispatchErr)
        }
      } catch (syncErr) {
        dispatchErr(syncErr)
      }
      return
    }
    fallback()
  }
  next()
  return true
}
