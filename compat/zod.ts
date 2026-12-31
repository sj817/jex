import * as C from './zod-core.ts'

export * from './zod-core.ts'

import {
  ZodArray,
  ZodBoolean,
  ZodDate,
  ZodEnum,
  type ZodInfer,
  ZodLiteral,
  ZodNativeEnum,
  ZodObject,
  type ZodRawShape,
  ZodSet,
  ZodTuple,
} from './zod-collections.ts'

export {
  type InferShape,
  ZodArray,
  ZodBoolean,
  ZodDate,
  ZodEnum,
  type ZodInfer,
  ZodLiteral,
  ZodNativeEnum,
  ZodObject,
  type ZodRawShape,
  ZodSet,
  ZodTuple,
} from './zod-collections.ts'

type Z = C.ZodType<unknown>
type P = readonly C.PathSegment[]
type Prim = string | number | bigint | boolean | null | undefined

type Rec<V extends Z> = Record<string, ZodInfer<V>>
type DUOpts = readonly ZodObject[]
type Inter<L extends Z, R extends Z> = ZodInfer<L> & ZodInfer<R>

function parsePairs<K, V>(pairs: [unknown, unknown][], ks: Z, vs: Z, p: P, isMap: boolean) {
  let [issues, out]: [C.ZodIssue[], [K, V][]] = [[], []]
  for (let i = 0; i < pairs.length; i++) {
    const [k, v] = pairs[i]
    const kr = ks._parse(k, isMap ? [...p, i, 'key'] : [...p, String(k)])
    const vr = vs._parse(v, isMap ? [...p, i, 'value'] : [...p, String(k)])
    if (kr.ok && vr.ok) {
      out = [...out, [kr.data as K, vr.data as V]]
    } else {
      issues = [...issues, ...(kr.ok ? [] : kr.issues), ...(vr.ok ? [] : vr.issues)]
    }
  }
  return issues.length ? C.fail(issues) : C.ok(out)
}

export class ZodRecord<K extends C.ZodType<string>, V extends Z> extends C.ZodType<Rec<V>> {
  readonly keySchema: K
  readonly valueSchema: V
  constructor(ks: K, vs: V) {
    super((i, p) => {
      if (C.getParsedType(i) !== 'object') {
        return C.typeFail(p, 'object', i)
      }
      const pairs = Object.entries(i as Record<string, unknown>)
      const r = parsePairs<string, ZodInfer<V>>(pairs, ks, vs, p, false)
      return r.ok ? C.ok(Object.fromEntries(r.data)) : r
    }, 'ZodRecord')
    this.keySchema = ks
    this.valueSchema = vs
  }
}

export class ZodMap<K extends Z, V extends Z> extends C.ZodType<Map<ZodInfer<K>, ZodInfer<V>>> {
  readonly keySchema: K
  readonly valueSchema: V
  constructor(ks: K, vs: V) {
    super((i, p) => {
      if (!(i instanceof Map)) {
        return C.typeFail(p, 'map', i)
      }
      const r = parsePairs<ZodInfer<K>, ZodInfer<V>>(Array.from(i.entries()), ks, vs, p, true)
      return r.ok ? C.ok(new Map(r.data)) : r
    }, 'ZodMap')
    this.keySchema = ks
    this.valueSchema = vs
  }
}

export class ZodUnion<T extends readonly Z[]> extends C.ZodType<ZodInfer<T[number]>> {
  readonly options: T
  constructor(options: T) {
    super((i, p) => {
      for (const opt of options) {
        const r = opt._parse(i, p)
        if (r.ok) {
          return r as C.ParseRes<ZodInfer<T[number]>>
        }
      }
      return C.failOne(p, 'invalid_union', 'Invalid input')
    }, 'ZodUnion')
    this.options = options
  }
}

export class ZodDiscriminatedUnion<D extends string, T extends DUOpts> extends C.ZodType<
  ZodInfer<T[number]>
