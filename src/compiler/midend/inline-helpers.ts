import { type Compiled, type IR, isIR, isNativeMathArity, words } from './ir.ts'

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
  if (ops.has(ir[0]) && ir[1] === slot) {
    return true
  }
  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i]) && hasSlotOp(ir[i] as IR, slot, ops)) {
      return true
    }
  }
  return false
}

export const litOps = words('num special str bool null undefined')

const safeUnary = words('! typeof void isArray')
const arithUnary = words('neg pos ~')
const safeBinary = words('=== !==')
const arithBinary = words('+ - * / % ** & | ^ << >> >>> < <= > >= == !=')
const lazyKinds = words('&& || ?? default')

export type CalleeInfo = {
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

export const cloneIR = (ir: IR): IR =>
  [ir[0], ...ir.slice(1).map((c) => (isIR(c) ? cloneIR(c) : c))] as IR

const countNodes = (ir: IR): number =>
  ir.slice(1).reduce<number>((n, c) => n + (isIR(c) ? countNodes(c) : 0), 1)

export function buildCallOrder(functions: readonly Compiled[]): {
  order: number[]
  cyclic: Set<number>
} {
  const n = functions.length
  const edges: Set<number>[] = Array.from({ length: n }, () => new Set())
  const collect = (ir: IR, from: number): void => {
    if (ir[0] === 'call' && typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < n) {
      edges[from].add(ir[1])
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        collect(ir[i] as IR, from)
      }
    }
  }

  for (let id = 0; id < n; id++) {
    for (const s of functions[id][2]) {
      collect(s, id)
    }
    for (const st of functions[id][3] ?? []) {
      for (const s of st[2]) {
        collect(s, id)
      }
    }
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
    if (visited[u]) {
      return
    }
    visited[u] = true
    for (const v of edges[u]) {
      dfs(v)
    }
    order.push(u)
  }

  for (let id = 0; id < n; id++) {
    dfs(id)
  }

  return { order, cyclic }
}

const checkRange = (ir: IR, start: number, fn: (c: IR) => boolean): boolean =>
  ir.slice(start).every((c) => isIR(c) && fn(c))

export function isDenseArrLit(ir: IR): boolean {
  return ir[0] === 'array' && checkRange(ir, 1, (c) => c[0] !== 'spread' && c[0] !== 'hole')
}

export function isPlainObjOrArrLit(ir: IR): boolean {
  if (ir[0] === 'array') {
    return checkRange(ir, 1, (c) => c[0] !== 'spread')
  }
  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) {
    return false
  }
  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    if (k === null || k.startsWith('\x00')) {
      return false
    }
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

  if (f.hasAccessorsOrProtoTrap || f.hasProxy || f.hasBigInt || f.hasSymbol) {
    return false
  }

  if (ir.length !== 3 || !isIR(ir[1]) || !isIR(ir[2])) {
    return false
  }

  const [base, key] = [ir[1], ir[2]]
  const ks = strOf(key)
  const validKey =
    (ks !== null && !ks.startsWith('\x00') && !OBJECT_PROTO_KEYS.has(ks)) ||
    (key[0] === 'num' && typeof key[1] === 'number' && Number.isInteger(key[1]) && key[1] >= 0)
  if (!validKey) {
    return false
  }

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

  if (ls >= 0) {
    return ctx.objLocals.has(ls)
  }

  return isPlainObjOrArrLit(base) && checkCalleeExpr(base, ctx)
}

