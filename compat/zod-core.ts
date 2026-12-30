const CODE_STR =
  'invalid_type invalid_literal unrecognized_keys invalid_union invalid_union_discriminator invalid_enum_value invalid_value invalid_arguments invalid_return_type invalid_date invalid_string invalid_format too_small too_big not_multiple_of custom invalid_intersection_types not_finite'
export type ZodIssueCodeType = string
export const ZodIssueCode: Record<string, string> = Object.fromEntries(
  CODE_STR.split(' ').map((c) => [c, c]),
)
export type PathSegment = string | number
export const NEVER: unique symbol = Symbol('zod.NEVER')
const ABORT = Symbol('zod.ABORT')
type P = readonly PathSegment[]
export interface ZodIssue {
  code: string
  path: PathSegment[]
  message: string
  expected?: unknown
  received?: unknown
  minimum?: number | bigint
  maximum?: number | bigint
  inclusive?: boolean
  exact?: boolean
  options?: readonly unknown[]
  keys?: readonly string[]
  validation?: string
  multipleOf?: number
  params?: Record<string, unknown>
}
export type SafeParseSuccess<T> = { success: true; data: T }
export type SafeParseError = { success: false; error: ZodError }
export type SafeParseReturnType<T> = SafeParseSuccess<T> | SafeParseError
export type ParseRes<T = unknown> = { ok: true; data: T } | { ok: false; issues: ZodIssue[] }
export type ParseFn<T = unknown> = (input: unknown, path: P) => ParseRes<T>
export type MsgParam = string | { message?: string; error?: string } | undefined
export type CheckFn<T> = (val: T, path: P) => ZodIssue | null
export type RefinementIssueInput = Partial<Omit<ZodIssue, 'path'>> & { path?: P }
export type RefinementCtx = { readonly path: P; addIssue(i: RefinementIssueInput): void }
export type FormattedError = { _errors: string[]; [key: string]: unknown }
export type FlattenedError<U = string> = { formErrors: U[]; fieldErrors: Record<string, U[]> }

export function getParsedType(d: unknown): string {
  const t = typeof d
  if (t === 'number') return Number.isNaN(d) ? 'nan' : 'number'
  if (t !== 'object') return t
  if (d === null) return 'null'
  if (Array.isArray(d)) return 'array'
  return d instanceof Date ? 'date' : d instanceof Map ? 'map' : d instanceof Set ? 'set' : 'object'
}
export const ok = <T>(data: T): ParseRes<T> => ({ ok: true, data })
export const fail = (issues: ZodIssue[]): ParseRes<never> => ({ ok: false, issues })
export const makeIssue = (p: P, code: string, msg: string, ex?: Partial<ZodIssue>): ZodIssue => ({
  ...(ex ?? {}),
  code,
  path: [...p],
  message: msg,
})
export const failOne = (p: P, code: string, msg: string, ex?: Partial<ZodIssue>) =>
  fail([makeIssue(p, code, msg, ex)])
export const typeFail = (p: P, expected: string, v: unknown) => {
  const received = getParsedType(v)
  return failOne(p, 'invalid_type', `Expected ${expected}, received ${received}`, {
    expected,
    received,
  })
}
export const extractMsg = (m: MsgParam, fb: string) =>
  typeof m === 'string' ? m : ((m && (m.message ?? m.error)) ?? fb)

export const boundEx = (sm: boolean, inc: boolean, n: number | bigint, ex: boolean) =>
  ex
    ? { minimum: n, maximum: n, exact: true, inclusive: true }
    : sm
      ? { minimum: n, inclusive: inc }
      : { maximum: n, inclusive: inc }

export type SizeMode = 'min' | 'max' | 'exact'
export function sizeIssue(p: P, k: string, md: SizeMode, l: number, n: number, m?: MsgParam) {
  if (md === 'min' ? l >= n : md === 'max' ? l <= n : l === n) return null
  const sm = md === 'min' || (md === 'exact' && l < n)
  const u = k === 'String' ? 'character' : k === 'Array' ? 'element' : 'value'
  const ph = md === 'min' ? 'at least' : md === 'max' ? 'at most' : 'exactly'
  const msg = extractMsg(m, `${k} must contain ${ph} ${n} ${u}(s)`)
  return makeIssue(p, sm ? 'too_small' : 'too_big', msg, boundEx(sm, true, n, md === 'exact'))
}

