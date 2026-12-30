import type { Compiled, IR, NativeMeta } from './ir.ts'

export type NativeTypeOpts = {
  readonly hasBigInt: boolean
  readonly hasSymbol: boolean
}

type ValType = 'unseen' | 'num' | 'bool' | 'prim' | 'prim_str' | 'any'
type NumFnVal = 'num' | 'bool'
type BitKind = 'unseen' | 'u31' | 'i32' | 'u32' | 'bit32' | 'bad'

const words = (s: string) => new Set(s.split(' '))
const unaryNativeMath = words(
  'abs floor ceil round trunc sqrt sin cos tan log log2 log10 exp clz32 sign fround cbrt expm1 log1p asin acos atan sinh cosh tanh asinh acosh atanh',
)
const binaryNativeMath = words('pow imul atan2')
const bitI32Ops = words('& | ^ << >>')
const arithBinaryOps = words('- * / % ** & | ^ << >> >>>')
const relBinaryOps = words('< <= > >=')
const numBuiltins = words(
  'date_now date_UTC date_parse perf_now perf_timeOrigin buffer_byteLength buffer_compare buffer_poolSize buffer_kMaxLength buffer_kStringMaxLength global_Number global_parseInt number_parseInt global_parseFloat number_parseFloat process_pid process_uptime os_totalmem os_freemem os_uptime os_availableParallelism net_isIP zlib_crc32 wt_threadId',
)
const boolBuiltins = words(
  'global_Boolean global_isNaN global_isFinite number_isNaN number_isFinite number_isInteger number_isSafeInteger object_hasOwn object_is object_isFrozen object_isSealed object_isExtensible buffer_isBuffer buffer_isEncoding buffer_isAscii buffer_isUtf8 arraybuffer_isView json_isRawJSON error_isError url_canParse fs_existsSync path_isAbsolute posix_isAbsolute win32_isAbsolute path_matchesGlob posix_matchesGlob win32_matchesGlob net_isIPv4 net_isIPv6 net_blocklist_isBlockList mod_isBuiltin tty_isatty wt_isMainThread util_isDeepStrictEqual crypto_timingSafeEqual dc_hasSubscribers',
)
const boolOps = words(
  '! == != === !== < <= > >= in delete instance isArray hasPriv isError isDomException isEventTarget isObjectInstance isBuffer isTextEncoder isTextDecoder isEvent isCustomEvent isBlob isFile isCryptoKey isErrorNamed isKind isTypedArray isStream isWebStream isTagged',
)
const baseDisq1 = words('write invoke stepCell stepField tryDispose delete')
const baseDisq3 = words('getPriv setPriv callPriv stepPriv hasPriv target')
const stepOtherOps = words('stepGlobal stepCell stepField stepPriv')
const singleExprStmts = words('return throw discard globalInit globalSet')
const multiExprStmts = words('write define defineOwn setPriv')

const isIR = (v: unknown): v is IR => Array.isArray(v) && typeof v[0] === 'string'
const isNativeMathArity = (name: string, n: number): boolean =>
  name === 'random'
    ? n === 0
    : name === 'min' ||
      name === 'max' ||
      (unaryNativeMath.has(name) ? n === 1 : binaryNativeMath.has(name) && n === 2)

function joinType(a: ValType, b: ValType): ValType {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  if (a === 'any' || b === 'any') return 'any'
  return a === 'prim_str' || b === 'prim_str' ? 'prim_str' : 'prim'
}

function joinBit(a: BitKind, b: BitKind): BitKind {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  if (a === 'bad' || b === 'bad') return 'bad'
  return a === 'u31' ? b : b === 'u31' ? a : 'bit32'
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
    if (typeof ir[1] !== 'string' || !isNativeMathArity(ir[1], ir.length - 2)) return null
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
  if (op === '===' || op === '!==' || op === '==' || op === '!=') {
    if (ir.length !== 3) return null
    const lt = inferNumArg(ir[1], ctx)
    return lt !== null && lt === inferNumArg(ir[2], ctx) ? 'bool' : null
  }
  if (op === 'lazy') {
    if (ir.length !== 4 || (ir[1] !== '&&' && ir[1] !== '||' && ir[1] !== '??')) return null
    const lt = inferNumArg(ir[2], ctx)
    if (lt === null || lt !== inferNumArg(ir[3], ctx)) return null
    return ir[1] === '??' ? (lt === 'num' ? 'num' : null) : lt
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
    if (fn.length === 3 && fn[0] >= 0 && fn[0] <= 8) candidates.add(id)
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
  if (op === 'init' && typeof s1 === 'number' && s1 >= 0 && s1 < slots) hasInit[s1] = true
  else if ((op === 'each' || op === 'guard') && typeof s1 === 'number' && s1 >= 0 && s1 < slots)
    disq[s1] = true
  else {
    const idx = baseDisq1.has(op) ? 1 : op === 'in' ? 2 : baseDisq3.has(op) ? 3 : 0
    const base = idx ? ir[idx] : null
    if (
      isIR(base) &&
      base[0] === 'local' &&
      typeof base[1] === 'number' &&
      base[1] >= 0 &&
      base[1] < slots
    )
      disq[base[1]] = true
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
  if (op === 'builtin') {
    visitAllChildren(ir, 2, ctx)
    const name = ir[1]
    if (typeof name !== 'string') return 'any'
    if (numBuiltins.has(name)) return 'num'
    return boolBuiltins.has(name) || name.startsWith('util_types_') ? 'bool' : 'any'
  }
  visitAllChildren(ir, 1, ctx)
  return 'any'
}

function inferSlotExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === 'num' || op === 'special') return 'num'
  if (op === 'bool') return 'bool'
  if (op === 'null' || op === 'undefined') return 'prim'
  if (op === 'str') return 'prim_str'
  if (op === 'typeof') {
    inferChild(ir[1], ctx)
    return 'prim_str'
  }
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
  if (op === 'neg' || op === 'pos' || op === '~') {
    const t = inferChild(ir[1], ctx)
    return op === 'pos' || !ctx.hasBigInt || t !== 'any' ? 'num' : 'any'
  }
  if (op === '+' || arithBinaryOps.has(op)) {
    const lt = inferChild(ir[1], ctx)
    const rt = inferChild(ir[2], ctx)
    if (op === '+')
      return lt !== 'any' && rt !== 'any' && lt !== 'prim_str' && rt !== 'prim_str' ? 'num' : 'any'
    return op === '>>>' || !ctx.hasBigInt || (lt !== 'any' && rt !== 'any') ? 'num' : 'any'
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
  } else if (singleExprStmts.has(op)) {
    inferChild(stmt[op === 'globalInit' || op === 'globalSet' ? 2 : 1], ctx)
  } else if (multiExprStmts.has(op)) {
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
    else if (types[s] === 'bool' || types[s] === 'prim' || types[s] === 'prim_str') prim.push(s)
  }
  return { num, prim }
}

