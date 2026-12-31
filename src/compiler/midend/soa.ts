import {
  hasSlotOp,
  localOf,
  OBJECT_PROTO_KEYS,
  type OptFlags,
  sameKeySet,
  strOf,
  visitControlStmt,
} from './inline.ts'
import { type Compiled, type IR, isIR, loopCoreEnd, words } from './ir.ts'

const mutOps = words('set stepLocal init each guard')
const refOps = words('local set stepLocal')

type StaticObj = {
  readonly keys: string[]
  readonly keySet: ReadonlySet<string>
  readonly pairs: readonly { key: string; val: IR }[]
}

type SoaCand = {
  readonly slot: number
  keys: string[] | null
  keySet: Set<string> | null
  readonly usedKeys: Set<string>
}

type SoaAlias = {
  readonly slot: number
  readonly arrSlot: number
  readonly idxSlot: number
  readonly loopBody: IR
}

type SoaPlan = {
  readonly keys: readonly string[]
  readonly keySlots: ReadonlyMap<string, number>
  readonly firstSlot: number
}

function parseDistinctObjLit(ir: IR): StaticObj | null {
  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) return null
  const keys: string[] = []
  const keySet = new Set<string>()
  const pairs: { key: string; val: IR }[] = []
  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    const v = ir[i + 1]
    if (k === null || !isIR(v) || k.startsWith('\x00') || OBJECT_PROTO_KEYS.has(k) || keySet.has(k))
      return null
    keySet.add(k)
    keys.push(k)
    pairs.push({ key: k, val: v })
  }
  return keys.length >= 1 && keys.length <= 8 ? { keys, keySet, pairs } : null
}

function isNonNegIntExpr(ir: IR, good: ReadonlySet<number>, depth: number): boolean {
  if (ir[0] === 'num')
    return typeof ir[1] === 'number' && Number.isInteger(ir[1]) && ir[1] >= 0 && ir[1] <= 0x3fffffff
  if (ir[0] === 'local') return typeof ir[1] === 'number' && good.has(ir[1])
  return (
    ir[0] === '+' &&
    depth > 0 &&
    ir.length === 3 &&
    isIR(ir[1]) &&
    isIR(ir[2]) &&
    isNonNegIntExpr(ir[1], good, depth - 1) &&
    isNonNegIntExpr(ir[2], good, depth - 1)
  )
}

function findNonNegIntSlots(fn: Compiled): Set<number> {
  const slots = fn[1]
  const inited = new Array<boolean>(slots).fill(false)
  const bad = new Array<boolean>(slots).fill(false)
  const writes: IR[][] = Array.from({ length: slots }, () => [])
  const walk = (ir: IR): void => {
    const [op, s] = ir
    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'init' && isIR(ir[2])) {
        inited[s] = true
        writes[s].push(ir[2])
      } else if (op === 'set' && isIR(ir[2])) writes[s].push(ir[2])
      else if (op === 'stepLocal') {
        if (ir[2] !== true) bad[s] = true
      } else if (op === 'each' || op === 'guard') bad[s] = true
    }
    for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) walk(ir[i] as IR)
  }
  for (const st of fn[2]) walk(st)
  const good = new Set<number>()
  for (let s = 0; s < slots; s++) if (inited[s] && !bad[s]) good.add(s)
  for (let changed = true; changed; ) {
    changed = false
    for (const s of [...good]) {
      if (!writes[s].every((w) => isNonNegIntExpr(w, good, 2))) {
        good.delete(s)
        changed = true
      }
    }
  }
  return good
}

function matchInBoundsWhile(st: IR, nonNeg: ReadonlySet<number>): [number, number] | null {
  if (st[0] !== 'while' || !isIR(st[1]) || !isIR(st[2])) return null
  const cond = st[1]
  if (cond[0] !== '<' || cond.length !== 3) return null
  const idxSlot = localOf(cond[1])
  if (idxSlot < 0 || !nonNeg.has(idxSlot) || hasSlotOp(st[2], idxSlot, mutOps)) return null
  const b = cond[2]
  if (!isIR(b) || b[0] !== 'get' || b.length !== 3 || strOf(b[2]) !== 'length') return null
  const arrSlot = localOf(b[1])
  return arrSlot >= 0 ? [arrSlot, idxSlot] : null
}

