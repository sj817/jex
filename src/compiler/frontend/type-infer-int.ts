import {
  arithBinaryOps,
  type Compiled,
  type IR,
  isIR,
  isNativeMathArity,
  loopCoreEnd,
  words,
} from '../midend/ir.ts'
import type { IntSlotResult } from './type-infer-int-types.ts'

export { findNoThrowFns } from './type-infer-int-nothrow.ts'
export {
  type IntSlotResult,
  isNonStrPrim,
  isPrimOrStr,
  isStrType,
  joinType,
  type PrimVal,
  type ResolvedOpts,
  type ValType,
} from './type-infer-int-types.ts'

type BitKind = 'unseen' | 'u31' | 'i32' | 'u32' | 'bit32' | 'bad'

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

const bitI32Ops = words('& | ^ << >>')

function joinBit(a: BitKind, b: BitKind): BitKind {
  if (a === 'unseen') {
    return b
  }
  if (b === 'unseen' || a === b) {
    return a
  }
  if (a === 'bad' || b === 'bad') {
    return 'bad'
  }
  if (a === 'u31') {
    return b
  }
  return b === 'u31' ? a : 'bit32'
}

function literalBitKind(v: unknown): BitKind {
  if (typeof v !== 'number' || !Number.isInteger(v) || Object.is(v, -0)) {
    return 'bad'
  }
  if (v >= 0 && v <= 0x7fffffff) {
    return 'u31'
  }
  if (v >= -0x80000000 && v < 0) {
    return 'i32'
  }
  return v > 0x7fffffff && v <= 0xffffffff ? 'u32' : 'bad'
}

function isNegIntLit(ir: IR): boolean {
  const v = ir.length === 2 && isIR(ir[1]) && ir[1][0] === 'num' ? ir[1][1] : null
  return typeof v === 'number' && Number.isInteger(v) && v >= 1 && v <= 0x80000000
}

const isBitMathNode = (ir: IR): boolean =>
  ir[0] === 'math' &&
  ((ir[1] === 'imul' && ir.length === 4) || (ir[1] === 'clz32' && ir.length === 3))

function isKnownStrNode(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node) || node.length !== 2) {
    return false
  }
  return (
    node[0] === 'str' ||
    (node[0] === 'local' && typeof node[1] === 'number' && ctx.strSlots.has(node[1]))
  )
}

function isPureNumTs(node: unknown, ctx: BitCtx): boolean {
  if (!isIR(node)) {
    return false
  }

  const [op, a, b] = node

  if (op === 'num' || op === 'special') {
    return true
  }

  if (op === 'parameter') {
    return ctx.isPureFn
  }
  if (op === 'local' || op === 'stepLocal') {
    return typeof a === 'number' && ctx.numSlots.has(a)
  }

  if (op === 'neg' || op === 'pos' || op === '~') {
    return node.length === 2 && isPureNumTs(a, ctx)
  }

  if (op === '+' || arithBinaryOps.has(op)) {
    return node.length === 3 && isPureNumTs(a, ctx) && isPureNumTs(b, ctx)
  }

  if (op === 'get' && node.length === 3 && isIR(b) && b[0] === 'str' && b[1] === 'length') {
    return (
      isKnownStrNode(a, ctx) ||
      (isIR(a) && a[0] === 'local' && typeof a[1] === 'number' && ctx.arrSlots.has(a[1]))
    )
  }

  if (op === 'method' && a === 'charCodeAt' && (node.length === 3 || node.length === 4)) {
    return (
      isKnownStrNode(b, ctx) &&
      (node.length === 3 ||
        isPureNumTs(node[3], ctx) ||
        (isIR(node[3]) && (node[3][0] === 'undefined' || node[3][0] === 'null')))
    )
  }

  if (op === 'call') {
    return (
      typeof a === 'number' &&
      ctx.numFns.has(a) &&
      node.length - 2 === ctx.functions[a][0] &&
      node.slice(2).every((arg) => isPureNumTs(arg, ctx))
    )
  }

  if (op !== 'math' || typeof a !== 'string') {
    return false
  }

  return (
    isNativeMathArity(a, node.length - 2) && node.slice(2).every((arg) => isPureNumTs(arg, ctx))
  )
}

function inferBitExpr(node: unknown, ctx: BitCtx): BitKind {
  if (!isIR(node)) {
    return 'bad'
  }

  const op = node[0]
  if (op === 'num') {
    return literalBitKind(node[1])
  }
  if (op === 'neg') {
    return isNegIntLit(node) ? 'i32' : 'bad'
  }
  if (op === 'local') {
    return typeof node[1] === 'number' && node[1] >= 0 && node[1] < ctx.types.length
      ? ctx.types[node[1]]
      : 'bad'
  }

  if (op === 'pos') {
    return node.length === 2 ? inferBitExpr(node[1], ctx) : 'bad'
  }

  const pureBit = ctx.isPureFn || isPureNumTs(node, ctx)

  if (op === '~' || bitI32Ops.has(op)) {
    return pureBit ? 'i32' : 'bad'
  }

  if (op === '>>>') {
    return pureBit ? 'u32' : 'bad'
  }
  if (isBitMathNode(node)) {
    if (!pureBit) {
      return 'bad'
    }
    return node[1] === 'clz32' ? 'u31' : 'i32'
  }

  if (op === '?:' && ctx.isPureFn && node.length === 4) {
    return joinBit(inferBitExpr(node[2], ctx), inferBitExpr(node[3], ctx))
  }

  return 'bad'
}