> {
  readonly discriminator: D
  readonly options: T
  constructor(disc: D, options: T) {
    super((i, p) => {
      if (C.getParsedType(i) !== 'object') {
        return C.typeFail(p, 'object', i)
      }
      const dv = (i as Record<string, unknown>)[disc]
      for (const o of options) {
        if (o.shape[disc]?._parse(dv, [...p, disc]).ok) {
          return o._parse(i, p) as C.ParseRes<ZodInfer<T[number]>>
        }
      }
      const getLit = (o: ZodObject) =>
        o.shape[disc] instanceof ZodLiteral ? o.shape[disc].value : undefined
      const opts = options.map(getLit)
      const msg = `Invalid discriminator value. Expected ${opts.map((v) => JSON.stringify(v)).join(' | ')}`
      return C.failOne([...p, disc], 'invalid_union_discriminator', msg, { options: opts })
    }, 'ZodDiscriminatedUnion')
    this.discriminator = disc
    this.options = options
  }
}

function mergeVals(a: unknown, b: unknown): { valid: boolean; data: unknown } {
  if (a === b) {
    return { valid: true, data: a }
  }
  const ta = C.getParsedType(a)
  if (ta !== C.getParsedType(b)) {
    return { valid: false, data: undefined }
  }
  if (ta === 'object') {
    const [ra, rb] = [a as Record<string, unknown>, b as Record<string, unknown>]
    let out: [string, unknown][] = Object.entries(ra).filter(([k]) => !Object.hasOwn(rb, k))
    for (const [k, v] of Object.entries(rb)) {
      const m = Object.hasOwn(ra, k) ? mergeVals(ra[k], v) : { valid: true, data: v }
      if (!m.valid) {
        return m
      }
      out = [...out, [k, m.data]]
    }
    return { valid: true, data: Object.fromEntries(out) }
  }
  if (ta === 'array') {
    const [aa, ab] = [a as unknown[], b as unknown[]]
    if (aa.length !== ab.length) {
      return { valid: false, data: undefined }
    }
    const ms = aa.map((x, i) => mergeVals(x, ab[i]))
    const okAll = ms.every((m) => m.valid)
    return { valid: okAll, data: okAll ? ms.map((m) => m.data) : undefined }
  }
  const same = ta === 'date' && (a as Date).getTime() === (b as Date).getTime()
  return { valid: same, data: same ? a : undefined }
}

export class ZodIntersection<L extends Z, R extends Z> extends C.ZodType<Inter<L, R>> {
  readonly left: L
  readonly right: R
  constructor(left: L, right: R) {
    super((i, p) => {
      const [r1, r2] = [left._parse(i, p), right._parse(i, p)]
      if (!r1.ok || !r2.ok) {
        return C.fail([...(r1.ok ? [] : r1.issues), ...(r2.ok ? [] : r2.issues)])
      }
      const m = mergeVals(r1.data, r2.data)
      const msg = 'Intersection results could not be merged'
      return m.valid ? C.ok(m.data as Inter<L, R>) : C.failOne(p, 'invalid_intersection_types', msg)
    }, 'ZodIntersection')
    this.left = left
    this.right = right
  }
}

export class ZodLazy<T extends Z> extends C.ZodType<ZodInfer<T>> {
  readonly getter: () => T
  constructor(getter: () => T) {
    super((i, p) => getter()._parse(i, p) as C.ParseRes<ZodInfer<T>>, 'ZodLazy')
    this.getter = getter
  }
}

const prim = <T>(exp: string, pred: (v: unknown) => boolean) => new C.ZodPrimitive<T>(exp, pred)
export const string = () => new C.ZodString()

