import { localOf, type OptFlags, sameKeySet, strOf, visitControlStmt } from './inline.ts'
import { type Compiled, type IR, isIR } from './ir.ts'
import {
  arrIdxOf,
  buildPodObjLit,
  type CollectCtx,
  collectFromList,
  foldCopyAliasesInFn,
  isSimplePodArg,
  locateCleanupClears,
  type PodClassInfo,
  parseStaticArrLit,
  parseStaticObjLit,
  type RewriteCtx,
  type SraCand,
  type SraPlan,
  scanPodClasses,
  type VerifyCtx,
} from './sra-helpers.ts'

const checkLiveRange = (c: SraCand, ctx: VerifyCtx): boolean => {
  if (c.clearIdx < 0) return true
  const cur = ctx.activeIdx.get(c.container)
  return cur !== undefined && cur > c.initIdx && cur < c.clearIdx
}

const localCand = (n: unknown, ctx: VerifyCtx): SraCand | null => {
  const s = localOf(n)
  return s >= 0 ? (ctx.cands.get(s) ?? null) : null
}

function validKeyForCand(c: SraCand, key: unknown, allowLen: boolean): boolean {
  const ks = strOf(key)
  if (c.kind === 'obj') return ks !== null && c.keySet.has(ks)
  return (allowLen && ks === 'length') || arrIdxOf(key, c.len) >= 0
}

function verifyExpr(ir: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) return
  const op = ir[0]
  if (op === 'seq') {
    verifyList(ir, 1, ir.length - 1, ctx)
    if (isIR(ir[ir.length - 1])) verifyExpr(ir[ir.length - 1] as IR, ctx)
    return
  }
  if ((op === 'local' || op === 'stepLocal') && typeof ir[1] === 'number') {
    ctx.cands.delete(ir[1])
    return
  }
  if (op === 'get' && ir.length === 3) {
    const c = localCand(ir[1], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx) || !validKeyForCand(c, ir[2], true)) ctx.cands.delete(c.slot)
      return
    }
  }
  if (op === 'stepField' && ir.length === 5) {
    const c = localCand(ir[1], ctx)
    if (c) {
      const ok =
        !ctx.flags.noArc &&
        checkLiveRange(c, ctx) &&
        typeof ir[3] === 'boolean' &&
        typeof ir[4] === 'boolean' &&
        validKeyForCand(c, ir[2], false)
      if (!ok) ctx.cands.delete(c.slot)
      return
    }
  }
  if (op === 'in' && ir.length === 3) {
    const c = localCand(ir[2], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx) || c.kind !== 'obj' || !validKeyForCand(c, ir[1], false))
        ctx.cands.delete(c.slot)
      return
    }
  }
  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const c = localCand(ir[1], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx)) ctx.cands.delete(c.slot)
      return
    }
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) verifyExpr(ir[i] as IR, ctx)
}

function verifyCandInitOrSet(
  st: IR,
  container: unknown[] | null,
  idx: number,
  ctx: VerifyCtx,
): void {
  const c = typeof st[1] === 'number' ? ctx.cands.get(st[1]) : undefined
  if (!c) return
  if (st[0] === 'init') {
    if (c.container !== container || c.initIdx !== idx || !isIR(st[2])) {
      ctx.cands.delete(c.slot)
      return
    }
    const inner =
      (st[2][0] === 'asObject' || st[2][0] === 'asArray') && isIR(st[2][1]) ? st[2][1] : st[2]
    const step = inner[0] === 'object' ? 2 : 1
    for (let i = inner[0] === 'object' ? 2 : 1; i < inner.length; i += step)
      if (isIR(inner[i])) verifyExpr(inner[i] as IR, ctx)
    return
  }
  if (c.clearIdx === idx && c.container === container) return
  if (!checkLiveRange(c, ctx) || !isIR(st[2])) {
    ctx.cands.delete(c.slot)
    return
  }
  if (c.kind === 'obj') {
    const obj = parseStaticObjLit(st[2])
    if (!obj || !sameKeySet(c.keySet, obj.keySet)) ctx.cands.delete(c.slot)
    else for (const e of obj.entries) verifyExpr(e.val, ctx)
  } else {
    const arr = parseStaticArrLit(st[2])
    if (!arr || arr.length !== c.len) ctx.cands.delete(c.slot)
    else for (const el of arr) verifyExpr(el, ctx)
  }
}

function verifyStmt(st: IR, container: unknown[] | null, idx: number, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) return
  const op = st[0]
  if (op === 'block') {
    verifyList(st, 1, st.length, ctx)
    return
  }
  if ((op === 'init' || op === 'set') && typeof st[1] === 'number' && ctx.cands.has(st[1])) {
    verifyCandInitOrSet(st, container, idx, ctx)
    return
  }
  if (op === 'write' && st.length === 4) {
    const c = localCand(st[1], ctx)
    if (c) {
      if (ctx.flags.noArc || !checkLiveRange(c, ctx) || !validKeyForCand(c, st[2], false))
        ctx.cands.delete(c.slot)
      if (isIR(st[3])) verifyExpr(st[3], ctx)
      return
    }
  }
  const onExpr = (e: IR): undefined => {
    verifyExpr(e, ctx)
  }
  const onStmt = (s: IR): undefined => {
    verifyStmt(s, null, -1, ctx)
  }
  if (!visitControlStmt(st, onExpr, onStmt)) verifyExpr(st, ctx)
}

