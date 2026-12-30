import type { Compiled, IR, NativeMeta } from './ir.ts'
import {
  analyzeFnIntSlots,
  arithBinaryOps,
  detectProxy,
  eqBinaryOps,
  isIR,
  isNativeMathArity,
  loopCoreEnd,
  type PureVal,
  pureBoolBuiltins1,
  pureNumBuiltins0,
  relBinaryOps,
  seedFnRetKind,
  seqDefinitelyReturns,
  words,
} from './type-infer-int.ts'

export type NativeTypeOpts = {
  readonly hasBigInt: boolean
  readonly hasSymbol: boolean
  readonly hasProxy?: boolean
}

type PrimVal = 'num' | 'bool' | 'prim_other' | 'lit_str' | 'prim_mix'
type ValType = 'unseen' | PrimVal | 'str' | 'arr' | 'any'
type FnSlots = { num: number[]; bool: number[]; prim: number[]; str: number[]; arr: number[] }
type ResolvedOpts = { hasBigInt: boolean; hasSymbol: boolean; hasProxy: boolean }
type PureSets = { numFns: ReadonlySet<number>; boolFns: ReadonlySet<number> }

const numBuiltins = words(
  'date_now date_UTC date_parse perf_now perf_timeOrigin buffer_byteLength buffer_compare buffer_poolSize buffer_kMaxLength buffer_kStringMaxLength global_Number global_parseInt number_parseInt global_parseFloat number_parseFloat process_pid process_uptime os_totalmem os_freemem os_uptime os_availableParallelism net_isIP zlib_crc32 wt_threadId',
)
const boolBuiltins = words(
  'global_Boolean global_isNaN global_isFinite number_isNaN number_isFinite number_isInteger number_isSafeInteger object_hasOwn object_is object_isFrozen object_isSealed object_isExtensible buffer_isBuffer buffer_isEncoding buffer_isAscii buffer_isUtf8 arraybuffer_isView json_isRawJSON error_isError url_canParse fs_existsSync path_isAbsolute posix_isAbsolute win32_isAbsolute path_matchesGlob posix_matchesGlob win32_matchesGlob net_isIPv4 net_isIPv6 net_blocklist_isBlockList mod_isBuiltin tty_isatty wt_isMainThread util_isDeepStrictEqual crypto_timingSafeEqual dc_hasSubscribers',
)
const strBuiltins = words('global_String string_fromCharCode string_fromCodePoint')
const boolOps = words(
  '! == != === !== < <= > >= in delete instance isArray hasPriv isError isDomException isEventTarget isObjectInstance isBuffer isTextEncoder isTextDecoder isEvent isCustomEvent isBlob isFile isCryptoKey isErrorNamed isKind isTypedArray isStream isWebStream isTagged',
)
const baseDisq1 = words('write invoke stepCell stepField tryDispose delete')
const baseDisq3 = words('getPriv setPriv callPriv stepPriv hasPriv target')
const stepOtherOps = words('stepGlobal stepCell stepField stepPriv')
const singleExprStmts = words('return throw discard globalInit globalSet')
const multiExprStmts = words('write define defineOwn setPriv')

const isStrType = (t: ValType): boolean => t === 'lit_str' || t === 'str'
const isNonStrPrim = (t: ValType): boolean => t === 'num' || t === 'bool' || t === 'prim_other'
const isPrimOrStr = (t: ValType): boolean => isStrType(t) || isNonStrPrim(t) || t === 'prim_mix'