function insertFmt(node: FormattedError, path: P, i: number, msg: string): FormattedError {
  if (i >= path.length) return { ...node, _errors: [...node._errors, msg] }
  const k = String(path[i])
  const prev = node[k] as FormattedError | undefined
  return {
    ...node,
    [k]: insertFmt(prev && '_errors' in prev ? prev : { _errors: [] }, path, i + 1, msg),
  }
}
export class ZodError extends Error {
  readonly issues: ZodIssue[]
  constructor(issues: ZodIssue[]) {
    super(JSON.stringify(issues, null, 2))
    this.name = 'ZodError'
    this.issues = issues
  }
  get errors() {
    return this.issues
  }
  get isEmpty() {
    return !this.issues.length
  }
  format() {
    return this.issues.reduce<FormattedError>((a, i) => insertFmt(a, i.path, 0, i.message), {
      _errors: [],
    })
  }
  flatten<U = string>(mapper?: (issue: ZodIssue) => U): FlattenedError<U> {
    const fn = mapper ?? ((iss: ZodIssue) => iss.message as unknown as U)
    let formErrors: U[] = []
    let fieldErrors: Record<string, U[]> = {}
    for (const iss of this.issues) {
      const v = fn(iss)
      if (!iss.path.length) formErrors = [...formErrors, v]
      else {
        const k = String(iss.path[0])
        fieldErrors = { ...fieldErrors, [k]: [...(fieldErrors[k] ?? []), v] }
      }
    }
    return { formErrors, fieldErrors }
  }
}
export function prettifyError(error: ZodError): string {
  const fmt = (p: P) =>
    p.map((s, j) => (typeof s === 'number' ? `[${s}]` : j ? `.${s}` : s)).join('')
  return error.issues
    .map((i) => `✖ ${i.message}${i.path.length ? `\n  → at ${fmt(i.path)}` : ''}`)
    .join('\n')
}

type RefineObj = { message?: string; path?: P; params?: Record<string, unknown> }
type RefineOpts<T> = string | RefineObj | ((val: T) => RefineObj)
type CatchIn<T> = T | ((ctx: { error: ZodError; input: unknown }) => T)
const valOf = <T>(v: T | (() => T)): T => (typeof v === 'function' ? (v as () => T)() : v)
function runRefine<T>(r: ParseRes<T>, p: P, ck: (v: T) => unknown, mo?: RefineOpts<T>) {
  if (!r.ok || ck(r.data)) return r
  const o = typeof mo === 'function' ? mo(r.data) : mo
  const msg = typeof o === 'string' ? o : (o?.message ?? 'Invalid input')
  const ep = o && typeof o === 'object' && o.path ? o.path : []
  const ex = o && typeof o === 'object' ? { params: o.params } : undefined
  return failOne([...p, ...ep], 'custom', msg, ex)
}
function runTx<T, U>(r: ParseRes<T>, p: P, fn: (v: T, c: RefinementCtx) => U): ParseRes<U> {
  if (!r.ok) return r
  const addIssue = (raw: RefinementIssueInput) => {
    const { path: rp, ...rest } = raw
    const iss = makeIssue(
      rp ? [...p, ...rp] : p,
      raw.code ?? 'custom',
      raw.message ?? 'Invalid input',
      rest,
    )
    throw { abort: ABORT, issue: iss }
  }
  try {
    const next = fn(r.data, { path: [...p], addIssue })
    return (next as unknown) === NEVER ? failOne(p, 'custom', 'Invalid input') : ok(next)
  } catch (err) {
    if (err && typeof err === 'object' && 'abort' in err && err.abort === ABORT)
      return fail([(err as unknown as { issue: ZodIssue }).issue])
    throw err
  }
}
function toPromise<T>(fn: () => T): Promise<T> {
  const Pr = (globalThis as Record<string, unknown>).Promise as typeof Promise | undefined
  if (!Pr) return fn() as unknown as Promise<T>
  try {
    return Pr.resolve(fn())
  } catch (err) {
    return Pr.reject(err)
  }
}

