import {
  boundEx,
  type CheckFn,
  extractMsg,
  fail,
  failOne,
  type MsgParam,
  makeIssue,
  ok,
  type P,
  type ParseFn,
  type ParseRes,
  sizeIssue,
  typeFail,
  type ZodIssue,
  ZodType,
} from './zod-base.ts'

export * from './zod-base.ts'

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

  let tz = 'Z'
  if (c?.local) {
    tz = '(?:Z|[+-]\\d{2}:\\d{2})?'
  } else if (c?.offset) {
    tz = '(?:Z|[+-]\\d{2}:\\d{2})'
  }
  return new RegExp(`^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}${f}${tz}$`).test(v)
}

const isIp = (v: string, o?: IpOpts) => {
  const ver = typeof o === 'object' ? o.version : undefined
  if (ver === 'v4') {
    return IPV4_RE.test(v)
  }
  if (ver === 'v6') {
    return IPV6_RE.test(v)
  }
  return IPV4_RE.test(v) || IPV6_RE.test(v)
}

const isMult = (v: number, s: number) => {
  if (!s) {
    return false
  }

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
    (() => {
      if (op === '>=') {
        return v >= n
      }
      if (op === '>') {
        return v > n
      }
      if (op === '<=') {
        return v <= n
      }
      return v < n
    })()
      ? null
      : makeIssue(p, sm ? 'too_small' : 'too_big', msg, boundEx(sm, inc, n, false))
}

const must = (w: string, s: string) => `Invalid input: must ${w} "${s}"`

function runStr(i: unknown, p: P, checks: readonly StrStep[], coerce: boolean): ParseRes<string> {
  const val = coerce ? String(i) : i
  if (typeof val !== 'string') {
    return typeFail(p, 'string', val)
  }

  let [cur, issues]: [string, ZodIssue[]] = [val, []]
  for (const step of checks) {
    const r = step(cur, p)
    if (r.ok) {
      cur = r.data
    } else {
      issues = [...issues, ...r.issues]
    }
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