const matchLocalGetLocal = (ir: unknown): [number, number] | null => {
  if (!isIR(ir) || ir[0] !== 'get' || ir.length !== 3) return null
  const [a, i] = [localOf(ir[1]), localOf(ir[2])]
  return a >= 0 && i >= 0 ? [a, i] : null
}

type CollectCtx = {
  readonly slots: number
  readonly initCount: number[]
  readonly mutated: boolean[]
  readonly cands: Map<number, SoaCand>
}

function buildInitCand(slot: number, arr: IR): SoaCand | null {
  let keys: string[] | null = null
  let keySet: Set<string> | null = null
  for (let i = 1; i < arr.length; i++) {
    const obj = isIR(arr[i]) ? parseDistinctObjLit(arr[i] as IR) : null
    if (!obj) return null
    if (!keySet) {
      keys = obj.keys
      keySet = new Set(obj.keys)
    } else if (!sameKeySet(keySet, obj.keySet)) return null
  }
  return { slot, keys, keySet, usedKeys: new Set() }
}

function collectList(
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
      if (
        inSw ||
        c.initCount[s] > 1 ||
        !isIR(st[2]) ||
        st[2][0] !== 'array' ||
        hasSlotOp(st[2], s, refOps)
      )
        c.cands.delete(s)
      else {
        const cand = buildInitCand(s, st[2])
        if (cand) c.cands.set(s, cand)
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
    collectList(ir, 1, ir.length, inSw, c)
    return
  }
  if (op === 'seq') {
    collectList(ir, 1, ir.length - 1, inSw, c)
    if (isIR(ir[ir.length - 1])) collectNode(ir[ir.length - 1] as IR, inSw, c)
    return
  }
  if (typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < c.slots) {
    if (op === 'init') {
      c.initCount[ir[1]]++
      c.cands.delete(ir[1])
    } else if (mutOps.has(op)) {
      c.mutated[ir[1]] = true
      c.cands.delete(ir[1])
    }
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

type AliasCtx = {
  readonly cands: ReadonlyMap<number, SoaCand>
  readonly initCount: readonly number[]
  readonly mutated: readonly boolean[]
  readonly nonNeg: ReadonlySet<number>
  readonly aliases: Map<number, SoaAlias>
  readonly inBounds: Map<number, Map<number, IR>>
}

function collectAliasesStmt(st: IR, inSw: boolean, ctx: AliasCtx): void {
  const op = st[0]
  if (op === 'block' || op === 'seq') {
    const end = op === 'seq' ? st.length - 1 : st.length
    for (let i = 1; i < end; i++) if (isIR(st[i])) collectAliasesItem(st[i] as IR, inSw, ctx)
    if (op === 'seq' && isIR(st[end])) collectAliasesStmt(st[end] as IR, inSw, ctx)
    return
  }
  if (op === 'while') {
    const pair = matchInBoundsWhile(st, ctx.nonNeg)
    if (pair && ctx.cands.has(pair[0])) {
      const [arrSlot, idxSlot] = pair
      let m = ctx.inBounds.get(arrSlot)
      if (!m) {
        m = new Map()
        ctx.inBounds.set(arrSlot, m)
      }
      const prev = m.get(idxSlot)
      m.set(idxSlot, st[2] as IR)
      collectAliasesStmt(st[2] as IR, inSw, ctx)
      if (prev === undefined) m.delete(idxSlot)
      else m.set(idxSlot, prev)
      if (loopCoreEnd(st) === 4 && isIR(st[3])) collectAliasesStmt(st[3], inSw, ctx)
      return
    }
  }
  if (op === 'switch') {
    for (let i = 2; i < st.length; i++) {
      const br = st[i]
      if (isIR(br) && isIR(br[2])) collectAliasesStmt(br[2], true, ctx)
    }
    return
  }
  for (let i = 1; i < st.length; i++) if (isIR(st[i])) collectAliasesStmt(st[i] as IR, inSw, ctx)
}

function collectAliasesItem(st: IR, inSw: boolean, ctx: AliasCtx): void {
  if (
    !inSw &&
    st[0] === 'init' &&
    typeof st[1] === 'number' &&
    ctx.initCount[st[1]] === 1 &&
    !ctx.mutated[st[1]]
  ) {
    const pair = matchLocalGetLocal(st[2])
    if (pair) {
      const [arrSlot, idxSlot] = pair
      const loopBody = ctx.inBounds.get(arrSlot)?.get(idxSlot)
      if (loopBody && st[1] !== arrSlot && st[1] !== idxSlot) {
        ctx.aliases.set(st[1], { slot: st[1], arrSlot, idxSlot, loopBody })
        return
      }
    }
  }
  collectAliasesStmt(st, inSw, ctx)
}

type VerifyCtx = {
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
      if (!(allowArrLen && ks === 'length')) ctx.cands.delete(cand.slot)
      return true
    }
    const al = ctx.aliases.get(s)
    if (al) {
      const owner = ctx.cands.get(al.arrSlot)
      if (!owner || !ctx.activeLoops.has(al.loopBody) || ks === null) ctx.cands.delete(al.arrSlot)
      else owner.usedKeys.add(ks)
      return true
    }
  }
  const pair = matchLocalGetLocal(base)
  if (!pair) return false
  const cand = ctx.cands.get(pair[0])
  if (!cand || !ctx.inBounds.get(cand.slot)?.has(pair[1])) return false
  if (ks === null) ctx.cands.delete(cand.slot)
  else cand.usedKeys.add(ks)
  return true
}