function verifyList(list: unknown[], start: number, end: number, ctx: VerifyCtx): void {
  const prev = ctx.activeIdx.get(list)
  for (let i = start; i < end; i++) {
    ctx.activeIdx.set(list, i)
    if (isIR(list[i])) verifyStmt(list[i] as IR, list, i, ctx)
  }
  if (prev === undefined) ctx.activeIdx.delete(list)
  else ctx.activeIdx.set(list, prev)
}

function buildReassignBlock(
  fn: Compiled,
  targets: readonly { slot: number | null; expr: IR }[],
): IR {
  const realWrites = targets.filter((t): t is { slot: number; expr: IR } => t.slot !== null)
  if (targets.length === 0) return ['block']
  if (targets.length === 1 && realWrites.length === 1)
    return ['set', realWrites[0].slot, realWrites[0].expr]
  const stmts: IR[] = []
  const temps: { target: number; temp: number }[] = []
  for (const t of targets) {
    if (t.slot === null) stmts.push(['discard', t.expr])
    else {
      const tmp = fn[1]++
      stmts.push(['init', tmp, t.expr])
      temps.push({ target: t.slot, temp: tmp })
    }
  }
  for (const { target, temp } of temps) stmts.push(['set', target, ['local', temp]])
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
      if (p.kind === 'arr' && strOf(ir[2]) === 'length') return ['num', p.elemSlots.length]
      return ['local', targetSlotForPlan(p, ir[2])]
    }
  }
  if (op === 'stepField' && ir.length === 5) {
    const p = planOfLocal(ir[1], ctx)
    if (p) return ['stepLocal', targetSlotForPlan(p, ir[2]), ir[3], ir[4]]
  }
  if (op === 'in' && ir.length === 3 && planOfLocal(ir[2], ctx)) return ['bool', true]
  if (op === 'typeof' && ir.length === 2 && planOfLocal(ir[1], ctx)) return ['str', 'object']
  if (op === 'isArray' && ir.length === 2) {
    const p = planOfLocal(ir[1], ctx)
    if (p) return ['bool', p.kind === 'arr']
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) ir[i] = rwExpr(ir[i] as IR, ctx)
  return ir
}

function rwStmtToList(st: IR, ctx: RewriteCtx): IR[] {
  const op = st[0]
  if (op === 'block') return [['block', ...rwList(st.slice(1).filter(isIR), ctx)]]
  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    const p = ctx.plans.get(st[1])
    if (p) {
      if (p.kind === 'obj') {
        const obj = parseStaticObjLit(st[2])
        if (obj)
          return obj.entries.map((e): IR => {
            const dst = p.keySlots.get(e.key)
            return e.isFinal && dst !== undefined
              ? ['init', dst, rwExpr(e.val, ctx)]
              : ['discard', rwExpr(e.val, ctx)]
          })
      } else {
        const elems = parseStaticArrLit(st[2])
        if (elems) return elems.map((el, i): IR => ['init', p.elemSlots[i], rwExpr(el, ctx)])
      }
    }
  }
  if (op === 'set' && typeof st[1] === 'number' && isIR(st[2])) {
    const p = ctx.plans.get(st[1])
    if (p) {
      if (st[2][0] === 'undefined' && p.clearIdx >= 0) return []
      if (p.kind === 'obj') {
        const obj = parseStaticObjLit(st[2])
        if (obj)
          return [
            buildReassignBlock(
              ctx.fn,
              obj.entries.map((e) => ({
                slot: e.isFinal ? (p.keySlots.get(e.key) ?? null) : null,
                expr: rwExpr(e.val, ctx),
              })),
            ),
          ]
      } else {
        const elems = parseStaticArrLit(st[2])
        if (elems)
          return [
            buildReassignBlock(
              ctx.fn,
              elems.map((el, i) => ({ slot: p.elemSlots[i], expr: rwExpr(el, ctx) })),
            ),
          ]
      }
    }
  }
  if (op === 'write' && st.length === 4) {
    const p = planOfLocal(st[1], ctx)
    if (p) return [['set', targetSlotForPlan(p, st[2]), isIR(st[3]) ? rwExpr(st[3], ctx) : st[3]]]
  }
  const rwSingle = (s: IR): IR => {
    const out = rwStmtToList(s, ctx)
    return out.length === 1 ? out[0] : ['block', ...out]
  }
  if (!visitControlStmt(st, (e) => rwExpr(e, ctx), rwSingle)) rwExpr(st, ctx)
  return [st]
}

