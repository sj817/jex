import { cloneIR, litOps, localOf, type OptFlags, strOf } from './inline-helpers.ts'
import { buildGuardedHofLoop } from './inline-hof-fast-build.ts'
import { type Compiled, type IR, isIR, isNativeMathArity, words } from './ir.ts'

export const GUARDED_HOF_METHODS = words('find some every filter map forEach reduce')

const UNARY_OPS = words('! typeof void isArray neg pos ~')
const BINARY_OPS = words('=== !== == != < <= > >= + - * / % ** & | ^ << >> >>>')
const LAZY_KINDS = words('&& || ?? default')
const MAX_CB_NODES = 64
const MAX_SLOTS = 256

export type GuardedHofCtx = {
  readonly fn: Compiled
  readonly functions: readonly Compiled[]
  readonly cyclic: ReadonlySet<number>
  readonly flags: OptFlags
  readonly mutatedHofProps: ReadonlySet<string>
  readonly maxNodeGrowth: number
  addedNodes: number
}

type GuardedCallback = {
  readonly arity: number
  readonly slots: number
  readonly paramAliases: ReadonlyMap<number, number>
  readonly bodyStmts: readonly IR[]
  readonly retExpr: IR
  readonly nodeCount: number
}

const countNodes = (ir: IR): number =>
  ir.slice(1).reduce<number>((n, c) => n + (isIR(c) ? countNodes(c) : 0), 1)

