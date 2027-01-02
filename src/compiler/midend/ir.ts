import type { Node, Function as OxcFunction, PropertyDefinition, StaticBlock } from 'oxc-parser'
import type { Stmt, Unit } from '../frontend/modules.ts'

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

export type FnMeta = [string, string, number, number?]
export type LazyJsonEntry = readonly [number, string]

export type NativeMeta = {
  /** Sorted fn IDs (id >= 1) with a pure raw-f64 fast path `jex_num_<id>(p0: f64, ...) f64` */
  readonly numFns: number[]
  /** Sorted fn IDs (id >= 1) with a pure raw-f64->bool fast path `jex_bool_<id>(p0: f64, ...) bool` */
  readonly boolFns: number[]
  /** Sorted sync fn IDs (id >= 1) provably unable to throw or inspect CallStack */
  readonly noThrowFns: number[]
  /** Sorted sync fn IDs (id >= 1, arity <= 6) eligible for direct register-arg calling convention */
  readonly directFns: number[]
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
  fixups: (() => void)[]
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

export function needsCell(ref: Local, noArc: boolean): boolean {
  return ref.state.captured && ref.state.written && !ref.constant && !noArc
}

export function rawSlot(ref: Local): IR {
  if (ref.slot === -1) {
    return ['receiver']
  }
  return [ref.env ? 'env' : 'local', ref.slot]
}

export const words = (s: string): Set<string> => new Set(s.split(' '))

const escapeOps = words('named closure selfClosure bindClosure')

export type PureVal = 'num' | 'bool'

const unaryNativeMath = words(
  'abs floor ceil round trunc sqrt sin cos tan log log2 log10 exp clz32 sign fround cbrt expm1 log1p asin acos atan sinh cosh tanh asinh acosh atanh',
)

const binaryNativeMath = words('pow imul atan2')

export const arithBinaryOps = words('- * / % ** & | ^ << >> >>>')

export const relBinaryOps = words('< <= > >=')

export const eqBinaryOps = words('=== !== == !=')

export const pureBoolBuiltins1 = words(
  'number_isNaN number_isFinite number_isInteger number_isSafeInteger global_isNaN global_isFinite',
)

export const pureNumBuiltins0 = words('date_now perf_now')

export const isIR = (v: unknown): v is IR => Array.isArray(v) && typeof v[0] === 'string'

export const isNativeMathArity = (name: string, n: number): boolean =>
  name === 'random'
    ? n === 0
    : name === 'min' ||
      name === 'max' ||
      name === 'hypot' ||
      (unaryNativeMath.has(name) ? n === 1 : binaryNativeMath.has(name) && n === 2)

export function loopCoreEnd(ir: IR): number {
  const last = ir[ir.length - 1]
  return ir.length >= 4 && isIR(last) && last[0] === 'loopLabels' ? ir.length - 1 : ir.length
}

function hasUnboundJump(stmt: IR): boolean {
  const op = stmt[0]
  if (op === 'stop' || op === 'next') {
    return true
  }
  if (op === 'while' || op === 'do') {
    return false
  }
  if (op === 'if') {
    return (isIR(stmt[2]) && hasUnboundJump(stmt[2])) || (isIR(stmt[3]) && hasUnboundJump(stmt[3]))
  }
  return op === 'block' && stmt.slice(1).some((c) => isIR(c) && hasUnboundJump(c))
}

function stmtDefinitelyReturns(stmt: IR): boolean {
  const op = stmt[0]
  if (op === 'return') {
    return true
  }
  if (op === 'block') {
    return seqDefinitelyReturns(stmt.slice(1).filter(isIR))
  }
  if (op !== 'if' || stmt.length !== 4 || !isIR(stmt[2]) || !isIR(stmt[3])) {
    return false
  }
  return stmtDefinitelyReturns(stmt[2]) && stmtDefinitelyReturns(stmt[3])
}

export function seqDefinitelyReturns(stmts: readonly IR[]): boolean {
  for (const s of stmts) {
    if (stmtDefinitelyReturns(s)) {
      return true
    }
    if (hasUnboundJump(s)) {
      return false
    }
  }
  return false
}

function hasProxyInIr(ir: IR): boolean {
  if (ir[0] === 'builtin' && (ir[1] === 'proxy_new' || ir[1] === 'proxy_revocable')) {
    return true
  }
  for (let i = 1; i < ir.length; i++) {
    const child = ir[i]
    if (isIR(child) && hasProxyInIr(child)) {
      return true
    }
  }
  return false
}

export function detectProxy(functions: readonly Compiled[]): boolean {
  for (const fn of functions) {
    if (fn[2].some(hasProxyInIr)) {
      return true
    }
    if (fn[3]?.some((st) => st[2].some(hasProxyInIr))) {
      return true
    }
  }
  return false
}

function walkEscaped(
  ir: IR,
  inAsync: boolean,
  escaped: Set<number>,
  badGlobals: Set<number>,
): void {
  const op = ir[0]

  if ((escapeOps.has(op) || (inAsync && op === 'call')) && typeof ir[1] === 'number') {
    escaped.add(ir[1])
  }

  if (
    inAsync &&
    (op === 'globalInit' || op === 'globalSet' || op === 'stepGlobal') &&
    typeof ir[1] === 'number'
  ) {
    badGlobals.add(ir[1])
  }

  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch)) {
      walkEscaped(ch, inAsync, escaped, badGlobals)
    }
  }
}

