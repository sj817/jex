import type { Compiled, IR, NativeMeta } from './ir.ts'
import {
  analyzeFnIntSlots,
  arithBinaryOps,
  detectProxy,
  findEscapedFns,
  findPureFns,
  isIR,
  loopCoreEnd,
  type PureVal,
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
type FnSlots = {
  num: number[]
  bool: number[]
  prim: number[]
  str: number[]
  arr: number[]
  numArr: number[]
}
type ResolvedOpts = { hasBigInt: boolean; hasSymbol: boolean; hasProxy: boolean }
type PureSets = { numFns: ReadonlySet<number>; boolFns: ReadonlySet<number> }

const numBuiltins = words(
  'date_now date_UTC date_parse perf_now perf_timeOrigin buffer_byteLength buffer_compare buffer_poolSize buffer_kMaxLength buffer_kStringMaxLength global_Number global_parseInt number_parseInt global_parseFloat number_parseFloat process_pid process_uptime os_totalmem os_freemem os_uptime os_availableParallelism net_isIP zlib_crc32 wt_threadId',
)
const boolBuiltins = words(
  'global_Boolean global_isNaN global_isFinite number_isNaN number_isFinite number_isInteger number_isSafeInteger object_hasOwn object_is object_isFrozen object_isSealed object_isExtensible buffer_isBuffer buffer_isEncoding buffer_isAscii buffer_isUtf8 arraybuffer_isView json_isRawJSON error_isError url_canParse fs_existsSync path_isAbsolute posix_isAbsolute win32_isAbsolute path_matchesGlob posix_matchesGlob win32_matchesGlob net_isIPv4 net_isIPv6 net_blocklist_isBlockList mod_isBuiltin tty_isatty wt_isMainThread util_isDeepStrictEqual crypto_timingSafeEqual dc_hasSubscribers',
)
const strBuiltins = words('global_String string_fromCharCode string_fromCodePoint')
const strNumMethods = words('charCodeAt indexOf lastIndexOf search localeCompare')
const strBoolMethods = words('startsWith endsWith includes isWellFormed')
const strStrMethods = words(
  'repeat slice substring substr trim trimStart trimEnd trimLeft trimRight toLowerCase toUpperCase toLocaleLowerCase toLocaleUpperCase concat charAt padStart padEnd replace replaceAll toString valueOf toWellFormed normalize',
)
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

type SlotFacts = { n: number; init: boolean[]; hard: boolean[]; prim: boolean[]; sw: boolean[] }

type InterInfo = {
  readonly escaped: ReadonlySet<number>
  readonly badGlobals: ReadonlySet<number>
  readonly called: boolean[]
  readonly params: ValType[][]
  readonly rets: ValType[]
  readonly globals: Map<number, ValType>
  readonly frozen: boolean
  changed: boolean
}

type SlotCtx = {
  fnId: number
  slots: number
  types: ValType[]
  f: SlotFacts
  pure: PureSets
  fns: readonly Compiled[]
  opts: ResolvedOpts
  inter: InterInfo
  changed: boolean
}

const promoteCrossFn = (t: ValType): ValType => (t === 'lit_str' ? 'str' : t)
const isNonNullish = (t: ValType): boolean =>
  t === 'num' || t === 'bool' || isStrType(t) || t === 'arr'

function updateGlobal(g: unknown, t: ValType, inter: InterInfo): void {
  if (inter.frozen || typeof g !== 'number' || g < 0 || t === 'unseen') return
  const incoming = inter.badGlobals.has(g) ? 'any' : promoteCrossFn(t)
  const prev = inter.globals.get(g) ?? 'unseen'
  const next = joinType(prev, incoming)
  if (next !== prev) {
    inter.globals.set(g, next)
    inter.changed = true
  }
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
  if (ir.length !== 3 || !isIR(base) || !isIR(key)) return false
  if (key[0] !== 'str' || key[1] !== 'length') return false
  if (base[0] === 'str') return true
  if (base[0] !== 'local' || typeof base[1] !== 'number') return false
  if (base[1] < 0 || base[1] >= ctx.slots || ctx.f.sw[base[1]]) return false
  return isStrType(bt) || (!ctx.opts.hasProxy && bt === 'arr')
}

function recordCallArgs(target: number, args: readonly unknown[], ctx: SlotCtx): ValType[] {
  const argTypes: ValType[] = []
  let hasSpread = false
  for (const arg of args) {
    if (isIR(arg) && arg[0] === 'spread') {
      inferChild(arg[1], ctx)
      argTypes.push('any')
      hasSpread = true
    } else argTypes.push(inferChild(arg, ctx))
  }
  const inter = ctx.inter
  if (inter.frozen || target <= 0 || target >= ctx.fns.length) return argTypes
  if (!inter.called[target]) {
    inter.called[target] = true
    inter.changed = true
  }
  if (inter.escaped.has(target)) return argTypes
  const p = inter.params[target]
  for (let k = 0; k < p.length; k++) {
    const incoming: ValType = hasSpread
      ? 'any'
      : k < argTypes.length
        ? promoteCrossFn(argTypes[k])
        : 'prim_other'
    if (incoming === 'unseen') continue
    const next = joinType(p[k], incoming)
    if (next !== p[k]) {
      p[k] = next
      inter.changed = true
    }
  }
  return argTypes
}

function inferSlotCall(ir: IR, ctx: SlotCtx): ValType {
  const c = ir[1]
  const args = ir.slice(2)
  const argTypes = recordCallArgs(typeof c === 'number' ? c : -1, args, ctx)
  if (typeof c !== 'number' || c <= 0 || c >= ctx.fns.length) return 'any'
  const m = args.length === ctx.fns[c][0]
  const pureRet: ValType =
    m && ctx.pure.numFns.has(c) ? 'num' : m && ctx.pure.boolFns.has(c) ? 'bool' : 'any'
  if (
    pureRet !== 'any' &&
    args.every((a, i) => isIR(a) && a[0] !== 'spread' && argTypes[i] === 'num')
  )
    return pureRet
  const ret = ctx.inter.rets[c]
  if (ret !== 'unseen') return ret
  return !ctx.inter.frozen && !ctx.inter.escaped.has(c) ? 'unseen' : 'any'
}

function inferSlotSpecialExpr(ir: IR, ctx: SlotCtx): ValType {
  const op = ir[0]
  if (op === '?:' || op === 'lazy') {
    if (op === '?:') inferChild(ir[1], ctx)
    const lt = inferChild(ir[2], ctx)
    const rt = inferChild(ir[3], ctx)
    if (op === 'lazy' && (ir[1] === '??' || ir[1] === 'default')) {
      if (isNonNullish(lt)) return lt
      if (ir[1] === '??' && lt === 'prim_other') return rt
    }
    return joinType(lt, rt)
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
  if (op === 'method') {
    const name = ir[1]
    const bt = inferChild(ir[2], ctx)
    visitAll(ir, 3, ctx)
    if (typeof name === 'string' && isStrType(bt)) {
      if (strNumMethods.has(name)) return 'num'
      if (strBoolMethods.has(name)) return 'bool'
      if (strStrMethods.has(name)) return 'str'
      if (name === 'split' && !ctx.opts.hasProxy) return 'arr'
    }
    if (name === 'push' && bt === 'arr' && !ctx.opts.hasProxy) return 'num'
    return 'any'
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
  if (op === 'parameter') {
    const idx = ir[1]
    const pt = typeof idx === 'number' ? ctx.inter.params[ctx.fnId]?.[idx] : undefined
    return pt && pt !== 'unseen' ? pt : 'any'
  }
  if (op === 'global') {
    const g = ir[1]
    if (typeof g !== 'number' || ctx.inter.badGlobals.has(g)) return 'any'
    const gt = ctx.inter.globals.get(g)
    return gt && gt !== 'unseen' ? gt : 'any'
  }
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
  if (stepOtherOps.has(op)) {
    const res: ValType = ctx.opts.hasBigInt ? 'any' : 'num'
    if (op === 'stepGlobal') updateGlobal(ir[1], res, ctx.inter)
    return visitAll(ir, 1, ctx, res)
  }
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
  } else if (singleExprStmts.has(op)) {
    const isGlob = op === 'globalInit' || op === 'globalSet'
    const t = inferChild(stmt[isGlob ? 2 : 1], ctx)
    if (isGlob) updateGlobal(stmt[1], t, ctx.inter)
    else if (op === 'return' && !ctx.inter.frozen && ctx.fnId > 0 && t !== 'unseen') {
      const next = joinType(ctx.inter.rets[ctx.fnId], promoteCrossFn(t))
      if (next !== ctx.inter.rets[ctx.fnId]) {
        ctx.inter.rets[ctx.fnId] = next
        ctx.inter.changed = true
      }
    }
  } else if (multiExprStmts.has(op)) visitAll(stmt, 1, ctx)
  else if (op !== 'stop' && op !== 'next' && op !== 'initialize') inferSlotExpr(stmt, ctx)
}

function hasLocalRef(ir: IR, slot: number): boolean {
  if (ir[0] === 'local' && ir[1] === slot) return true
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch) && hasLocalRef(ch, slot)) return true
  }
  return false
}

