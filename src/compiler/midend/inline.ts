import {
  analyzeCallee,
  buildCallOrder,
  type CalleeInfo,
  checkPureOps,
  cloneIR,
  isDenseArrLit,
  isPlainObjOrArrLit,
  litOps,
  localOf,
  type OptFlags,
} from './inline-helpers.ts'
import { expandGuardedArrayHof, scanMutatedHofProps } from './inline-hof-fast.ts'
import { type Compiled, type IR, isIR, loopCoreEnd, words } from './ir.ts'

export {
  hasSlotOp,
  localOf,
  OBJECT_PROTO_KEYS,
  type OptFlags,
  sameKeySet,
  strOf,
} from './inline-helpers.ts'

const protoTrapBuiltins = words(
  'object_defineProperty object_defineProperties reflect_defineProperty object_setPrototypeOf reflect_setPrototypeOf proto_object proto_array',
)
const symbolBuiltins = words(
  'global_Symbol object_getOwnPropertySymbols iter_from reflect_ownKeys events_addAbortListener events_on events_errorMonitor events_captureRejectionSymbol wt_SHARE_ENV array_fromAsync tp_setInterval fsp_watch fsp_open fsp_opendir fs_opendirSync fs_mkdtempDisposableSync fsp_mkdtempDisposable',
)
const statBigIntBuiltins = words('fs_statSync fs_lstatSync fs_fstatSync fsp_stat fsp_lstat')
const bigIntBuiltinRe =
  /^(global_BigInt|bigint_|process_hrtime_bigint|ta_bigu?int64_|sqlite_|crypto_.*Prime)/

const isBigStat = (ir: IR): boolean => {
  const a = ir[ir.length - 1]
  if (ir.length < 4) return false
  if (!isIR(a) || a[0] !== 'object' || (a.length - 1) % 2 !== 0) return true
  for (let i = 1; i < a.length; i += 2)
    if (!isIR(a[i]) || (a[i] as IR)[0] !== 'str' || (a[i] as IR)[1] === 'bigint') return true
  return false
}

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
      if (bigIntBuiltinRe.test(b) || (statBigIntBuiltins.has(b) && isBigStat(ir))) hasBigInt = true
      if (/^(symbol_|dispose_|sqlite_)/.test(b) || symbolBuiltins.has(b)) hasSymbol = true
    } else if (op === 'method' && typeof ir[1] === 'string') {
      if (/^(read|write|get|set)Big/.test(ir[1]) || (ir[1] === 'stat' && isBigStat(ir)))
        hasBigInt = true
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

const MAX_NODE_GROWTH = 600
const EXPR_SITE_SCALAR_MAX_NODES = 28
const HOF_METHODS = words('forEach every some find')

function findArraySlots(fn: Compiled, flags: OptFlags): Set<number> {
  if (flags.hasProxy || flags.hasAccessorsOrProtoTrap) return new Set()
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
    if ((op === 'delete' || op === 'setProp' || op === 'assignProp') && isIR(ir[1])) {
      const ls = localOf(ir[1])
      if (ls >= 0 && ls < slots) bad[ls] = true
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) walk(ir[i] as IR)
  }
  for (const st of fn[2]) walk(st)
  const arrSlots = new Set<number>()
  for (let s = 0; s < slots; s++) if (inited[s] && !bad[s] && assigns[s].length > 0) arrSlots.add(s)
  for (let changed = true; changed; ) {
    changed = false
    for (const s of [...arrSlots]) {
      const ok = assigns[s].every((rhs) => {
        if (isDenseArrLit(rhs)) return true
        const ls = localOf(rhs)
        return ls >= 0 && arrSlots.has(ls)
      })
      if (!ok) {
        arrSlots.delete(s)
        changed = true
      }
    }
  }
  return arrSlots
}

