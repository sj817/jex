// Acyclic Pure-ARC Fastify 4 & 5 core: types, routing, JSON Schema validation, body parsing,
// logger, and completely decoupled FastifyRequest & FastifyReply (zero cross-references).

import { Buffer } from 'node:buffer'
import type { IncomingMessage } from 'node:http'
import type {
  FastifyError,
  HeaderVal,
  JsonSchema,
  Rec,
  ResolvedOptions,
  RouteRecord,
  RouteSegment,
  ValidationIssue,
} from './fastify-types.ts'
import { createFastifyError, normalizeError } from './fastify-types.ts'

export * from './fastify-types.ts'

export function compileRoute(url: string, opts: ResolvedOptions): RouteSegment[] {
  let norm = url || '/'
  if (opts.ignoreTrailingSlash && norm.length > 1 && norm.endsWith('/')) {
    norm = norm.slice(0, -1)
  }
  if (!opts.caseSensitive) {
    norm = norm.toLowerCase()
  }
  if (norm === '/') {
    return []
  }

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
    if (i >= normParts.length) {
      return null
    }
    if (seg.kind === 'param') {
      params[seg.value] = decodeURIComponent(rawParts[i])
    } else if (seg.value !== normParts[i]) {
      return null
    }
  }
  return segs.length === normParts.length ? params : null
}

function matchSegmentsFast(
  segs: readonly RouteSegment[],
  pathname: string,
): Record<string, string> | null {
  const len = pathname.length
  if (segs.length === 0) {
    return len <= 1 ? {} : null
  }

  const params: Record<string, string> = {}

  let pos = pathname.charCodeAt(0) === 47 ? 1 : 0
  for (let i = 0; i < segs.length; i++) {
    const seg = segs[i]
    if (seg.kind === 'wildcard') {
      const rest = pos <= len ? pathname.slice(pos) : ''
      params['*'] = rest.indexOf('%') === -1 ? rest : decodeURIComponent(rest)
      return params
    }
    if (pos > len || (pos === len && len > 0)) {
      return null
    }
    let slash = pathname.indexOf('/', pos)
    if (slash === -1) {
      slash = len
    }
    if (seg.kind === 'param') {
      const val = pathname.slice(pos, slash)
      params[seg.value] = val.indexOf('%') === -1 ? val : decodeURIComponent(val)
    } else if (slash - pos !== seg.value.length || !pathname.startsWith(seg.value, pos)) {
      return null
    }
    pos = slash + 1
  }
  return pos === len + 1 ? params : null
}

export function matchRoute(
  routes: readonly RouteRecord[],
  method: string,
  pathname: string,
  opts: ResolvedOptions,
): { route: RouteRecord; params: Record<string, string> } | null {
  const upper = method.toUpperCase()
  const fast = opts.caseSensitive && !opts.ignoreTrailingSlash

  const p = pathname || '/'

  let rawParts: string[] | null = null

  let normParts: string[] | null = null
  let fallback: { route: RouteRecord; params: Record<string, string> } | null = null
  for (const route of routes) {
    const exact = route.method === upper
    if (!exact && !(upper === 'HEAD' && route.method === 'GET') && route.method !== '*') {
      continue
    }
    let params: Record<string, string> | null
    if (fast) {
      params = matchSegmentsFast(route.segments, p)
    } else {
      if (!rawParts) {
        const rawTrim =
          opts.ignoreTrailingSlash && p.length > 1 && p.endsWith('/') ? p.slice(0, -1) : p
        const norm = opts.caseSensitive ? rawTrim : rawTrim.toLowerCase()
        rawParts = rawTrim === '/' ? [] : rawTrim.slice(1).split('/')
        normParts = norm === '/' ? [] : norm.slice(1).split('/')
      }
      params = matchSegments(route.segments, rawParts, normParts ?? [])
    }
    if (!params) {
      continue
    }
    if (exact) {
      return { route, params }
    }
    if (!fallback) {
      fallback = { route, params }
    }
  }
  return fallback
}

function putQs(out: Record<string, HeaderVal>, k: string, v: string): void {
  const p = Object.hasOwn(out, k) ? out[k] : undefined
  if (p === undefined) {
    out[k] = v
  } else if (Array.isArray(p)) {
    out[k] = [...p, v]
  } else {
    out[k] = [p, v]
  }
}

export function parseQueryString(qs: string): Record<string, HeaderVal> {
  const out: Record<string, HeaderVal> = {}
  if (!qs) {
    return out
  }
  if (qs.indexOf('%') === -1 && qs.indexOf('+') === -1) {
    for (let s = 0, len = qs.length; s <= len; ) {
      let a = qs.indexOf('&', s)
      if (a === -1) {
        a = len
      }
      if (a > s) {
        const eq = qs.indexOf('=', s)
        if (eq === -1 || eq > a) {
          putQs(out, qs.slice(s, a), '')
        } else {
          putQs(out, qs.slice(s, eq), qs.slice(eq + 1, a))
        }
      }
      if (a === len) {
        break
      }
      s = a + 1
    }
    return out
  }
  for (const [k, v] of new URLSearchParams(qs)) {
    putQs(out, k, v)
  }
  return out
}