function collectNumArrInits(ir: IR, cands: Set<number>, initCount: number[], ctx: SlotCtx): void {
  const op = ir[0]
  if (op === 'init' && typeof ir[1] === 'number' && cands.has(ir[1])) {
    const s = ir[1]
    initCount[s]++
    const rhs = ir[2]
    const ok =
      initCount[s] === 1 &&
      isIR(rhs) &&
      rhs[0] === 'array' &&
      !hasLocalRef(rhs, s) &&
      rhs.slice(1).every((el) => isIR(el) && el[0] !== 'spread' && inferSlotExpr(el, ctx) === 'num')
    if (!ok) cands.delete(s)
  } else if ((op === 'set' || op === 'stepLocal') && typeof ir[1] === 'number') {
    cands.delete(ir[1])
  }
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch)) collectNumArrInits(ch, cands, initCount, ctx)
  }
}

function verifyNumArrUses(ir: IR, cands: Set<number>, ctx: SlotCtx): void {
  if (cands.size === 0) return
  const op = ir[0]
  const localCand = (n: unknown): number =>
    isIR(n) && n[0] === 'local' && typeof n[1] === 'number' && cands.has(n[1]) ? n[1] : -1
  if (op === 'local' && typeof ir[1] === 'number') {
    cands.delete(ir[1])
    return
  }
  if (op === 'init' && typeof ir[1] === 'number' && cands.has(ir[1]) && isIR(ir[2])) {
    for (let i = 1; i < ir[2].length; i++) {
      const ch = ir[2][i]
      if (isIR(ch)) verifyNumArrUses(ch, cands, ctx)
    }
    return
  }
  if (op === 'get' && ir.length === 3 && localCand(ir[1]) >= 0) {
    const key = ir[2]
    if (isIR(key) && key[0] === 'str' && key[1] === 'length') return
    if (isIR(key) && inferSlotExpr(key, ctx) === 'num') {
      verifyNumArrUses(key, cands, ctx)
      return
    }
  }
  if (op === 'write' && ir.length === 4 && localCand(ir[1]) >= 0) {
    const key = ir[2]
    const val = ir[3]
    if (
      isIR(key) &&
      isIR(val) &&
      inferSlotExpr(key, ctx) === 'num' &&
      inferSlotExpr(val, ctx) === 'num'
    ) {
      verifyNumArrUses(key, cands, ctx)
      verifyNumArrUses(val, cands, ctx)
      return
    }
  }
  if (op === 'method' && typeof ir[1] === 'string' && localCand(ir[2]) >= 0) {
    if (ir[1] === 'pop' && ir.length === 3) return
    if (
      ir[1] === 'push' &&
      ir.slice(3).every((a) => isIR(a) && a[0] !== 'spread' && inferSlotExpr(a, ctx) === 'num')
    ) {
      for (let i = 3; i < ir.length; i++) {
        const ch = ir[i]
        if (isIR(ch)) verifyNumArrUses(ch, cands, ctx)
      }
      return
    }
  }
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch)) verifyNumArrUses(ch, cands, ctx)
  }
}

