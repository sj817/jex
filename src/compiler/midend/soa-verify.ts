import { localOf, sameKeySet, strOf, visitControlStmt } from './inline.ts'
import { type IR, isIR, loopCoreEnd } from './ir.ts'
import {
  matchInBoundsWhile,
  matchLocalGetLocal,
  parseDistinctObjLit,
  type SoaAlias,
  type SoaCand,
} from './soa-analyze.ts'

export type VerifyCtx = {
  readonly cands: Map<number, SoaCand>
  readonly aliases: Map<number, SoaAlias>
  readonly nonNeg: ReadonlySet<number>
  readonly inBounds: Map<number, Set<number>>
  readonly activeLoops: Set<IR>
}

function verifyKeyAccess(
  base: unknown,
  key: unknown,
  ctx: VerifyCtx,
  allowArrLen: boolean,
): boolean {
  const ks = strOf(key)
  const s = localOf(base)

  if (s >= 0) {
    const cand = ctx.cands.get(s)
    if (cand) {
      if (!(allowArrLen && ks === 'length')) {
        ctx.cands.delete(cand.slot)
      }
      return true
    }
    const al = ctx.aliases.get(s)
    if (al) {
      const owner = ctx.cands.get(al.arrSlot)
      if (!owner || !ctx.activeLoops.has(al.loopBody) || ks === null) {
        ctx.cands.delete(al.arrSlot)
      } else {
        owner.usedKeys.add(ks)
      }
      return true
    }
  }

  const pair = matchLocalGetLocal(base)
  if (!pair) {
    return false
  }

  const cand = ctx.cands.get(pair[0])

  if (!cand || !ctx.inBounds.get(cand.slot)?.has(pair[1])) {
    return false
  }

  if (ks === null) {
    ctx.cands.delete(cand.slot)
  } else {
    cand.usedKeys.add(ks)
  }

  return true
}

export function verifyExpr(ir: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) {
    return
  }

  const op = ir[0]

  if (op === 'seq') {
    for (let i = 1; i < ir.length - 1; i++) {
      if (isIR(ir[i])) {
        verifyStmt(ir[i] as IR, ctx)
      }
    }
    if (isIR(ir[ir.length - 1])) {
      verifyExpr(ir[ir.length - 1] as IR, ctx)
    }
    return
  }

  if (op === 'local' && typeof ir[1] === 'number') {
    ctx.cands.delete(ir[1])
    const al = ctx.aliases.get(ir[1])
    if (al) {
      ctx.cands.delete(al.arrSlot)
    }
    return
  }

  if (op === 'get' && ir.length === 3 && verifyKeyAccess(ir[1], ir[2], ctx, true)) {
    return
  }

  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const s = localOf(ir[1])
    if (s >= 0) {
      if (ctx.cands.has(s)) {
        return
      }
      const al = ctx.aliases.get(s)
      if (al) {
        if (op !== 'typeof' || !ctx.activeLoops.has(al.loopBody)) {
          ctx.cands.delete(al.arrSlot)
        }
        return
      }
    }
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      verifyExpr(ir[i] as IR, ctx)
    }
  }
}

function verifyPushDiscard(st: IR, ctx: VerifyCtx): boolean {
  if (st[0] !== 'discard' || st.length !== 2 || !isIR(st[1])) {
    return false
  }

  const call = st[1]

  if (call[0] !== 'method' || call[1] !== 'push' || call.length !== 4) {
    return false
  }

  const cand = ctx.cands.get(localOf(call[2]))
  if (!cand) {
    return false
  }

  const obj = isIR(call[3]) ? parseDistinctObjLit(call[3]) : null

  if (!obj) {
    ctx.cands.delete(cand.slot)
    return true
  }

  if (!cand.keySet) {
    cand.keys = obj.keys
    cand.keySet = new Set(obj.keys)
  } else if (!sameKeySet(cand.keySet, obj.keySet)) {
    ctx.cands.delete(cand.slot)
    return true
  }

  for (const p of obj.pairs) {
    verifyExpr(p.val, ctx)
  }

  return true
}

export function verifyStmt(st: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) {
    return
  }

  const op = st[0]

  if (op === 'block') {
    for (let i = 1; i < st.length; i++) {
      if (isIR(st[i])) {
        verifyStmt(st[i] as IR, ctx)
      }
    }
    return
  }

  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    if (ctx.cands.has(st[1])) {
      for (let i = 1; i < st[2].length; i++) {
        const obj = st[2][i]
        if (isIR(obj)) {
          for (let k = 2; k < obj.length; k += 2) {
            if (isIR(obj[k])) {
              verifyExpr(obj[k] as IR, ctx)
            }
          }
        }
      }
      return
    }
    const al = ctx.aliases.get(st[1])
    if (al && ctx.activeLoops.has(al.loopBody)) {
      return
    }
  }

  if (verifyPushDiscard(st, ctx)) {
    return
  }

  if (op === 'write' && st.length === 4 && verifyKeyAccess(st[1], st[2], ctx, false)) {
    if (isIR(st[3])) {
      verifyExpr(st[3], ctx)
    }
    return
  }

  if (op === 'while') {
    const pair = matchInBoundsWhile(st, ctx.nonNeg)
    if (isIR(st[1])) {
      verifyExpr(st[1], ctx)
    }
    if (pair && ctx.cands.has(pair[0])) {
      const [arrSlot, idxSlot] = pair
      let set = ctx.inBounds.get(arrSlot)
      if (!set) {
        set = new Set()
        ctx.inBounds.set(arrSlot, set)
      }
      const had = set.has(idxSlot)
      set.add(idxSlot)
      ctx.activeLoops.add(st[2] as IR)
      verifyStmt(st[2] as IR, ctx)
      ctx.activeLoops.delete(st[2] as IR)
      if (!had) {
        set.delete(idxSlot)
      }
    } else if (isIR(st[2])) {
      verifyStmt(st[2], ctx)
    }
    if (loopCoreEnd(st) === 4 && isIR(st[3])) {
      verifyStmt(st[3], ctx)
    }
    return
  }

  const onExpr = (e: IR): undefined => {
    verifyExpr(e, ctx)
  }
  const onStmt = (s: IR): undefined => {
    verifyStmt(s, ctx)
  }

  if (!visitControlStmt(st, onExpr, onStmt)) {
    verifyExpr(st, ctx)
  }
}
