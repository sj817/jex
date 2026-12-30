import { type Compiled, type IR, isIR, isNativeMathArity, loopCoreEnd, words } from './ir.ts'

export type OptFlags = {
  readonly noArc: boolean
  readonly hasProxy: boolean
  readonly hasBigInt: boolean
  readonly hasSymbol: boolean
  readonly hasAccessorsOrProtoTrap: boolean
}

export const OBJECT_PROTO_KEYS = words(
  '__proto__ constructor toString valueOf toLocaleString hasOwnProperty isPrototypeOf propertyIsEnumerable __defineGetter__ __defineSetter__ __lookupGetter__ __lookupSetter__',
)

export const localOf = (n: unknown): number =>
  isIR(n) && n[0] === 'local' && typeof n[1] === 'number' ? n[1] : -1

export const strOf = (n: unknown): string | null =>
  isIR(n) && n[0] === 'str' && typeof n[1] === 'string' ? n[1] : null

export const sameKeySet = (a: ReadonlySet<string>, b: ReadonlySet<string>): boolean =>
  a.size === b.size && [...a].every((k) => b.has(k))

export function hasSlotOp(ir: IR, slot: number, ops: ReadonlySet<string>): boolean {
  if (ops.has(ir[0]) && ir[1] === slot) return true
  for (let i = 1; i < ir.length; i++)
    if (isIR(ir[i]) && hasSlotOp(ir[i] as IR, slot, ops)) return true
  return false
}

const protoTrapBuiltins = words(
  'object_defineProperty object_defineProperties reflect_defineProperty object_setPrototypeOf reflect_setPrototypeOf proto_object proto_array',
)
const symbolBuiltins = words(
  'global_Symbol object_getOwnPropertySymbols iter_from reflect_ownKeys events_addAbortListener events_on events_errorMonitor events_captureRejectionSymbol wt_SHARE_ENV array_fromAsync tp_setInterval fsp_watch fsp_open fsp_opendir fs_opendirSync fs_mkdtempDisposableSync fsp_mkdtempDisposable',
)
const statBigIntBuiltins = words('fs_statSync fs_lstatSync fs_fstatSync fsp_stat fsp_lstat')
const bigIntBuiltinRe =
  /^(global_BigInt|bigint_|process_hrtime_bigint|ta_bigu?int64_|sqlite_|crypto_.*Prime)/

export function scanOptFlags(
  functions: readonly Compiled[],
  noArc: boolean,
  hasAccessors: boolean,
): OptFlags {
  let hasProxy = false
  let hasBigInt = false
  let hasSymbol = false
  let hasTrap = hasAccessors
  const walk = (ir: IR): void => {
    const op = ir[0]
    if (op === 'bigint') hasBigInt = true
    else if (op === 'tryDispose') hasSymbol = true
    else if (op === 'str' && typeof ir[1] === 'string' && ir[1].startsWith('\x00')) hasTrap = true
    else if (op === 'builtin' && typeof ir[1] === 'string') {
      const b = ir[1]
      if (b.startsWith('proxy_')) hasProxy = true
      if (protoTrapBuiltins.has(b)) hasTrap = true
      if (bigIntBuiltinRe.test(b) || (ir.length >= 4 && statBigIntBuiltins.has(b))) hasBigInt = true
      if (/^(symbol_|dispose_|sqlite_)/.test(b) || symbolBuiltins.has(b)) hasSymbol = true
    } else if (op === 'method' && typeof ir[1] === 'string') {
      if (/^(read|write|get|set)Big/.test(ir[1]) || (ir[1] === 'stat' && ir.length >= 4))
        hasBigInt = true
      if (ir[1] === 'take' || ir[1] === 'drop' || ir[1] === 'toArray') hasSymbol = true
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) walk(ir[i] as IR)
  }
  for (const fn of functions) {
    for (const s of fn[2]) walk(s)
    for (const st of fn[3] ?? []) for (const s of st[2]) walk(s)
  }
  return { noArc, hasProxy, hasBigInt, hasSymbol, hasAccessorsOrProtoTrap: hasTrap }
}