export function findEscapedFns(fns: readonly Compiled[]): {
  escaped: Set<number>
  badGlobals: Set<number>
} {
  const escaped = new Set<number>([0])
  const badGlobals = new Set<number>()

  for (let id = 0; id < fns.length; id++) {
    const fn = fns[id]
    const isAsync = fn.length >= 4
    if (isAsync) {
      escaped.add(id)
    }
    for (const s of fn[2]) {
      walkEscaped(s, isAsync, escaped, badGlobals)
    }
    if (fn[3]) {
      for (const st of fn[3]) {
        for (const s of st[2]) {
          walkEscaped(s, true, escaped, badGlobals)
        }
      }
    }
  }

  return { escaped, badGlobals }
}

export type SlotFacts = {
  n: number
  init: boolean[]
  hard: boolean[]
  prim: boolean[]
  sw: boolean[]
}

const baseDisq1 = words('write invoke stepCell stepField tryDispose delete')
const baseDisq3 = words('getPriv setPriv callPriv stepPriv hasPriv target')

export function collectSlotFacts(ir: IR, inSw: boolean, f: SlotFacts): void {
  const [op, s1] = ir
  const validS1 = typeof s1 === 'number' && s1 >= 0 && s1 < f.n

  if (op === 'init' && validS1) {
    f.init[s1] = true
    if (inSw) {
      f.sw[s1] = true
    }
  } else if ((op === 'each' || op === 'guard') && validS1) {
    f.hard[s1] = f.prim[s1] = true
  } else {
    let idx = 0
    if (baseDisq1.has(op)) {
      idx = 1
    } else if (op === 'in') {
      idx = 2
    } else if (baseDisq3.has(op)) {
      idx = 3
    }
    const b = idx ? ir[idx] : null
    if (isIR(b) && b[0] === 'local' && typeof b[1] === 'number' && b[1] >= 0 && b[1] < f.n) {
      f.prim[b[1]] = true
      if (op === 'tryDispose') {
        f.hard[b[1]] = true
      }
    }
  }

  for (let i = 1; i < ir.length; i++) {
    const item = ir[i]
    if (isIR(item)) {
      collectSlotFacts(item, inSw || (op === 'switch' && i >= 2), f)
    }
  }
}

export * from './ir-methods.ts'
export { findPureFns } from './ir-pure.ts'
export * from './ir-tables.ts'

const frameOps = words('rest receiver define defineOwn env selfClosure')

function hasFrameOrParamOp(ir: IR): boolean {
  const op = ir[0]
  if (frameOps.has(op) || op === 'parameter' || (op === 'target' && ir[1] === 'base')) {
    return true
  }
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch) && hasFrameOrParamOp(ch)) {
      return true
    }
  }
  return false
}

export function findDirectFns(
  fns: readonly Compiled[],
  numFns: ReadonlySet<number>,
  boolFns: ReadonlySet<number>,
): number[] {
  const res: number[] = []

  for (let id = 1; id < fns.length; id++) {
    const fn = fns[id]
    if (fn.length !== 3 || numFns.has(id) || boolFns.has(id)) {
      continue
    }
    const [arity, slots, body] = fn
    if (arity < 0 || arity > 6 || body.length < arity) {
      continue
    }
    let ok = true
    const seen = new Set<number>()
    for (let k = 0; k < arity; k++) {
      const st = body[k]
      if (
        st[0] !== 'init' ||
        st.length !== 3 ||
        typeof st[1] !== 'number' ||
        st[1] < 0 ||
        st[1] >= slots ||
        seen.has(st[1]) ||
        !isIR(st[2]) ||
        st[2][0] !== 'parameter' ||
        st[2][1] !== k
      ) {
        ok = false
        break
      }
      seen.add(st[1])
    }
    if (!ok) {
      continue
    }
    for (let i = arity; i < body.length; i++) {
      if (hasFrameOrParamOp(body[i])) {
        ok = false
        break
      }
    }
    if (ok) {
      res.push(id)
    }
  }

  return res
}
