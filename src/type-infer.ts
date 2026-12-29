import type { Compiled, IR, NativeMeta } from './ir.ts'

export type NativeTypeOpts = {
  readonly hasBigInt: boolean
  readonly hasSymbol: boolean
}

type ValType = 'unseen' | 'num' | 'bool' | 'prim' | 'any'
type NumFnVal = 'num' | 'bool'

const unaryNativeMath = new Set(
  'abs floor ceil round trunc sqrt sin cos tan log exp clz32 sign fround'.split(' '),
)
const binaryNativeMath = new Set(['pow', 'imul', 'min', 'max'])
const arithBinaryOps = new Set('- * / % ** & | ^ << >> >>>'.split(' '))
const relBinaryOps = new Set(['<', '<=', '>', '>='])
const boolOps = new Set([
  ...'! == != === !== < <= > >= in delete instance isArray hasPriv'.split(' '),
  ...'isError isDomException isEventTarget isObjectInstance isBuffer isTextEncoder'.split(' '),
  ...'isTextDecoder isEvent isCustomEvent isBlob isFile isCryptoKey isErrorNamed'.split(' '),
  ...'isKind isTypedArray isStream isWebStream isTagged'.split(' '),
])
const baseDisq1 = new Set('get write invoke stepCell stepField tryDispose delete'.split(' '))
const baseDisq2 = new Set(['method', 'in'])
const baseDisq3 = new Set('getPriv setPriv callPriv stepPriv hasPriv target'.split(' '))
const stepOtherOps = new Set(['stepGlobal', 'stepCell', 'stepField', 'stepPriv'])

const isIR = (v: unknown): v is IR => Array.isArray(v) && typeof v[0] === 'string'

function joinType(a: ValType, b: ValType): ValType {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  return a === 'any' || b === 'any' ? 'any' : 'prim'
}

