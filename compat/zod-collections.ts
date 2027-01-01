import * as C from './zod-core.ts'

export * from './zod-core.ts'

type Z = C.ZodType<unknown>

type P = readonly C.PathSegment[]

type Prim = string | number | bigint | boolean | null | undefined
export type ZodInfer<T extends Z> = T extends C.ZodType<infer U> ? U : never

export type ZodRawShape = Record<string, Z>
export type InferShape<S extends ZodRawShape> = { [K in keyof S]: ZodInfer<S[K]> }

type UnknownKeysMode = 'strip' | 'strict' | 'passthrough'
type SizeCheck = (len: number, path: P) => C.ZodIssue | null

type Mask = Record<string, true | undefined>

export class ZodBoolean extends C.ZodType<boolean> {
  constructor(coerce = false) {
    super((i, p) => {
      const v = coerce ? Boolean(i) : i
      return typeof v === 'boolean' ? C.ok(v) : C.typeFail(p, 'boolean', v)
    }, 'ZodBoolean')
  }
}

export class ZodDate extends C.ZodType<Date> {
  readonly checks: readonly C.CheckFn<Date>[]
  readonly coerce: boolean
  constructor(checks: readonly C.CheckFn<Date>[] = [], coerce = false) {
    super((i, p) => {
      const v = coerce ? new Date(i as string | number | Date) : i
      if (!(v instanceof Date)) {
        return C.typeFail(p, 'date', v)
      }
      return Number.isNaN(v.getTime())
        ? C.failOne(p, 'invalid_date', 'Invalid date')
        : C.runChecks(v, p, checks)
    }, 'ZodDate')
    this.checks = checks
    this.coerce = coerce
  }
  _b(min: boolean, d: Date, m?: C.MsgParam) {
    const [t, dir] = [d.getTime(), min ? 'greater' : 'smaller']
    const msg = C.extractMsg(m, `Date must be ${dir} than or equal to ${d.toISOString()}`)
    const ex = C.boundEx(min, true, t, false)
    const ck: C.CheckFn<Date> = (v, p) =>
      (min ? v.getTime() >= t : v.getTime() <= t)
        ? null
        : C.makeIssue(p, min ? 'too_small' : 'too_big', msg, ex)
    return new ZodDate([...this.checks, ck], this.coerce)
  }
  min(d: Date, m?: C.MsgParam) {
    return this._b(true, d, m)
  }
  max(d: Date, m?: C.MsgParam) {
    return this._b(false, d, m)
  }
}

export class ZodLiteral<T extends Prim> extends C.ZodType<T> {
  readonly value: T
  readonly values: readonly T[]
  constructor(value: T | readonly T[]) {
    const vals: readonly T[] = Array.isArray(value) ? (value as readonly T[]) : [value as T]
    const exp = vals.length === 1 ? vals[0] : vals
    const msg = `Invalid literal value, expected ${JSON.stringify(exp)}`
    const run: C.ParseFn<T> = (i, p) =>
      vals.includes(i as T)
        ? C.ok(i as T)
        : C.failOne(p, 'invalid_literal', msg, { expected: exp, received: i })
    super(run, 'ZodLiteral')
    this.value = vals[0]
    this.values = vals
  }
}

function enumParse<T>(vals: readonly unknown[], exp: string, strOnly: boolean): C.ParseFn<T> {
  const set = new Set<unknown>(vals)
  return (i, p) => {
    if ((!strOnly || typeof i === 'string') && set.has(i)) {
      return C.ok(i as T)
    }
    const msg = `Invalid enum value. Expected ${exp}, received ${JSON.stringify(i)}`
    return C.failOne(p, 'invalid_enum_value', msg, { options: [...vals], received: i })
  }
}

export class ZodEnum<T extends readonly [string, ...string[]]> extends C.ZodType<T[number]> {
  readonly options: T
  readonly enum: Record<string, string>
  readonly Values: Record<string, string>
  constructor(values: T) {
    const map = Object.fromEntries(values.map((v) => [v, v]))
    super(enumParse<T[number]>(values, values.map((v) => `'${v}'`).join(' | '), true), 'ZodEnum')
    this.options = values
    this.enum = map
    this.Values = map
  }
  extract<U extends readonly [string, ...string[]]>(subset: U) {
    return new ZodEnum(subset)
  }
  exclude(omitted: readonly string[]) {
    const drop = new Set(omitted)
    return new ZodEnum(this.options.filter((v) => !drop.has(v)) as [string, ...string[]])
  }
}

export class ZodNativeEnum<T extends Record<string, string | number>> extends C.ZodType<
  T[keyof T]
