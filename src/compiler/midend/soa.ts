import { localOf, type OptFlags, strOf, visitControlStmt } from './inline.ts'
import { type Compiled, type IR, isIR } from './ir.ts'
import {
  type AliasCtx,
  type CollectCtx,
  collectAliasesItem,
  collectList,
  findNonNegIntSlots,
  parseDistinctObjLit,
  type SoaAlias,
  type SoaPlan,
  type StaticObj,
} from './soa-analyze.ts'
import { decomposePodRingArrays } from './soa-pod-ring.ts'
import { type VerifyCtx, verifyStmt } from './soa-verify.ts'

type SoaRewriteCtx = {
  readonly fn: Compiled
  readonly plans: ReadonlyMap<number, SoaPlan>
  readonly aliases: ReadonlyMap<number, SoaAlias>
}

function buildPushBlock(plan: SoaPlan, obj: StaticObj, ctx: SoaRewriteCtx): IR {
  const stmts: IR[] = []
  const temps = new Map<string, number>()

  for (const p of obj.pairs) {
    const tmp = ctx.fn[1]++
    stmts.push(['init', tmp, rwExpr(p.val, ctx)])
    temps.set(p.key, tmp)
  }

  for (const k of plan.keys) {
    const arrSlot = plan.keySlots.get(k)
    const tmpSlot = temps.get(k)
    if (arrSlot !== undefined && tmpSlot !== undefined) {
      stmts.push(['discard', ['method', 'push', ['local', arrSlot], ['local', tmpSlot]]])
    }
  }

  return ['block', ...stmts]
}

function rwFieldBase(base: unknown, key: string, ctx: SoaRewriteCtx): [number, IR] | null {
  const s = localOf(base)
  if (s >= 0) {
    const al = ctx.aliases.get(s)
    const slot = al ? ctx.plans.get(al.arrSlot)?.keySlots.get(key) : undefined
    if (al && slot !== undefined) {
      return [slot, ['local', al.idxSlot]]
    }
  }
  if (isIR(base) && base[0] === 'get' && base.length === 3 && isIR(base[2])) {
    const slot = ctx.plans.get(localOf(base[1]))?.keySlots.get(key)
    if (slot !== undefined) {
      return [slot, rwExpr(base[2], ctx)]
    }
  }
  return null
}

function rwExpr(ir: IR, ctx: SoaRewriteCtx): IR {
  const op = ir[0]

  if (op === 'seq') {
    const tail = ir[ir.length - 1]
    return [
      'seq',
      ...rwList(ir.slice(1, -1).filter(isIR), ctx),
      isIR(tail) ? rwExpr(tail, ctx) : tail,
    ]
  }

  if (op === 'get' && ir.length === 3) {
    const key = strOf(ir[2])
    if (key !== null) {
      const plan = ctx.plans.get(localOf(ir[1]))
      if (plan && key === 'length') {
        return ['get', ['local', plan.firstSlot], ['str', 'length']]
      }
      const target = rwFieldBase(ir[1], key, ctx)
      if (target) {
        return ['get', ['local', target[0]], target[1]]
      }
    }
  }

  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const s = localOf(ir[1])
    if (ctx.plans.has(s)) {
      return op === 'typeof' ? ['str', 'object'] : ['bool', true]
    }
    const al = ctx.aliases.get(s)
    if (al && ctx.plans.has(al.arrSlot) && op === 'typeof') {
      return ['str', 'object']
    }
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      ir[i] = rwExpr(ir[i] as IR, ctx)
    }
  }

  return ir
}

