import type { Compiled, IR } from './ir.ts'

export type PureVal = 'num' | 'bool'
type BitKind = 'unseen' | 'u31' | 'i32' | 'u32' | 'bit32' | 'bad'

export type IntSlotResult = { i32: number[]; u32: number[]; bit32: number[] }

type BitCtx = {
  readonly isPureFn: boolean
  readonly numSlots: ReadonlySet<number>
  readonly numFns: ReadonlySet<number>
  readonly functions: readonly Compiled[]
  readonly types: BitKind[]
  changed: boolean
}

export const words = (s: string): Set<string> => new Set(s.split(' '))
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

function isPureNumTs(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node)) return false
  const [op, a, b] = node
  if (op === 'num' || op === 'special') return true
  if (op === 'parameter') return ctx.isPureFn
  if (op === 'local' || op === 'stepLocal') return typeof a === 'number' && ctx.numSlots.has(a)
  if (op === 'neg' || op === 'pos' || op === '~') return node.length === 2 && isPureNumTs(a, ctx)
  if (op === '+' || arithBinaryOps.has(op))
    return node.length === 3 && isPureNumTs(a, ctx) && isPureNumTs(b, ctx)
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

function walkBitWrites(ir: IR, ctx: BitCtx): void {
  const [op, s] = ir
  if (typeof s === 'number' && s >= 0 && s < ctx.types.length) {
    const next =
      op === 'init' || op === 'set'
        ? joinBit(ctx.types[s], inferBitExpr(ir[2], ctx))
        : op === 'stepLocal'
          ? 'bad'
          : ctx.types[s]
    if (next !== ctx.types[s]) {
      ctx.types[s] = next
      ctx.changed = true
    }
  }
  for (let i = 1; i < ir.length; i++) {
    const child = ir[i]
    if (isIR(child)) walkBitWrites(child, ctx)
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
): IntSlotResult {
  if (fn.length !== 3 || fn[1] <= 0) return { i32: [], u32: [], bit32: [] }
  const [, slots, body] = fn
  const numSet = new Set(numSlots)
  const types = new Array<BitKind>(slots).fill('unseen')
  for (let s = 0; s < slots; s++) if (!numSet.has(s)) types[s] = 'bad'
  const ctx: BitCtx = { isPureFn, numSlots: numSet, numFns, functions, types, changed: true }
  while (ctx.changed) {
    ctx.changed = false
    for (const stmt of body) walkBitWrites(stmt, ctx)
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