function substIR(
  ir: IR,
  paramMap: readonly IR[],
  paramAliases: ReadonlyMap<number, number>,
  slotMap: ReadonlyMap<number, number>,
  envMap?: readonly IR[],
): IR {
  const op = ir[0]
  if (op === 'parameter' && typeof ir[1] === 'number' && ir[1] < paramMap.length)
    return cloneIR(paramMap[ir[1]])
  if (op === 'env' && envMap && typeof ir[1] === 'number' && ir[1] < envMap.length)
    return cloneIR(envMap[ir[1]])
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
    out.push(isIR(ch) ? substIR(ch, paramMap, paramAliases, slotMap, envMap) : ch)
  }
  return out as IR
}

type InlineCtx = {
  readonly fn: Compiled
  readonly functions: readonly Compiled[]
  readonly cyclic: ReadonlySet<number>
  readonly callees: ReadonlyMap<number, CalleeInfo>
  readonly objSlots: Set<number>
  readonly arrSlots: ReadonlySet<number>
  readonly flags: OptFlags
  readonly mutatedHofProps: ReadonlySet<string>
  readonly maxNodeGrowth: number
  addedNodes: number
}

function canInlineCall(callIr: IR, ctx: InlineCtx): CalleeInfo | null {
  if (callIr[0] !== 'call' || typeof callIr[1] !== 'number') return null
  const info = ctx.callees.get(callIr[1])
  if (
    !info ||
    ctx.addedNodes + info.nodeCount > MAX_NODE_GROWTH ||
    ctx.fn[1] + info.slots + info.arity > 256
  )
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
  envMap?: readonly IR[],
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
  for (const st of info.bodyStmts)
    preStmts.push(substIR(st, paramMap, info.paramAliases, slotMap, envMap))
  ctx.addedNodes += info.nodeCount
  return { preStmts, retExpr: substIR(info.retExpr, paramMap, info.paramAliases, slotMap, envMap) }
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
  if (
    exprSite &&
    info.reqNonNullObjParams.size === 0 &&
    !info.returnsObjOrArr &&
    info.nodeCount > EXPR_SITE_SCALAR_MAX_NODES
  )
    return null
  return buildExpansion(info, args, ctx)
}

function extractReadOnlyCaptures(cb: IR): IR[] | null {
  const out: IR[] = []
  for (let i = 3; i < cb.length; i++) {
    const c = cb[i]
    if (!isIR(c)) return null
    if ((c[0] === 'local' && typeof c[1] === 'number' && c[1] >= 0) || litOps.has(c[0])) out.push(c)
    else return null
  }
  return out.length > 0 ? out : null
}

const countIrNodes = (ir: IR): number =>
  ir.slice(1).reduce<number>((n, c) => n + (isIR(c) ? countIrNodes(c) : 0), 1)