> {
  readonly enum: T
  constructor(enumObj: T) {
    const valid = Object.keys(enumObj)
      .filter((k) => typeof enumObj[String(enumObj[k])] !== 'number')
      .map((k) => enumObj[k])
    const exp = valid.map((v) => JSON.stringify(v)).join(' | ')
    super(enumParse<T[keyof T]>(valid, exp, false), 'ZodNativeEnum')
    this.enum = enumObj
  }
}

function parseList<T>(items: readonly unknown[], el: Z, checks: readonly SizeCheck[], path: P) {
  let issues = checks.map((ck) => ck(items.length, path)).filter((x): x is C.ZodIssue => x !== null)
  let out: T[] = []
  for (let i = 0; i < items.length; i++) {
    const r = el._parse(items[i], [...path, i])
    if (r.ok) {
      out = [...out, r.data as T]
    } else {
      issues = [...issues, ...r.issues]
    }
  }
  return issues.length ? C.fail(issues) : C.ok(out)
}

class ZodSized<T, Self> extends C.ZodType<T> {
  readonly checks: readonly SizeCheck[]
  readonly _kind: string
  readonly _mk: (c: readonly SizeCheck[]) => Self
  constructor(
    run: C.ParseFn<T>,
    kind: string,
    checks: readonly SizeCheck[],
    mk: (c: readonly SizeCheck[]) => Self,
    desc?: string,
  ) {
    super(run, `Zod${kind}`, desc)
    this.checks = checks
    this._kind = kind
    this._mk = mk
  }
  _c(md: 'min' | 'max' | 'exact', n: number, m?: C.MsgParam) {
    return this._mk([...this.checks, (l, p) => C.sizeIssue(p, this._kind, md, l, n, m)])
  }
  min(n: number, m?: C.MsgParam) {
    return this._c('min', n, m)
  }
  max(n: number, m?: C.MsgParam) {
    return this._c('max', n, m)
  }
  nonempty(m?: C.MsgParam) {
    return this.min(1, m)
  }
}

export class ZodArray<T extends Z> extends ZodSized<ZodInfer<T>[], ZodArray<T>> {
  readonly element: T
  constructor(element: T, checks: readonly SizeCheck[] = [], desc?: string) {
    const run: C.ParseFn<ZodInfer<T>[]> = (i, p) =>
      Array.isArray(i) ? parseList<ZodInfer<T>>(i, element, checks, p) : C.typeFail(p, 'array', i)
    super(run, 'Array', checks, (c) => new ZodArray(element, c, desc), desc)
    this.element = element
  }
  length(n: number, m?: C.MsgParam) {
    return this._c('exact', n, m)
  }
}

export class ZodSet<V extends Z> extends ZodSized<Set<ZodInfer<V>>, ZodSet<V>> {
  readonly valueSchema: V
  constructor(vs: V, checks: readonly SizeCheck[] = []) {
    const run: C.ParseFn<Set<ZodInfer<V>>> = (i, p) => {
      if (!(i instanceof Set)) {
        return C.typeFail(p, 'set', i)
      }
      const r = parseList<ZodInfer<V>>(Array.from(i.values()), vs, checks, p)
      return r.ok ? C.ok(new Set(r.data)) : r
    }
    super(run, 'Set', checks, (c) => new ZodSet(vs, c))
    this.valueSchema = vs
  }
  size(n: number, m?: C.MsgParam) {
    return this._c('exact', n, m)
  }
}

export class ZodTuple<Items extends readonly Z[]> extends C.ZodType<unknown[]> {
  readonly items: Items
  readonly _rest: Z | undefined
  constructor(items: Items, restSchema?: Z, desc?: string) {
    const run: C.ParseFn<unknown[]> = (input, path) => {
      if (!Array.isArray(input)) {
        return C.typeFail(path, 'array', input)
      }
      const b =
        C.sizeIssue(path, 'Array', 'min', input.length, items.length) ??
        (!restSchema ? C.sizeIssue(path, 'Array', 'max', input.length, items.length) : null)
      if (b) {
        return C.fail([b])
      }
      let [issues, out]: [C.ZodIssue[], unknown[]] = [[], []]
      for (let i = 0; i < input.length; i++) {
        const sc = i < items.length ? items[i] : restSchema
        if (!sc) {
          continue
        }
        const r = sc._parse(input[i], [...path, i])
        if (r.ok) {
          out = [...out, r.data]
        } else {
          issues = [...issues, ...r.issues]
        }
      }
      return issues.length ? C.fail(issues) : C.ok(out)
    }
    super(run, 'ZodTuple', desc)
    this.items = items
    this._rest = restSchema
  }
  rest(schema: Z) {
    return new ZodTuple(this.items, schema, this.description)
  }
}