function loopCoreEnd(ir: IR): number {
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

function seqDefinitelyReturns(stmts: readonly IR[]): boolean {
  for (const s of stmts) {
    if (stmtDefinitelyReturns(s)) return true
    if (hasUnboundJump(s)) return false
  }
  return false
}

type NumFnCtx = {
  readonly arity: number
  readonly slots: number
  readonly functions: readonly Compiled[]
  readonly candidates: ReadonlySet<number>
  readonly initialized: Set<number>
}

const inferNumArg = (node: unknown, ctx: NumFnCtx): NumFnVal | null =>
  isIR(node) ? inferNumFnExpr(node, ctx) : null

function inferNumFnCallOrMath(ir: IR, ctx: NumFnCtx): NumFnVal | null {
  if (ir[0] === 'math') {
    const name = ir[1]
    if (typeof name !== 'string') return null
    const want = unaryNativeMath.has(name) ? 1 : binaryNativeMath.has(name) ? 2 : 0
    if (!want || ir.length !== want + 2) return null
  } else {
    const callee = ir[1]
    if (typeof callee !== 'number' || !ctx.candidates.has(callee)) return null
    if (ir.length - 2 !== ctx.functions[callee][0]) return null
  }
  for (let i = 2; i < ir.length; i++) if (inferNumArg(ir[i], ctx) !== 'num') return null
  return 'num'
}

function inferNumFnExpr(ir: IR, ctx: NumFnCtx): NumFnVal | null {
  const op = ir[0]
  if (op === 'num' || op === 'special') return 'num'
  if (op === 'bool') return 'bool'
  if (op === 'parameter')
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < ctx.arity ? 'num' : null
  if (op === 'local' || op === 'stepLocal') {
    if (typeof ir[1] !== 'number' || !ctx.initialized.has(ir[1])) return null
    return op === 'local' || (typeof ir[2] === 'boolean' && typeof ir[3] === 'boolean')
      ? 'num'
      : null
  }
  if (op === 'neg' || op === 'pos' || op === '~')
    return ir.length === 2 && inferNumArg(ir[1], ctx) === 'num' ? 'num' : null
  if (op === '!') return ir.length === 2 && inferNumArg(ir[1], ctx) !== null ? 'bool' : null
  if (op === '+' || arithBinaryOps.has(op) || relBinaryOps.has(op)) {
    if (ir.length !== 3 || inferNumArg(ir[1], ctx) !== 'num' || inferNumArg(ir[2], ctx) !== 'num')
      return null
    return relBinaryOps.has(op) ? 'bool' : 'num'
  }
  if (op === '===' || op === '!==') {
    if (ir.length !== 3) return null
    const lt = inferNumArg(ir[1], ctx)
    return lt !== null && lt === inferNumArg(ir[2], ctx) ? 'bool' : null
  }
  if (op === 'lazy') {
    if (ir.length !== 4 || (ir[1] !== '&&' && ir[1] !== '||')) return null
    return inferNumArg(ir[2], ctx) === 'bool' && inferNumArg(ir[3], ctx) === 'bool' ? 'bool' : null
  }
  if (op === '?:') {
    if (ir.length !== 4 || inferNumArg(ir[1], ctx) === null) return null
    const tt = inferNumArg(ir[2], ctx)
    return tt !== null && tt === inferNumArg(ir[3], ctx) ? tt : null
  }
  return op === 'math' || op === 'call' ? inferNumFnCallOrMath(ir, ctx) : null
}

function checkNumFnScoped(items: readonly unknown[], ctx: NumFnCtx): boolean {
  const added: number[] = []
  try {
    return items.every((item) => isIR(item) && checkNumFnStmt(item, ctx, added))
  } finally {
    for (const s of added) ctx.initialized.delete(s)
  }
}

function checkNumFnStmt(stmt: IR, ctx: NumFnCtx, added: number[]): boolean {
  const op = stmt[0]
  if (op === 'block') return checkNumFnScoped(stmt.slice(1), ctx)
  if (op === 'init') {
    const slot = stmt[1]
    if (stmt.length !== 3 || typeof slot !== 'number' || slot < 0 || slot >= ctx.slots) return false
    if (ctx.initialized.has(slot) || inferNumArg(stmt[2], ctx) !== 'num') return false
    ctx.initialized.add(slot)
    added.push(slot)
    return true
  }
  if (op === 'set')
    return (
      stmt.length === 3 &&
      typeof stmt[1] === 'number' &&
      ctx.initialized.has(stmt[1]) &&
      inferNumArg(stmt[2], ctx) === 'num'
    )
  if (op === 'if' || op === 'while' || op === 'do') {
    const end = op === 'if' ? stmt.length : loopCoreEnd(stmt)
    if (end < 3 || end > 4 || inferNumArg(stmt[1], ctx) === null) return false
    return checkNumFnScoped([stmt[2]], ctx) && (end === 3 || checkNumFnScoped([stmt[3]], ctx))
  }
  if (op === 'stop' || op === 'next') return stmt.length === 1 || stmt[1] === 0
  if (op === 'return') return stmt.length === 2 && inferNumArg(stmt[1], ctx) === 'num'
  if (op === 'discard') return stmt.length === 2 && inferNumArg(stmt[1], ctx) !== null
  return false
}

function findNumFns(functions: readonly Compiled[]): Set<number> {
  const candidates = new Set<number>()
  for (let id = 1; id < functions.length; id++) {
    const fn = functions[id]
    if (fn.length === 3 && fn[0] >= 1 && fn[0] <= 8) candidates.add(id)
  }
  let changed = true
  while (changed) {
    changed = false
    for (const id of [...candidates]) {
      const [arity, slots, body] = functions[id]
      const ctx: NumFnCtx = { arity, slots, functions, candidates, initialized: new Set() }
      if (!seqDefinitelyReturns(body) || !checkNumFnScoped(body, ctx)) {
        candidates.delete(id)
        changed = true
      }
    }
  }
  return candidates
}

type SlotCtx = {
  readonly slots: number
  readonly types: ValType[]
  readonly numFns: ReadonlySet<number>
  readonly functions: readonly Compiled[]
  readonly hasBigInt: boolean
  changed: boolean
}

function collectSlotFacts(ir: IR, hasInit: boolean[], disq: boolean[], slots: number): void {
  const op = ir[0]
  const s1 = ir[1]
  if (op === 'init' && typeof s1 === 'number' && s1 >= 0 && s1 < slots) {
    hasInit[s1] = true
  } else if ((op === 'each' || op === 'guard') && typeof s1 === 'number') {
    if (s1 >= 0 && s1 < slots) disq[s1] = true
  } else {
    const idx = baseDisq1.has(op) ? 1 : baseDisq2.has(op) ? 2 : baseDisq3.has(op) ? 3 : 0
    const base = idx ? ir[idx] : null
    if (isIR(base) && base[0] === 'local' && typeof base[1] === 'number') {
      if (base[1] >= 0 && base[1] < slots) disq[base[1]] = true
    }
  }
  for (let i = 1; i < ir.length; i++) {
    const item = ir[i]
    if (isIR(item)) collectSlotFacts(item, hasInit, disq, slots)
  }
}

function updateSlot(slot: number, valueType: ValType, ctx: SlotCtx): void {
  if (slot < 0 || slot >= ctx.slots) return
  const next = joinType(ctx.types[slot], valueType)
  if (next !== ctx.types[slot]) {
    ctx.types[slot] = next
    ctx.changed = true
  }
}

const inferChild = (node: unknown, ctx: SlotCtx): ValType =>
  isIR(node) ? inferSlotExpr(node, ctx) : 'any'
const visitStmtChild = (node: unknown, ctx: SlotCtx): void => {
  if (isIR(node)) visitSlotStmt(node, ctx)
}
const visitAllChildren = (ir: IR, start: number, ctx: SlotCtx): void => {
  for (let i = start; i < ir.length; i++) inferChild(ir[i], ctx)
}

function inferSlotSpecialExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === '?:') {
    inferChild(ir[1], ctx)
    return joinType(inferChild(ir[2], ctx), inferChild(ir[3], ctx))
  }
  if (op === 'lazy') return joinType(inferChild(ir[2], ctx), inferChild(ir[3], ctx))
  if (op === 'guard') {
    inferChild(ir[2], ctx)
    return joinType('prim', inferChild(ir[3], ctx))
  }
  if (op === 'seq') {
    for (let i = 1; i < ir.length - 1; i++) visitStmtChild(ir[i], ctx)
    return inferChild(ir[ir.length - 1], ctx)
  }
  if (op === 'call') {
    const callee = ir[1]
    let allNum =
      typeof callee === 'number' &&
      ctx.numFns.has(callee) &&
      ir.length - 2 === ctx.functions[callee][0]
    for (let i = 2; i < ir.length; i++) {
      const arg = ir[i]
      const t = inferChild(arg, ctx)
      if (!isIR(arg) || arg[0] === 'spread' || t !== 'num') allNum = false
    }
    return allNum ? 'num' : 'any'
  }
  visitAllChildren(ir, 1, ctx)
  return 'any'
}

function inferSlotExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === 'num' || op === 'special') return 'num'
  if (op === 'bool') return 'bool'
  if (op === 'null' || op === 'undefined') return 'prim'
  if (op === 'local') {
    const slot = ir[1]
    if (typeof slot !== 'number' || slot < 0 || slot >= ctx.slots) return 'any'
    return ctx.types[slot] === 'unseen' ? 'any' : ctx.types[slot]
  }
  if (op === 'stepLocal') {
    const slot = ir[1]
    if (typeof slot !== 'number' || slot < 0 || slot >= ctx.slots)
      return ctx.hasBigInt ? 'any' : 'num'
    const res: ValType =
      ctx.hasBigInt && (ctx.types[slot] === 'any' || ctx.types[slot] === 'unseen') ? 'any' : 'num'
    updateSlot(slot, res, ctx)
    return res
  }
  if (op === 'neg' || op === 'pos' || op === '~')
    return !ctx.hasBigInt || inferChild(ir[1], ctx) !== 'any' ? 'num' : 'any'
  if (op === '+' || arithBinaryOps.has(op)) {
    const lt = inferChild(ir[1], ctx)
    const rt = inferChild(ir[2], ctx)
    if (op === '+') return lt !== 'any' && rt !== 'any' ? 'num' : 'any'
    return !ctx.hasBigInt || (lt !== 'any' && rt !== 'any') ? 'num' : 'any'
  }
  if (boolOps.has(op)) {
    visitAllChildren(ir, 1, ctx)
    return 'bool'
  }
  if (op === 'void' || op === 'log') {
    visitAllChildren(ir, 1, ctx)
    return 'prim'
  }
  if (op === 'math') {
    visitAllChildren(ir, 2, ctx)
    return 'num'
  }
  if (stepOtherOps.has(op)) {
    visitAllChildren(ir, 1, ctx)
    return ctx.hasBigInt ? 'any' : 'num'
  }
  return inferSlotSpecialExpr(ir, ctx)
}

