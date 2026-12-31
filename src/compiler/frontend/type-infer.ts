import {
  type Compiled,
  collectSlotFacts,
  detectProxy,
  findDirectFns,
  findEscapedFns,
  findPureFns,
  type IR,
  isIR,
  type NativeMeta,
  type PureVal,
  type SlotFacts,
  seqDefinitelyReturns,
} from '../midend/ir.ts'
import { type FnSlots, promoteCounters, promoteNumArrReads } from './type-infer-counters.ts'
import {
  analyzeFnIntSlots,
  findNoThrowFns,
  isStrType,
  joinType,
  type ResolvedOpts,
  type ValType,
} from './type-infer-int.ts'
import {
  type InterInfo,
  inferSlotExpr,
  type PureSets,
  type SlotCtx,
  visitSlotStmt,
} from './type-infer-ops.ts'

export type NativeTypeOpts = {
  readonly hasBigInt: boolean
  readonly hasSymbol: boolean
  readonly hasProxy?: boolean
}

function hasLocalRef(ir: IR, slot: number): boolean {
  return (
    (ir[0] === 'local' && ir[1] === slot) ||
    ir.slice(1).some((ch) => isIR(ch) && hasLocalRef(ch, slot))
  )
}

function newArrLen(rhs: unknown): number {
  const l =
    isIR(rhs) && rhs[0] === 'builtin' && rhs[1] === 'array_new' && rhs.length === 3 ? rhs[2] : null
  const n = isIR(l) && l[0] === 'num' && typeof l[1] === 'number' ? l[1] : -1
  return Number.isInteger(n) && n >= 0 && n <= 1_048_576 ? n : -1
}

function collectFilledNewArrs(
  stmts: readonly unknown[],
  arity: number,
  cands: Set<number>,
  ctx: SlotCtx,
): void {
  for (let i = 0; i < stmts.length; i++) {
    const st = stmts[i]
    if (!isIR(st)) {
      continue
    }
    if (st[0] === 'block') {
      collectFilledNewArrs(st.slice(1), arity, cands, ctx)
      continue
    }
    const s = st[0] === 'init' && typeof st[1] === 'number' ? st[1] : -1
    const n = s >= arity && s < ctx.slots && !ctx.f.hard[s] && !ctx.f.sw[s] ? newArrLen(st[2]) : -1
    const m =
      isIR(stmts[i + 1]) && (stmts[i + 1] as IR)[0] === 'discard' ? (stmts[i + 1] as IR)[1] : null
    const filled =
      isIR(m) &&
      m[0] === 'method' &&
      m[1] === 'fill' &&
      m.length === 4 &&
      isIR(m[2]) &&
      m[2][1] === s &&
      isIR(m[3]) &&
      inferSlotExpr(m[3], ctx) === 'num'
    if (n === 0 || (n > 0 && filled)) {
      cands.add(s)
    }
  }
}

function collectNumArrInits(ir: IR, cands: Set<number>, initCount: number[], ctx: SlotCtx): void {
  const op = ir[0]
  if (op === 'init' && typeof ir[1] === 'number' && cands.has(ir[1])) {
    const s = ir[1],
      rhs = ir[2]
    initCount[s]++
    const isArr =
      isIR(rhs) &&
      rhs[0] === 'array' &&
      !hasLocalRef(rhs, s) &&
      rhs.slice(1).every((el) => isIR(el) && el[0] !== 'spread' && inferSlotExpr(el, ctx) === 'num')
    if (initCount[s] !== 1 || (!isArr && newArrLen(rhs) < 0)) {
      cands.delete(s)
    }
  } else if ((op === 'set' || op === 'stepLocal') && typeof ir[1] === 'number') {
    cands.delete(ir[1])
  }
  for (const ch of ir.slice(1)) {
    if (isIR(ch)) {
      collectNumArrInits(ch, cands, initCount, ctx)
    }
  }
}