function rwStmtToList(st: IR, ctx: SoaRewriteCtx): IR[] {
  const op = st[0]

  if (op === 'block') {
    return [['block', ...rwList(st.slice(1).filter(isIR), ctx)]]
  }

  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    const plan = ctx.plans.get(st[1])
    if (plan) {
      const out: IR[] = []
      for (const k of plan.keys) {
        const ks = plan.keySlots.get(k)
        if (ks !== undefined) {
          out.push(['init', ks, ['array']])
        }
      }
      for (let i = 1; i < st[2].length; i++) {
        const obj = isIR(st[2][i]) ? parseDistinctObjLit(st[2][i] as IR) : null
        if (obj) {
          out.push(buildPushBlock(plan, obj, ctx))
        }
      }
      return out
    }
    const al = ctx.aliases.get(st[1])
    if (al && ctx.plans.has(al.arrSlot)) {
      return []
    }
  }

  if (
    op === 'discard' &&
    st.length === 2 &&
    isIR(st[1]) &&
    st[1][0] === 'method' &&
    st[1][1] === 'push' &&
    st[1].length === 4
  ) {
    const plan = ctx.plans.get(localOf(st[1][2]))
    const obj = plan && isIR(st[1][3]) ? parseDistinctObjLit(st[1][3]) : null
    if (plan && obj) {
      return [buildPushBlock(plan, obj, ctx)]
    }
  }

  if (op === 'write' && st.length === 4) {
    const key = strOf(st[2])
    const target = key !== null ? rwFieldBase(st[1], key, ctx) : null
    if (target) {
      return [['write', ['local', target[0]], target[1], isIR(st[3]) ? rwExpr(st[3], ctx) : st[3]]]
    }
  }

  const rwSingle = (s: IR): IR => {
    const out = rwStmtToList(s, ctx)
    return out.length === 1 ? out[0] : ['block', ...out]
  }

  if (!visitControlStmt(st, (e) => rwExpr(e, ctx), rwSingle)) {
    rwExpr(st, ctx)
  }

  return [st]
}

const rwList = (stmts: readonly IR[], ctx: SoaRewriteCtx): IR[] =>
  stmts.flatMap((s) => rwStmtToList(s, ctx))

function runSoaFn(fn: Compiled): void {
  const slots = fn[1]
  const c: CollectCtx = {
    slots,
    initCount: new Array<number>(slots).fill(0),
    mutated: new Array<boolean>(slots).fill(false),
    cands: new Map(),
  }
  collectList(fn[2], 0, fn[2].length, false, c)

  for (const [s] of [...c.cands]) {
    if (c.initCount[s] !== 1 || c.mutated[s]) {
      c.cands.delete(s)
    }
  }

  if (c.cands.size === 0) {
    return
  }

  const nonNeg = findNonNegIntSlots(fn)
  const aliases = new Map<number, SoaAlias>()
  const aliasCtx: AliasCtx = {
    cands: c.cands,
    initCount: c.initCount,
    mutated: c.mutated,
    nonNeg,
    aliases,
    inBounds: new Map(),
  }

  for (const st of fn[2]) {
    collectAliasesItem(st, false, aliasCtx)
  }

  const vCtx: VerifyCtx = {
    cands: c.cands,
    aliases,
    nonNeg,
    inBounds: new Map(),
    activeLoops: new Set(),
  }

  for (const st of fn[2]) {
    verifyStmt(st, vCtx)
  }

  const plans = new Map<number, SoaPlan>()

  for (const cand of c.cands.values()) {
    const ks = cand.keySet
    if (
      !cand.keys ||
      !ks ||
      cand.keys.length === 0 ||
      ![...cand.usedKeys].every((k) => ks.has(k))
    ) {
      continue
    }
    if (fn[1] + cand.keys.length > 384) {
      continue
    }
    const keySlots = new Map<string, number>()
    for (const k of cand.keys) {
      keySlots.set(k, fn[1]++)
    }
    const firstSlot = keySlots.get(cand.keys[0])
    if (firstSlot !== undefined) {
      plans.set(cand.slot, { keys: cand.keys, keySlots, firstSlot })
    }
  }

  if (plans.size === 0) {
    return
  }

  fn[2] = rwList(fn[2], { fn, plans, aliases })
}

export function decomposeStructArrays(functions: Compiled[], flags: OptFlags): void {
  if (flags.noArc || flags.hasProxy) {
    return
  }
  for (const fn of functions) {
    if (fn.length < 4) {
      runSoaFn(fn)
    }
  }
  decomposePodRingArrays(functions, flags)
}