export function visitControlStmt(
  st: IR,
  onExpr: (e: IR) => IR | undefined,
  onStmt: (s: IR) => IR | undefined,
): boolean {
  const op = st[0]
  const apply = (arr: IR, i: number, fn: (x: IR) => IR | undefined): void => {
    const next = isIR(arr[i]) ? fn(arr[i] as IR) : undefined
    if (next !== undefined) arr[i] = next
  }
  if (op === 'if' || op === 'while' || op === 'do') {
    apply(st, 1, onExpr)
    apply(st, 2, onStmt)
    if ((op === 'if' ? st.length : loopCoreEnd(st)) === 4) apply(st, 3, onStmt)
  } else if (op === 'each' || op === 'tryDispose') {
    const ei = op === 'each' ? 2 : 1
    apply(st, ei, onExpr)
    apply(st, ei + 1, onStmt)
  } else if (op === 'try') {
    for (let i = 1; i <= 3; i++)
      if (isIR(st[i]) && (st[i] as IR)[0] !== 'none') apply(st, i, onStmt)
  } else if (op === 'labeled') apply(st, 2, onStmt)
  else if (op === 'switch') {
    apply(st, 1, onExpr)
    for (let i = 2; i < st.length; i++) {
      const br = st[i]
      if (!isIR(br)) continue
      if (isIR(br[1]) && br[1][0] !== 'none') apply(br, 1, onExpr)
      apply(br, 2, onStmt)
    }
  } else return false
  return true
}

const litOps = words('num special str bool null undefined')
const safeUnary = words('! typeof void isArray')
const arithUnary = words('neg pos ~')
const safeBinary = words('=== !==')
const arithBinary = words('+ - * / % ** & | ^ << >> >>> < <= > >= == !=')
const lazyKinds = words('&& || ?? default')

type CalleeInfo = {
  readonly arity: number
  readonly slots: number
  readonly paramAliases: ReadonlyMap<number, number>
  readonly bodyStmts: readonly IR[]
  readonly retExpr: IR
  readonly isExprBody: boolean
  readonly paramUses: readonly number[]
  readonly exactLinearParams: boolean
  readonly reqNonNullObjParams: ReadonlySet<number>
  readonly returnsObjOrArr: boolean
  readonly nodeCount: number
}

const cloneIR = (ir: IR): IR => [ir[0], ...ir.slice(1).map((c) => (isIR(c) ? cloneIR(c) : c))] as IR
const countNodes = (ir: IR): number =>
  ir.slice(1).reduce<number>((n, c) => n + (isIR(c) ? countNodes(c) : 0), 1)

function buildCallOrder(functions: readonly Compiled[]): { order: number[]; cyclic: Set<number> } {
  const n = functions.length
  const edges: Set<number>[] = Array.from({ length: n }, () => new Set())
  const collect = (ir: IR, from: number): void => {
    if (ir[0] === 'call' && typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < n)
      edges[from].add(ir[1])
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) collect(ir[i] as IR, from)
  }
  for (let id = 0; id < n; id++) {
    for (const s of functions[id][2]) collect(s, id)
    for (const st of functions[id][3] ?? []) for (const s of st[2]) collect(s, id)
  }
  const cyclic = new Set<number>()
  for (let s = 1; s < n; s++) {
    const seen = new Set<number>()
    const stack = [...edges[s]]
    for (let cur = stack.pop(); cur !== undefined; cur = stack.pop()) {
      if (cur === s) {
        cyclic.add(s)
        break
      }
      if (!seen.has(cur)) {
        seen.add(cur)
        stack.push(...edges[cur])
      }
    }
  }
  const visited = new Array<boolean>(n).fill(false)
  const order: number[] = []
  const dfs = (u: number): void => {
    if (visited[u]) return
    visited[u] = true
    for (const v of edges[u]) dfs(v)
    order.push(u)
  }
  for (let id = 0; id < n; id++) dfs(id)
  return { order, cyclic }
}

const checkRange = (ir: IR, start: number, fn: (c: IR) => boolean): boolean =>
  ir.slice(start).every((c) => isIR(c) && fn(c))

function isPlainObjOrArrLit(ir: IR): boolean {
  if (ir[0] === 'array') return checkRange(ir, 1, (c) => c[0] !== 'spread')
  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) return false
  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    if (k === null || k.startsWith('\x00')) return false
  }
  return true
}

type CalleeCheckCtx = {
  readonly arity: number
  readonly flags: OptFlags
  readonly paramAliases: ReadonlyMap<number, number>
  readonly objLocals: ReadonlySet<number>
  readonly reqObjParams: Set<number>
  readonly paramUses: number[]
}

