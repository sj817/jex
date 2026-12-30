import type { Node, Function as OxcFunction, PropertyDefinition, StaticBlock } from 'oxc-parser'
import type { Stmt, Unit } from './modules.ts'

export type IR = [string, ...(number | boolean | string | IR)[]]
export type BindingState = { captured: boolean; written: boolean }
export type Local = {
  pending?: false
  slot: number
  constant: boolean
  env?: boolean
  state: BindingState
}
export type Slot = { pending: true } | Local
export type AsyncState = [number, number, IR[]]
export type GenKind = 'async' | 'gen' | 'async_gen'
export type Compiled =
  | [number, number, IR[]]
  | [number, number, IR[], AsyncState[]]
  | [number, number, IR[], AsyncState[], 'gen' | 'async_gen']
export type Field = PropertyDefinition
export type PrivateInfo = {
  slot: number
  isStatic: boolean
  kind: 'field' | 'method' | 'accessor'
  mangled: string
}
export type PrivateScope = {
  slot: number
  members: Map<string, PrivateInfo>
  parent?: PrivateScope
}
export type ComputedMember = {
  kind: 'method' | 'get' | 'set'
  isStatic: boolean
  key: Node
  id: number
  arity: number
}
export type ClassScope = {
  slot: number
  derived: boolean
  kind: 'ctor' | 'method' | 'fields' | 'static_block'
  fields?: Field[]
  staticItems?: (Field | StaticBlock)[]
  computedMembers?: ComputedMember[]
  privates?: PrivateScope
}
export type SelfFn = { name: string; id: number; arity: number }
export type CompileOptions = {
  top?: boolean
  outer?: (name: string) => Slot | undefined
  captures?: IR[]
  sharedCaptured?: Map<string, Local>
  home?: ClassScope
  privates?: PrivateScope
  classSelfs?: Map<string, number>
  selfFn?: SelfFn
  selfFns?: Map<string, SelfFn>
  hasThis?: boolean
  hasArguments?: boolean
  noReturn?: boolean
  isAsync?: boolean
  isGenerator?: boolean
}
export type FnMeta = [string, string, number]
export type LazyJsonEntry = readonly [number, string]
export type NativeMeta = {
  /** Sorted fn IDs (id >= 1) with a pure raw-f64 fast path `jex_num_<id>(p0: f64, ...) f64` */
  readonly numFns: number[]
  /** Sorted fn IDs (id >= 1) with a pure raw-f64->bool fast path `jex_bool_<id>(p0: f64, ...) bool` */
  readonly boolFns: number[]
  /** Per-function (len === functions.length): sorted local slots always holding f64 */
  readonly numSlots: number[][]
  /** Per-function (len === functions.length): sorted local slots always holding bool (emitted as `var b_<s>: bool`) */
  readonly boolSlots: number[][]
  /** Per-function (len === functions.length): sorted local slots holding other non-heap primitives (vars[s] without ARC drop) */
  readonly primSlots: number[][]
  /** Per-function (len === functions.length): sorted local slots always holding exact i32 */
  readonly i32Slots: number[][]
  /** Per-function (len === functions.length): sorted local slots always holding exact u32 */
  readonly u32Slots: number[][]
  /** Per-function (len === functions.length): sorted local slots holding 32-bit ints read only by bitwise ops */
  readonly bit32Slots: number[][]
  /** Per-function (len === functions.length): sorted local slots in vars[s] provably holding .str */
  readonly strSlots: number[][]
  /** Per-function (len === functions.length): sorted local slots in vars[s] provably holding plain .array */
  readonly arrSlots: number[][]
  /** Per-function (len === functions.length): sorted local slots that are non-escaping dense numeric arrays */
  readonly numArrSlots: number[][]
}
export type CompilerState = {
  noArc: boolean
  control: boolean
  exceptions: boolean
  hasAccessors: boolean
  globals: number
  classMethods: Set<string>
  objectMethods: Set<string>
  hasDynamicMethods: boolean
  builtinWrappers: Map<string, number>
  all: Compiled[]
  fnMeta: FnMeta[]
  nextId: number
  compile: (
    unit: Unit,
    params: OxcFunction['params'],
    body: Stmt[] | Node,
    options?: CompileOptions,
  ) => Compiled
}

export function runtimeParams(params: OxcFunction['params']): OxcFunction['params'] {
  return params[0]?.type === 'Identifier' && params[0].name === 'this' ? params.slice(1) : params
}

export function callbackArity(params: OxcFunction['params']): number {
  const real = runtimeParams(params)
  return real.at(-1)?.type === 'RestElement' ? 64 : real.length
}

export function rawSlot(ref: Local): IR {
  if (ref.slot === -1) return ['receiver']
  return [ref.env ? 'env' : 'local', ref.slot]
}

export * from './ir-methods.ts'
export * from './ir-tables.ts'