export class ZodType<T = unknown> {
  readonly _run: ParseFn<T>
  readonly _typeName: string
  readonly description: string | undefined
  readonly _inner: ZodType<unknown> | undefined
  constructor(run: ParseFn<T>, tn = 'ZodType', desc?: string, inner?: ZodType<unknown>) {
    this._run = run
    this._typeName = tn
    this.description = desc
    this._inner = inner
  }
  get _isOptional() {
    return this._typeName === 'ZodOptional' || this._typeName === 'ZodNullish'
  }
  _t<U>(run: ParseFn<U>, tn = 'ZodType', inner?: ZodType<unknown>) {
    return new ZodType(run, tn, this.description, inner)
  }
  _opt<U>(pred: (i: unknown) => boolean, tn: string) {
    return this._t<U>(
      (i, p) => (pred(i) ? ok(i as U) : (this._parse(i, p) as ParseRes<U>)),
      tn,
      this,
    )
  }
  _parse(i: unknown, p: P) {
    return this._run(i, p)
  }
  parse(i: unknown): T {
    const r = this._parse(i, [])
    if (!r.ok) throw new ZodError(r.issues)
    return r.data
  }
  safeParse(i: unknown): SafeParseReturnType<T> {
    const r = this._parse(i, [])
    return r.ok
      ? { success: true, data: r.data }
      : { success: false, error: new ZodError(r.issues) }
  }
  parseAsync(i: unknown) {
    return toPromise(() => this.parse(i))
  }
  safeParseAsync(i: unknown) {
    return toPromise(() => this.safeParse(i))
  }
  optional() {
    return this._opt<T | undefined>((i) => i === undefined, 'ZodOptional')
  }
  nullable() {
    return this._opt<T | null>((i) => i === null, 'ZodNullable')
  }
  nullish() {
    return this._opt<T | null | undefined>((i) => i == null, 'ZodNullish')
  }
  default(v: T | (() => T)) {
    return this._t((i, p) => (i === undefined ? ok(valOf(v)) : this._parse(i, p)), 'ZodDefault')
  }
  prefault(v: unknown | (() => unknown)) {
    return this._t((i, p) => this._parse(i === undefined ? valOf(v) : i, p), 'ZodPrefault')
  }
  catch(v: CatchIn<T>) {
    const g =
      typeof v === 'function' ? (v as (c: { error: ZodError; input: unknown }) => T) : () => v
    return this._t((i, p) => {
      const r = this._parse(i, p)
      return r.ok ? r : ok(g({ error: new ZodError(r.issues), input: i }))
    }, 'ZodCatch')
  }
  refine(ck: (val: T) => unknown, mo?: RefineOpts<T>) {
    return this._t((i, p) => runRefine(this._parse(i, p), p, ck, mo), 'ZodEffects')
  }
  superRefine(ck: (val: T, ctx: RefinementCtx) => void) {
    return this._t(
      (i, p) =>
        runTx(this._parse(i, p), p, (v, c) => {
          ck(v, c)
          return v
        }),
      'ZodEffects',
    )
  }
  transform<U>(fn: (val: T, ctx: RefinementCtx) => U) {
    return this._t((i, p) => runTx(this._parse(i, p), p, fn), 'ZodEffects')
  }
  pipe<U>(next: ZodType<U>) {
    return this._t((i, p) => {
      const r = this._parse(i, p)
      return r.ok ? next._parse(r.data, p) : r
    }, 'ZodPipeline')
  }
  describe(desc: string) {
    return new ZodType(this._run, this._typeName, desc, this._inner)
  }
  readonly() {
    return this._t<Readonly<T>>((i, p) => {
      const r = this._parse(i, p)
      if (r.ok && r.data !== null && typeof r.data === 'object')
        return ok(Object.freeze(r.data) as Readonly<T>)
      return r as ParseRes<Readonly<T>>
    }, 'ZodReadonly')
  }
  brand<B extends string | number | symbol = string>() {
    return this._t(this._run as ParseFn<T & { readonly __brand?: B }>, 'ZodBranded')
  }
  or<U>(other: ZodType<U>) {
    return this._t<T | U>((i, p) => {
      const r = this._parse(i, p)
      if (r.ok) return r
      const r2 = other._parse(i, p)
      return r2.ok ? r2 : failOne(p, 'invalid_union', 'Invalid input')
    }, 'ZodUnion')
  }
}