function checkCalleeGet(ir: IR, ctx: CalleeCheckCtx): boolean {
  const f = ctx.flags
  if (f.hasAccessorsOrProtoTrap || f.hasProxy || f.hasBigInt || f.hasSymbol) return false
  if (ir.length !== 3 || !isIR(ir[1]) || !isIR(ir[2])) return false
  const [base, key] = [ir[1], ir[2]]
  const ks = strOf(key)
  const validKey =
    (ks !== null && !ks.startsWith('\x00') && !OBJECT_PROTO_KEYS.has(ks)) ||
    (key[0] === 'num' && typeof key[1] === 'number' && Number.isInteger(key[1]) && key[1] >= 0)
  if (!validKey) return false
  const ls = localOf(base)
  const pIdx =
    base[0] === 'parameter' && typeof base[1] === 'number'
      ? base[1]
      : ls >= 0
        ? (ctx.paramAliases.get(ls) ?? -1)
        : -1
  if (pIdx >= 0 && pIdx < ctx.arity) {
    ctx.reqObjParams.add(pIdx)
    ctx.paramUses[pIdx]++
    return true
  }
  if (ls >= 0) return ctx.objLocals.has(ls)
  return isPlainObjOrArrLit(base) && checkCalleeExpr(base, ctx)
}

function checkPureOps(ir: IR, numSafe: boolean, visit: (c: IR) => boolean): boolean {
  const op = ir[0]
  if (op === 'object') {
    if ((ir.length - 1) % 2 !== 0) return false
    for (let i = 1; i < ir.length; i += 2) {
      const k = strOf(ir[i])
      if (k === null || k.startsWith('\x00') || !isIR(ir[i + 1]) || !visit(ir[i + 1] as IR))
        return false
    }
    return true
  }
  if (op === 'array') return checkRange(ir, 1, (c) => c[0] !== 'spread' && visit(c))
  if (safeUnary.has(op) || (numSafe && arithUnary.has(op)))
    return ir.length === 2 && checkRange(ir, 1, visit)
  if (safeBinary.has(op) || (numSafe && arithBinary.has(op)))
    return ir.length === 3 && checkRange(ir, 1, visit)
  if (op === '?:') return ir.length === 4 && checkRange(ir, 1, visit)
  if (op === 'lazy')
    return (
      ir.length === 4 &&
      typeof ir[1] === 'string' &&
      lazyKinds.has(ir[1]) &&
      checkRange(ir, 2, visit)
    )
  return (
    op === 'math' &&
    numSafe &&
    typeof ir[1] === 'string' &&
    isNativeMathArity(ir[1], ir.length - 2) &&
    checkRange(ir, 2, (c) => c[0] !== 'spread' && visit(c))
  )
}

function checkCalleeExpr(ir: IR, ctx: CalleeCheckCtx): boolean {
  const op = ir[0]
  if (litOps.has(op)) return true
  if (op === 'parameter') {
    if (typeof ir[1] !== 'number' || ir[1] < 0 || ir[1] >= ctx.arity) return false
    ctx.paramUses[ir[1]]++
    return true
  }
  if (op === 'local') {
    if (typeof ir[1] !== 'number') return false
    const aliased = ctx.paramAliases.get(ir[1])
    if (aliased !== undefined) ctx.paramUses[aliased]++
    return true
  }
  const numSafe = !ctx.flags.hasBigInt && !ctx.flags.hasSymbol
  if (op === 'stepLocal')
    return (
      numSafe &&
      ir.length === 4 &&
      typeof ir[1] === 'number' &&
      !ctx.paramAliases.has(ir[1]) &&
      typeof ir[2] === 'boolean' &&
      typeof ir[3] === 'boolean'
    )
  if (op === 'get') return checkCalleeGet(ir, ctx)
  return checkPureOps(ir, numSafe, (c) => checkCalleeExpr(c, ctx))
}

function checkCalleeStmt(st: IR, ctx: CalleeCheckCtx): boolean {
  const op = st[0]
  if (op === 'init' || op === 'set')
    return (
      st.length === 3 && typeof st[1] === 'number' && isIR(st[2]) && checkCalleeExpr(st[2], ctx)
    )
  if (op === 'discard') return st.length === 2 && isIR(st[1]) && checkCalleeExpr(st[1], ctx)
  if (op === 'block') return checkRange(st, 1, (s) => checkCalleeStmt(s, ctx))
  return (
    op === 'if' &&
    (st.length === 3 || st.length === 4) &&
    isIR(st[1]) &&
    checkCalleeExpr(st[1], ctx) &&
    checkRange(st, 2, (s) => checkCalleeStmt(s, ctx))
  )
}

