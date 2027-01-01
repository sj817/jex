import { localOf, strOf, visitControlStmt } from './inline.ts'
import { type Compiled, type IR, isIR } from './ir.ts'
import {
  arrIdxOf,
  parseStaticArrLit,
  parseStaticObjLit,
  type RewriteCtx,
  type SraPlan,
} from './sra-helpers.ts'

function buildReassignBlock(
  fn: Compiled,
  targets: readonly { slot: number | null; expr: IR }[],
): IR {
  const realWrites = targets.filter((t): t is { slot: number; expr: IR } => t.slot !== null)
  if (targets.length === 0) {
    return ['block']
  }
  if (targets.length === 1 && realWrites.length === 1) {
    return ['set', realWrites[0].slot, realWrites[0].expr]
  }

  const stmts: IR[] = []
  const temps: { target: number; temp: number }[] = []

  for (const t of targets) {
    if (t.slot === null) {
      stmts.push(['discard', t.expr])
    } else {
      const tmp = fn[1]++
      stmts.push(['init', tmp, t.expr])
      temps.push({ target: t.slot, temp: tmp })
    }
  }

  for (const { target, temp } of temps) {
    stmts.push(['set', target, ['local', temp]])
  }

  return ['block', ...stmts]
}

const planOfLocal = (n: unknown, ctx: RewriteCtx): SraPlan | null => {
  const s = localOf(n)
  return s >= 0 ? (ctx.plans.get(s) ?? null) : null
}

function targetSlotForPlan(plan: SraPlan, key: unknown): number {
  if (plan.kind === 'obj') {
    const ks = strOf(key)
    return ks !== null ? (plan.keySlots.get(ks) ?? -1) : -1
  }
  const idx = arrIdxOf(key, plan.elemSlots.length)
  return idx >= 0 ? plan.elemSlots[idx] : -1
}

function rwExpr(ir: IR, ctx: RewriteCtx): IR {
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
    const p = planOfLocal(ir[1], ctx)
    if (p) {
      if (p.kind === 'arr' && strOf(ir[2]) === 'length') {
        return ['num', p.elemSlots.length]
      }
      return ['local', targetSlotForPlan(p, ir[2])]
    }
  }

  if (op === 'stepField' && ir.length === 5) {
    const p = planOfLocal(ir[1], ctx)
    if (p) {
      return ['stepLocal', targetSlotForPlan(p, ir[2]), ir[3], ir[4]]
    }
  }

  if (op === 'in' && ir.length === 3 && planOfLocal(ir[2], ctx)) {
    return ['bool', true]
  }

  if (op === 'typeof' && ir.length === 2 && planOfLocal(ir[1], ctx)) {
    return ['str', 'object']
  }

  if (op === 'isArray' && ir.length === 2) {
    const p = planOfLocal(ir[1], ctx)
    if (p) {
      return ['bool', p.kind === 'arr']
    }
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      ir[i] = rwExpr(ir[i] as IR, ctx)
    }
  }

  return ir
}

function rwStmtToList(st: IR, ctx: RewriteCtx): IR[] {
  const op = st[0]

  if (op === 'block') {
    return [['block', ...rwList(st.slice(1).filter(isIR), ctx)]]
  }

  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    const p = ctx.plans.get(st[1])
    if (p) {
      if (p.kind === 'obj') {
        const obj = parseStaticObjLit(st[2])
        if (obj) {
          return obj.entries.map((e): IR => {
            const dst = p.keySlots.get(e.key)
            return e.isFinal && dst !== undefined
              ? ['init', dst, rwExpr(e.val, ctx)]
              : ['discard', rwExpr(e.val, ctx)]
          })
        }
      } else {
        const elems = parseStaticArrLit(st[2])
        if (elems && elems.length > 0) {
          return elems.map((el, i): IR => ['init', p.elemSlots[i], rwExpr(el, ctx)])
        }
      }
    }
  }

  if (op === 'set' && typeof st[1] === 'number' && isIR(st[2])) {
    const p = ctx.plans.get(st[1])
    if (p) {
      if (st[2][0] === 'undefined' && p.clearIdx >= 0) {
        return []
      }
      if (p.kind === 'obj') {
        const obj = parseStaticObjLit(st[2])
        if (obj) {
          return [
            buildReassignBlock(
              ctx.fn,
              obj.entries.map((e) => ({
                slot: e.isFinal ? (p.keySlots.get(e.key) ?? null) : null,
                expr: rwExpr(e.val, ctx),
              })),
            ),
          ]
        }
      } else {
        const elems = parseStaticArrLit(st[2])
        if (elems) {
          return [
            buildReassignBlock(
              ctx.fn,
              elems.map((el, i) => ({ slot: p.elemSlots[i], expr: rwExpr(el, ctx) })),
            ),
          ]
        }
      }
    }
  }

  if (op === 'write' && st.length === 4) {
    const p = planOfLocal(st[1], ctx)
    if (p) {
      return [['set', targetSlotForPlan(p, st[2]), isIR(st[3]) ? rwExpr(st[3], ctx) : st[3]]]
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

const rwList = (stmts: readonly IR[], ctx: RewriteCtx): IR[] =>
  stmts.flatMap((s) => rwStmtToList(s, ctx))

export { rwList }