function findNumArrSlots(
  arity: number,
  slots: number,
  body: readonly IR[],
  arrSlots: readonly number[],
  ctx: SlotCtx,
): number[] {
  if (arrSlots.length === 0 || ctx.opts.hasProxy) return []
  const cands = new Set<number>()
  for (const s of arrSlots) if (s >= arity) cands.add(s)
  if (cands.size === 0) return []
  const initCount = new Array<number>(slots).fill(0)
  for (const stmt of body) collectNumArrInits(stmt, cands, initCount, ctx)
  for (const s of [...cands]) if (initCount[s] !== 1) cands.delete(s)
  for (const stmt of body) verifyNumArrUses(stmt, cands, ctx)
  return arrSlots.filter((s) => cands.has(s))
}

function analyzeFnSlots(
  fnId: number,
  fn: Compiled,
  fns: readonly Compiled[],
  p: PureSets,
  o: ResolvedOpts,
  inter: InterInfo,
) {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [], numArr: [] }
  if (fn.length !== 3) return res
  const [arity, slots, body] = fn
  if (!inter.frozen && fnId > 0 && !seqDefinitelyReturns(body)) {
    const next = joinType(inter.rets[fnId], 'prim_other')
    if (next !== inter.rets[fnId]) {
      inter.rets[fnId] = next
      inter.changed = true
    }
  }
  const flags = () => new Array<boolean>(slots).fill(false)
  const f: SlotFacts = { n: slots, init: flags(), hard: flags(), prim: flags(), sw: flags() }
  for (const stmt of body) collectSlotFacts(stmt, false, f)
  const types = new Array<ValType>(slots).fill('unseen')
  for (let s = 0; s < slots; s++) if (f.hard[s] || !f.init[s]) types[s] = 'any'
  const ctx: SlotCtx = { fnId, slots, types, f, pure: p, fns, opts: o, inter, changed: true }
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
  if (inter.frozen) res.numArr = findNumArrSlots(arity, slots, body, res.arr, ctx)
  return res
}