function coercePrimitive(val: unknown, types: readonly string[]): unknown {
  if (typeof val !== 'string') {
    return val
  }
  if (types.includes('integer') || types.includes('number')) {
    const n = Number(val)
    if (val.trim() !== '' && !Number.isNaN(n)) {
      return n
    }
  }
  if (types.includes('boolean')) {
    if (val === 'true') {
      return true
    }
    if (val === 'false') {
      return false
    }
    return val
  }
  return val
}

function matchesType(val: unknown, t: string): boolean {
  if (t === 'string' || t === 'boolean') {
    return typeof val === t
  }
  if (t === 'number') {
    return typeof val === 'number' && !Number.isNaN(val)
  }
  if (t === 'integer') {
    return typeof val === 'number' && Number.isInteger(val)
  }
  if (t === 'null') {
    return val === null
  }
  if (t === 'array') {
    return Array.isArray(val)
  }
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
    if (!Object.hasOwn(obj, key) || obj[key] === undefined) {
      pushIssue(issues, path, 'required', `must have required property '${key}'`)
    }
  }

  const props = schema.properties ?? {}
  for (const [k, ps] of Object.entries(props)) {
    if (Object.hasOwn(obj, k) && obj[k] !== undefined) {
      obj[k] = validateNode(ps, obj[k], `${path}/${k}`, coerce, issues)
    }
  }
  if (schema.additionalProperties === undefined) {
    return
  }
  for (const k of Object.keys(obj)) {
    if (Object.hasOwn(props, k)) {
      continue
    }
    if (schema.additionalProperties === false) {
      pushIssue(issues, path, 'additionalProperties', `must NOT have additional property '${k}'`)
    } else if (typeof schema.additionalProperties === 'object') {
      obj[k] = validateNode(schema.additionalProperties, obj[k], `${path}/${k}`, coerce, issues)
    }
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

  let types: string[] | null = null
  if (schema.type) {
    types = Array.isArray(schema.type) ? schema.type : [schema.type]
  }
  if (types && coerce) {
    val = coercePrimitive(val, types)
  }
  if (types && !types.some((t) => matchesType(val, t))) {
    pushIssue(issues, path, 'type', `must be ${types.join(' or ')}`)
    return val
  }
  if (schema.enum && !schema.enum.some((item) => item === val)) {
    pushIssue(issues, path, 'enum', 'must be equal to one of the allowed values')
  }
  if (typeof val === 'string') {
    if (schema.minLength !== undefined && val.length < schema.minLength) {
      pushIssue(
        issues,
        path,
        'minLength',
        `must NOT have fewer than ${schema.minLength} characters`,
      )
    }
    if (schema.maxLength !== undefined && val.length > schema.maxLength) {
      pushIssue(issues, path, 'maxLength', `must NOT have more than ${schema.maxLength} characters`)
    }
  } else if (typeof val === 'number') {
    if (schema.minimum !== undefined && val < schema.minimum) {
      pushIssue(issues, path, 'minimum', `must be >= ${schema.minimum}`)
    }
    if (schema.maximum !== undefined && val > schema.maximum) {
      pushIssue(issues, path, 'maximum', `must be <= ${schema.maximum}`)
    }
  } else if (Array.isArray(val) && schema.items) {
    for (let i = 0; i < val.length; i++) {
      val[i] = validateNode(schema.items, val[i], `${path}/${i}`, coerce, issues)
    }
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
      if (done) {
        return
      }
      done = true
      if (err) {
        reject(err)
      } else {
        resolve(chunks.length ? Buffer.concat(chunks) : Buffer.alloc(0))
      }
    }
    raw.on('data', (chunk: unknown) => {
      if (done) {
        return
      }
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), 'utf8')
      total += buf.byteLength
      if (total > bodyLimit) {
        finish(createFastifyError(413, 'Request body is too large', 'FST_ERR_CTP_BODY_TOO_LARGE'))
      } else {
        chunks.push(buf)
      }
    })
    raw.on('end', () => finish())
    raw.on('error', (err: unknown) => finish(normalizeError(err)))
  })
}

export function parseBody(buf: Buffer, contentType: string): unknown {
  if (!buf.byteLength) {
    return undefined
  }
  const mime = contentType.split(';', 1)[0].trim().toLowerCase()
  if (mime === 'application/json' || mime.endsWith('+json')) {
    try {
      return JSON.parse(buf.toString('utf8'))
    } catch {
      throw createFastifyError(400, 'Body is not valid JSON', 'FST_ERR_CTP_INVALID_JSON_BODY')
    }
  }
  if (mime.startsWith('text/')) {
    return buf.toString('utf8')
  }
  if (mime === 'application/x-www-form-urlencoded') {
    return parseQueryString(buf.toString('utf8'))
  }
  return buf
}

export * from './fastify-http.ts'