function joinType(a: ValType, b: ValType): ValType {
  if (a === 'unseen') return b
  if (b === 'unseen' || a === b) return a
  if (a === 'any' || b === 'any' || a === 'arr' || b === 'arr') return 'any'
  if (a === 'str' || b === 'str') return a === 'lit_str' || b === 'lit_str' ? 'str' : 'any'
  return 'prim_mix'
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

function findPureFns(fns: readonly Compiled[]) {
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

type SlotFacts = { n: number; init: boolean[]; hard: boolean[]; prim: boolean[]; sw: boolean[] }

type SlotCtx = {
  slots: number
  types: ValType[]
  f: SlotFacts
  pure: PureSets
  fns: readonly Compiled[]
  opts: ResolvedOpts
  changed: boolean
}

function collectSlotFacts(ir: IR, inSw: boolean, f: SlotFacts): void {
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

function updateSlot(slot: number, valueType: ValType, ctx: SlotCtx): void {
  if (slot < 0 || slot >= ctx.slots) return
  const next = joinType(ctx.types[slot], valueType)
  if (next !== ctx.types[slot]) {
    ctx.types[slot] = next
    ctx.changed = true
  }
}

const inferChild = (n: unknown, ctx: SlotCtx): ValType => (isIR(n) ? inferSlotExpr(n, ctx) : 'any')
const visitStmtChild = (node: unknown, ctx: SlotCtx): void => {
  if (isIR(node)) visitSlotStmt(node, ctx)
}
const visitAll = (ir: IR, start: number, ctx: SlotCtx, res: ValType = 'any'): ValType => {
  for (let i = start; i < ir.length; i++) inferChild(ir[i], ctx)
  return res
}

function isLengthGet(ir: IR, bt: ValType, ctx: SlotCtx): boolean {
  const [, base, key] = ir
  if (ir.length !== 3 || ctx.opts.hasProxy || !isIR(base) || !isIR(key)) return false
  if (base[0] !== 'local' || typeof base[1] !== 'number') return false
  if (base[1] < 0 || base[1] >= ctx.slots || ctx.f.sw[base[1]]) return false
  return key[0] === 'str' && key[1] === 'length' && (isStrType(bt) || bt === 'arr')
}

function inferSlotCall(ir: IR, ctx: SlotCtx): ValType {
  const c = ir[1]
  const m = typeof c === 'number' && ir.length - 2 === ctx.fns[c]?.[0]
  const ret: ValType =
    m && ctx.pure.numFns.has(c) ? 'num' : m && ctx.pure.boolFns.has(c) ? 'bool' : 'any'
  let ok = ret !== 'any'
  for (let i = 2; i < ir.length; i++) {
    const arg = ir[i]
    const t = inferChild(arg, ctx)
    if (!isIR(arg) || arg[0] === 'spread' || t !== 'num') ok = false
  }
  return ok ? ret : 'any'
}

function inferSlotSpecialExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === '?:' || op === 'lazy') {
    if (op === '?:') inferChild(ir[1], ctx)
    return joinType(inferChild(ir[2], ctx), inferChild(ir[3], ctx))
  }
  if (op === 'guard') {
    inferChild(ir[2], ctx)
    return joinType('prim_other', inferChild(ir[3], ctx))
  }
  if (op === 'seq') {
    for (let i = 1; i < ir.length - 1; i++) visitStmtChild(ir[i], ctx)
    return inferChild(ir[ir.length - 1], ctx)
  }
  if (op === 'array') return visitAll(ir, 1, ctx, ctx.opts.hasProxy ? 'any' : 'arr')
  if (op === 'get') {
    const bt = inferChild(ir[1], ctx)
    inferChild(ir[2], ctx)
    return isLengthGet(ir, bt, ctx) ? 'num' : 'any'
  }
  if (op === 'call') return inferSlotCall(ir, ctx)
  if (op === 'builtin') {
    visitAll(ir, 2, ctx)
    const n = ir[1]
    if (typeof n !== 'string') return 'any'
    if (strBuiltins.has(n)) return 'str'
    return numBuiltins.has(n)
      ? 'num'
      : boolBuiltins.has(n) || n.startsWith('util_types_')
        ? 'bool'
        : 'any'
  }
  return visitAll(ir, 1, ctx)
}

function inferSlotExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === 'num' || op === 'special') return 'num'
  if (op === 'bool') return 'bool'
  if (op === 'null' || op === 'undefined') return 'prim_other'
  if (op === 'str') return 'lit_str'
  if (op === 'typeof') return visitAll(ir, 1, ctx, 'lit_str')
  if (op === 'local') {
    const s = ir[1]
    return typeof s === 'number' && s >= 0 && s < ctx.slots && ctx.types[s] !== 'unseen'
      ? ctx.types[s]
      : 'any'
  }
  if (op === 'stepLocal') {
    const s = ir[1]
    if (typeof s !== 'number' || s < 0 || s >= ctx.slots) return ctx.opts.hasBigInt ? 'any' : 'num'
    const res: ValType = ctx.opts.hasBigInt && !isPrimOrStr(ctx.types[s]) ? 'any' : 'num'
    updateSlot(s, res, ctx)
    return res
  }
  if (op === 'neg' || op === 'pos' || op === '~')
    return op === 'pos' || !ctx.opts.hasBigInt || isPrimOrStr(inferChild(ir[1], ctx))
      ? 'num'
      : 'any'
  if (op === '+' || arithBinaryOps.has(op)) {
    const lt = inferChild(ir[1], ctx)
    const rt = inferChild(ir[2], ctx)
    if (op === '+') {
      if (isNonStrPrim(lt) && isNonStrPrim(rt)) return 'num'
      const strConcat = (isStrType(lt) && isPrimOrStr(rt)) || (isStrType(rt) && isPrimOrStr(lt))
      return !ctx.opts.hasSymbol && strConcat ? 'str' : 'any'
    }
    return op === '>>>' || !ctx.opts.hasBigInt || (isPrimOrStr(lt) && isPrimOrStr(rt))
      ? 'num'
      : 'any'
  }
  if (boolOps.has(op)) return visitAll(ir, 1, ctx, 'bool')
  if (op === 'void' || op === 'log') return visitAll(ir, 1, ctx, 'prim_other')
  if (op === 'math') return visitAll(ir, 2, ctx, 'num')
  if (stepOtherOps.has(op)) return visitAll(ir, 1, ctx, ctx.opts.hasBigInt ? 'any' : 'num')
  return inferSlotSpecialExpr(ir, ctx)
}

