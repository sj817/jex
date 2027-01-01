import {
  findArraySlots,
  findNonNullObjSlots,
  isNonNullObjExpr,
  isSideEffectFree,
  visitControlStmt,
} from './inline-flags.ts'
import {
  analyzeCallee,
  buildCallOrder,
  type CalleeInfo,
  cloneIR,
  litOps,
  type OptFlags,
} from './inline-helpers.ts'
import { expandArrayHof } from './inline-hof.ts'
import { expandGuardedArrayHof, scanMutatedHofProps } from './inline-hof-fast.ts'
import { type Compiled, type IR, isIR, words } from './ir.ts'

export { scanOptFlags, visitControlStmt } from './inline-flags.ts'
export {
  hasSlotOp,
  localOf,
  OBJECT_PROTO_KEYS,
  type OptFlags,
  sameKeySet,
  strOf,
} from './inline-helpers.ts'

export const MAX_NODE_GROWTH = 600
const EXPR_SITE_SCALAR_MAX_NODES = 28
export const HOF_METHODS = words('forEach every some find')

function substIR(
  ir: IR,
  paramMap: readonly IR[],
  paramAliases: ReadonlyMap<number, number>,
  slotMap: ReadonlyMap<number, number>,
  envMap?: readonly IR[],
): IR {
  const op = ir[0]

  if (op === 'parameter' && typeof ir[1] === 'number' && ir[1] < paramMap.length) {
    return cloneIR(paramMap[ir[1]])
  }

  if (op === 'env' && envMap && typeof ir[1] === 'number' && ir[1] < envMap.length) {
    return cloneIR(envMap[ir[1]])
  }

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

export type InlineCtx = {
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
  if (callIr[0] !== 'call' || typeof callIr[1] !== 'number') {
    return null
  }

  const info = ctx.callees.get(callIr[1])

  if (
    !info ||
    ctx.addedNodes + info.nodeCount > MAX_NODE_GROWTH ||
    ctx.fn[1] + info.slots + info.arity > 256
  ) {
    return null
  }

  const args = callIr.slice(2)
  if (!args.every((a) => isIR(a) && a[0] !== 'spread')) {
    return null
  }

  if (!info.hasPropWrite) {
    for (const p of info.reqNonNullObjParams) {
      if (p >= args.length || !isNonNullObjExpr(args[p], ctx.objSlots, ctx.callees)) {
        return null
      }
    }
  }

  return info
}

function canDirectSubst(info: CalleeInfo, args: readonly IR[], flags: OptFlags): boolean {
  if (!info.isExprBody) {
    return false
  }
  if (info.exactLinearParams && args.length <= info.arity) {
    return true
  }
  if (!args.every((a) => isSideEffectFree(a, flags))) {
    return false
  }
  return info.paramUses.every(
    (u, i) => u <= 1 || i >= args.length || litOps.has(args[i][0]) || args[i][0] === 'local',
  )
}

export function buildExpansion(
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
    if (litOps.has(a[0]) || (a[0] === 'local' && allPure)) {
      paramMap.push(a)
    } else {
      const pSlot = ctx.fn[1]++
      preStmts.push(['init', pSlot, a])
      if (isNonNullObjExpr(a, ctx.objSlots, ctx.callees)) {
        ctx.objSlots.add(pSlot)
      }
      paramMap.push(['local', pSlot])
    }
  }

  for (let i = info.arity; i < args.length; i++) {
    preStmts.push(['discard', args[i]])
  }

  const slotMap = new Map<number, number>()

  for (let s = 0; s < info.slots; s++) {
    if (!info.paramAliases.has(s)) {
      slotMap.set(s, ctx.fn[1]++)
    }
  }

  for (const st of info.bodyStmts) {
    preStmts.push(substIR(st, paramMap, info.paramAliases, slotMap, envMap))
  }

  ctx.addedNodes += info.nodeCount

  return { preStmts, retExpr: substIR(info.retExpr, paramMap, info.paramAliases, slotMap, envMap) }
}

function expandCall(
  call: IR,
  ctx: InlineCtx,
  exprSite: boolean,
): { preStmts: IR[]; retExpr: IR } | null {
  const info = canInlineCall(call, ctx)
  if (!info) {
    return null
  }

  const args = call.slice(2) as IR[]

  if (canDirectSubst(info, args, ctx.flags)) {
    const pm: IR[] = Array.from({ length: info.arity }, (_, i) => args[i] ?? ['undefined'])
    ctx.addedNodes += info.nodeCount
    return { preStmts: [], retExpr: substIR(info.retExpr, pm, info.paramAliases, new Map()) }
  }

  if (
    exprSite &&
    !info.hasPropWrite &&
    info.reqNonNullObjParams.size === 0 &&
    !info.returnsObjOrArr &&
    info.nodeCount > EXPR_SITE_SCALAR_MAX_NODES
  ) {
    return null
  }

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

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      ir[i] = rwExpr(ir[i] as IR, ctx)
    }
  }

  if (op === 'method') {
    const hof = expandArrayHof(ir, ctx) ?? expandGuardedArrayHof(ir, ctx)
    if (hof) {
      return ['seq', ...hof.preStmts, hof.retExpr]
    }
    return ir
  }

  if (op !== 'call') {
    return ir
  }

  const exp = expandCall(ir, ctx, true)
  if (!exp) {
    return ir
  }

  return exp.preStmts.length > 0 ? ['seq', ...exp.preStmts, exp.retExpr] : exp.retExpr
}

function rwStmtToList(st: IR, ctx: InlineCtx): IR[] {
  const op = st[0]

  if (op === 'block') {
    return [['block', ...rwStmtList(st.slice(1).filter(isIR), ctx)]]
  }

  const isBind = (op === 'init' || op === 'set') && typeof st[1] === 'number'
  let callIdx = -1
  if (isBind) {
    callIdx = 2
  } else if (op === 'return' || op === 'discard') {
    callIdx = 1
  }

  if (op === 'discard' && isIR(st[1]) && (st[1] as IR)[0] === 'method') {
    const m = st[1] as IR
    for (let i = 2; i < m.length; i++) {
      if (isIR(m[i])) {
        m[i] = rwExpr(m[i] as IR, ctx)
      }
    }
    const hof = expandArrayHof(m, ctx) ?? expandGuardedArrayHof(m, ctx)
    if (hof) {
      return hof.preStmts
    }
    return [st]
  }

  if (callIdx > 0 && isIR(st[callIdx]) && (st[callIdx] as IR)[0] === 'call') {
    const call = st[callIdx] as IR
    for (let i = 2; i < call.length; i++) {
      if (isIR(call[i])) {
        call[i] = rwExpr(call[i] as IR, ctx)
      }
    }
    const exp = expandCall(call, ctx, false)
    if (exp) {
      const fin: IR = isBind ? [op, st[1], exp.retExpr] : [op, exp.retExpr]
      if (op === 'init') {
        return [...exp.preStmts, fin]
      }
      return exp.preStmts.length > 0 ? [['block', ...exp.preStmts, fin]] : [fin]
    }
    return [st]
  }

  const rwSingle = (s: IR): IR => {
    const out = rwStmtToList(s, ctx)
    return out.length === 1 ? out[0] : ['block', ...out]
  }

  if (!visitControlStmt(st, (e) => rwExpr(e, ctx), rwSingle)) {
    for (let i = 1; i < st.length; i++) {
      if (isIR(st[i])) {
        st[i] = rwExpr(st[i] as IR, ctx)
      }
    }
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
    if (fn.length >= 4) {
      continue
    }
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
      if (info) {
        callees.set(id, info)
      }
    }
  }
}
