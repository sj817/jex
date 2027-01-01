import {
  ap,
  backRef,
  bl,
  buildHttpError,
  CLEAR_H,
  defAcc,
  defFn,
  delegate,
  escHtml,
  fullUrl,
  type GetMap,
  getHost,
  getProto,
  type HttpError,
  hdr,
  head,
  isBuf,
  isEmpty,
  isStream,
  type KoaContext,
  type KoaMode,
  MIME,
  makeCookies,
  matchTypes,
  nonErr,
  parseQs,
  q,
  type Rec,
  type Res,
  resolveMime,
  rq,
  rs,
  type SetMap,
  type Sock,
  statusText,
  toArr,
} from './koa-v3-http.ts'

export const reqProto: Rec = {}
defFn<Rec>(reqProto, {
  get: (r, f) => hdr(rq(r), String(f)),
  is: (r, ...t) => {
    const cl = hdr(rq(r), 'content-length')
    const has = hdr(rq(r), 'transfer-encoding') || (cl && !Number.isNaN(Number(cl)))

    return has ? matchTypes(String(r.type), t as (string | string[])[]) : null
  },
})
delegate(reqProto, 'req', 'header:headers headers* method* url* socket')
defAcc<Rec>(
  reqProto,
  {
    path: (r) => {
      const u = String(r.url || '/')
      const qi = u.indexOf('?')

      return qi < 0 ? u || '/' : u.slice(0, qi) || '/'
    },
    querystring: (r) => {
      const u = String(r.url || '/')
      const qi = u.indexOf('?')

      return qi === -1 ? '' : u.slice(qi + 1)
    },
    search: (r) => {
      const qs = r.querystring as string

      return qs ? `?${qs}` : ''
    },
    query: (r) => {
      const qs = r.querystring as string

      if (r._qStr === qs && r._qVal) {
        return r._qVal
      }

      r._qStr = qs
      r._qVal = parseQs(qs)

      return r._qVal
    },
    host: (r) => getHost(rq(r), ap(r).proxy),
    hostname: (r) => String(r.host).replace(/:\d+$|^\[|\]$/g, ''),
    protocol: (r) => getProto(rq(r), ap(r).proxy),
    secure: (r) => r.protocol === 'https',
    origin: (r) => (r._mode === 2 ? `${r.protocol}://${r.host}` : rq(r).headers.origin || null),
    href: (r) => fullUrl(r),
    URL: (r) => (r._urlObj ??= new URL(fullUrl(r, 'localhost'))),
    type: (r) => head(hdr(rq(r), 'content-type')),
    length: (r) => Number.parseInt(hdr(rq(r), 'content-length'), 10) || undefined,
  },
  {
    path: (r, v) => {
      r.url = r.querystring ? `${v}?${r.querystring}` : String(v)
    },
    querystring: (r, v) => {
      const c = String(v).replace(/^\?/, '')
      const b = head(r.url || '/', '?') || '/'
      r.url = c ? `${b}?${c}` : b
    },
    search: (r, v) => {
      r.querystring = String(v)
    },
  },
)
function setHdr(res: Res, field: string | Rec, val?: unknown): void {
  if (res.headersSent || !field) {
    return
  }

  const norm = (v: unknown) => (Array.isArray(v) ? v.map(String) : String(v))
  if (typeof field === 'string') {
    res.setHeader(field, norm(val))
  } else {
    for (const [k, v] of Object.entries(field)) {
      res.setHeader(k, norm(v))
    }
  }
  if (res.hasHeader('Transfer-Encoding')) {
    res.removeHeader('Content-Length')
  }
}

function doRedirect(r: Rec, url: string, alt?: string): void {
  const req = q(r)
  let tgt = r._mode === 2 && url === 'back' ? backRef(req, ap(r).proxy) || alt || '/' : url
  if (/^https?:\/\//i.test(tgt)) {
    tgt = new URL(tgt).toString()
  }
  rs(r).setHeader('Location', encodeURI(tgt))
  const st = rs(r).statusCode
  if (!((st >= 300 && st <= 303) || st === 305 || st === 307 || st === 308)) {
    r.status = 302
  }
  const acc = hdr(req, 'accept').toLowerCase()
  const html = acc.includes('text/html') || acc.includes('*/*') || !acc
  r.type = html ? MIME.html : MIME.text
  r.body = `Redirecting to ${html ? escHtml(tgt) : tgt}.`
}

