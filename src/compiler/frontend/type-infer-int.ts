import {
  arithBinaryOps,
  type Compiled,
  type IR,
  isIR,
  isNativeMathArity,
  loopCoreEnd,
  relBinaryOps,
  words,
} from '../midend/ir.ts'

export type PrimVal = 'num' | 'bool' | 'prim_other' | 'lit_str' | 'prim_mix'
export type ValType = 'unseen' | PrimVal | 'str' | 'arr' | 'any'
export type ResolvedOpts = { hasBigInt: boolean; hasSymbol: boolean; hasProxy: boolean }
type BitKind = 'unseen' | 'u31' | 'i32' | 'u32' | 'bit32' | 'bad'

export const isStrType = (t: ValType): boolean => t === 'lit_str' || t === 'str'
export const isNonStrPrim = (t: ValType): boolean =>
  t === 'num' || t === 'bool' || t === 'prim_other'
export const isPrimOrStr = (t: ValType): boolean =>
  isStrType(t) || isNonStrPrim(t) || t === 'prim_mix'

export function joinType(a: ValType, b: ValType): ValType {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  if (a === 'any' || b === 'any' || a === 'arr' || b === 'arr') return 'any'
  if (a === 'str' || b === 'str') return a === 'lit_str' || b === 'lit_str' ? 'str' : 'any'
  return 'prim_mix'
}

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

const bitI32Ops = words('& | ^ << >>')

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

const noThrowLeaves = words(
  'num special bool str null undefined local parameter rest env receiver global argv stop next',
)
const noThrowBuiltins = words(
  'perf_now perf_timeOrigin date_now process_pid process_uptime number_isNaN number_isFinite number_isInteger number_isSafeInteger object_is global_Boolean',
)
const noThrowPrimBuiltins = words('global_Number global_isNaN global_isFinite')
const noThrowUnary = words('typeof ! void')
const noThrowClosures = words('closure named selfClosure bindClosure')

type NoThrowCtx = {
  readonly fnCount: number
  readonly opts: ResolvedOpts
  readonly numArr: ReadonlySet<number>
  readonly evalType: (n: IR) => ValType
  readonly callees: Set<number>
}

const isSafePrim = (t: ValType, o: ResolvedOpts): boolean =>
  isNonStrPrim(t) || (!o.hasBigInt && !o.hasSymbol && isPrimOrStr(t))

function noThrowType(n: IR, ctx: NoThrowCtx): ValType {
  if (
    n[0] === 'get' &&
    n.length === 3 &&
    isIR(n[1]) &&
    n[1][0] === 'local' &&
    typeof n[1][1] === 'number' &&
    ctx.numArr.has(n[1][1]) &&
    isIR(n[2]) &&
    ctx.evalType(n[2]) === 'num'
  )
    return 'prim_other'
  if (
    n[0] === 'method' &&
    n[1] === 'pop' &&
    n.length === 3 &&
    isIR(n[2]) &&
    n[2][0] === 'local' &&
    typeof n[2][1] === 'number' &&
    ctx.numArr.has(n[2][1])
  )
    return 'prim_other'
  return ctx.evalType(n)
}

const noSpreadOk = (items: readonly unknown[], ctx: NoThrowCtx): boolean =>
  items.every((a) => isIR(a) && a[0] !== 'spread' && checkNoThrow(a, ctx))

function checkNoThrowBuiltin(n: IR, ctx: NoThrowCtx): boolean {
  const name = n[1]
  const args = n.slice(2)
  if (typeof name !== 'string' || !noSpreadOk(args, ctx)) return false
  if (noThrowBuiltins.has(name)) return true
  if (noThrowPrimBuiltins.has(name))
    return (
      args.length === 0 ||
      (args.length === 1 && isIR(args[0]) && isSafePrim(ctx.evalType(args[0]), ctx.opts))
    )
  return (
    name === 'string_fromCharCode' &&
    (args.length === 0 ||
      (args.length === 1 && isIR(args[0]) && isNonStrPrim(ctx.evalType(args[0]))))
  )
}

function checkNoThrowMember(n: IR, ctx: NoThrowCtx): boolean {
  const op = n[0]
  if (op === 'get' && n.length === 3 && isIR(n[1]) && isIR(n[2])) {
    if (!checkNoThrow(n[1], ctx) || !checkNoThrow(n[2], ctx)) return false
    if (n[2][0] === 'str' && n[2][1] === 'length') {
      const bt = ctx.evalType(n[1])
      return isStrType(bt) || (!ctx.opts.hasProxy && bt === 'arr')
    }
    return (
      n[1][0] === 'local' &&
      typeof n[1][1] === 'number' &&
      ctx.numArr.has(n[1][1]) &&
      ctx.evalType(n[2]) === 'num'
    )
  }
  if (op === 'write' && n.length === 4 && isIR(n[1]) && isIR(n[2]) && isIR(n[3]))
    return (
      n[1][0] === 'local' &&
      typeof n[1][1] === 'number' &&
      ctx.numArr.has(n[1][1]) &&
      checkNoThrow(n[2], ctx) &&
      checkNoThrow(n[3], ctx) &&
      ctx.evalType(n[2]) === 'num' &&
      ctx.evalType(n[3]) === 'num'
    )
  if (op !== 'method' || typeof n[1] !== 'string' || n.length < 3 || !isIR(n[2])) return false
  const args = n.slice(3)
  if (!checkNoThrow(n[2], ctx) || !noSpreadOk(args, ctx)) return false
  if (n[1] === 'charCodeAt' && args.length <= 1 && isStrType(ctx.evalType(n[2])))
    return args.length === 0 || (isIR(args[0]) && isSafePrim(ctx.evalType(args[0]), ctx.opts))
  if (n[2][0] === 'local' && typeof n[2][1] === 'number' && ctx.numArr.has(n[2][1]))
    return (
      (n[1] === 'pop' && args.length === 0) ||
      (n[1] === 'push' && args.every((a) => isIR(a) && ctx.evalType(a) === 'num'))
    )
  return false
}