function paramsInExactOrder(ir: IR, arity: number, aliases: ReadonlyMap<number, number>): boolean {
  const order: number[] = []
  let ok = true
  const walk = (n: IR): void => {
    if (!ok) return
    if (n[0] === 'parameter' && typeof n[1] === 'number') order.push(n[1])
    else if (n[0] === 'local' && typeof n[1] === 'number') {
      const p = aliases.get(n[1])
      if (p !== undefined) order.push(p)
    } else if (n[0] === '?:' || n[0] === 'lazy') ok = false
    else for (let i = 1; i < n.length; i++) if (isIR(n[i])) walk(n[i] as IR)
  }
  walk(ir)
  return ok && order.length === arity && order.every((p, i) => p === i)
}

function analyzeCallee(fn: Compiled, id: number, flags: OptFlags): CalleeInfo | null {
  if (id < 1 || fn.length >= 4) return null
  const [arity, slots, body] = fn
  if (arity > 6 || slots > 12 || body.length === 0) return null
  const nodeCount = body.reduce((acc, s) => acc + countNodes(s), 0)
  const last = body[body.length - 1]
  if (nodeCount > 45 || last[0] !== 'return' || last.length !== 2 || !isIR(last[1])) return null
  const mutated = new Set<number>()
  const markMut = (ir: IR): void => {
    if ((ir[0] === 'set' || ir[0] === 'stepLocal') && typeof ir[1] === 'number') mutated.add(ir[1])
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) markMut(ir[i] as IR)
  }
  for (const s of body) markMut(s)
  const paramAliases = new Map<number, number>()
  let lead = 0
  for (; lead < body.length - 1; lead++) {
    const st = body[lead]
    const p =
      st[0] === 'init' && st.length === 3 && isIR(st[2]) && st[2][0] === 'parameter' ? st[2][1] : -1
    if (
      typeof st[1] !== 'number' ||
      typeof p !== 'number' ||
      p < 0 ||
      p >= arity ||
      mutated.has(st[1]) ||
      paramAliases.has(st[1])
    )
      break
    paramAliases.set(st[1], p)
  }
  const bodyStmts = body.slice(lead, -1)
  const objLocals = new Set<number>()
  for (const st of bodyStmts) {
    if (
      st[0] === 'init' &&
      typeof st[1] === 'number' &&
      !mutated.has(st[1]) &&
      isIR(st[2]) &&
      isPlainObjOrArrLit(st[2])
    )
      objLocals.add(st[1])
  }
  const paramUses = new Array<number>(arity).fill(0)
  const reqObjParams = new Set<number>()
  const ctx: CalleeCheckCtx = { arity, flags, paramAliases, objLocals, reqObjParams, paramUses }
  if (!bodyStmts.every((s) => checkCalleeStmt(s, ctx)) || !checkCalleeExpr(last[1], ctx))
    return null
  return {
    arity,
    slots,
    paramAliases,
    bodyStmts,
    retExpr: last[1],
    isExprBody: bodyStmts.length === 0,
    paramUses,
    exactLinearParams:
      bodyStmts.length === 0 &&
      reqObjParams.size === 0 &&
      paramUses.every((c) => c === 1) &&
      paramsInExactOrder(last[1], arity, paramAliases),
    reqNonNullObjParams: reqObjParams,
    returnsObjOrArr: isPlainObjOrArrLit(last[1]),
    nodeCount,
  }
}

const isSideEffectFree = (ir: IR, flags: OptFlags): boolean =>
  litOps.has(ir[0]) ||
  ir[0] === 'local' ||
  ir[0] === 'parameter' ||
  checkPureOps(ir, !flags.hasBigInt && !flags.hasSymbol, (c) => isSideEffectFree(c, flags))

function isNonNullObjExpr(
  ir: unknown,
  objSlots: ReadonlySet<number>,
  callees: ReadonlyMap<number, CalleeInfo>,
): boolean {
  if (!isIR(ir)) return false
  const op = ir[0]
  if (isPlainObjOrArrLit(ir)) return true
  if (op === 'local' && typeof ir[1] === 'number') return objSlots.has(ir[1])
  if ((op === 'asObject' || op === 'asArray') && isIR(ir[1]))
    return isNonNullObjExpr(ir[1], objSlots, callees)
  if (op === 'call' && typeof ir[1] === 'number')
    return callees.get(ir[1])?.returnsObjOrArr === true
  if (op === '?:' && ir.length === 4)
    return isNonNullObjExpr(ir[2], objSlots, callees) && isNonNullObjExpr(ir[3], objSlots, callees)
  return op === 'seq' && ir.length >= 2 && isNonNullObjExpr(ir[ir.length - 1], objSlots, callees)
}