function visitSlotStmt(stmt: IR, ctx: SlotCtx): void {
  const op = stmt[0]
  if (op === 'block') {
    for (let i = 1; i < stmt.length; i++) visitStmtChild(stmt[i], ctx)
  } else if (op === 'init' || op === 'set') {
    const t = inferChild(stmt[2], ctx)
    if (typeof stmt[1] === 'number') updateSlot(stmt[1], t, ctx)
  } else if (op === 'if' || op === 'while' || op === 'do') {
    inferChild(stmt[1], ctx)
    visitStmtChild(stmt[2], ctx)
    if ((op === 'if' ? stmt.length : loopCoreEnd(stmt)) === 4) visitStmtChild(stmt[3], ctx)
  } else if (op === 'each' || op === 'tryDispose') {
    const i = op === 'each' ? 2 : 1
    inferChild(stmt[i], ctx)
    visitStmtChild(stmt[i + 1], ctx)
  } else if (op === 'try') {
    visitStmtChild(stmt[1], ctx)
    if (isIR(stmt[2]) && stmt[2][0] !== 'none') visitSlotStmt(stmt[2], ctx)
    if (isIR(stmt[3]) && stmt[3][0] !== 'none') visitSlotStmt(stmt[3], ctx)
  } else if (op === 'labeled') {
    visitStmtChild(stmt[2], ctx)
  } else if (op === 'switch') {
    inferChild(stmt[1], ctx)
    for (let i = 2; i < stmt.length; i++) {
      const branch = stmt[i]
      if (!isIR(branch)) continue
      if (isIR(branch[1]) && branch[1][0] !== 'none') inferSlotExpr(branch[1], ctx)
      visitStmtChild(branch[2], ctx)
    }
  } else if (
    op === 'return' ||
    op === 'throw' ||
    op === 'discard' ||
    op === 'globalInit' ||
    op === 'globalSet'
  ) {
    inferChild(stmt[op === 'globalInit' || op === 'globalSet' ? 2 : 1], ctx)
  } else if (op === 'write' || op === 'define' || op === 'defineOwn' || op === 'setPriv') {
    visitAllChildren(stmt, 1, ctx)
  } else if (op !== 'stop' && op !== 'next' && op !== 'initialize') {
    inferSlotExpr(stmt, ctx)
  }
}

function analyzeFnSlots(
  fn: Compiled,
  functions: readonly Compiled[],
  numFns: ReadonlySet<number>,
  hasBigInt: boolean,
): { num: number[]; prim: number[] } {
  if (fn.length !== 3 || fn[1] <= 0) return { num: [], prim: [] }
  const [, slots, body] = fn
  const hasInit = new Array<boolean>(slots).fill(false)
  const disq = new Array<boolean>(slots).fill(false)
  for (const stmt of body) collectSlotFacts(stmt, hasInit, disq, slots)
  const types = new Array<ValType>(slots).fill('unseen')
  for (let s = 0; s < slots; s++) if (disq[s] || !hasInit[s]) types[s] = 'any'
  const ctx: SlotCtx = { slots, types, numFns, functions, hasBigInt, changed: true }
  while (ctx.changed) {
    ctx.changed = false
    for (const stmt of body) visitSlotStmt(stmt, ctx)
  }
  const num: number[] = []
  const prim: number[] = []
  for (let s = 0; s < slots; s++) {
    if (disq[s] || !hasInit[s]) continue
    if (types[s] === 'num') num.push(s)
    else if (types[s] === 'bool' || types[s] === 'prim') prim.push(s)
  }
  return { num, prim }
}

export function analyzeNativeTypes(
  functions: readonly Compiled[],
  opts: NativeTypeOpts,
): NativeMeta {
  const numFnSet = findNumFns(functions)
  const perFn = functions.map((fn) => analyzeFnSlots(fn, functions, numFnSet, opts.hasBigInt))
  return {
    numFns: [...numFnSet].sort((a, b) => a - b),
    numSlots: perFn.map((r) => r.num),
    primSlots: perFn.map((r) => r.prim),
  }
}