function isSmallExactIntTs(node: unknown, ctx: BitCtx, depth: number): boolean {
  if (!isIR(node)) {
    return false
  }
  if ((node[0] === '+' || node[0] === '-') && depth > 0 && node.length === 3) {
    return isSmallExactIntTs(node[1], ctx, depth - 1) && isSmallExactIntTs(node[2], ctx, depth - 1)
  }
  const k = inferBitExpr(node, ctx)
  return k !== 'bad' && k !== 'unseen'
}

function isStepOnlyUpdate(n: unknown, slot: number): boolean {
  if (!isIR(n)) {
    return false
  }
  if (n[0] === 'block' && n.length === 2) {
    return isStepOnlyUpdate(n[1], slot)
  }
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
  if (!isIR(node)) {
    return false
  }

  if (
    node[0] === 'get' &&
    node.length === 3 &&
    isIR(node[2]) &&
    node[2][0] === 'str' &&
    node[2][1] === 'length'
  ) {
    if (isKnownStrNode(node[1], ctx)) {
      return true
    }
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
      } else if (op === 'set') {
        sets[s]++
      } else if (op === 'stepLocal') {
        steps[s]++
      }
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
      if (ls >= 0 && ls < slots && isI32Bound(ir[1][2], ctx) && isStepOnlyUpdate(ir[3], ls)) {
        loopOk[ls] = true
      }
    }

    for (let i = 1; i < ir.length; i++) {
      const ch = ir[i]
      if (isIR(ch)) {
        walk(ch)
      }
    }
  }

  for (const st of body) {
    walk(st)
  }

  const res = new Set<number>()

  for (let s = 0; s < slots; s++) {
    if (
      ctx.numSlots.has(s) &&
      inits[s] === 1 &&
      initU31[s] &&
      sets[s] === 0 &&
      steps[s] === 1 &&
      loopOk[s]
    ) {
      res.add(s)
    }
  }

  return res
}

function walkBitWrites(ir: IR, ctx: BitCtx, boundedInc: ReadonlySet<number>): void {
  const [op, s] = ir

  if (typeof s === 'number' && s >= 0 && s < ctx.types.length) {
    let next = ctx.types[s]
    if (op === 'init' || op === 'set') {
      next = joinBit(ctx.types[s], inferBitExpr(ir[2], ctx))
    } else if (op === 'stepLocal') {
      next = boundedInc.has(s) ? joinBit(ctx.types[s], 'u31') : 'bad'
    }
    if (next !== ctx.types[s]) {
      ctx.types[s] = next
      ctx.changed = true
    }
  }

  for (let i = 1; i < ir.length; i++) {
    const child = ir[i]
    if (isIR(child)) {
      walkBitWrites(child, ctx, boundedInc)
    }
  }
}

function checkBit32Reads(ir: IR, inBit: boolean, ctx: BitCtx, escaped: Set<number>): void {
  const op = ir[0]

  if (op === 'local') {
    if (!inBit && typeof ir[1] === 'number') {
      escaped.add(ir[1])
    }
    return
  }

  const bitMath = isBitMathNode(ir)
  const go = (x: unknown, b: boolean) => isIR(x) && checkBit32Reads(x, b, ctx, escaped)

  if (
    (ctx.isPureFn || isPureNumTs(ir, ctx)) &&
    (op === '~' || bitI32Ops.has(op) || op === '>>>' || bitMath)
  ) {
    for (let i = bitMath ? 2 : 1; i < ir.length; i++) {
      go(ir[i], true)
    }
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
    for (let i = 1; i < ir.length; i++) {
      go(ir[i], false)
    }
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
  if (fn.length !== 3 || fn[1] <= 0) {
    return { i32: [], u32: [], bit32: [] }
  }

  const [, slots, body] = fn
  const numSet = new Set(numSlots)
  const types = new Array<BitKind>(slots).fill('unseen')

  for (let s = 0; s < slots; s++) {
    if (!numSet.has(s)) {
      types[s] = 'bad'
    }
  }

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
    for (const stmt of body) {
      walkBitWrites(stmt, ctx, boundedInc)
    }
  }

  for (let demoted = true; demoted; ) {
    demoted = false
    const escaped = new Set<number>()
    for (const stmt of body) {
      checkBit32Reads(stmt, false, ctx, escaped)
    }
    for (const s of escaped) {
      if (types[s] === 'bit32') {
        types[s] = 'bad'
        demoted = true
      }
    }
  }

  const res: IntSlotResult = { i32: [], u32: [], bit32: [] }

  for (let s = 0; s < slots; s++) {
    if (types[s] === 'u31' || types[s] === 'i32') {
      res.i32.push(s)
    } else if (types[s] === 'u32') {
      res.u32.push(s)
    } else if (types[s] === 'bit32') {
      res.bit32.push(s)
    }
  }

  return res
}