function verifyNumArrUses(ir: IR, cands: Set<number>, ctx: SlotCtx): void {
  if (!cands.size) {
    return
  }
  const op = ir[0]
  const localCand = (n: unknown): number =>
    isIR(n) && n[0] === 'local' && typeof n[1] === 'number' && cands.has(n[1]) ? n[1] : -1
  if (op === 'local' && typeof ir[1] === 'number') {
    cands.delete(ir[1])
    return
  }

  if (op === 'init' && typeof ir[1] === 'number' && cands.has(ir[1]) && isIR(ir[2])) {
    for (const ch of ir[2].slice(1)) {
      if (isIR(ch)) {
        verifyNumArrUses(ch, cands, ctx)
      }
    }
    return
  }

  if (op === 'get' && ir.length === 3 && localCand(ir[1]) >= 0) {
    const key = ir[2]
    if (isIR(key) && key[0] === 'str' && key[1] === 'length') {
      return
    }
    if (isIR(key) && inferSlotExpr(key, ctx) === 'num') {
      verifyNumArrUses(key, cands, ctx)
      return
    }
  }

  if (op === 'write' && ir.length === 4 && localCand(ir[1]) >= 0) {
    const key = ir[2]
    const val = ir[3]
    if (
      isIR(key) &&
      isIR(val) &&
      inferSlotExpr(key, ctx) === 'num' &&
      inferSlotExpr(val, ctx) === 'num'
    ) {
      verifyNumArrUses(key, cands, ctx)
      verifyNumArrUses(val, cands, ctx)
      return
    }
  }

  if (op === 'method' && typeof ir[1] === 'string' && localCand(ir[2]) >= 0) {
    if (ir[1] === 'pop' && ir.length === 3) {
      return
    }
    if (ir[1] === 'fill' && ir.length === 4 && isIR(ir[3]) && inferSlotExpr(ir[3], ctx) === 'num') {
      verifyNumArrUses(ir[3], cands, ctx)
      return
    }
    if (
      ir[1] === 'push' &&
      ir.slice(3).every((a) => isIR(a) && a[0] !== 'spread' && inferSlotExpr(a, ctx) === 'num')
    ) {
      for (let i = 3; i < ir.length; i++) {
        const ch = ir[i]
        if (isIR(ch)) {
          verifyNumArrUses(ch, cands, ctx)
        }
      }
      return
    }
  }
  for (const ch of ir.slice(1)) {
    if (isIR(ch)) {
      verifyNumArrUses(ch, cands, ctx)
    }
  }
}

function findNumArrSlots(
  arity: number,
  slots: number,
  body: readonly IR[],
  arrSlots: readonly number[],
  ctx: SlotCtx,
): number[] {
  if (ctx.opts.hasProxy) {
    return []
  }
  const cands = new Set<number>(arrSlots.filter((s) => s >= arity))
  collectFilledNewArrs(body, arity, cands, ctx)
  if (!cands.size) {
    return []
  }

  const initCount = new Array<number>(slots).fill(0)
  body.forEach((stmt) => {
    collectNumArrInits(stmt, cands, initCount, ctx)
  })

  for (const s of [...cands]) {
    if (initCount[s] !== 1) {
      cands.delete(s)
    }
  }

  body.forEach((stmt) => {
    verifyNumArrUses(stmt, cands, ctx)
  })

  return [...cands].sort((a, b) => a - b)
}

function analyzeFnSlots(
  fnId: number,
  fn: Compiled,
  fns: readonly Compiled[],
  p: PureSets,
  o: ResolvedOpts,
  inter: InterInfo,
): { slots: FnSlots; ctx: SlotCtx | null } {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [], numArr: [] }
  if (fn.length !== 3) {
    return { slots: res, ctx: null }
  }

  const [arity, slots, body] = fn
  if (!inter.frozen && fnId > 0 && !seqDefinitelyReturns(body)) {
    const next = joinType(inter.rets[fnId], 'prim_other')
    if (next !== inter.rets[fnId]) {
      inter.rets[fnId] = next
      inter.changed = true
    }
  }
  const flags = () => new Array<boolean>(slots).fill(false)
  const f: SlotFacts = { n: slots, init: flags(), hard: flags(), prim: flags(), sw: flags() }
  body.forEach((stmt) => {
    collectSlotFacts(stmt, false, f)
  })

  const types = new Array<ValType>(slots).fill('unseen')
  types.forEach((_, s) => {
    types[s] = f.hard[s] || !f.init[s] ? 'any' : 'unseen'
  })

  const ctx: SlotCtx = { fnId, slots, types, f, pure: p, fns, opts: o, inter, changed: true }

  while (ctx.changed) {
    ctx.changed = false
    for (const stmt of body) {
      visitSlotStmt(stmt, ctx)
    }
  }

  for (let s = 0; s < slots; s++) {
    if (f.hard[s] || !f.init[s]) {
      continue
    }
    const t = types[s]
    if (!f.prim[s]) {
      if (t === 'num') {
        res.num.push(s)
      } else if (t === 'bool') {
        res.bool.push(s)
      } else if (t === 'prim_other' || t === 'lit_str' || t === 'prim_mix') {
        res.prim.push(s)
      }
    }
    if (!f.sw[s]) {
      if (isStrType(t)) {
        res.str.push(s)
      } else if (t === 'arr' && !o.hasProxy) {
        res.arr.push(s)
      }
    }
  }

  if (inter.frozen) {
    res.numArr = findNumArrSlots(arity, slots, body, res.arr, ctx)
    if (res.numArr.length > 0) {
      promoteNumArrReads(body, res, ctx, arity)
    }
  }

  return { slots: res, ctx }
}