function extractPureFnSlots(slots: number, m: ReadonlyMap<number, PureVal>): FnSlots {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [], numArr: [] }
  for (let s = 0; s < slots; s++) if (m.has(s)) res[m.get(s) === 'num' ? 'num' : 'bool'].push(s)
  return res
}

function buildInterInfo(
  fns: readonly Compiled[],
  pure: PureSets,
  resolved: ResolvedOpts,
): InterInfo {
  const { escaped, badGlobals } = findEscapedFns(fns)
  const params = fns.map((fn, id) =>
    new Array<ValType>(fn[0]).fill(escaped.has(id) ? 'any' : 'unseen'),
  )
  const rets = fns.map((_, id): ValType => (id === 0 ? 'any' : 'unseen'))
  const called = fns.map((_, id) => id === 0 || escaped.has(id))
  const globals = new Map<number, ValType>()
  const inter: InterInfo = {
    escaped,
    badGlobals,
    called,
    params,
    rets,
    globals,
    frozen: false,
    changed: true,
  }
  for (let pass = 0; pass < 8 && inter.changed; pass++) {
    inter.changed = false
    for (let id = 0; id < fns.length; id++) {
      if (!called[id] || fns[id].length !== 3) continue
      analyzeFnSlots(id, fns[id], fns, pure, resolved, inter)
    }
  }
  if (inter.changed) globals.clear()
  for (let id = 0; id < fns.length; id++) {
    if (inter.changed) {
      params[id].fill('any')
      rets[id] = 'any'
      continue
    }
    for (let k = 0; k < params[id].length; k++)
      if (params[id][k] === 'unseen') params[id][k] = 'any'
    if (rets[id] === 'unseen') rets[id] = 'any'
  }
  return { ...inter, frozen: true, changed: false }
}

export function analyzeNativeTypes(fns: readonly Compiled[], opts: NativeTypeOpts): NativeMeta {
  const resolved: ResolvedOpts = { ...opts, hasProxy: Boolean(opts.hasProxy) || detectProxy(fns) }
  const { numFns, boolFns, pureSlots } = findPureFns(fns)
  const pure: PureSets = { numFns, boolFns }
  const inter = buildInterInfo(fns, pure, resolved)
  const perFn = fns.map((fn, id) => {
    const m = pureSlots.get(id)
    return m ? extractPureFnSlots(fn[1], m) : analyzeFnSlots(id, fn, fns, pure, resolved, inter)
  })
  const intFn = fns.map((fn, id) =>
    analyzeFnIntSlots(
      fn,
      fns,
      numFns,
      perFn[id].num,
      pureSlots.has(id),
      perFn[id].str,
      perFn[id].arr,
    ),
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
    numArrSlots: perFn.map((r) => r.numArr),
  }
}