function analyzeCapturedHofCallee(
  fn: Compiled,
  id: number,
  flags: OptFlags,
  captures: readonly IR[],
  objSlots: ReadonlySet<number>,
): CalleeInfo | null {
  if (id < 1 || fn.length >= 4) return null
  const [arity, slots, body] = fn
  if (arity > 2 || slots > 12 || body.length === 0) return null
  const nodeCount = body.reduce((acc, s) => acc + countIrNodes(s), 0)
  const last = body[body.length - 1]
  if (nodeCount > 45 || last[0] !== 'return' || last.length !== 2 || !isIR(last[1])) return null
  const bodyStmts = body.slice(0, -1)
  const numSafe = !flags.hasBigInt && !flags.hasSymbol
  const checkGet = (ir: IR): boolean => {
    if (flags.hasAccessorsOrProtoTrap || flags.hasProxy || !numSafe || ir.length !== 3) return false
    const [base, key] = [ir[1], ir[2]]
    if (!isIR(base) || !isIR(key)) return false
    const isStr = key[0] === 'str' && typeof key[1] === 'string' && !key[1].startsWith(' ')
    const isIdx = key[0] === 'num' && typeof key[1] === 'number' && Number.isInteger(key[1])
    if (!isStr && !(isIdx && (key[1] as number) >= 0)) return false
    if (base[0] === 'env' && typeof base[1] === 'number') {
      const cap = captures[base[1]]
      return cap !== undefined && objSlots.has(localOf(cap))
    }
    return isPlainObjOrArrLit(base) && checkExpr(base)
  }
  const checkExpr = (ir: IR): boolean => {
    const op = ir[0]
    if (litOps.has(op)) return true
    if (op === 'parameter') return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < arity
    if (op === 'local') return typeof ir[1] === 'number'
    if (op === 'env') return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < captures.length
    if (op === 'get') return checkGet(ir)
    return checkPureOps(ir, numSafe, checkExpr)
  }
  const checkStmt = (st: IR): boolean => {
    const op = st[0]
    if (op === 'init' || op === 'set')
      return st.length === 3 && typeof st[1] === 'number' && isIR(st[2]) && checkExpr(st[2])
    if (op === 'discard') return st.length === 2 && isIR(st[1]) && checkExpr(st[1])
    if (op === 'block') return st.slice(1).every((s) => isIR(s) && checkStmt(s))
    return (
      op === 'if' &&
      isIR(st[1]) &&
      checkExpr(st[1]) &&
      st.slice(2).every((s) => isIR(s) && checkStmt(s))
    )
  }
  if (!bodyStmts.every(checkStmt) || !checkExpr(last[1])) return null
  return {
    arity,
    slots,
    paramAliases: new Map<number, number>(),
    bodyStmts,
    retExpr: last[1],
    isExprBody: bodyStmts.length === 0,
    paramUses: new Array<number>(arity).fill(0),
    exactLinearParams: false,
    reqNonNullObjParams: new Set<number>(),
    returnsObjOrArr: isPlainObjOrArrLit(last[1]),
    nodeCount,
  }
}