function extractPureFnSlots(m: ReadonlyMap<number, PureVal>): FnSlots {
  const r: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [], numArr: [] }
  for (const [s, v] of m) {
    r[v === 'num' ? 'num' : 'bool'].push(s)
  }
  return r
}

function buildInterInfo(
  fns: readonly Compiled[],
  pure: PureSets,
  resolved: ResolvedOpts,
): InterInfo {
  const { escaped, badGlobals } = findEscapedFns(fns)
  const params = fns.map((fn, id) =>
    new Array<ValType>(fn[0]).fill(escaped.has(id) ? 'any' : 'unseen'),
  )
  const rets = fns.map((_, id): ValType => (id === 0 ? 'any' : 'unseen'))
  const called = fns.map((_, id) => id === 0 || escaped.has(id))
  const globals = new Map<number, ValType>()
  const inter: InterInfo = {
    escaped,
    badGlobals,
    called,
    params,
    rets,
    globals,
    frozen: false,
    changed: true,
  }

  for (let pass = 0; pass < 24 && inter.changed; pass++) {
    inter.changed = false
    for (let id = 0; id < fns.length; id++) {
      if (!called[id] || fns[id].length !== 3) {
        continue
      }
      analyzeFnSlots(id, fns[id], fns, pure, resolved, inter)
    }
  }

  if (inter.changed) {
    globals.clear()
  }

  for (let id = 0; id < fns.length; id++) {
    if (inter.changed) {
      params[id].fill('any')
      rets[id] = 'any'
      continue
    }
    for (let k = 0; k < params[id].length; k++) {
      if (params[id][k] === 'unseen') {
        params[id][k] = 'any'
      }
    }
    if (rets[id] === 'unseen') {
      rets[id] = 'any'
    }
  }

  return { ...inter, frozen: true, changed: false }
}

export function analyzeNativeTypes(fns: readonly Compiled[], opts: NativeTypeOpts): NativeMeta {
  const resolved: ResolvedOpts = { ...opts, hasProxy: Boolean(opts.hasProxy) || detectProxy(fns) }
  const { numFns, boolFns, pureSlots } = findPureFns(fns)
  const pure: PureSets = { numFns, boolFns }
  const inter = buildInterInfo(fns, pure, resolved)
  const analyzed = fns.map((fn, id) => analyzeFnSlots(id, fn, fns, pure, resolved, inter))
  const perFn = fns.map((_fn, id) => {
    const m = pureSlots.get(id)
    return m ? extractPureFnSlots(m) : analyzed[id].slots
  })
  const intFn = fns.map((fn, id) => {
    const r = analyzeFnIntSlots(
      fn,
      fns,
      numFns,
      perFn[id].num,
      pureSlots.has(id),
      perFn[id].str,
      perFn[id].arr,
    )
    promoteCounters(fn, perFn[id].num, r)
    return r
  })
  const numArrSlots = perFn.map((r) => r.numArr)
  const noThrowFns = findNoThrowFns(fns, resolved, numArrSlots, (id, n) => {
    const ctx = analyzed[id].ctx
    return ctx ? inferSlotExpr(n, ctx) : 'any'
  })
  return {
    numFns: [...numFns].sort((a, b) => a - b),
    boolFns: [...boolFns].sort((a, b) => a - b),
    noThrowFns,
    directFns: findDirectFns(fns, numFns, boolFns),
    numSlots: perFn.map((r) => r.num),
    boolSlots: perFn.map((r) => r.bool),
    primSlots: perFn.map((r) => r.prim),
    i32Slots: intFn.map((r) => r.i32),
    u32Slots: intFn.map((r) => r.u32),
    bit32Slots: intFn.map((r) => r.bit32),
    strSlots: perFn.map((r) => r.str),
    arrSlots: perFn.map((r) => r.arr),
    numArrSlots,
  }
}
