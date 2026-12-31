import { localOf, strOf, visitControlStmt } from './inline.ts'
import { type Compiled, type IR, isIR } from './ir.ts'
import { matchPodConstruct, type PodClassInfo } from './sra-pod.ts'

export type RingPlan = {
  readonly len: number
  readonly info: PodClassInfo
  readonly colSlots: Map<string, number>
}

export type NodePlan = {
  readonly info: PodClassInfo
  readonly fieldSlots: Map<string, number>
}

export type AliasPlan = {
  readonly arrSlot: number
  readonly fieldSlots: Map<string, number>
}

export type RingRewriteCtx = {
  readonly fn: Compiled
  readonly rings: ReadonlyMap<number, RingPlan>
  readonly nodes: ReadonlyMap<number, NodePlan>
  readonly aliases: ReadonlyMap<number, AliasPlan>
}

function evalPodArgs(
  args: readonly IR[],
  info: PodClassInfo,
  ctx: RingRewriteCtx,
): {
  pre: IR[]
  vals: Map<string, IR>
} {
  const pre: IR[] = []
  const argVals: IR[] = []

  for (const a of args) {
    const rw = rwExpr(a, ctx)
    if (
      rw[0] === 'num' ||
      rw[0] === 'str' ||
      rw[0] === 'bool' ||
      rw[0] === 'null' ||
      rw[0] === 'undefined' ||
      rw[0] === 'local'
    ) {
      argVals.push(rw)
    } else {
      const tmp = ctx.fn[1]++
      pre.push(['init', tmp, rw])
      argVals.push(['local', tmp])
    }
  }

  const vals = new Map<string, IR>()
  for (const f of info.fields) {
    if (f.kind === 'param') {
      vals.set(f.key, f.idx < argVals.length ? argVals[f.idx] : ['undefined'])
    } else {
      vals.set(f.key, f.val)
    }
  }

  return { pre, vals }
}

function rwExpr(ir: IR, ctx: RingRewriteCtx): IR {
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
    const s = localOf(ir[1])
    const ks = strOf(ir[2])
    const ring = ctx.rings.get(s)
    if (ring && ks === 'length') {
      return ['num', ring.len]
    }
    const node = ctx.nodes.get(s)
    if (node && ks !== null) {
      const fs = node.fieldSlots.get(ks)
      if (fs !== undefined) {
        return ['local', fs]
      }
    }
    const al = ctx.aliases.get(s)
    if (al && ks !== null) {
      const fs = al.fieldSlots.get(ks)
      if (fs !== undefined) {
        return ['local', fs]
      }
    }
  }

  if (op === 'stepField' && ir.length === 5) {
    const node = ctx.nodes.get(localOf(ir[1]))
    const ks = strOf(ir[2])
    if (node && ks !== null) {
      const fs = node.fieldSlots.get(ks)
      if (fs !== undefined) {
        return ['stepLocal', fs, ir[3], ir[4]]
      }
    }
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      ir[i] = rwExpr(ir[i] as IR, ctx)
    }
  }

  return ir
}