const EMAIL_RE =
  /^(?!\.)(?!.*\.\.)([a-zA-Z0-9_'+\-.]*)[a-zA-Z0-9_+-]@([a-zA-Z0-9][a-zA-Z0-9-]*\.)+[a-zA-Z]{2,}$/
const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/
const IPV4_RE = /^(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$/
const IPV6_RE =
  /^(([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,7}:|::([0-9a-fA-F]{1,4}:){0,6}[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|::)$/
type DtOpts = string | { message?: string; offset?: boolean; local?: boolean; precision?: number }
type IpOpts = string | { message?: string; version?: 'v4' | 'v6' }
type IncOpts = string | { message?: string; position?: number }
type StrStep = (v: string, p: P) => ParseRes<string>
const isDt = (v: string, o?: DtOpts) => {
  const c = typeof o === 'object' ? o : undefined
  const f = c?.precision !== undefined ? `\\.\\d{${c.precision}}` : '(?:\\.\\d+)?'
  const tz = c?.local ? '(?:Z|[+-]\\d{2}:\\d{2})?' : c?.offset ? '(?:Z|[+-]\\d{2}:\\d{2})' : 'Z'
  return new RegExp(`^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}${f}${tz}$`).test(v)
}
const isIp = (v: string, o?: IpOpts) => {
  const ver = typeof o === 'object' ? o.version : undefined
  return ver === 'v4'
    ? IPV4_RE.test(v)
    : ver === 'v6'
      ? IPV6_RE.test(v)
      : IPV4_RE.test(v) || IPV6_RE.test(v)
}
const isMult = (v: number, s: number) => {
  if (!s) return false
  const sc =
    10 ** Math.max(String(v).split('.')[1]?.length ?? 0, String(s).split('.')[1]?.length ?? 0)
  return Math.round(v * sc) % Math.round(s * sc) === 0
}
export const runChecks = <T>(v: T, p: P, cks: readonly CheckFn<T>[]): ParseRes<T> => {
  const issues = cks.map((ck) => ck(v, p)).filter((x): x is ZodIssue => x !== null)
  return issues.length ? fail(issues) : ok(v)
}
function cmp<V extends number | bigint>(
  kind: string,
  op: '>=' | '>' | '<=' | '<',
  n: V,
  m?: MsgParam,
): CheckFn<V> {
  const [sm, inc] = [op === '>=' || op === '>', op === '>=' || op === '<=']
  const msg = extractMsg(
    m,
    `${kind} must be ${sm ? 'greater' : 'less'} than${inc ? ' or equal to' : ''} ${n}`,
  )
  return (v, p) =>
    (op === '>=' ? v >= n : op === '>' ? v > n : op === '<=' ? v <= n : v < n)
      ? null
      : makeIssue(p, sm ? 'too_small' : 'too_big', msg, boundEx(sm, inc, n, false))
}
const must = (w: string, s: string) => `Invalid input: must ${w} "${s}"`

function runStr(i: unknown, p: P, checks: readonly StrStep[], coerce: boolean): ParseRes<string> {
  const val = coerce ? String(i) : i
  if (typeof val !== 'string') return typeFail(p, 'string', val)
  let [cur, issues]: [string, ZodIssue[]] = [val, []]
  for (const step of checks) {
    const r = step(cur, p)
    if (r.ok) cur = r.data
    else issues = [...issues, ...r.issues]
  }
  return issues.length ? fail(issues) : ok(cur)
}
export class ZodString extends ZodType<string> {
  readonly checks: readonly StrStep[]
  readonly coerce: boolean
  constructor(checks: readonly StrStep[] = [], coerce = false, desc?: string) {
    super((i, p) => runStr(i, p, checks, coerce), 'ZodString', desc)
    this.checks = checks
    this.coerce = coerce
  }
  _s(fn: StrStep) {
    return new ZodString([...this.checks, fn], this.coerce, this.description)
  }
  _f(pred: (v: string) => boolean, val: string, fb: string, m?: MsgParam) {
    const msg = extractMsg(m, fb)
    return this._s((v, p) =>
      pred(v) ? ok(v) : failOne(p, 'invalid_string', msg, { validation: val }),
    )
  }
  _l(md: 'min' | 'max' | 'exact', n: number, m?: MsgParam) {
    return this._s((v, p) => {
      const i = sizeIssue(p, 'String', md, v.length, n, m)
      return i ? fail([i]) : ok(v)
    })
  }
  min(n: number, m?: MsgParam) {
    return this._l('min', n, m)
  }
  max(n: number, m?: MsgParam) {
    return this._l('max', n, m)
  }
  length(n: number, m?: MsgParam) {
    return this._l('exact', n, m)
  }
  nonempty(m?: MsgParam) {
    return this.min(1, m)
  }
  email(m?: MsgParam) {
    return this._f((v) => EMAIL_RE.test(v), 'email', 'Invalid email', m)
  }
  url(m?: MsgParam) {
    return this._f((v) => URL.canParse(v), 'url', 'Invalid url', m)
  }
  uuid(m?: MsgParam) {
    return this._f((v) => UUID_RE.test(v), 'uuid', 'Invalid uuid', m)
  }
  regex(re: RegExp, m?: MsgParam) {
    return this._f((v) => re.test(v), 'regex', 'Invalid', m)
  }
  includes(s: string, o?: IncOpts) {
    const pos = typeof o === 'object' ? o.position : undefined
    const fn = (v: string) => (pos === undefined ? v.includes(s) : v.includes(s, pos))
    return this._f(fn, 'includes', must('include', s), o)
  }
  startsWith(s: string, m?: MsgParam) {
    return this._f((v) => v.startsWith(s), 'startsWith', must('start with', s), m)
  }
  endsWith(s: string, m?: MsgParam) {
    return this._f((v) => v.endsWith(s), 'endsWith', must('end with', s), m)
  }
  trim() {
    return this._s((v) => ok(v.trim()))
  }
  toLowerCase() {
    return this._s((v) => ok(v.toLowerCase()))
  }
  toUpperCase() {
    return this._s((v) => ok(v.toUpperCase()))
  }
  datetime(o?: DtOpts) {
    return this._f((v) => isDt(v, o), 'datetime', 'Invalid datetime', o)
  }
  ip(o?: IpOpts) {
    return this._f((v) => isIp(v, o), 'ip', 'Invalid ip', o)
  }
}

class ZodOrdered<V extends number | bigint, Self> extends ZodType<V> {
  readonly checks: readonly CheckFn<V>[]
  readonly _kind: string
  readonly _mk: (c: readonly CheckFn<V>[]) => Self
  constructor(
    run: ParseFn<V>,
    kind: string,
    checks: readonly CheckFn<V>[],
    mk: (c: readonly CheckFn<V>[]) => Self,
  ) {
    super(run, `Zod${kind}`)
    this.checks = checks
    this._kind = kind
    this._mk = mk
  }
  _a(fn: CheckFn<V>) {
    return this._mk([...this.checks, fn])
  }
  _chk(pred: (v: V) => boolean, code: string, fb: string, m?: MsgParam, ex?: Partial<ZodIssue>) {
    const msg = extractMsg(m, fb)
    return this._a((v, p) => (pred(v) ? null : makeIssue(p, code, msg, ex)))
  }
  gte(n: V, m?: MsgParam) {
    return this._a(cmp(this._kind, '>=', n, m))
  }
  min(n: V, m?: MsgParam) {
    return this.gte(n, m)
  }
  gt(n: V, m?: MsgParam) {
    return this._a(cmp(this._kind, '>', n, m))
  }
  lte(n: V, m?: MsgParam) {
    return this._a(cmp(this._kind, '<=', n, m))
  }
  max(n: V, m?: MsgParam) {
    return this.lte(n, m)
  }
  lt(n: V, m?: MsgParam) {
    return this._a(cmp(this._kind, '<', n, m))
  }
  positive(m?: MsgParam) {
    return this.gt((this._kind === 'BigInt' ? 0n : 0) as V, m)
  }
  nonnegative(m?: MsgParam) {
    return this.gte((this._kind === 'BigInt' ? 0n : 0) as V, m)
  }
  negative(m?: MsgParam) {
    return this.lt((this._kind === 'BigInt' ? 0n : 0) as V, m)
  }
  nonpositive(m?: MsgParam) {
    return this.lte((this._kind === 'BigInt' ? 0n : 0) as V, m)
  }
}

export class ZodNumber extends ZodOrdered<number, ZodNumber> {
  readonly coerce: boolean
  constructor(checks: readonly CheckFn<number>[] = [], coerce = false) {
    const run: ParseFn<number> = (i, p) => {
      const v = coerce ? Number(i) : i
      return typeof v === 'number' && !Number.isNaN(v)
        ? runChecks(v, p, checks)
        : typeFail(p, 'number', v)
    }
    super(run, 'Number', checks, (c) => new ZodNumber(c, coerce))
    this.coerce = coerce
  }
  int(m?: MsgParam) {
    const ex = { expected: 'integer', received: 'float' }
    const fn = (v: number) => Number.isInteger(v)
    return this._chk(fn, 'invalid_type', 'Expected integer, received float', m, ex)
  }
  finite(m?: MsgParam) {
    return this._chk((v) => Number.isFinite(v), 'not_finite', 'Number must be finite', m)
  }
  safe(m?: MsgParam) {
    return this.gte(Number.MIN_SAFE_INTEGER, m).lte(Number.MAX_SAFE_INTEGER, m)
  }
  multipleOf(s: number, m?: MsgParam) {
    const fb = `Number must be a multiple of ${s}`
    return this._chk((v) => isMult(v, s), 'not_multiple_of', fb, m, { multipleOf: s })
  }
  step(s: number, m?: MsgParam) {
    return this.multipleOf(s, m)
  }
}

function tryBigInt(i: unknown): unknown {
  try {
    return BigInt(i as string | number | bigint | boolean)
  } catch {
    return undefined
  }
}
export class ZodBigInt extends ZodOrdered<bigint, ZodBigInt> {
  readonly coerce: boolean
  constructor(checks: readonly CheckFn<bigint>[] = [], coerce = false) {
    const run: ParseFn<bigint> = (i, p) => {
      const v = coerce ? tryBigInt(i) : i
      return typeof v === 'bigint' ? runChecks(v, p, checks) : typeFail(p, 'bigint', i)
    }
    super(run, 'BigInt', checks, (c) => new ZodBigInt(c, coerce))
    this.coerce = coerce
  }
}

export class ZodPrimitive<T> extends ZodType<T> {
  constructor(exp: string, pred: (v: unknown) => boolean, tn = `Zod${exp}`) {
    super((i, p) => (pred(i) ? ok(i as T) : typeFail(p, exp, i)), tn)
  }
}
export {
  ZodPrimitive as ZodAny,
  ZodPrimitive as ZodNaN,
  ZodPrimitive as ZodNever,
  ZodPrimitive as ZodNull,
  ZodPrimitive as ZodSymbol,
  ZodPrimitive as ZodUndefined,
  ZodPrimitive as ZodUnknown,
  ZodPrimitive as ZodVoid,
}