function visitSlotStmt(stmt: IR, ctx: SlotCtx): void {
  const op = stmt[0]
  if (op === 'block') for (let i = 1; i < stmt.length; i++) visitStmtChild(stmt[i], ctx)
  else if (op === 'init' || op === 'set') {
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
  } else if (op === 'labeled') visitStmtChild(stmt[2], ctx)
  else if (op === 'switch') {
    inferChild(stmt[1], ctx)
    for (let i = 2; i < stmt.length; i++) {
      const br = stmt[i]
      if (!isIR(br)) continue
      if (isIR(br[1]) && br[1][0] !== 'none') inferSlotExpr(br[1], ctx)
      visitStmtChild(br[2], ctx)
    }
  } else if (singleExprStmts.has(op))
    inferChild(stmt[op === 'globalInit' || op === 'globalSet' ? 2 : 1], ctx)
  else if (multiExprStmts.has(op)) visitAll(stmt, 1, ctx)
  else if (op !== 'stop' && op !== 'next' && op !== 'initialize') inferSlotExpr(stmt, ctx)
}

function analyzeFnSlots(fn: Compiled, fns: readonly Compiled[], p: PureSets, o: ResolvedOpts) {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [] }
  if (fn.length !== 3 || fn[1] <= 0) return res
  const [, slots, body] = fn
  const flags = () => new Array<boolean>(slots).fill(false)
  const f: SlotFacts = { n: slots, init: flags(), hard: flags(), prim: flags(), sw: flags() }
  for (const stmt of body) collectSlotFacts(stmt, false, f)
  const types = new Array<ValType>(slots).fill('unseen')
  for (let s = 0; s < slots; s++) if (f.hard[s] || !f.init[s]) types[s] = 'any'
  const ctx: SlotCtx = { slots, types, f, pure: p, fns, opts: o, changed: true }
  while (ctx.changed) {
    ctx.changed = false
    for (const stmt of body) visitSlotStmt(stmt, ctx)
  }
  for (let s = 0; s < slots; s++) {
    if (f.hard[s] || !f.init[s]) continue
    const t = types[s]
    if (!f.prim[s]) {
      if (t === 'num') res.num.push(s)
      else if (t === 'bool') res.bool.push(s)
      else if (t === 'prim_other' || t === 'lit_str' || t === 'prim_mix') res.prim.push(s)
    }
    if (!f.sw[s]) {
      if (isStrType(t)) res.str.push(s)
      else if (t === 'arr' && !o.hasProxy) res.arr.push(s)
    }
  }
  return res
}

function extractPureFnSlots(slots: number, m: ReadonlyMap<number, PureVal>): FnSlots {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [] }
  for (let s = 0; s < slots; s++) if (m.has(s)) res[m.get(s) === 'num' ? 'num' : 'bool'].push(s)
  return res
}

export function analyzeNativeTypes(fns: readonly Compiled[], opts: NativeTypeOpts): NativeMeta {
  const resolved: ResolvedOpts = { ...opts, hasProxy: Boolean(opts.hasProxy) || detectProxy(fns) }
  const { numFns, boolFns, pureSlots } = findPureFns(fns)
  const pure: PureSets = { numFns, boolFns }
  const perFn = fns.map((fn, id) => {
    const m = pureSlots.get(id)
    return m ? extractPureFnSlots(fn[1], m) : analyzeFnSlots(fn, fns, pure, resolved)
  })
  const intFn = fns.map((fn, id) =>
    analyzeFnIntSlots(fn, fns, numFns, perFn[id].num, pureSlots.has(id)),
  )
  return {
    numFns: [...numFns].sort((a, b) => a - b),
    boolFns: [...boolFns].sort((a, b) => a - b),
    numSlots: perFn.map((r) => r.num),
    boolSlots: perFn.map((r) => r.bool),
    primSlots: perFn.map((r) => r.prim),
    i32Slots: intFn.map((r) => r.i32),
    u32Slots: intFn.map((r) => r.u32),
    bit32Slots: intFn.map((r) => r.bit32),
    strSlots: perFn.map((r) => r.str),
    arrSlots: perFn.map((r) => r.arr),
  }
}