function rwStmtToList(st: IR, ctx: RingRewriteCtx): IR[] {
  const op = st[0]

  if (op === 'block') {
    return [['block', ...rwList(st.slice(1).filter(isIR), ctx)]]
  }

  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    const s = st[1]
    const ring = ctx.rings.get(s)
    if (ring) {
      const out: IR[] = []
      for (const f of ring.info.fields) {
        const cs = ring.colSlots.get(f.key)
        if (cs !== undefined) {
          out.push(['init', cs, ['builtin', 'array_new', ['num', ring.len]]])
        }
      }
      return out
    }

    const node = ctx.nodes.get(s)
    if (node) {
      const ctor = matchPodConstruct(st[2])
      if (ctor) {
        const { pre, vals } = evalPodArgs(ctor.args, node.info, ctx)
        const out: IR[] = [...pre]
        for (const f of node.info.fields) {
          const fs = node.fieldSlots.get(f.key)
          if (fs !== undefined) {
            out.push(['init', fs, vals.get(f.key) ?? ['undefined']])
          }
        }
        return out
      }
    }

    const al = ctx.aliases.get(s)
    if (al && st[2][0] === 'get' && st[2].length === 3 && isIR(st[2][2])) {
      const ringPlan = ctx.rings.get(al.arrSlot)
      if (ringPlan) {
        const idxSlot = ctx.fn[1]++
        const out: IR[] = [['init', idxSlot, rwExpr(st[2][2], ctx)]]
        for (const [k, fs] of al.fieldSlots) {
          const cs = ringPlan.colSlots.get(k)
          if (cs !== undefined) {
            out.push(['init', fs, ['get', ['local', cs], ['local', idxSlot]]])
          }
        }
        return out
      }
    }
  }

  if (op === 'write' && st.length === 4 && isIR(st[2]) && isIR(st[3])) {
    const s = localOf(st[1])
    const ring = ctx.rings.get(s)
    if (ring) {
      const idxSlot = ctx.fn[1]++
      const ctor = matchPodConstruct(st[3])
      if (ctor) {
        const { pre, vals } = evalPodArgs(ctor.args, ring.info, ctx)
        const out: IR[] = [['init', idxSlot, rwExpr(st[2], ctx)], ...pre]
        for (const f of ring.info.fields) {
          const cs = ring.colSlots.get(f.key)
          if (cs !== undefined) {
            out.push(['write', ['local', cs], ['local', idxSlot], vals.get(f.key) ?? ['undefined']])
          }
        }
        return [['block', ...out]]
      }
      const node = ctx.nodes.get(localOf(st[3]))
      if (node) {
        const out: IR[] = [['init', idxSlot, rwExpr(st[2], ctx)]]
        for (const f of ring.info.fields) {
          const cs = ring.colSlots.get(f.key)
          const fs = node.fieldSlots.get(f.key)
          if (cs !== undefined && fs !== undefined) {
            out.push(['write', ['local', cs], ['local', idxSlot], ['local', fs]])
          }
        }
        return [['block', ...out]]
      }
    }

    const node = ctx.nodes.get(s)
    const ks = strOf(st[2])
    if (node && ks !== null) {
      const fs = node.fieldSlots.get(ks)
      if (fs !== undefined) {
        return [['set', fs, rwExpr(st[3], ctx)]]
      }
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

function isPodScalarLit(ir: IR): boolean {
  return (
    ir[0] === 'num' ||
    ir[0] === 'bool' ||
    ir[0] === 'null' ||
    ir[0] === 'undefined' ||
    ir[0] === 'special'
  )
}

function isNumLit(ir: IR): boolean {
  return ir[0] === 'num' || ir[0] === 'special'
}

function matchConstFillLoop(st: IR, ringSlot: number, ring: RingPlan): Map<string, IR> | null {
  if (ring.len > 4096 || st[0] !== 'block' || st.length !== 3) {
    return null
  }
  const initSt = st[1]
  const wh = st[2]
  if (!isIR(initSt) || initSt[0] !== 'init' || typeof initSt[1] !== 'number' || !isIR(initSt[2])) {
    return null
  }
  const idxSlot = initSt[1]
  if (
    initSt[2][0] !== 'num' ||
    initSt[2][1] !== 0 ||
    !isIR(wh) ||
    wh[0] !== 'while' ||
    wh.length !== 4
  ) {
    return null
  }
  const cond = wh[1]
  const isRingLen =
    isIR(cond) &&
    isIR(cond[2]) &&
    ((cond[2][0] === 'num' && cond[2][1] === ring.len) ||
      (cond[2][0] === 'get' &&
        cond[2].length === 3 &&
        localOf(cond[2][1]) === ringSlot &&
        strOf(cond[2][2]) === 'length'))
  if (!isIR(cond) || cond[0] !== '<' || localOf(cond[1]) !== idxSlot || !isRingLen) {
    return null
  }
  const upd = wh[3]
  if (
    !isIR(upd) ||
    upd[0] !== 'block' ||
    upd.length !== 2 ||
    !isIR(upd[1]) ||
    upd[1][0] !== 'discard' ||
    !isIR(upd[1][1]) ||
    upd[1][1][0] !== 'stepLocal' ||
    upd[1][1][1] !== idxSlot ||
    upd[1][1][2] !== true
  ) {
    return null
  }
  let body = wh[2]
  while (isIR(body) && body[0] === 'block' && body.length === 2) {
    body = body[1]
  }
  if (!isIR(body) || body[0] !== 'write' || body.length !== 4) {
    return null
  }
  if (localOf(body[1]) !== ringSlot || localOf(body[2]) !== idxSlot || !isIR(body[3])) {
    return null
  }
  const ctor = matchPodConstruct(body[3])
  if (!ctor) {
    return null
  }
  const vals = new Map<string, IR>()
  for (const f of ring.info.fields) {
    if (f.kind === 'param') {
      const a = f.idx < ctor.args.length ? ctor.args[f.idx] : (['undefined'] as IR)
      if (!isPodScalarLit(a)) {
        return null
      }
      vals.set(f.key, a)
    } else {
      if (!isPodScalarLit(f.val)) {
        return null
      }
      vals.set(f.key, f.val)
    }
  }
  return vals
}

export const rwList = (stmts: readonly IR[], ctx: RingRewriteCtx): IR[] => {
  const out: IR[] = []
  for (let i = 0; i < stmts.length; i++) {
    const st = stmts[i]
    if (st[0] === 'init' && typeof st[1] === 'number' && i + 1 < stmts.length) {
      const ring = ctx.rings.get(st[1])
      const fill = ring ? matchConstFillLoop(stmts[i + 1], st[1], ring) : null
      if (ring && fill) {
        if (ring.len <= 64) {
          for (const f of ring.info.fields) {
            const cs = ring.colSlots.get(f.key)
            const v = fill.get(f.key) ?? (['undefined'] as IR)
            if (cs !== undefined) {
              const elems: IR[] = Array.from(
                { length: ring.len },
                () => [v[0], ...v.slice(1)] as IR,
              )
              out.push(['init', cs, ['array', ...elems]])
            }
          }
          i++
          continue
        }
        const allNum = ring.info.fields.every((f) =>
          isNumLit(fill.get(f.key) ?? (['undefined'] as IR)),
        )
        if (allNum) {
          for (const f of ring.info.fields) {
            const cs = ring.colSlots.get(f.key)
            const v = fill.get(f.key) ?? (['num', 0] as IR)
            if (cs !== undefined) {
              out.push(['init', cs, ['builtin', 'array_new', ['num', ring.len]]])
              out.push(['discard', ['method', 'fill', ['local', cs], [v[0], ...v.slice(1)] as IR]])
            }
          }
          i++
          continue
        }
      }
    }
    out.push(...rwStmtToList(st, ctx))
  }
  return out
}
