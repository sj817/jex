import {
  hasSlotOp,
  localOf,
  OBJECT_PROTO_KEYS,
  type OptFlags,
  sameKeySet,
  strOf,
  visitControlStmt,
} from './inline.ts'
import { type Compiled, type IR, isIR, words } from './ir.ts'

const slotWriteOps = words('set stepLocal init')
const slotRefOps = words('local set stepLocal')

type ObjLitInfo = {
  readonly keys: string[]
  readonly keySet: ReadonlySet<string>
  readonly entries: readonly { key: string; val: IR; isFinal: boolean }[]
}

type SraCand =
  | {
      readonly kind: 'obj'
      readonly slot: number
      readonly keys: string[]
      readonly keySet: ReadonlySet<string>
      readonly container: unknown[]
      readonly endIdx: number
      readonly initIdx: number
      clearIdx: number
    }
  | {
      readonly kind: 'arr'
      readonly slot: number
      readonly len: number
      readonly container: unknown[]
      readonly endIdx: number
      readonly initIdx: number
      clearIdx: number
    }

type SraPlan =
  | {
      readonly kind: 'obj'
      readonly keySlots: ReadonlyMap<string, number>
      readonly clearIdx: number
    }
  | { readonly kind: 'arr'; readonly elemSlots: readonly number[]; readonly clearIdx: number }

type CollectCtx = {
  readonly slots: number
  readonly initCount: number[]
  readonly disq: boolean[]
  readonly cands: Map<number, SraCand>
}

type VerifyCtx = {
  readonly cands: Map<number, SraCand>
  readonly flags: OptFlags
  readonly activeIdx: Map<unknown[], number>
}

type RewriteCtx = {
  readonly fn: Compiled
  readonly plans: ReadonlyMap<number, SraPlan>
}

function parseStaticObjLit(raw: IR): ObjLitInfo | null {
  const ir = raw[0] === 'asObject' && raw.length === 2 && isIR(raw[1]) ? raw[1] : raw
  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) return null
  const lastIdx = new Map<string, number>()
  const pairs: { key: string; val: IR }[] = []
  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    const v = ir[i + 1]
    if (k === null || !isIR(v) || k.startsWith('\x00') || OBJECT_PROTO_KEYS.has(k)) return null
    lastIdx.set(k, pairs.length)
    pairs.push({ key: k, val: v })
  }
  if (lastIdx.size > 16) return null
  const keys = [...lastIdx.keys()]
  return {
    keys,
    keySet: new Set(keys),
    entries: pairs.map((p, idx) => ({ ...p, isFinal: lastIdx.get(p.key) === idx })),
  }
}

function parseStaticArrLit(raw: IR): IR[] | null {
  const ir = raw[0] === 'asArray' && raw.length === 2 && isIR(raw[1]) ? raw[1] : raw
  if (ir[0] !== 'array' || ir.length - 1 > 12) return null
  const elems: IR[] = []
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (!isIR(ch) || ch[0] === 'spread' || ch[0] === 'hole') return null
    elems.push(ch)
  }
  return elems
}

const arrIdxOf = (key: unknown, len: number): number =>
  isIR(key) &&
  key[0] === 'num' &&
  typeof key[1] === 'number' &&
  Number.isInteger(key[1]) &&
  key[1] >= 0 &&
  key[1] < len
    ? key[1]
    : -1

function checkAliasMemberOnly(ir: IR, tmp: number, src: number): number {
  if (hasSlotOp(ir, src, slotWriteOps)) return -1
  const op = ir[0]
  if (op === 'local' && ir[1] === tmp) return -1
  const isBase = (op === 'get' || op === 'write' || op === 'stepField') && localOf(ir[1]) === tmp
  let n = isBase ? 1 : 0
  for (let k = isBase ? 2 : 1; k < ir.length; k++) {
    if (!isIR(ir[k])) continue
    const sub = checkAliasMemberOnly(ir[k] as IR, tmp, src)
    if (sub < 0) return -1
    n += sub
  }
  return n
}

function replaceLocalSlot(ir: IR, from: number, to: number): void {
  if (ir[0] === 'local' && ir[1] === from) {
    ir[1] = to
    return
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) replaceLocalSlot(ir[i] as IR, from, to)
}