type BitCtx = {
  readonly isNumFn: boolean
  readonly numSlots: ReadonlySet<number>
  readonly numFns: ReadonlySet<number>
  readonly functions: readonly Compiled[]
  readonly types: BitKind[]
  changed: boolean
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
  if (op === 'parameter') return ctx.isNumFn
  if (op === 'local' || op === 'stepLocal')
    return typeof a === 'number' && (ctx.isNumFn || ctx.numSlots.has(a))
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
  const pureBit = ctx.isNumFn || isPureNumTs(node, ctx)
  if (op === '~' || bitI32Ops.has(op)) return pureBit ? 'i32' : 'bad'
  if (op === '>>>') return pureBit ? 'u32' : 'bad'
  if (isBitMathNode(node)) return pureBit ? (node[1] === 'clz32' ? 'u31' : 'i32') : 'bad'
  if (op === '?:' && ctx.isNumFn && node.length === 4)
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
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) walkBitWrites(ir[i] as IR, ctx)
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
    (ctx.isNumFn || isPureNumTs(ir, ctx)) &&
    (op === '~' || bitI32Ops.has(op) || op === '>>>' || bitMath)
  ) {
    for (let i = bitMath ? 2 : 1; i < ir.length; i++) go(ir[i], true)
  } else if (inBit && op === 'pos' && ir.length === 2) {
    go(ir[1], true)
  } else if (inBit && (op === '+' || op === '-') && ir.length === 3) {
    const exact = isSmallExactIntTs(ir[1], ctx, 8) && isSmallExactIntTs(ir[2], ctx, 8)
    go(ir[1], exact)
    go(ir[2], exact)
  } else if (inBit && ctx.isNumFn && op === '?:' && ir.length === 4) {
    go(ir[1], false)
    go(ir[2], true)
    go(ir[3], true)
  } else {
    for (let i = 1; i < ir.length; i++) go(ir[i], false)
  }
}

function analyzeFnIntSlots(
  fn: Compiled,
  functions: readonly Compiled[],
  numFns: ReadonlySet<number>,
  numSlots: readonly number[],
  isNumFn: boolean,
): { i32: number[]; u32: number[]; bit32: number[] } {
  if (fn.length !== 3 || fn[1] <= 0) return { i32: [], u32: [], bit32: [] }
  const [, slots, body] = fn
  const numSet = new Set(numSlots)
  const types = new Array<BitKind>(slots).fill('unseen')
  if (!isNumFn) for (let s = 0; s < slots; s++) if (!numSet.has(s)) types[s] = 'bad'
  const ctx: BitCtx = { isNumFn, numSlots: numSet, numFns, functions, types, changed: true }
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
  const res = { i32: [] as number[], u32: [] as number[], bit32: [] as number[] }
  for (let s = 0; s < slots; s++) {
    if (types[s] === 'u31' || types[s] === 'i32') res.i32.push(s)
    else if (types[s] === 'u32') res.u32.push(s)
    else if (types[s] === 'bit32') res.bit32.push(s)
  }
  return res
}

export function analyzeNativeTypes(
  functions: readonly Compiled[],
  opts: NativeTypeOpts,
): NativeMeta {
  const numFnSet = findNumFns(functions)
  const perFn = functions.map((fn) => analyzeFnSlots(fn, functions, numFnSet, opts.hasBigInt))
  const intFn = functions.map((fn, id) =>
    analyzeFnIntSlots(fn, functions, numFnSet, perFn[id].num, numFnSet.has(id)),
  )
  return {
    numFns: [...numFnSet].sort((a, b) => a - b),
    numSlots: perFn.map((r) => r.num),
    primSlots: perFn.map((r) => r.prim),
    i32Slots: intFn.map((r) => r.i32),
    u32Slots: intFn.map((r) => r.u32),
    bit32Slots: intFn.map((r) => r.bit32),
  }
}