export const number = () => new C.ZodNumber()
export const boolean = () => new ZodBoolean()
export const bigint = () => new C.ZodBigInt()
export const date = () => new ZodDate()
export const symbol = () => prim<symbol>('symbol', (v) => typeof v === 'symbol')
const zNull = () => prim<null>('null', (v) => v === null)
const zUndefined = () => prim<undefined>('undefined', (v) => v === undefined)
const zVoid = () => prim<undefined>('void', (v) => v === undefined)
export const any = () => prim<unknown>('any', () => true)
export const unknown = () => prim<unknown>('unknown', () => true)
export const never = () => prim<never>('never', () => false)

export const nan = () => prim<number>('nan', (v) => typeof v === 'number' && Number.isNaN(v))
export const literal = <T extends Prim>(v: T | readonly T[]) => new ZodLiteral(v)
const zEnum = <T extends readonly [string, ...string[]]>(v: T | Record<string, string>) =>
  new ZodEnum(Array.isArray(v) ? (v as T) : (Object.values(v) as unknown as T))
export const nativeEnum = <T extends Record<string, string | number>>(o: T) => new ZodNativeEnum(o)
export const array = <T extends Z>(e: T) => new ZodArray(e)
export const tuple = <Items extends readonly Z[]>(i: Items) => new ZodTuple(i)
export const object = <S extends ZodRawShape>(s: S) => new ZodObject(s)
export const strictObject = <S extends ZodRawShape>(s: S) => new ZodObject(s, 'strict')
export const looseObject = <S extends ZodRawShape>(s: S) => new ZodObject(s, 'passthrough')
export const record = (a: Z, b?: Z): ZodRecord<C.ZodType<string>, Z> =>
  b ? new ZodRecord(a as C.ZodType<string>, b) : new ZodRecord(new C.ZodString(), a)
export const map = <K extends Z, V extends Z>(k: K, v: V) => new ZodMap(k, v)

export const set = <V extends Z>(v: V) => new ZodSet(v)
export const union = <T extends readonly Z[]>(o: T) => new ZodUnion(o)
export const discriminatedUnion = <D extends string, T extends readonly ZodObject[]>(d: D, o: T) =>
  new ZodDiscriminatedUnion(d, o)
export const intersection = <L extends Z, R extends Z>(l: L, r: R) => new ZodIntersection(l, r)
export const lazy = <T extends Z>(g: () => T) => new ZodLazy(g)
export const email = (m?: C.MsgParam) => new C.ZodString().email(m)
export const url = (m?: C.MsgParam) => new C.ZodString().url(m)
export const uuid = (m?: C.MsgParam) => new C.ZodString().uuid(m)
export const int = (m?: C.MsgParam) => new C.ZodNumber().int(m)
type DtOpt = string | { message?: string; offset?: boolean; local?: boolean; precision?: number }
export const iso = { datetime: (o?: DtOpt) => new C.ZodString().datetime(o) }
export const coerce = {
  string: () => new C.ZodString([], true),
  number: () => new C.ZodNumber([], true),
  boolean: () => new ZodBoolean(true),
  bigint: () => new C.ZodBigInt([], true),
  date: () => new ZodDate([], true),
}

export const z = Object.assign({}, C, {
  string,
  number,
  boolean,
  bigint,
  date,
  symbol,
  null: zNull,
  undefined: zUndefined,
  void: zVoid,
  any,
  unknown,
  never,
  nan,
  literal,
  enum: zEnum,
  nativeEnum,
  array,
  tuple,
  object,
  strictObject,
  looseObject,
  record,
  map,
  set,
  union,
  discriminatedUnion,
  intersection,
  lazy,
  email,
  url,
  uuid,
  int,
  iso,
  coerce,
  ZodBoolean,
  ZodDate,
  ZodLiteral,
  ZodEnum,
  ZodNativeEnum,
  ZodArray,
  ZodTuple,
  ZodObject,
  ZodRecord,
  ZodMap,
  ZodSet,
  ZodUnion,
  ZodDiscriminatedUnion,
  ZodIntersection,
  ZodLazy,
})

export type { ZodInfer as infer }
export { zEnum as enum, zNull as null, zUndefined as undefined, zVoid as void }
export default z