function setResBody(r: Rec, val: unknown): void {
  const prev = r._body
  r._body = val
  const res = rs(r)
  if (val == null) {
    if (!isEmpty(res.statusCode)) {
      r.status = 204
    }

    if (val === null) {
      r._explicitNullBody = true
    }
    if (!res.headersSent) {
      for (const h of CLEAR_H) {
        res.removeHeader(h)
      }
    }
    return
  }
  if (!r._explicitStatus) {
    r.status = 200
  }

  const noType = !res.hasHeader('Content-Type')
  if (typeof val === 'string' || isBuf(val)) {
    if (noType) {
      if (typeof val === 'string') {
        r.type = /^\s*</.test(val) ? 'html' : 'text'
      } else {
        r.type = 'bin'
      }
    }
    r.length = typeof val === 'string' ? bl(val) : val.byteLength
  } else if (isStream(val)) {
    if (prev != null && prev !== val && !res.headersSent) {
      res.removeHeader('Content-Length')
    }
    if (noType) {
      r.type = 'bin'
    }
  } else {
    if (!res.headersSent) {
      res.removeHeader('Content-Length')
    }
    if (r._mode === 2 || !r.type || !/\bjson\b/i.test(String(r.type))) {
      r.type = 'json'
    }
  }
}

function bodyLen(r: Rec): number | undefined {
  const cl = rs(r).getHeader('Content-Length')
  if (cl !== undefined) {
    return Number.parseInt(String(cl), 10) || 0
  }

  const b = r._body
  if (b == null || isStream(b)) {
    return
  }
  if (typeof b === 'string') {
    return bl(b)
  }
  return isBuf(b) ? b.byteLength : bl(JSON.stringify(b))
}

const isW = (s: Res) => !s.writableEnded && !s.finished && (s.socket as Sock)?.writable !== false
const RES_NATIVE = 'socket flushHeaders() get:getHeader() has:hasHeader() headerSent:headersSent'
export const resProto: Rec = {}
defFn<Rec>(resProto, {
  remove: (r, f) => void (!rs(r).headersSent && rs(r).removeHeader(String(f))),
  is: (r, ...t) => matchTypes(String(r.type), t as (string | string[])[]),
  set: (r, f, v) => setHdr(rs(r), f as string | Rec, v),
  append: (r, f, v) => {
    const k = String(f)
    const p = rs(r).getHeader(k)
    setHdr(rs(r), k, p === undefined || p === '' ? v : [...toArr(p), ...toArr(v)])
  },
  redirect: (r, u, a) => doRedirect(r, String(u), a as string | undefined),
  back: (r, a) => doRedirect(r, backRef(q(r), ap(r).proxy) || String(a || '/')),
})
delegate(resProto, 'res', RES_NATIVE)
defAcc<Rec>(
  resProto,
  {
    header: (r) => rs(r).getHeaders(),
    headers: (r) => rs(r).getHeaders(),
    status: (r) => rs(r).statusCode,
    message: (r) => rs(r).statusMessage || statusText(rs(r).statusCode),
    body: (r) => r._body,
    length: bodyLen,
    writable: (r) => isW(rs(r)),
    type: (r) => head(rs(r).getHeader('Content-Type')),
  },
  {
    status: (r, v) => {
      const res = rs(r)
      const code = Number(v)
      if (res.headersSent) {
        return
      }
      if (!Number.isInteger(code) || code < 100 || code > 999) {
        throw new RangeError(`invalid status code: ${code}`)
      }
      r._explicitStatus = true
      res.statusCode = code
      if (
        (q(r).httpVersionMajor ?? 1) < 2 &&
        (r._customMsg || (code !== 200 && code !== 201 && code !== 204 && code !== 404))
      ) {
        res.statusMessage = statusText(code)
      }
      if (r._body != null && isEmpty(code)) {
        r.body = null
      }
    },
    message: (r, v) => {
      r._customMsg = true
      rs(r).statusMessage = String(v)
    },
    body: setResBody,
    length: (r, v) => {
      if (!rs(r).hasHeader('Transfer-Encoding')) {
        rs(r).setHeader('Content-Length', String(v))
      }
    },
    type: (r, v) => {
      const m = v ? resolveMime(String(v)) : ''
      if (m) {
        rs(r).setHeader('Content-Type', m)
      } else if (!rs(r).headersSent) {
        rs(r).removeHeader('Content-Type')
      }
    },
  },
)
function ctxOnError(this: KoaContext, err: unknown): void {
  if (err == null) {
    return
  }

  const e = err instanceof Error ? (err as HttpError) : nonErr(err)
  const sent = Boolean(this.headerSent || !this.writable)
  if (sent) {
    ;(e as unknown as Rec).headerSent = true
  }
  if (this.app.listenerCount('error') > 0) {
    this.app.emit('error', e, this)
  } else {
    this.app.onerror(e)
  }
  if (sent) {
    return
  }

  for (const h of this.res.getHeaderNames()) {
    this.res.removeHeader(h)
  }
  for (const [k, v] of Object.entries(e.headers ?? {})) {
    if (this._mode !== 3 || !/^content-(type|length)$/i.test(k)) {
      setHdr(this.res, k, v)
    }
  }
  const enoent = this._mode === 2 && (e as unknown as Rec).code === 'ENOENT'
  let code = enoent ? 404 : Number(e.status ?? e.statusCode)
  if (!Number.isInteger(code) || code < 100 || code > 999) {
    code = 500
  }

  const msg = e.expose ? e.message : statusText(code)
  this.status = e.status = code
  setHdr(this.res, { 'Content-Type': MIME.text, 'Content-Length': bl(msg) })
  this.res.end(msg)
}

