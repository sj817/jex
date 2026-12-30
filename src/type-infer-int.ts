import type { Compiled, IR } from './ir.ts'

export type PureVal = 'num' | 'bool'
type BitKind = 'unseen' | 'u31' | 'i32' | 'u32' | 'bit32' | 'bad'

export type IntSlotResult = { i32: number[]; u32: number[]; bit32: number[] }

type BitCtx = {
  readonly isPureFn: boolean
  readonly numSlots: ReadonlySet<number>
  readonly strSlots: ReadonlySet<number>
  readonly arrSlots: ReadonlySet<number>
  readonly numFns: ReadonlySet<number>
  readonly functions: readonly Compiled[]
  readonly types: BitKind[]
  changed: boolean
}

export const words = (s: string): Set<string> => new Set(s.split(' '))
const escapeOps = words('named closure selfClosure bindClosure')
const unaryNativeMath = words(
  'abs floor ceil round trunc sqrt sin cos tan log log2 log10 exp clz32 sign fround cbrt expm1 log1p asin acos atan sinh cosh tanh asinh acosh atanh',
)
const binaryNativeMath = words('pow imul atan2')
const bitI32Ops = words('& | ^ << >>')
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

export function seedFnRetKind(body: readonly IR[], rets: Map<number, PureVal>): PureVal | null {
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

function joinBit(a: BitKind, b: BitKind): BitKind {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  if (a === 'bad' || b === 'bad') return 'bad'
  return a === 'u31' ? b : b === 'u31' ? a : 'bit32'
}

function literalBitKind(v: unknown): BitKind {
  if (typeof v !== 'number' || !Number.isInteger(v) || Object.is(v, -0)) return 'bad'
  if (v >= 0 && v <= 0x7fffffff) return 'u31'
  return v >= -0x80000000 && v < 0 ? 'i32' : v > 0x7fffffff && v <= 0xffffffff ? 'u32' : 'bad'
}

function isNegIntLit(ir: IR): boolean {
  const v = ir.length === 2 && isIR(ir[1]) && ir[1][0] === 'num' ? ir[1][1] : null
  return typeof v === 'number' && Number.isInteger(v) && v >= 1 && v <= 0x80000000
}

const isBitMathNode = (ir: IR): boolean =>
  ir[0] === 'math' &&
  ((ir[1] === 'imul' && ir.length === 4) || (ir[1] === 'clz32' && ir.length === 3))

function isKnownStrNode(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node) || node.length !== 2) return false
  return (
    node[0] === 'str' ||
    (node[0] === 'local' && typeof node[1] === 'number' && ctx.strSlots.has(node[1]))
  )
}

function isPureNumTs(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node)) return false
  const [op, a, b] = node
  if (op === 'num' || op === 'special') return true
  if (op === 'parameter') return ctx.isPureFn
  if (op === 'local' || op === 'stepLocal') return typeof a === 'number' && ctx.numSlots.has(a)
  if (op === 'neg' || op === 'pos' || op === '~') return node.length === 2 && isPureNumTs(a, ctx)
  if (op === '+' || arithBinaryOps.has(op))
    return node.length === 3 && isPureNumTs(a, ctx) && isPureNumTs(b, ctx)
  if (op === 'get' && node.length === 3 && isIR(b) && b[0] === 'str' && b[1] === 'length')
    return (
      isKnownStrNode(a, ctx) ||
      (isIR(a) && a[0] === 'local' && typeof a[1] === 'number' && ctx.arrSlots.has(a[1]))
    )
  if (op === 'method' && a === 'charCodeAt' && (node.length === 3 || node.length === 4))
    return (
      isKnownStrNode(b, ctx) &&
      (node.length === 3 ||
        isPureNumTs(node[3], ctx) ||
        (isIR(node[3]) && (node[3][0] === 'undefined' || node[3][0] === 'null')))
    )
  if (op === 'call')
    return (
      typeof a === 'number' &&
      ctx.numFns.has(a) &&
      node.length - 2 === ctx.functions[a][0] &&
      node.slice(2).every((arg) => isPureNumTs(arg, ctx))
    )
  if (op !== 'math' || typeof a !== 'string') return false
  return (
    isNativeMathArity(a, node.length - 2) && node.slice(2).every((arg) => isPureNumTs(arg, ctx))
  )
}

