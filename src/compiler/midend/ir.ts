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
export type FnMeta = [string, string, number]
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
  if (ref.slot === -1) return ['receiver']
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
const quickNumOps = words('num special parameter stepLocal math neg pos ~ +')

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
  if (op === 'stop' || op === 'next') return true
  if (op === 'while' || op === 'do') return false
  if (op === 'if')
    return (isIR(stmt[2]) && hasUnboundJump(stmt[2])) || (isIR(stmt[3]) && hasUnboundJump(stmt[3]))
  return op === 'block' && stmt.slice(1).some((c) => isIR(c) && hasUnboundJump(c))
}

function stmtDefinitelyReturns(stmt: IR): boolean {
  const op = stmt[0]
  if (op === 'return') return true
  if (op === 'block') return seqDefinitelyReturns(stmt.slice(1).filter(isIR))
  if (op !== 'if' || stmt.length !== 4 || !isIR(stmt[2]) || !isIR(stmt[3])) return false
  return stmtDefinitelyReturns(stmt[2]) && stmtDefinitelyReturns(stmt[3])
}

export function seqDefinitelyReturns(stmts: readonly IR[]): boolean {
  for (const s of stmts) {
    if (stmtDefinitelyReturns(s)) return true
    if (hasUnboundJump(s)) return false
  }
  return false
}

function hasProxyInIr(ir: IR): boolean {
  if (ir[0] === 'builtin' && (ir[1] === 'proxy_new' || ir[1] === 'proxy_revocable')) return true
  for (let i = 1; i < ir.length; i++) {
    const child = ir[i]
    if (isIR(child) && hasProxyInIr(child)) return true
  }
  return false
}

export function detectProxy(functions: readonly Compiled[]): boolean {
  for (const fn of functions) {
    if (fn[2].some(hasProxyInIr)) return true
    if (fn[3]?.some((st) => st[2].some(hasProxyInIr))) return true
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
  if ((escapeOps.has(op) || (inAsync && op === 'call')) && typeof ir[1] === 'number')
    escaped.add(ir[1])
  if (
    inAsync &&
    (op === 'globalInit' || op === 'globalSet' || op === 'stepGlobal') &&
    typeof ir[1] === 'number'
  )
    badGlobals.add(ir[1])
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch)) walkEscaped(ch, inAsync, escaped, badGlobals)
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
    if (isAsync) escaped.add(id)
    for (const s of fn[2]) walkEscaped(s, isAsync, escaped, badGlobals)
    if (fn[3])
      for (const st of fn[3]) for (const s of st[2]) walkEscaped(s, true, escaped, badGlobals)
  }
  return { escaped, badGlobals }
}

function seedExprKind(
  n: unknown,
  rets: ReadonlyMap<number, PureVal>,
  locs: ReadonlyMap<number, PureVal>,
): PureVal | null {
  if (!isIR(n)) return null
  const [op, a, b, c] = n
  if (quickNumOps.has(op) || arithBinaryOps.has(op)) return 'num'
  if (op === 'bool' || op === '!' || relBinaryOps.has(op) || eqBinaryOps.has(op)) return 'bool'
  if (op === 'local') return typeof a === 'number' ? (locs.get(a) ?? null) : null
  if ((op === '?:' || op === 'lazy') && n.length === 4)
    return seedExprKind(b, rets, locs) ?? seedExprKind(c, rets, locs)
  if (op === 'call') return typeof a === 'number' ? (rets.get(a) ?? null) : null
  if (op !== 'builtin' || typeof a !== 'string') return null
  if (pureBoolBuiltins1.has(a) || a === 'global_Boolean') return 'bool'
  return pureNumBuiltins0.has(a) || a === 'global_Number' ? 'num' : null
}

function seedFnRetKind(body: readonly IR[], rets: Map<number, PureVal>): PureVal | null {
  const locs = new Map<number, PureVal>()
  let found: PureVal | null = null
  const visit = (s: IR): void => {
    if ((s[0] === 'init' || s[0] === 'set') && typeof s[1] === 'number') {
      const k = seedExprKind(s[2], rets, locs)
      if (k) locs.set(s[1], k)
    } else if (s[0] === 'return') found ??= seedExprKind(s[1], rets, locs)
    else {
      for (let i = 1; i < s.length; i++) {
        const ch = s[i]
        if (isIR(ch)) visit(ch)
      }
    }
  }
  for (const s of body) visit(s)
  return found
}