function checkNoThrow(n: unknown, ctx: NoThrowCtx): boolean {
  if (!isIR(n)) return false
  const op = n[0]
  if (noThrowLeaves.has(op)) return true
  if (noThrowUnary.has(op) || op === 'discard' || op === 'return')
    return n.length === 2 && checkNoThrow(n[1], ctx)
  if (op === '===' || op === '!==')
    return n.length === 3 && checkNoThrow(n[1], ctx) && checkNoThrow(n[2], ctx)
  if (op === '?:')
    return (
      n.length === 4 &&
      checkNoThrow(n[1], ctx) &&
      checkNoThrow(n[2], ctx) &&
      checkNoThrow(n[3], ctx)
    )
  if (op === 'lazy') return n.length === 4 && checkNoThrow(n[2], ctx) && checkNoThrow(n[3], ctx)
  if (op === 'seq' || op === 'block') return n.slice(1).every((c) => checkNoThrow(c, ctx))
  if (
    op === 'init' ||
    op === 'set' ||
    op === 'globalInit' ||
    op === 'globalSet' ||
    op === 'labeled'
  )
    return n.length === 3 && checkNoThrow(n[2], ctx)
  if (op === 'if' || op === 'while' || op === 'do') {
    const end = op === 'if' ? n.length : loopCoreEnd(n)
    return end >= 3 && end <= 4 && n.slice(1, end).every((s) => checkNoThrow(s, ctx))
  }
  if (op === 'switch')
    return (
      checkNoThrow(n[1], ctx) &&
      n
        .slice(2)
        .every(
          (b) =>
            isIR(b) &&
            b[0] === 'case' &&
            isIR(b[1]) &&
            (b[1][0] === 'none' || checkNoThrow(b[1], ctx)) &&
            checkNoThrow(b[2], ctx),
        )
    )
  if (op === 'neg' || op === 'pos' || op === '~')
    return (
      n.length === 2 &&
      isIR(n[1]) &&
      checkNoThrow(n[1], ctx) &&
      isSafePrim(noThrowType(n[1], ctx), ctx.opts)
    )
  if (op === 'stepLocal')
    return typeof n[1] === 'number' && isSafePrim(ctx.evalType(['local', n[1]]), ctx.opts)
  if (op === '+' || arithBinaryOps.has(op) || relBinaryOps.has(op)) {
    if (
      n.length !== 3 ||
      !isIR(n[1]) ||
      !isIR(n[2]) ||
      !checkNoThrow(n[1], ctx) ||
      !checkNoThrow(n[2], ctx)
    )
      return false
    const lt = noThrowType(n[1], ctx)
    const rt = noThrowType(n[2], ctx)
    return op === '+'
      ? (isNonStrPrim(lt) && isNonStrPrim(rt)) ||
          (!ctx.opts.hasSymbol && isPrimOrStr(lt) && isPrimOrStr(rt))
      : isSafePrim(lt, ctx.opts) && isSafePrim(rt, ctx.opts)
  }
  if (op === 'math')
    return (
      noSpreadOk(n.slice(2), ctx) &&
      n.slice(2).every((a) => isIR(a) && isSafePrim(noThrowType(a, ctx), ctx.opts))
    )
  if (op === 'isArray' || op === 'array') return !ctx.opts.hasProxy && noSpreadOk(n.slice(1), ctx)
  if (op === 'object') {
    if (ctx.opts.hasProxy || ctx.opts.hasSymbol || (n.length - 1) % 2 !== 0) return false
    for (let i = 1; i < n.length; i += 2) {
      const k = n[i]
      if (
        !isIR(k) ||
        k[0] !== 'str' ||
        typeof k[1] !== 'string' ||
        k[1].charCodeAt(0) === 0 ||
        !checkNoThrow(n[i + 1], ctx)
      )
        return false
    }
    return true
  }
  if (noThrowClosures.has(op)) return n.slice(3).every((a) => checkNoThrow(a, ctx))
  if (op === 'call') {
    const id = n[1]
    if (typeof id !== 'number' || id <= 0 || id >= ctx.fnCount || !noSpreadOk(n.slice(2), ctx))
      return false
    ctx.callees.add(id)
    return true
  }
  return op === 'builtin' ? checkNoThrowBuiltin(n, ctx) : checkNoThrowMember(n, ctx)
}

export function findNoThrowFns(
  fns: readonly Compiled[],
  opts: ResolvedOpts,
  numArrSlots: readonly (readonly number[])[],
  evalForFn: (fnId: number, n: IR) => ValType,
): number[] {
  const cands = new Set<number>()
  const edges = new Map<number, Set<number>>()
  for (let id = 1; id < fns.length; id++) {
    if (fns[id].length !== 3) continue
    const callees = new Set<number>()
    const ctx: NoThrowCtx = {
      fnCount: fns.length,
      opts,
      numArr: new Set(numArrSlots[id]),
      evalType: (n) => evalForFn(id, n),
      callees,
    }
    if (fns[id][2].every((s) => checkNoThrow(s, ctx))) {
      cands.add(id)
      edges.set(id, callees)
    }
  }
  for (let changed = true; changed; ) {
    changed = false
    for (const id of [...cands]) {
      for (const c of edges.get(id) ?? []) {
        if (!cands.has(c)) {
          cands.delete(id)
          changed = true
          break
        }
      }
    }
  }
  return [...cands].sort((a, b) => a - b)
}