function inferBitExpr(node: unknown, ctx: BitCtx): BitKind {
  if (!isIR(node)) return 'bad'
  const op = node[0]
  if (op === 'num') return literalBitKind(node[1])
  if (op === 'neg') return isNegIntLit(node) ? 'i32' : 'bad'
  if (op === 'local')
    return typeof node[1] === 'number' && node[1] >= 0 && node[1] < ctx.types.length
      ? ctx.types[node[1]]
      : 'bad'
  if (op === 'pos') return node.length === 2 ? inferBitExpr(node[1], ctx) : 'bad'
  const pureBit = ctx.isPureFn || isPureNumTs(node, ctx)
  if (op === '~' || bitI32Ops.has(op)) return pureBit ? 'i32' : 'bad'
  if (op === '>>>') return pureBit ? 'u32' : 'bad'
  if (isBitMathNode(node)) return pureBit ? (node[1] === 'clz32' ? 'u31' : 'i32') : 'bad'
  if (op === '?:' && ctx.isPureFn && node.length === 4)
    return joinBit(inferBitExpr(node[2], ctx), inferBitExpr(node[3], ctx))
  return 'bad'
}

function isSmallExactIntTs(node: unknown, ctx: BitCtx, depth: number): boolean {
  if (!isIR(node)) return false
  if ((node[0] === '+' || node[0] === '-') && depth > 0 && node.length === 3)
    return isSmallExactIntTs(node[1], ctx, depth - 1) && isSmallExactIntTs(node[2], ctx, depth - 1)
  const k = inferBitExpr(node, ctx)
  return k !== 'bad' && k !== 'unseen'
}

function isStepOnlyUpdate(n: unknown, slot: number): boolean {
  if (!isIR(n)) return false
  if (n[0] === 'block' && n.length === 2) return isStepOnlyUpdate(n[1], slot)
  return (
    n[0] === 'discard' &&
    n.length === 2 &&
    isIR(n[1]) &&
    n[1][0] === 'stepLocal' &&
    n[1][1] === slot &&
    n[1][2] === true
  )
}

function isI32Bound(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node)) return false
  if (
    node[0] === 'get' &&
    node.length === 3 &&
    isIR(node[2]) &&
    node[2][0] === 'str' &&
    node[2][1] === 'length'
  ) {
    if (isKnownStrNode(node[1], ctx)) return true
    return (
      isIR(node[1]) &&
      node[1][0] === 'local' &&
      typeof node[1][1] === 'number' &&
      ctx.arrSlots.has(node[1][1])
    )
  }
  const k = inferBitExpr(node, ctx)
  return k === 'u31' || k === 'i32'
}

function findBoundedIncLoops(body: readonly IR[], slots: number, ctx: BitCtx): Set<number> {
  const inits = new Array<number>(slots).fill(0)
  const sets = new Array<number>(slots).fill(0)
  const steps = new Array<number>(slots).fill(0)
  const initU31 = new Array<boolean>(slots).fill(false)
  const loopOk = new Array<boolean>(slots).fill(false)
  const walk = (ir: IR): void => {
    const [op, s] = ir
    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'init') {
        inits[s]++
        initU31[s] = inferBitExpr(ir[2], ctx) === 'u31'
      } else if (op === 'set') sets[s]++
      else if (op === 'stepLocal') steps[s]++
    }
    if (
      op === 'while' &&
      loopCoreEnd(ir) === 4 &&
      isIR(ir[1]) &&
      ir[1][0] === '<' &&
      ir[1].length === 3 &&
      isIR(ir[1][1]) &&
      ir[1][1][0] === 'local' &&
      typeof ir[1][1][1] === 'number'
    ) {
      const ls = ir[1][1][1]
      if (ls >= 0 && ls < slots && isI32Bound(ir[1][2], ctx) && isStepOnlyUpdate(ir[3], ls))
        loopOk[ls] = true
    }
    for (let i = 1; i < ir.length; i++) {
      const ch = ir[i]
      if (isIR(ch)) walk(ch)
    }
  }
  for (const st of body) walk(st)
  const res = new Set<number>()
  for (let s = 0; s < slots; s++)
    if (
      ctx.numSlots.has(s) &&
      inits[s] === 1 &&
      initU31[s] &&
      sets[s] === 0 &&
      steps[s] === 1 &&
      loopOk[s]
    )
      res.add(s)
  return res
}