function expandArrayHof(ir: IR, ctx: InlineCtx): { preStmts: IR[]; retExpr: IR } | null {
  const f = ctx.flags
  if (f.hasProxy || f.hasAccessorsOrProtoTrap) return null
  if (ir[0] !== 'method' || ir.length !== 4 || typeof ir[1] !== 'string') return null
  const m = ir[1]
  if (!HOF_METHODS.has(m)) return null
  const recv = ir[2]
  const cb = ir[3]
  if (!isIR(recv) || !isIR(cb) || cb[0] !== 'closure' || cb.length < 3) return null
  const captures = cb.length > 3 ? (extractReadOnlyCaptures(cb) ?? undefined) : undefined
  if (cb.length > 3 && !captures) return null
  const ls = localOf(recv)
  if (!isDenseArrLit(recv) && !(ls >= 0 && ctx.arrSlots.has(ls))) return null
  const fnId = cb[1]
  if (typeof fnId !== 'number' || fnId < 1 || fnId >= ctx.functions.length || ctx.cyclic.has(fnId))
    return null
  const info = captures
    ? analyzeCapturedHofCallee(ctx.functions[fnId], fnId, ctx.flags, captures, ctx.objSlots)
    : (ctx.callees.get(fnId) ?? analyzeCallee(ctx.functions[fnId], fnId, ctx.flags))
  if (!info || info.arity > 2) return null
  const isForEach = m === 'forEach'
  const isFind = m === 'find'
  if (
    ctx.addedNodes + info.nodeCount > MAX_NODE_GROWTH ||
    ctx.fn[1] + info.slots + info.arity + (isFind ? 6 : 4) > 256
  )
    return null
  for (const p of info.reqNonNullObjParams) if (p !== 2) return null
  const arrSlot = ctx.fn[1]++
  const lenSlot = ctx.fn[1]++
  const idxSlot = ctx.fn[1]++
  const preStmts: IR[] = [
    ['init', arrSlot, recv],
    ['init', lenSlot, ['get', ['local', arrSlot], ['str', 'length']]],
    ['init', idxSlot, ['num', 0]],
  ]
  ctx.objSlots.add(arrSlot)
  const loopUpdate: IR = ['set', idxSlot, ['+', ['local', idxSlot], ['num', 1]]]
  if (isFind) {
    const foundSlot = ctx.fn[1]++
    const resSlot = ctx.fn[1]++
    const elemSlot = ctx.fn[1]++
    preStmts.push(['init', foundSlot, ['bool', false]], ['init', resSlot, ['undefined']])
    const cbArgs: IR[] = [
      ['local', elemSlot],
      ['local', idxSlot],
    ]
    const cbExp = buildExpansion(info, cbArgs.slice(0, info.arity), ctx, captures)
    const loopBody: IR = [
      'block',
      ['init', elemSlot, ['get', ['local', arrSlot], ['local', idxSlot]]],
      ...cbExp.preStmts,
      [
        'if',
        cbExp.retExpr,
        ['block', ['set', foundSlot, ['bool', true]], ['set', resSlot, ['local', elemSlot]]],
      ],
    ]
    const loopCond: IR = [
      'lazy',
      '&&',
      ['<', ['local', idxSlot], ['local', lenSlot]],
      ['!', ['local', foundSlot]],
    ]
    preStmts.push(['while', loopCond, loopBody, loopUpdate])
    return { preStmts, retExpr: ['local', resSlot] }
  }
  const resSlot = isForEach ? -1 : ctx.fn[1]++
  if (!isForEach) preStmts.push(['init', resSlot, ['bool', m === 'every']])
  const allCbArgs: IR[] = [
    ['get', ['local', arrSlot], ['local', idxSlot]],
    ['local', idxSlot],
  ]
  const cbExp = buildExpansion(info, allCbArgs.slice(0, info.arity), ctx, captures)
  const step: IR = isForEach
    ? ['discard', cbExp.retExpr]
    : ['set', resSlot, ['!', ['!', cbExp.retExpr]]]
  const loopBody: IR = ['block', ...cbExp.preStmts, step]
  const loopCond: IR = isForEach
    ? ['<', ['local', idxSlot], ['local', lenSlot]]
    : [
        'lazy',
        '&&',
        ['<', ['local', idxSlot], ['local', lenSlot]],
        m === 'every' ? ['local', resSlot] : ['!', ['local', resSlot]],
      ]
  preStmts.push(['while', loopCond, loopBody, loopUpdate])
  return { preStmts, retExpr: isForEach ? ['undefined'] : ['local', resSlot] }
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
  if (op === 'method') {
    const hof = expandArrayHof(ir, ctx) ?? expandGuardedArrayHof(ir, ctx)
    if (hof) return ['seq', ...hof.preStmts, hof.retExpr]
    return ir
  }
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
  if (op === 'discard' && isIR(st[1]) && (st[1] as IR)[0] === 'method') {
    const m = st[1] as IR
    for (let i = 2; i < m.length; i++) if (isIR(m[i])) m[i] = rwExpr(m[i] as IR, ctx)
    const hof = expandArrayHof(m, ctx)
    if (hof) return hof.preStmts
    return [st]
  }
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
  const mutatedHofProps = scanMutatedHofProps(functions)
  const callees = new Map<number, CalleeInfo>()
  for (const id of order) {
    const fn = functions[id]
    if (fn.length >= 4) continue
    const objSlots = findNonNullObjSlots(fn, callees)
    const arrSlots = findArraySlots(fn, flags)
    fn[2] = rwStmtList(fn[2], {
      fn,
      functions,
      cyclic,
      callees,
      objSlots,
      arrSlots,
      flags,
      mutatedHofProps,
      maxNodeGrowth: MAX_NODE_GROWTH,
      addedNodes: 0,
    })
    if (id >= 1 && !cyclic.has(id)) {
      const info = analyzeCallee(fn, id, flags)
      if (info) callees.set(id, info)
    }
  }
}