const rwList = (stmts: readonly IR[], ctx: RewriteCtx): IR[] =>
  stmts.flatMap((s) => rwStmtToList(s, ctx))

function runSraPass(fn: Compiled, flags: OptFlags): boolean {
  foldCopyAliasesInFn(fn)
  const slots = fn[1]
  const c: CollectCtx = {
    slots,
    initCount: new Array<number>(slots).fill(0),
    disq: new Array<boolean>(slots).fill(false),
    cands: new Map(),
  }
  collectFromList(fn[2], 0, fn[2].length, false, c)
  for (const [s] of [...c.cands]) if (c.disq[s] || c.initCount[s] !== 1) c.cands.delete(s)
  if (c.cands.size === 0) return false
  locateCleanupClears(c.cands)
  verifyList(fn[2], 0, fn[2].length, { cands: c.cands, flags, activeIdx: new Map() })
  if (c.cands.size === 0) return false
  const plans = new Map<number, SraPlan>()
  for (const cand of c.cands.values()) {
    const needed = cand.kind === 'obj' ? cand.keys.length : cand.len
    if (fn[1] + needed > 384) continue
    if (cand.kind === 'obj') {
      const keySlots = new Map<string, number>()
      for (const k of cand.keys) keySlots.set(k, fn[1]++)
      plans.set(cand.slot, { kind: 'obj', keySlots, clearIdx: cand.clearIdx })
    } else {
      const elemSlots: number[] = []
      for (let i = 0; i < cand.len; i++) elemSlots.push(fn[1]++)
      plans.set(cand.slot, { kind: 'arr', elemSlots, clearIdx: cand.clearIdx })
    }
  }
  if (plans.size === 0) return false
  fn[2] = rwList(fn[2], { fn, plans })
  return true
}

function lowerNonEscapingPodNews(
  fn: Compiled,
  podClasses: ReadonlyMap<number, PodClassInfo>,
): void {
  if (podClasses.size === 0) return
  const podInitCount = new Map<number, number>()
  const podSlots = new Map<number, { stmt: IR; info: PodClassInfo; args: IR[] }>()
  const bad = new Set<number>()
  const scan = (list: unknown[]): void => {
    for (const st of list) {
      if (!isIR(st)) continue
      if (st[0] === 'block') {
        scan(st.slice(1))
        continue
      }
      if (st[0] === 'while' || st[0] === 'do' || st[0] === 'if' || st[0] === 'each') {
        for (let i = 1; i < st.length; i++) if (isIR(st[i])) scan([st[i]])
        continue
      }
      if (
        st[0] === 'init' &&
        typeof st[1] === 'number' &&
        isIR(st[2]) &&
        st[2][0] === 'new' &&
        isIR(st[2][1]) &&
        st[2][1][0] === 'global' &&
        typeof st[2][1][1] === 'number'
      ) {
        const slot = st[1]
        const info = podClasses.get(st[2][1][1])
        podInitCount.set(slot, (podInitCount.get(slot) ?? 0) + 1)
        const args = st[2].slice(2).filter(isIR)
        if (info && args.length === st[2].length - 2 && args.every(isSimplePodArg)) {
          podSlots.set(slot, { stmt: st, info, args })
        } else {
          bad.add(slot)
        }
        for (const a of args) scanExpr(a)
        continue
      }
      scanExpr(st)
    }
  }
  const scanExpr = (ir: IR): void => {
    const op = ir[0]
    if ((op === 'local' || op === 'stepLocal') && typeof ir[1] === 'number') {
      bad.add(ir[1])
      return
    }
    if (
      (op === 'get' || op === 'write' || op === 'stepField') &&
      isIR(ir[1]) &&
      ir[1][0] === 'local'
    ) {
      for (let i = 2; i < ir.length; i++) if (isIR(ir[i])) scanExpr(ir[i] as IR)
      return
    }
    if (op === 'set' && typeof ir[1] === 'number') {
      if (!(isIR(ir[2]) && (ir[2][0] === 'undefined' || ir[2][0] === 'null'))) bad.add(ir[1])
      if (isIR(ir[2])) scanExpr(ir[2])
      return
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) scanExpr(ir[i] as IR)
  }
  scan(fn[2])
  for (const [slot, rec] of podSlots) {
    if (bad.has(slot) || podInitCount.get(slot) !== 1) continue
    rec.stmt[2] = buildPodObjLit(rec.info, rec.args)
  }
}

export function scalarReplaceAggregates(functions: Compiled[], flags: OptFlags): void {
  // Candidates never escape and only access own data properties defined in the literal,
  // so unrelated accessors or prototype mutations cannot intercept them.
  if (flags.hasProxy) return
  const podClasses = scanPodClasses(functions)
  for (const fn of functions) {
    if (fn.length >= 4) continue
    lowerNonEscapingPodNews(fn, podClasses)
    for (let iter = 0; iter < 4; iter++) if (!runSraPass(fn, flags)) break
  }
}