function walkBitWrites(ir: IR, ctx: BitCtx, boundedInc: ReadonlySet<number>): void {
  const [op, s] = ir
  if (typeof s === 'number' && s >= 0 && s < ctx.types.length) {
    const next =
      op === 'init' || op === 'set'
        ? joinBit(ctx.types[s], inferBitExpr(ir[2], ctx))
        : op === 'stepLocal'
          ? boundedInc.has(s)
            ? joinBit(ctx.types[s], 'u31')
            : 'bad'
          : ctx.types[s]
    if (next !== ctx.types[s]) {
      ctx.types[s] = next
      ctx.changed = true
    }
  }
  for (let i = 1; i < ir.length; i++) {
    const child = ir[i]
    if (isIR(child)) walkBitWrites(child, ctx, boundedInc)
  }
}

function checkBit32Reads(ir: IR, inBit: boolean, ctx: BitCtx, escaped: Set<number>): void {
  const op = ir[0]
  if (op === 'local') {
    if (!inBit && typeof ir[1] === 'number') escaped.add(ir[1])
    return
  }
  const bitMath = isBitMathNode(ir)
  const go = (x: unknown, b: boolean) => isIR(x) && checkBit32Reads(x, b, ctx, escaped)
  if (
    (ctx.isPureFn || isPureNumTs(ir, ctx)) &&
    (op === '~' || bitI32Ops.has(op) || op === '>>>' || bitMath)
  ) {
    for (let i = bitMath ? 2 : 1; i < ir.length; i++) go(ir[i], true)
  } else if (inBit && op === 'pos' && ir.length === 2) {
    go(ir[1], true)
  } else if (inBit && (op === '+' || op === '-') && ir.length === 3) {
    const exact = isSmallExactIntTs(ir[1], ctx, 8) && isSmallExactIntTs(ir[2], ctx, 8)
    go(ir[1], exact)
    go(ir[2], exact)
  } else if (inBit && ctx.isPureFn && op === '?:' && ir.length === 4) {
    go(ir[1], false)
    go(ir[2], true)
    go(ir[3], true)
  } else {
    for (let i = 1; i < ir.length; i++) go(ir[i], false)
  }
}

export function analyzeFnIntSlots(
  fn: Compiled,
  functions: readonly Compiled[],
  numFns: ReadonlySet<number>,
  numSlots: readonly number[],
  isPureFn: boolean,
  strSlots: readonly number[] = [],
  arrSlots: readonly number[] = [],
): IntSlotResult {
  if (fn.length !== 3 || fn[1] <= 0) return { i32: [], u32: [], bit32: [] }
  const [, slots, body] = fn
  const numSet = new Set(numSlots)
  const types = new Array<BitKind>(slots).fill('unseen')
  for (let s = 0; s < slots; s++) if (!numSet.has(s)) types[s] = 'bad'
  const ctx: BitCtx = {
    isPureFn,
    numSlots: numSet,
    strSlots: new Set(strSlots),
    arrSlots: new Set(arrSlots),
    numFns,
    functions,
    types,
    changed: true,
  }
  const boundedInc = findBoundedIncLoops(body, slots, ctx)
  while (ctx.changed) {
    ctx.changed = false
    for (const stmt of body) walkBitWrites(stmt, ctx, boundedInc)
  }
  for (let demoted = true; demoted; ) {
    demoted = false
    const escaped = new Set<number>()
    for (const stmt of body) checkBit32Reads(stmt, false, ctx, escaped)
    for (const s of escaped) {
      if (types[s] === 'bit32') {
        types[s] = 'bad'
        demoted = true
      }
    }
  }
  const res: IntSlotResult = { i32: [], u32: [], bit32: [] }
  for (let s = 0; s < slots; s++) {
    if (types[s] === 'u31' || types[s] === 'i32') res.i32.push(s)
    else if (types[s] === 'u32') res.u32.push(s)
    else if (types[s] === 'bit32') res.bit32.push(s)
  }
  return res
}