export function scanMutatedHofProps(functions: readonly Compiled[]): Set<string> {
  const mutated = new Set<string>()
  const markStr = (node: unknown): void => {
    const s = strOf(node)
    if (s !== null && GUARDED_HOF_METHODS.has(s)) {
      mutated.add(s)
    }
  }
  const walk = (ir: IR): void => {
    if (mutated.size === GUARDED_HOF_METHODS.size) {
      return
    }

    const op = ir[0]

    if (op === 'builtin' && ir[1] === 'proto_array') {
      for (const m of GUARDED_HOF_METHODS) {
        mutated.add(m)
      }
      return
    }

    if (op === 'write' || op === 'stepField' || op === 'delete') {
      markStr(ir[2])
    } else if (
      op === 'builtin' &&
      (ir[1] === 'object_defineProperty' || ir[1] === 'reflect_defineProperty')
    ) {
      markStr(ir[3])
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const fn of functions) {
    for (const s of fn[2]) {
      walk(s)
    }
    for (const st of fn[3] ?? []) {
      for (const s of st[2]) {
        walk(s)
      }
    }
  }

  return mutated
}

function extractCaptures(cb: IR): IR[] | null {
  const out: IR[] = []
  for (let i = 3; i < cb.length; i++) {
    const c = cb[i]
    if (!isIR(c)) {
      return null
    }
    if ((c[0] === 'local' && typeof c[1] === 'number' && c[1] >= 0) || litOps.has(c[0])) {
      out.push(c)
    } else {
      return null
    }
  }
  return out
}

function isRecvRef(node: IR, captures: readonly IR[], recvLocal: number): boolean {
  if (recvLocal < 0 || node[0] !== 'env' || typeof node[1] !== 'number') {
    return false
  }
  const cap = captures[node[1]]
  return cap !== undefined && localOf(cap) === recvLocal
}

function checkGuardedExpr(
  ir: IR,
  arity: number,
  slots: number,
  captures: readonly IR[],
  recvLocal: number,
): boolean {
  const op = ir[0]
  if (litOps.has(op)) {
    return true
  }
  if (op === 'parameter') {
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < arity
  }

  if (op === 'local') {
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < slots
  }

  if (op === 'env') {
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < captures.length
  }

  const check = (c: unknown): boolean =>
    isIR(c) && checkGuardedExpr(c, arity, slots, captures, recvLocal)
  if (op === 'get') {
    return ir.length === 3 && check(ir[1]) && check(ir[2])
  }
  if (op === 'guard') {
    return (
      ir.length === 4 &&
      typeof ir[1] === 'number' &&
      ir[1] >= 0 &&
      ir[1] < slots &&
      check(ir[2]) &&
      check(ir[3])
    )
  }

  if (op === '?:') {
    return ir.length === 4 && check(ir[1]) && check(ir[2]) && check(ir[3])
  }

  if (op === 'lazy') {
    return (
      ir.length === 4 &&
      typeof ir[1] === 'string' &&
      LAZY_KINDS.has(ir[1]) &&
      check(ir[2]) &&
      check(ir[3])
    )
  }

  if (UNARY_OPS.has(op)) {
    return ir.length === 2 && check(ir[1])
  }
  if (BINARY_OPS.has(op)) {
    return ir.length === 3 && check(ir[1]) && check(ir[2])
  }

  if (op === 'math') {
    return (
      typeof ir[1] === 'string' &&
      isNativeMathArity(ir[1], ir.length - 2) &&
      ir.slice(2).every((a) => isIR(a) && a[0] !== 'spread' && check(a))
    )
  }

  if (op === 'call') {
    return (
      typeof ir[1] === 'number' &&
      ir.slice(2).every((a) => isIR(a) && a[0] !== 'spread' && check(a))
    )
  }

  if (op === 'invoke') {
    return (
      ir.length >= 2 &&
      isIR(ir[1]) &&
      !isRecvRef(ir[1], captures, recvLocal) &&
      check(ir[1]) &&
      ir.slice(2).every((a) => isIR(a) && a[0] !== 'spread' && check(a))
    )
  }

  if (op === 'method') {
    return (
      ir.length >= 3 &&
      typeof ir[1] === 'string' &&
      isIR(ir[2]) &&
      !isRecvRef(ir[2], captures, recvLocal) &&
      check(ir[2]) &&
      ir.slice(3).every((a) => isIR(a) && a[0] !== 'spread' && check(a))
    )
  }

  return false
}

function checkGuardedStmt(
  st: IR,
  arity: number,
  slots: number,
  captures: readonly IR[],
  recvLocal: number,
): boolean {
  const op = st[0]

  if (op === 'init' || op === 'set') {
    return (
      st.length === 3 &&
      typeof st[1] === 'number' &&
      st[1] >= 0 &&
      st[1] < slots &&
      isIR(st[2]) &&
      checkGuardedExpr(st[2], arity, slots, captures, recvLocal)
    )
  }

  if (op === 'discard') {
    return (
      st.length === 2 && isIR(st[1]) && checkGuardedExpr(st[1], arity, slots, captures, recvLocal)
    )
  }

  if (op === 'block') {
    return st
      .slice(1)
      .every((c) => isIR(c) && checkGuardedStmt(c, arity, slots, captures, recvLocal))
  }

  return false
}

function analyzeGuardedCallback(
  fn: Compiled,
  id: number,
  captures: readonly IR[],
  recvLocal: number,
  maxArity: number,
): GuardedCallback | null {
  if (id < 1 || fn.length >= 4) {
    return null
  }

  const [arity, slots, body] = fn

  if (arity > maxArity || slots > 16 || body.length === 0) {
    return null
  }

  const nodeCount = body.reduce((acc, s) => acc + countNodes(s), 0)
  const last = body[body.length - 1]

  if (nodeCount > MAX_CB_NODES || last[0] !== 'return' || last.length !== 2 || !isIR(last[1])) {
    return null
  }

  const mutated = new Set<number>()
  const markMut = (n: IR): void => {
    if ((n[0] === 'set' || n[0] === 'stepLocal') && typeof n[1] === 'number') {
      mutated.add(n[1])
    }
    for (let i = 1; i < n.length; i++) {
      if (isIR(n[i])) {
        markMut(n[i] as IR)
      }
    }
  }
  for (const s of body) {
    markMut(s)
  }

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
    ) {
      break
    }
    paramAliases.set(st[1], p)
  }

  const bodyStmts = body.slice(lead, -1)

  if (
    !bodyStmts.every((s) => checkGuardedStmt(s, arity, slots, captures, recvLocal)) ||
    !checkGuardedExpr(last[1], arity, slots, captures, recvLocal)
  ) {
    return null
  }

  return { arity, slots, paramAliases, bodyStmts, retExpr: last[1], nodeCount }
}