const REQ_SPEC =
  'method* url* path* querystring* search* query header headers host hostname protocol secure origin href URL socket get() is()'
const RES_SPEC =
  'status* message* body* length* type* headerSent writable has() set() append() remove() flushHeaders() redirect()'
const CK_G: GetMap<KoaContext> = {
  cookies: (c) => (c._cookies ??= makeCookies(c.req, c.res)),
  state: (c) => (c._state ??= {}),
}

const CK_S: SetMap<KoaContext> = {
  cookies: (c, v) => {
    c._cookies = v
  },
  state: (c, v) => {
    c._state = v
  },
}

function makeCtxProto(includeBack: boolean): Rec {
  const p: Rec = { onerror: ctxOnError }
  defFn<KoaContext>(p, {
    throw: (c, ...a) => {
      throw buildHttpError(c._mode as KoaMode, a)
    },
    assert: (c, v, ...a) => {
      if (!v) {
        throw buildHttpError(c._mode as KoaMode, a)
      }
    },
  })
  defAcc(p, CK_G, CK_S)
  delegate(p, 'request', REQ_SPEC)
  delegate(p, 'response', includeBack ? `${RES_SPEC} back()` : RES_SPEC)
  return p
}

export const ctxProtos: Record<KoaMode, Rec> = { 2: makeCtxProto(false), 3: makeCtxProto(true) }
export function respond(ctx: KoaContext, mode: KoaMode): void {
  const res = ctx.res
  if (ctx.respond === false) {
    return
  }
  if (!ctx.writable) {
    return void (mode === 3 && res.end())
  }
  const code = ctx.status
  if (isEmpty(code)) {
    ctx.body = null
    res.end()
    return
  }
  if (ctx.method === 'HEAD') {
    if (!res.headersSent && !res.hasHeader('Content-Length') && Number.isInteger(ctx.length)) {
      const len = ctx.length
      ctx.length = len
    }

    return void res.end()
  }
  const body = ctx.body
  if (body == null) {
    if (ctx.response._explicitNullBody) {
      for (const h of ['Content-Type', 'Transfer-Encoding']) {
        res.removeHeader(h)
      }
      if (mode === 3) {
        ctx.length = 0
      }

      return void res.end()
    }
    const txt = (ctx.req.httpVersionMajor ?? 1) >= 2 ? String(code) : String(ctx.message || code)
    if (!res.headersSent) {
      setHdr(res, { 'Content-Type': MIME.text, 'Content-Length': bl(txt) })
    }
    return void res.end(txt)
  }

  if (isBuf(body) || typeof body === 'string') {
    return void res.end(body)
  }
  if (isStream(body)) {
    return void body.pipe(res)
  }
  const out = JSON.stringify(body)
  if (!res.headersSent) {
    ctx.length = bl(out)
  }
  res.end(out)
}