function verifyExpr(ir: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) return
  const op = ir[0]
  if (op === 'seq') {
    for (let i = 1; i < ir.length - 1; i++) if (isIR(ir[i])) verifyStmt(ir[i] as IR, ctx)
    if (isIR(ir[ir.length - 1])) verifyExpr(ir[ir.length - 1] as IR, ctx)
    return
  }
  if (op === 'local' && typeof ir[1] === 'number') {
    ctx.cands.delete(ir[1])
    const al = ctx.aliases.get(ir[1])
    if (al) ctx.cands.delete(al.arrSlot)
    return
  }
  if (op === 'get' && ir.length === 3 && verifyKeyAccess(ir[1], ir[2], ctx, true)) return
  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const s = localOf(ir[1])
    if (s >= 0) {
      if (ctx.cands.has(s)) return
      const al = ctx.aliases.get(s)
      if (al) {
        if (op !== 'typeof' || !ctx.activeLoops.has(al.loopBody)) ctx.cands.delete(al.arrSlot)
        return
      }
    }
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) verifyExpr(ir[i] as IR, ctx)
}

function verifyPushDiscard(st: IR, ctx: VerifyCtx): boolean {
  if (st[0] !== 'discard' || st.length !== 2 || !isIR(st[1])) return false
  const call = st[1]
  if (call[0] !== 'method' || call[1] !== 'push' || call.length !== 4) return false
  const cand = ctx.cands.get(localOf(call[2]))
  if (!cand) return false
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
  for (const p of obj.pairs) verifyExpr(p.val, ctx)
  return true
}

function verifyStmt(st: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) return
  const op = st[0]
  if (op === 'block') {
    for (let i = 1; i < st.length; i++) if (isIR(st[i])) verifyStmt(st[i] as IR, ctx)
    return
  }
  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    if (ctx.cands.has(st[1])) {
      for (let i = 1; i < st[2].length; i++) {
        const obj = st[2][i]
        if (isIR(obj))
          for (let k = 2; k < obj.length; k += 2) if (isIR(obj[k])) verifyExpr(obj[k] as IR, ctx)
      }
      return
    }
    const al = ctx.aliases.get(st[1])
    if (al && ctx.activeLoops.has(al.loopBody)) return
  }
  if (verifyPushDiscard(st, ctx)) return
  if (op === 'write' && st.length === 4 && verifyKeyAccess(st[1], st[2], ctx, false)) {
    if (isIR(st[3])) verifyExpr(st[3], ctx)
    return
  }
  if (op === 'while') {
    const pair = matchInBoundsWhile(st, ctx.nonNeg)
    if (isIR(st[1])) verifyExpr(st[1], ctx)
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
      if (!had) set.delete(idxSlot)
    } else if (isIR(st[2])) verifyStmt(st[2], ctx)
    if (loopCoreEnd(st) === 4 && isIR(st[3])) verifyStmt(st[3], ctx)
    return
  }
  const onExpr = (e: IR): undefined => {
    verifyExpr(e, ctx)
  }
  const onStmt = (s: IR): undefined => {
    verifyStmt(s, ctx)
  }
  if (!visitControlStmt(st, onExpr, onStmt)) verifyExpr(st, ctx)
}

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
    if (arrSlot !== undefined && tmpSlot !== undefined)
      stmts.push(['discard', ['method', 'push', ['local', arrSlot], ['local', tmpSlot]]])
  }
  return ['block', ...stmts]
}