function findNonNullObjSlots(fn: Compiled, callees: ReadonlyMap<number, CalleeInfo>): Set<number> {
  const slots = fn[1]
  const inited = new Array<boolean>(slots).fill(false)
  const bad = new Array<boolean>(slots).fill(false)
  const assigns: IR[][] = Array.from({ length: slots }, () => [])
  const walk = (ir: IR): void => {
    const [op, s] = ir
    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'init' && isIR(ir[2])) {
        inited[s] = true
        assigns[s].push(ir[2])
      } else if (op === 'set' && isIR(ir[2])) assigns[s].push(ir[2])
      else if (op === 'stepLocal' || op === 'each' || op === 'guard') bad[s] = true
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) walk(ir[i] as IR)
  }
  for (const st of fn[2]) walk(st)
  const objSlots = new Set<number>()
  for (let s = 0; s < slots; s++) if (inited[s] && !bad[s] && assigns[s].length > 0) objSlots.add(s)
  for (let changed = true; changed; ) {
    changed = false
    for (const s of [...objSlots]) {
      if (!assigns[s].every((rhs) => isNonNullObjExpr(rhs, objSlots, callees))) {
        objSlots.delete(s)
        changed = true
      }
    }
  }
  return objSlots
}

function substIR(
  ir: IR,
  paramMap: readonly IR[],
  paramAliases: ReadonlyMap<number, number>,
  slotMap: ReadonlyMap<number, number>,
): IR {
  const op = ir[0]
  if (op === 'parameter' && typeof ir[1] === 'number' && ir[1] < paramMap.length)
    return cloneIR(paramMap[ir[1]])
  if (op === 'local' && typeof ir[1] === 'number') {
    const pIdx = paramAliases.get(ir[1])
    return pIdx !== undefined ? cloneIR(paramMap[pIdx]) : ['local', slotMap.get(ir[1]) ?? ir[1]]
  }
  const out: (string | number | boolean | IR)[] = [op]
  let start = 1
  if ((op === 'init' || op === 'set' || op === 'stepLocal') && typeof ir[1] === 'number') {
    out.push(slotMap.get(ir[1]) ?? ir[1])
    start = 2
  }
  for (let i = start; i < ir.length; i++) {
    const ch = ir[i]
    out.push(isIR(ch) ? substIR(ch, paramMap, paramAliases, slotMap) : ch)
  }
  return out as IR
}

type InlineCtx = {
  readonly fn: Compiled
  readonly callees: ReadonlyMap<number, CalleeInfo>
  readonly objSlots: Set<number>
  readonly flags: OptFlags
  addedNodes: number
}

function canInlineCall(callIr: IR, ctx: InlineCtx): CalleeInfo | null {
  if (callIr[0] !== 'call' || typeof callIr[1] !== 'number') return null
  const info = ctx.callees.get(callIr[1])
  if (!info || ctx.addedNodes + info.nodeCount > 400 || ctx.fn[1] + info.slots + info.arity > 256)
    return null
  const args = callIr.slice(2)
  if (!args.every((a) => isIR(a) && a[0] !== 'spread')) return null
  for (const p of info.reqNonNullObjParams) {
    if (p >= args.length || !isNonNullObjExpr(args[p], ctx.objSlots, ctx.callees)) return null
  }
  return info
}

function canDirectSubst(info: CalleeInfo, args: readonly IR[], flags: OptFlags): boolean {
  if (!info.isExprBody) return false
  if (info.exactLinearParams && args.length <= info.arity) return true
  if (!args.every((a) => isSideEffectFree(a, flags))) return false
  return info.paramUses.every(
    (u, i) => u <= 1 || i >= args.length || litOps.has(args[i][0]) || args[i][0] === 'local',
  )
}