function parseObj(
  shape: ZodRawShape,
  mode: UnknownKeysMode,
  ca: Z | undefined,
  sm: string | undefined,
  input: unknown,
  path: P,
) {
  if (C.getParsedType(input) !== 'object') {
    return C.typeFail(path, 'object', input)
  }

  const rec = input as Record<string, unknown>
  let [issues, entries]: [C.ZodIssue[], [string, unknown][]] = [[], []]
  for (const [k, sc] of Object.entries(shape)) {
    const r = sc._parse(rec[k], [...path, k])
    if (!r.ok) {
      issues = [...issues, ...r.issues]
    } else if (Object.hasOwn(rec, k) || r.data !== undefined) {
      entries = [...entries, [k, r.data]]
    }
  }

  const extra = Object.keys(rec).filter((k) => !Object.hasOwn(shape, k))
  if (extra.length && ca) {
    for (const k of extra) {
      const r = ca._parse(rec[k], [...path, k])
      if (r.ok) {
        entries = [...entries, [k, r.data]]
      } else {
        issues = [...issues, ...r.issues]
      }
    }
  } else if (extra.length && mode === 'strict') {
    const msg = sm ?? `Unrecognized key(s) in object: ${extra.map((k) => `'${k}'`).join(', ')}`
    issues = [...issues, C.makeIssue(path, 'unrecognized_keys', msg, { keys: extra })]
  } else if (extra.length && mode === 'passthrough') {
    entries = [...entries, ...extra.map((k): [string, unknown] => [k, rec[k]])]
  }
  return issues.length ? C.fail(issues) : C.ok(Object.fromEntries(entries))
}

const optShape = (s: ZodRawShape, m: Mask | undefined, opt: boolean): ZodRawShape =>
  Object.fromEntries(
    Object.entries(s).map(([k, f]): [string, Z] => {
      let next = f
      if (!m || m[k]) {
        if (opt) {
          next = f.optional()
        } else if (f._isOptional && f._inner) {
          next = f._inner
        }
      }
      return [k, next]
    }),
  )
const filterShape = (s: ZodRawShape, m: Mask, keep: boolean): ZodRawShape =>
  Object.fromEntries(Object.entries(s).filter(([k]) => Boolean(m[k]) === keep))

export class ZodObject<S extends ZodRawShape = ZodRawShape> extends C.ZodType<InferShape<S>> {
  readonly shape: S
  readonly unknownKeys: UnknownKeysMode
  readonly _catchall: Z | undefined
  readonly _strictMsg: string | undefined
  constructor(shape: S, mode: UnknownKeysMode = 'strip', ca?: Z, sm?: string, desc?: string) {
    const run: C.ParseFn<InferShape<S>> = (i, p) =>
      parseObj(shape, mode, ca, sm, i, p) as C.ParseRes<InferShape<S>>
    super(run, 'ZodObject', desc)
    this.shape = shape
    this.unknownKeys = mode
    this._catchall = ca
    this._strictMsg = sm
  }
  _w<N extends ZodRawShape>(s: N) {
    return new ZodObject(s, this.unknownKeys, this._catchall, this._strictMsg)
  }
  _m(md: UnknownKeysMode, ca?: Z, sm?: string) {
    return new ZodObject(this.shape, md, ca, sm, this.description)
  }
  keyof() {
    return new ZodEnum(Object.keys(this.shape) as [string, ...string[]])
  }
  extend<A extends ZodRawShape>(aug: A) {
    return this._w({ ...this.shape, ...aug })
  }
  merge<O extends ZodRawShape>(o: ZodObject<O>) {
    return new ZodObject({ ...this.shape, ...o.shape }, o.unknownKeys, o._catchall, o._strictMsg)
  }
  pick(m: Mask) {
    return this._w(filterShape(this.shape, m, true))
  }
  omit(m: Mask) {
    return this._w(filterShape(this.shape, m, false))
  }
  partial(m?: Mask) {
    return this._w(optShape(this.shape, m, true))
  }
  required(m?: Mask) {
    return this._w(optShape(this.shape, m, false))
  }
  strict(m?: C.MsgParam) {
    const sm = m ? C.extractMsg(m, 'Unrecognized key(s) in object') : undefined
    return this._m('strict', undefined, sm)
  }
  passthrough() {
    return this._m('passthrough')
  }
  strip() {
    return this._m('strip')
  }
  catchall(s: Z) {
    return this._m(this.unknownKeys, s, this._strictMsg)
  }
  setKey(k: string, s: Z) {
    return this._w({ ...this.shape, [k]: s })
  }
}