function rwFieldBase(base: unknown, key: string, ctx: SoaRewriteCtx): [number, IR] | null {
  const s = localOf(base)
  if (s >= 0) {
    const al = ctx.aliases.get(s)
    const slot = al ? ctx.plans.get(al.arrSlot)?.keySlots.get(key) : undefined
    if (al && slot !== undefined) return [slot, ['local', al.idxSlot]]
  }
  if (isIR(base) && base[0] === 'get' && base.length === 3 && isIR(base[2])) {
    const slot = ctx.plans.get(localOf(base[1]))?.keySlots.get(key)
    if (slot !== undefined) return [slot, rwExpr(base[2], ctx)]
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
      if (plan && key === 'length') return ['get', ['local', plan.firstSlot], ['str', 'length']]
      const target = rwFieldBase(ir[1], key, ctx)
      if (target) return ['get', ['local', target[0]], target[1]]
    }
  }
  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const s = localOf(ir[1])
    if (ctx.plans.has(s)) return op === 'typeof' ? ['str', 'object'] : ['bool', true]
    const al = ctx.aliases.get(s)
    if (al && ctx.plans.has(al.arrSlot) && op === 'typeof') return ['str', 'object']
  }
  for (let i = 1; i < ir.length; i++) if (isIR(ir[i])) ir[i] = rwExpr(ir[i] as IR, ctx)
  return ir
}

function rwStmtToList(st: IR, ctx: SoaRewriteCtx): IR[] {
  const op = st[0]
  if (op === 'block') return [['block', ...rwList(st.slice(1).filter(isIR), ctx)]]
  if (op === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
    const plan = ctx.plans.get(st[1])
    if (plan) {
      const out: IR[] = []
      for (const k of plan.keys) {
        const ks = plan.keySlots.get(k)
        if (ks !== undefined) out.push(['init', ks, ['array']])
      }
      for (let i = 1; i < st[2].length; i++) {
        const obj = isIR(st[2][i]) ? parseDistinctObjLit(st[2][i] as IR) : null
        if (obj) out.push(buildPushBlock(plan, obj, ctx))
      }
      return out
    }
    const al = ctx.aliases.get(st[1])
    if (al && ctx.plans.has(al.arrSlot)) return []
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
    if (plan && obj) return [buildPushBlock(plan, obj, ctx)]
  }
  if (op === 'write' && st.length === 4) {
    const key = strOf(st[2])
    const target = key !== null ? rwFieldBase(st[1], key, ctx) : null
    if (target)
      return [['write', ['local', target[0]], target[1], isIR(st[3]) ? rwExpr(st[3], ctx) : st[3]]]
  }
  const rwSingle = (s: IR): IR => {
    const out = rwStmtToList(s, ctx)
    return out.length === 1 ? out[0] : ['block', ...out]
  }
  if (!visitControlStmt(st, (e) => rwExpr(e, ctx), rwSingle)) rwExpr(st, ctx)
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
  for (const [s] of [...c.cands]) if (c.initCount[s] !== 1 || c.mutated[s]) c.cands.delete(s)
  if (c.cands.size === 0) return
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
  for (const st of fn[2]) collectAliasesItem(st, false, aliasCtx)
  const vCtx: VerifyCtx = {
    cands: c.cands,
    aliases,
    nonNeg,
    inBounds: new Map(),
    activeLoops: new Set(),
  }
  for (const st of fn[2]) verifyStmt(st, vCtx)
  const plans = new Map<number, SoaPlan>()
  for (const cand of c.cands.values()) {
    const ks = cand.keySet
    if (!cand.keys || !ks || cand.keys.length === 0 || ![...cand.usedKeys].every((k) => ks.has(k)))
      continue
    if (fn[1] + cand.keys.length > 384) continue
    const keySlots = new Map<string, number>()
    for (const k of cand.keys) keySlots.set(k, fn[1]++)
    const firstSlot = keySlots.get(cand.keys[0])
    if (firstSlot !== undefined) plans.set(cand.slot, { keys: cand.keys, keySlots, firstSlot })
  }
  if (plans.size === 0) return
  fn[2] = rwList(fn[2], { fn, plans, aliases })
}

export function decomposeStructArrays(functions: Compiled[], flags: OptFlags): void {
  if (flags.noArc || flags.hasProxy || flags.hasAccessorsOrProtoTrap) return
  for (const fn of functions) if (fn.length < 4) runSoaFn(fn)
}