function buildExpansion(
  info: CalleeInfo,
  args: readonly IR[],
  ctx: InlineCtx,
): { preStmts: IR[]; retExpr: IR } {
  const preStmts: IR[] = []
  const paramMap: IR[] = []
  const allPure = args.every((a) => isSideEffectFree(a, ctx.flags))
  for (let i = 0; i < info.arity; i++) {
    const a: IR = i < args.length ? args[i] : ['undefined']
    if (litOps.has(a[0]) || (a[0] === 'local' && allPure)) paramMap.push(a)
    else {
      const pSlot = ctx.fn[1]++
      preStmts.push(['init', pSlot, a])
      if (isNonNullObjExpr(a, ctx.objSlots, ctx.callees)) ctx.objSlots.add(pSlot)
      paramMap.push(['local', pSlot])
    }
  }
  for (let i = info.arity; i < args.length; i++) preStmts.push(['discard', args[i]])
  const slotMap = new Map<number, number>()
  for (let s = 0; s < info.slots; s++) if (!info.paramAliases.has(s)) slotMap.set(s, ctx.fn[1]++)
  for (const st of info.bodyStmts) preStmts.push(substIR(st, paramMap, info.paramAliases, slotMap))
  ctx.addedNodes += info.nodeCount
  return { preStmts, retExpr: substIR(info.retExpr, paramMap, info.paramAliases, slotMap) }
}

function expandCall(
  call: IR,
  ctx: InlineCtx,
  exprSite: boolean,
): { preStmts: IR[]; retExpr: IR } | null {
  const info = canInlineCall(call, ctx)
  if (!info) return null
  const args = call.slice(2) as IR[]
  if (canDirectSubst(info, args, ctx.flags)) {
    const pm: IR[] = Array.from({ length: info.arity }, (_, i) => args[i] ?? ['undefined'])
    ctx.addedNodes += info.nodeCount
    return { preStmts: [], retExpr: substIR(info.retExpr, pm, info.paramAliases, new Map()) }
  }
  if (exprSite && info.reqNonNullObjParams.size === 0 && !info.returnsObjOrArr) return null
  return buildExpansion(info, args, ctx)
}

function rwExpr(ir: IR, ctx: InlineCtx): IR {
  const op = ir[0]
  if (op === 'seq') {
    const last = ir[ir.length - 1]
    return [
      'seq',
      ...rwStmtList(ir.slice(1, -1).filter(isIR), ctx),
      isIR(last) ? rwExpr(last, ctx) : last,
    ]
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) ir[i] = rwExpr(ir[i] as IR, ctx)
  if (op !== 'call') return ir
  const exp = expandCall(ir, ctx, true)
  if (!exp) return ir
  return exp.preStmts.length > 0 ? ['seq', ...exp.preStmts, exp.retExpr] : exp.retExpr
}

function rwStmtToList(st: IR, ctx: InlineCtx): IR[] {
  const op = st[0]
  if (op === 'block') return [['block', ...rwStmtList(st.slice(1).filter(isIR), ctx)]]
  const isBind = (op === 'init' || op === 'set') && typeof st[1] === 'number'
  const callIdx = isBind ? 2 : op === 'return' || op === 'discard' ? 1 : -1
  if (callIdx > 0 && isIR(st[callIdx]) && (st[callIdx] as IR)[0] === 'call') {
    const call = st[callIdx] as IR
    for (let i = 2; i < call.length; i++) if (isIR(call[i])) call[i] = rwExpr(call[i] as IR, ctx)
    const exp = expandCall(call, ctx, false)
    if (exp) {
      const fin: IR = isBind ? [op, st[1], exp.retExpr] : [op, exp.retExpr]
      if (op === 'init') return [...exp.preStmts, fin]
      return exp.preStmts.length > 0 ? [['block', ...exp.preStmts, fin]] : [fin]
    }
    return [st]
  }
  const rwSingle = (s: IR): IR => {
    const out = rwStmtToList(s, ctx)
    return out.length === 1 ? out[0] : ['block', ...out]
  }
  if (!visitControlStmt(st, (e) => rwExpr(e, ctx), rwSingle)) {
    for (let i = 1; i < st.length; i++) if (isIR(st[i])) st[i] = rwExpr(st[i] as IR, ctx)
  }
  return [st]
}

const rwStmtList = (stmts: readonly IR[], ctx: InlineCtx): IR[] =>
  stmts.flatMap((s) => rwStmtToList(s, ctx))

export function inlineSmallFunctions(functions: Compiled[], flags: OptFlags): void {
  const { order, cyclic } = buildCallOrder(functions)
  const callees = new Map<number, CalleeInfo>()
  for (const id of order) {
    const fn = functions[id]
    if (fn.length >= 4) continue
    if (callees.size > 0) {
      const objSlots = findNonNullObjSlots(fn, callees)
      fn[2] = rwStmtList(fn[2], { fn, callees, objSlots, flags, addedNodes: 0 })
    }
    if (id >= 1 && !cyclic.has(id)) {
      const info = analyzeCallee(fn, id, flags)
      if (info) callees.set(id, info)
    }
  }
}