type PureFnCtx = {
  arity: number
  slots: number
  ret: PureVal
  fns: readonly Compiled[]
  numFns: ReadonlySet<number>
  boolFns: ReadonlySet<number>
  init: Set<number>
  types: Map<number, PureVal>
}

const inferPureArg = (node: unknown, ctx: PureFnCtx): PureVal | null =>
  isIR(node) ? inferPureFnExpr(node, ctx) : null

function inferPureBuiltin(ir: IR, ctx: PureFnCtx): PureVal | null {
  const name = ir[1]
  const n = ir.length - 2
  if (typeof name !== 'string') return null
  if (pureBoolBuiltins1.has(name))
    return n === 1 && inferPureArg(ir[2], ctx) !== null ? 'bool' : null
  if (pureNumBuiltins0.has(name)) return n === 0 ? 'num' : null
  if (name !== 'global_Boolean' && name !== 'global_Number') return null
  const ok = n === 0 || (n === 1 && inferPureArg(ir[2], ctx) !== null)
  return ok ? (name === 'global_Boolean' ? 'bool' : 'num') : null
}

function inferPureCallOrMath(ir: IR, ctx: PureFnCtx): PureVal | null {
  let ret: PureVal | null = 'num'
  if (ir[0] === 'math') {
    if (typeof ir[1] !== 'string' || !isNativeMathArity(ir[1], ir.length - 2)) return null
  } else {
    const c = ir[1]
    if (typeof c !== 'number') return null
    ret = ctx.numFns.has(c) ? 'num' : ctx.boolFns.has(c) ? 'bool' : null
    if (ret === null || ir.length - 2 !== ctx.fns[c][0]) return null
  }
  for (let i = 2; i < ir.length; i++) if (inferPureArg(ir[i], ctx) !== 'num') return null
  return ret
}

function inferPureFnExpr(ir: IR, ctx: PureFnCtx): PureVal | null {
  const op = ir[0]
  if (op === 'num' || op === 'special') return 'num'
  if (op === 'bool') return 'bool'
  if (op === 'parameter')
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < ctx.arity ? 'num' : null
  if (op === 'local' || op === 'stepLocal') {
    if (typeof ir[1] !== 'number' || !ctx.init.has(ir[1])) return null
    const st = ctx.types.get(ir[1]) ?? null
    if (op === 'local') return ir.length === 2 ? st : null
    const okStep = ir.length === 4 && typeof ir[2] === 'boolean' && typeof ir[3] === 'boolean'
    return okStep && st === 'num' ? 'num' : null
  }
  if (op === 'neg' || op === 'pos' || op === '~')
    return ir.length === 2 && inferPureArg(ir[1], ctx) === 'num' ? 'num' : null
  if (op === '!') return ir.length === 2 && inferPureArg(ir[1], ctx) !== null ? 'bool' : null
  if (op === '+' || arithBinaryOps.has(op) || relBinaryOps.has(op)) {
    if (ir.length !== 3 || inferPureArg(ir[1], ctx) !== 'num' || inferPureArg(ir[2], ctx) !== 'num')
      return null
    return relBinaryOps.has(op) ? 'bool' : 'num'
  }
  if (eqBinaryOps.has(op)) {
    const lt = ir.length === 3 ? inferPureArg(ir[1], ctx) : null
    return lt !== null && lt === inferPureArg(ir[2], ctx) ? 'bool' : null
  }
  if (
    (op === 'lazy' && (ir[1] === '&&' || ir[1] === '||' || ir[1] === '??')) ||
    (op === '?:' && inferPureArg(ir[1], ctx) !== null)
  ) {
    const lt = ir.length === 4 ? inferPureArg(ir[2], ctx) : null
    return lt !== null && lt === inferPureArg(ir[3], ctx) ? lt : null
  }
  if (op === 'builtin') return inferPureBuiltin(ir, ctx)
  return op === 'math' || op === 'call' ? inferPureCallOrMath(ir, ctx) : null
}

function checkPureFnScoped(items: readonly unknown[], ctx: PureFnCtx): boolean {
  const added: number[] = []
  try {
    return items.every((item) => isIR(item) && checkPureFnStmt(item, ctx, added))
  } finally {
    for (const s of added) ctx.init.delete(s)
  }
}

