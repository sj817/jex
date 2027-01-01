const CODE_STR =
  'invalid_type invalid_literal unrecognized_keys invalid_union invalid_union_discriminator invalid_enum_value invalid_value invalid_arguments invalid_return_type invalid_date invalid_string invalid_format too_small too_big not_multiple_of custom invalid_intersection_types not_finite'

export type ZodIssueCodeType = string
export const ZodIssueCode: Record<string, string> = Object.fromEntries(
  CODE_STR.split(' ').map((c) => [c, c]),
)
export type PathSegment = string | number
export const NEVER: unique symbol = Symbol('zod.NEVER')

const ABORT = Symbol('zod.ABORT')
export type P = readonly PathSegment[]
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
  if (t === 'number') {
    return Number.isNaN(d) ? 'nan' : 'number'
  }
  if (t !== 'object') {
    return t
  }
  if (d === null) {
    return 'null'
  }
  if (Array.isArray(d)) {
    return 'array'
  }
  if (d instanceof Date) {
    return 'date'
  }
  if (d instanceof Map) {
    return 'map'
  }
  return d instanceof Set ? 'set' : 'object'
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

export function boundEx(sm: boolean, inc: boolean, n: number | bigint, ex: boolean) {
  if (ex) {
    return { minimum: n, maximum: n, exact: true, inclusive: true }
  }
  if (sm) {
    return { minimum: n, inclusive: inc }
  }
  return { maximum: n, inclusive: inc }
}

export type SizeMode = 'min' | 'max' | 'exact'
export function sizeIssue(p: P, k: string, md: SizeMode, l: number, n: number, m?: MsgParam) {
  let ok = l === n
  if (md === 'min') {
    ok = l >= n
  } else if (md === 'max') {
    ok = l <= n
  }
  if (ok) {
    return null
  }
  const sm = md === 'min' || (md === 'exact' && l < n)
  let u = 'value'
  if (k === 'String') {
    u = 'character'
  } else if (k === 'Array') {
    u = 'element'
  }

  let ph = 'exactly'
  if (md === 'min') {
    ph = 'at least'
  } else if (md === 'max') {
    ph = 'at most'
  }
  const msg = extractMsg(m, `${k} must contain ${ph} ${n} ${u}(s)`)
  return makeIssue(p, sm ? 'too_small' : 'too_big', msg, boundEx(sm, true, n, md === 'exact'))
}

function insertFmt(node: FormattedError, path: P, i: number, msg: string): FormattedError {
  if (i >= path.length) {
    return { ...node, _errors: [...node._errors, msg] }
  }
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
      if (!iss.path.length) {
        formErrors = [...formErrors, v]
      } else {
        const k = String(iss.path[0])
        fieldErrors = { ...fieldErrors, [k]: [...(fieldErrors[k] ?? []), v] }
      }
    }
    return { formErrors, fieldErrors }
  }
}

export function prettifyError(error: ZodError): string {
  const fmt = (p: P) =>
    p
      .map((s, j) => {
        if (typeof s === 'number') {
          return `[${s}]`
        }
        return j ? `.${s}` : s
      })
      .join('')
  return error.issues
    .map((i) => `✖ ${i.message}${i.path.length ? `\n  → at ${fmt(i.path)}` : ''}`)
    .join('\n')
}

type RefineObj = { message?: string; path?: P; params?: Record<string, unknown> }

type RefineOpts<T> = string | RefineObj | ((val: T) => RefineObj)
type CatchIn<T> = T | ((ctx: { error: ZodError; input: unknown }) => T)
const valOf = <T>(v: T | (() => T)): T => (typeof v === 'function' ? (v as () => T)() : v)
function runRefine<T>(r: ParseRes<T>, p: P, ck: (v: T) => unknown, mo?: RefineOpts<T>) {
  if (!r.ok || ck(r.data)) {
    return r
  }

  const o = typeof mo === 'function' ? mo(r.data) : mo
  const msg = typeof o === 'string' ? o : (o?.message ?? 'Invalid input')
  const ep = o && typeof o === 'object' && o.path ? o.path : []
  const ex = o && typeof o === 'object' ? { params: o.params } : undefined
  return failOne([...p, ...ep], 'custom', msg, ex)
}

function runTx<T, U>(r: ParseRes<T>, p: P, fn: (v: T, c: RefinementCtx) => U): ParseRes<U> {
  if (!r.ok) {
    return r
  }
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
    if (err && typeof err === 'object' && 'abort' in err && err.abort === ABORT) {
      return fail([(err as unknown as { issue: ZodIssue }).issue])
    }
    throw err
  }
}

function toPromise<T>(fn: () => T): Promise<T> {
  const Pr = (globalThis as Record<string, unknown>).Promise as typeof Promise | undefined
  if (!Pr) {
    return fn() as unknown as Promise<T>
  }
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
    if (!r.ok) {
      throw new ZodError(r.issues)
    }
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
      if (r.ok && r.data !== null && typeof r.data === 'object') {
        return ok(Object.freeze(r.data) as Readonly<T>)
      }
      return r as ParseRes<Readonly<T>>
    }, 'ZodReadonly')
  }
  brand<B extends string | number | symbol = string>() {
    return this._t(this._run as ParseFn<T & { readonly __brand?: B }>, 'ZodBranded')
  }
  or<U>(other: ZodType<U>) {
    return this._t<T | U>((i, p) => {
      const r = this._parse(i, p)
      if (r.ok) {
        return r
      }
      const r2 = other._parse(i, p)
      return r2.ok ? r2 : failOne(p, 'invalid_union', 'Invalid input')
    }, 'ZodUnion')
  }
}