function foldCopyAliasesInFn(fn: Compiled): void {
  const slots = fn[1]
  const refCounts = new Array<number>(slots).fill(0)
  const mutated = new Array<boolean>(slots).fill(false)
  const initCount = new Array<number>(slots).fill(0)
  const countWalk = (ir: IR): void => {
    const [op, s] = ir
    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'local') refCounts[s]++
      else if (op === 'init') initCount[s]++
      else if (op === 'set' || op === 'stepLocal' || op === 'each' || op === 'guard')
        mutated[s] = true
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) countWalk(ir[i] as IR)
  }
  for (const s of fn[2]) countWalk(s)
  const tryFoldList = (list: unknown[], start: number, end: number): void => {
    for (let i = start; i < end; i++) {
      const st = list[i]
      if (!isIR(st) || st[0] !== 'init' || typeof st[1] !== 'number') continue
      const [tmp, src] = [st[1], localOf(st[2])]
      if (src < 0 || tmp === src || initCount[tmp] !== 1 || mutated[tmp] || refCounts[tmp] === 0)
        continue
      let innerRefs = 0
      let ok = true
      for (let j = i + 1; j < end && ok; j++) {
        const sub = isIR(list[j]) ? checkAliasMemberOnly(list[j] as IR, tmp, src) : 0
        if (sub < 0) ok = false
        else innerRefs += sub
      }
      if (!ok || innerRefs !== refCounts[tmp]) continue
      for (let j = i + 1; j < end; j++) if (isIR(list[j])) replaceLocalSlot(list[j] as IR, tmp, src)
      list.splice(i, 1)
      end--
      i--
    }
  }
  const visit = (ir: IR): void => {
    if (ir[0] === 'block') tryFoldList(ir, 1, ir.length)
    else if (ir[0] === 'seq') tryFoldList(ir, 1, ir.length - 1)
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) visit(ir[i] as IR)
  }
  for (const s of fn[2]) visit(s)
}

function collectFromList(
  list: unknown[],
  start: number,
  end: number,
  inSw: boolean,
  c: CollectCtx,
): void {
  for (let i = start; i < end; i++) {
    const st = list[i]
    if (!isIR(st)) continue
    if (st[0] === 'init' && typeof st[1] === 'number' && st[1] >= 0 && st[1] < c.slots) {
      const s = st[1]
      c.initCount[s]++
      if (inSw || c.initCount[s] > 1 || !isIR(st[2]) || hasSlotOp(st[2], s, slotRefOps)) {
        c.disq[s] = true
        c.cands.delete(s)
      } else {
        const obj = parseStaticObjLit(st[2])
        const arr = obj ? null : parseStaticArrLit(st[2])
        if (obj)
          c.cands.set(s, {
            kind: 'obj',
            slot: s,
            keys: obj.keys,
            keySet: obj.keySet,
            container: list,
            endIdx: end,
            initIdx: i,
            clearIdx: -1,
          })
        else if (arr)
          c.cands.set(s, {
            kind: 'arr',
            slot: s,
            len: arr.length,
            container: list,
            endIdx: end,
            initIdx: i,
            clearIdx: -1,
          })
      }
      if (isIR(st[2])) collectNode(st[2], inSw, c)
      continue
    }
    collectNode(st, inSw, c)
  }
}

function collectNode(ir: IR, inSw: boolean, c: CollectCtx): void {
  const op = ir[0]
  if (op === 'block') {
    collectFromList(ir, 1, ir.length, inSw, c)
    return
  }
  if (op === 'seq') {
    collectFromList(ir, 1, ir.length - 1, inSw, c)
    if (isIR(ir[ir.length - 1])) collectNode(ir[ir.length - 1] as IR, inSw, c)
    return
  }
  if (
    (op === 'init' || op === 'each' || op === 'guard') &&
    typeof ir[1] === 'number' &&
    ir[1] < c.slots
  ) {
    c.disq[ir[1]] = true
    c.cands.delete(ir[1])
  }
  if (op === 'switch') {
    if (isIR(ir[1])) collectNode(ir[1], inSw, c)
    for (let i = 2; i < ir.length; i++) {
      const br = ir[i]
      if (!isIR(br)) continue
      if (isIR(br[1]) && br[1][0] !== 'none') collectNode(br[1], inSw, c)
      if (isIR(br[2])) collectNode(br[2], true, c)
    }
    return
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) collectNode(ir[i] as IR, inSw, c)
}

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

function locateCleanupClears(cands: Map<number, SraCand>): void {
  for (const cand of [...cands.values()]) {
    for (let i = cand.initIdx + 1; i < cand.endIdx; i++) {
      const st = cand.container[i]
      if (
        isIR(st) &&
        st[0] === 'set' &&
        st[1] === cand.slot &&
        isIR(st[2]) &&
        st[2][0] === 'undefined'
      ) {
        if (cand.clearIdx >= 0) {
          cands.delete(cand.slot)
          break
        }
        cand.clearIdx = i
      }
    }
  }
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

export function scalarReplaceAggregates(functions: Compiled[], flags: OptFlags): void {
  if (flags.hasProxy || flags.hasAccessorsOrProtoTrap) return
  for (const fn of functions) {
    if (fn.length >= 4) continue
    for (let iter = 0; iter < 4; iter++) if (!runSraPass(fn, flags)) break
  }
}