function substGuardedIR(
  ir: IR,
  paramMap: readonly IR[],
  paramAliases: ReadonlyMap<number, number>,
  slotMap: ReadonlyMap<number, number>,
  envMap: readonly IR[],
): IR {
  const op = ir[0]

  if (op === 'parameter' && typeof ir[1] === 'number' && ir[1] < paramMap.length) {
    return cloneIR(paramMap[ir[1]])
  }

  if (op === 'env' && typeof ir[1] === 'number' && ir[1] < envMap.length) {
    return cloneIR(envMap[ir[1]])
  }

  if (op === 'local' && typeof ir[1] === 'number') {
    const pIdx = paramAliases.get(ir[1])
    return pIdx !== undefined ? cloneIR(paramMap[pIdx]) : ['local', slotMap.get(ir[1]) ?? ir[1]]
  }

  const out: (string | number | boolean | IR)[] = [op]
  let start = 1

  if (
    (op === 'init' || op === 'set' || op === 'stepLocal' || op === 'guard') &&
    typeof ir[1] === 'number'
  ) {
    out.push(slotMap.get(ir[1]) ?? ir[1])
    start = 2
  }

  for (let i = start; i < ir.length; i++) {
    const ch = ir[i]
    out.push(isIR(ch) ? substGuardedIR(ch, paramMap, paramAliases, slotMap, envMap) : ch)
  }

  return out as IR
}

export function expandGuardedArrayHof(
  ir: IR,
  ctx: GuardedHofCtx,
): { preStmts: IR[]; retExpr: IR } | null {
  if (ctx.flags.hasProxy) {
    return null
  }
  if (ir[0] !== 'method' || typeof ir[1] !== 'string') {
    return null
  }

  const opName = ir[1]
  const isReduce = opName === 'reduce'

  if (ir.length !== (isReduce ? 5 : 4)) {
    return null
  }

  if (!GUARDED_HOF_METHODS.has(opName) || ctx.mutatedHofProps.has(opName)) {
    return null
  }

  const recv = ir[2]
  const cb = ir[3]
  let initArg: IR | null = null

  if (!isIR(recv) || !isIR(cb) || cb[0] !== 'closure' || cb.length < 3) {
    return null
  }

  if (isReduce) {
    if (!isIR(ir[4])) {
      return null
    }
    initArg = ir[4]
  }

  const fnId = cb[1]

  if (
    typeof fnId !== 'number' ||
    fnId < 1 ||
    fnId >= ctx.functions.length ||
    ctx.cyclic.has(fnId)
  ) {
    return null
  }

  const captures = extractCaptures(cb)
  if (!captures) {
    return null
  }

  const info = analyzeGuardedCallback(
    ctx.functions[fnId],
    fnId,
    captures,
    localOf(recv),
    isReduce ? 3 : 2,
  )
  if (!info) {
    return null
  }

  const isFind = opName === 'find'
  const neededSlots = info.slots + (isFind ? 6 : 5)

  if (ctx.addedNodes + info.nodeCount > ctx.maxNodeGrowth || ctx.fn[1] + neededSlots > MAX_SLOTS) {
    return null
  }

  const recvSlot = ctx.fn[1]++
  const resSlot = ctx.fn[1]++
  const lenSlot = ctx.fn[1]++
  const idxSlot = ctx.fn[1]++
  const elemSlot = ctx.fn[1]++
  const foundSlot = isFind ? ctx.fn[1]++ : -1
  const slotMap = new Map<number, number>()

  for (let s = 0; s < info.slots; s++) {
    if (!info.paramAliases.has(s)) {
      slotMap.set(s, ctx.fn[1]++)
    }
  }

  const fullParams: IR[] = isReduce
    ? [
        ['local', resSlot],
        ['local', elemSlot],
        ['local', idxSlot],
      ]
    : [
        ['local', elemSlot],
        ['local', idxSlot],
      ]
  const paramMap = fullParams.slice(0, info.arity)
  const cbStmts = info.bodyStmts.map((s) =>
    substGuardedIR(s, paramMap, info.paramAliases, slotMap, captures),
  )
  const cbRet = substGuardedIR(info.retExpr, paramMap, info.paramAliases, slotMap, captures)
  ctx.addedNodes += info.nodeCount

  return buildGuardedHofLoop({
    opName,
    recv,
    cb,
    initArg,
    recvSlot,
    resSlot,
    lenSlot,
    idxSlot,
    elemSlot,
    foundSlot,
    cbStmts,
    cbRet,
  })
}