function checkPureFnStmt(stmt: IR, ctx: PureFnCtx, added: number[]): boolean {
  const op = stmt[0]
  if (op === 'block') return checkPureFnScoped(stmt.slice(1), ctx)
  if (op === 'init') {
    const slot = stmt[1]
    if (stmt.length !== 3 || typeof slot !== 'number' || slot < 0 || slot >= ctx.slots) return false
    const vt = inferPureArg(stmt[2], ctx)
    const prev = ctx.types.get(slot)
    if (ctx.init.has(slot) || vt === null || (prev !== undefined && prev !== vt)) return false
    ctx.types.set(slot, vt)
    ctx.init.add(slot)
    added.push(slot)
    return true
  }
  if (op === 'set')
    return (
      stmt.length === 3 &&
      typeof stmt[1] === 'number' &&
      ctx.init.has(stmt[1]) &&
      inferPureArg(stmt[2], ctx) === ctx.types.get(stmt[1])
    )
  if (op === 'if' || op === 'while' || op === 'do') {
    const end = op === 'if' ? stmt.length : loopCoreEnd(stmt)
    if (end < 3 || end > 4 || inferPureArg(stmt[1], ctx) === null) return false
    return checkPureFnScoped([stmt[2]], ctx) && (end === 3 || checkPureFnScoped([stmt[3]], ctx))
  }
  if (op === 'stop' || op === 'next') return stmt.length === 1 || stmt[1] === 0
  if (op === 'return') return stmt.length === 2 && inferPureArg(stmt[1], ctx) === ctx.ret
  return op === 'discard' && stmt.length === 2 && inferPureArg(stmt[1], ctx) !== null
}

export function findPureFns(fns: readonly Compiled[]) {
  const eligible: number[] = []
  for (let id = 1; id < fns.length; id++) {
    const fn = fns[id]
    if (fn.length === 3 && fn[0] >= 0 && fn[0] <= 8 && seqDefinitelyReturns(fn[2]))
      eligible.push(id)
  }
  const retKinds = new Map<number, PureVal>()
  for (let progressed = true; progressed; ) {
    progressed = false
    for (const id of eligible) {
      if (retKinds.has(id)) continue
      const k = seedFnRetKind(fns[id][2], retKinds)
      if (k) {
        retKinds.set(id, k)
        progressed = true
      }
    }
  }
  const numFns = new Set<number>()
  const boolFns = new Set<number>()
  for (const [id, k] of retKinds) (k === 'num' ? numFns : boolFns).add(id)
  const pureSlots = new Map<number, Map<number, PureVal>>()
  for (let changed = true; changed; ) {
    changed = false
    for (const id of [...numFns, ...boolFns]) {
      const [arity, slots, body] = fns[id]
      const ret: PureVal = numFns.has(id) ? 'num' : 'bool'
      const types = new Map<number, PureVal>()
      const ctx: PureFnCtx = { arity, slots, ret, fns, numFns, boolFns, init: new Set(), types }
      if (!checkPureFnScoped(body, ctx)) {
        numFns.delete(id)
        boolFns.delete(id)
        pureSlots.delete(id)
        changed = true
      } else pureSlots.set(id, types)
    }
  }
  return { numFns, boolFns, pureSlots }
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
    if (inSw) f.sw[s1] = true
  } else if ((op === 'each' || op === 'guard') && validS1) {
    f.hard[s1] = f.prim[s1] = true
  } else {
    const idx = baseDisq1.has(op) ? 1 : op === 'in' ? 2 : baseDisq3.has(op) ? 3 : 0
    const b = idx ? ir[idx] : null
    if (isIR(b) && b[0] === 'local' && typeof b[1] === 'number' && b[1] >= 0 && b[1] < f.n) {
      f.prim[b[1]] = true
      if (op === 'tryDispose') f.hard[b[1]] = true
    }
  }
  for (let i = 1; i < ir.length; i++) {
    const item = ir[i]
    if (isIR(item)) collectSlotFacts(item, inSw || (op === 'switch' && i >= 2), f)
  }
}

export * from './ir-methods.ts'
export * from './ir-tables.ts'

const frameOps = words('rest receiver define defineOwn env selfClosure')

function hasFrameOrParamOp(ir: IR): boolean {
  const op = ir[0]
  if (frameOps.has(op) || op === 'parameter' || (op === 'target' && ir[1] === 'base')) return true
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch) && hasFrameOrParamOp(ch)) return true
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
    if (fn.length !== 3 || numFns.has(id) || boolFns.has(id)) continue
    const [arity, slots, body] = fn
    if (arity < 0 || arity > 6 || body.length < arity) continue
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
    if (!ok) continue
    for (let i = arity; i < body.length; i++) {
      if (hasFrameOrParamOp(body[i])) {
        ok = false
        break
      }
    }
    if (ok) res.push(id)
  }
  return res
}