export function checkPureOps(ir: IR, numSafe: boolean, visit: (c: IR) => boolean): boolean {
  const op = ir[0]

  if (op === 'object') {
    if ((ir.length - 1) % 2 !== 0) {
      return false
    }
    for (let i = 1; i < ir.length; i += 2) {
      const k = strOf(ir[i])
      if (k === null || k.startsWith('\x00') || !isIR(ir[i + 1]) || !visit(ir[i + 1] as IR)) {
        return false
      }
    }
    return true
  }

  if (op === 'array') {
    return checkRange(ir, 1, (c) => c[0] !== 'spread' && visit(c))
  }

  if (safeUnary.has(op) || (numSafe && arithUnary.has(op))) {
    return ir.length === 2 && checkRange(ir, 1, visit)
  }

  if (safeBinary.has(op) || (numSafe && arithBinary.has(op))) {
    return ir.length === 3 && checkRange(ir, 1, visit)
  }

  if (op === '?:') {
    return ir.length === 4 && checkRange(ir, 1, visit)
  }
  if (op === 'lazy') {
    return (
      ir.length === 4 &&
      typeof ir[1] === 'string' &&
      lazyKinds.has(ir[1]) &&
      checkRange(ir, 2, visit)
    )
  }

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
  if (litOps.has(op)) {
    return true
  }

  if (op === 'parameter') {
    if (typeof ir[1] !== 'number' || ir[1] < 0 || ir[1] >= ctx.arity) {
      return false
    }
    ctx.paramUses[ir[1]]++
    return true
  }

  if (op === 'local') {
    if (typeof ir[1] !== 'number') {
      return false
    }
    const aliased = ctx.paramAliases.get(ir[1])
    if (aliased !== undefined) {
      ctx.paramUses[aliased]++
    }
    return true
  }

  const numSafe = !ctx.flags.hasBigInt && !ctx.flags.hasSymbol

  if (op === 'stepLocal') {
    return (
      numSafe &&
      ir.length === 4 &&
      typeof ir[1] === 'number' &&
      !ctx.paramAliases.has(ir[1]) &&
      typeof ir[2] === 'boolean' &&
      typeof ir[3] === 'boolean'
    )
  }

  if (op === 'get') {
    return checkCalleeGet(ir, ctx)
  }

  return checkPureOps(ir, numSafe, (c) => checkCalleeExpr(c, ctx))
}

function checkCalleeStmt(st: IR, ctx: CalleeCheckCtx): boolean {
  const op = st[0]

  if (op === 'init' || op === 'set') {
    return (
      st.length === 3 && typeof st[1] === 'number' && isIR(st[2]) && checkCalleeExpr(st[2], ctx)
    )
  }

  if (op === 'discard') {
    return st.length === 2 && isIR(st[1]) && checkCalleeExpr(st[1], ctx)
  }

  if (op === 'block') {
    return checkRange(st, 1, (s) => checkCalleeStmt(s, ctx))
  }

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
    if (!ok) {
      return
    }
    if (n[0] === 'parameter' && typeof n[1] === 'number') {
      order.push(n[1])
    } else if (n[0] === 'local' && typeof n[1] === 'number') {
      const p = aliases.get(n[1])
      if (p !== undefined) {
        order.push(p)
      }
    } else if (n[0] === '?:' || n[0] === 'lazy') {
      ok = false
    } else {
      for (let i = 1; i < n.length; i++) {
        if (isIR(n[i])) {
          walk(n[i] as IR)
        }
      }
    }
  }
  walk(ir)

  return ok && order.length === arity && order.every((p, i) => p === i)
}

export function analyzeCallee(fn: Compiled, id: number, flags: OptFlags): CalleeInfo | null {
  if (id < 1 || fn.length >= 4) {
    return null
  }

  const [arity, slots, body] = fn

  if (arity > 6 || slots > 12 || body.length === 0) {
    return null
  }

  const nodeCount = body.reduce((acc, s) => acc + countNodes(s), 0)
  const last = body[body.length - 1]

  if (nodeCount > 45 || last[0] !== 'return' || last.length !== 2 || !isIR(last[1])) {
    return null
  }

  const mutated = new Set<number>()
  const markMut = (ir: IR): void => {
    if ((ir[0] === 'set' || ir[0] === 'stepLocal') && typeof ir[1] === 'number') {
      mutated.add(ir[1])
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        markMut(ir[i] as IR)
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
  const objLocals = new Set<number>()

  for (const st of bodyStmts) {
    if (
      st[0] === 'init' &&
      typeof st[1] === 'number' &&
      !mutated.has(st[1]) &&
      isIR(st[2]) &&
      isPlainObjOrArrLit(st[2])
    ) {
      objLocals.add(st[1])
    }
  }

  const paramUses = new Array<number>(arity).fill(0)
  const reqObjParams = new Set<number>()
  const ctx: CalleeCheckCtx = { arity, flags, paramAliases, objLocals, reqObjParams, paramUses }

  if (!bodyStmts.every((s) => checkCalleeStmt(s, ctx)) || !checkCalleeExpr(last[1], ctx)) {
    return null
  }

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
