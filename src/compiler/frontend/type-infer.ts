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

type FnSlots = {
  num: number[]
  bool: number[]
  prim: number[]
  str: number[]
  arr: number[]
  numArr: number[]
}

function hasLocalRef(ir: IR, slot: number): boolean {
  if (ir[0] === 'local' && ir[1] === slot) {
    return true
  }
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch) && hasLocalRef(ch, slot)) {
      return true
    }
  }
  return false
}

function collectNumArrInits(ir: IR, cands: Set<number>, initCount: number[], ctx: SlotCtx): void {
  const op = ir[0]

  if (op === 'init' && typeof ir[1] === 'number' && cands.has(ir[1])) {
    const s = ir[1]
    initCount[s]++
    const rhs = ir[2]
    const ok =
      initCount[s] === 1 &&
      isIR(rhs) &&
      rhs[0] === 'array' &&
      !hasLocalRef(rhs, s) &&
      rhs.slice(1).every((el) => isIR(el) && el[0] !== 'spread' && inferSlotExpr(el, ctx) === 'num')
    if (!ok) {
      cands.delete(s)
    }
  } else if ((op === 'set' || op === 'stepLocal') && typeof ir[1] === 'number') {
    cands.delete(ir[1])
  }

  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (isIR(ch)) {
      collectNumArrInits(ch, cands, initCount, ctx)
    }
  }
}

function verifyNumArrUses(ir: IR, cands: Set<number>, ctx: SlotCtx): void {
  if (cands.size === 0) {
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
    for (let i = 1; i < ir[2].length; i++) {
      const ch = ir[2][i]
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

  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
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
  if (arrSlots.length === 0 || ctx.opts.hasProxy) {
    return []
  }

  const cands = new Set<number>()

  for (const s of arrSlots) {
    if (s >= arity) {
      cands.add(s)
    }
  }

  if (cands.size === 0) {
    return []
  }

  const initCount = new Array<number>(slots).fill(0)

  for (const stmt of body) {
    collectNumArrInits(stmt, cands, initCount, ctx)
  }

  for (const s of [...cands]) {
    if (initCount[s] !== 1) {
      cands.delete(s)
    }
  }

  for (const stmt of body) {
    verifyNumArrUses(stmt, cands, ctx)
  }

  return arrSlots.filter((s) => cands.has(s))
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

  for (const stmt of body) {
    collectSlotFacts(stmt, false, f)
  }

  const types = new Array<ValType>(slots).fill('unseen')

  for (let s = 0; s < slots; s++) {
    if (f.hard[s] || !f.init[s]) {
      types[s] = 'any'
    }
  }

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
  }

  return { slots: res, ctx }
}

function extractPureFnSlots(slots: number, m: ReadonlyMap<number, PureVal>): FnSlots {
  const res: FnSlots = { num: [], bool: [], prim: [], str: [], arr: [], numArr: [] }
  for (let s = 0; s < slots; s++) {
    if (m.has(s)) {
      res[m.get(s) === 'num' ? 'num' : 'bool'].push(s)
    }
  }
  return res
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
  const perFn = fns.map((fn, id) => {
    const m = pureSlots.get(id)
    return m ? extractPureFnSlots(fn[1], m) : analyzed[id].slots
  })
  const intFn = fns.map((fn, id) =>
    analyzeFnIntSlots(
      fn,
      fns,
      numFns,
      perFn[id].num,
      pureSlots.has(id),
      perFn[id].str,
      perFn[id].arr,
    ),
  )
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
