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
  matchPodConstruct,
  type PodClassInfo,
  parseStaticArrLit,
  parseStaticObjLit,
  type SraCand,
  type SraPlan,
  scanPodClasses,
  type VerifyCtx,
} from './sra-helpers.ts'
import { rwList } from './sra-rewrite.ts'

const checkLiveRange = (c: SraCand, ctx: VerifyCtx): boolean => {
  if (c.clearIdx < 0) {
    return true
  }
  const cur = ctx.activeIdx.get(c.container)
  return cur !== undefined && cur > c.initIdx && cur < c.clearIdx
}

const localCand = (n: unknown, ctx: VerifyCtx): SraCand | null => {
  const s = localOf(n)
  return s >= 0 ? (ctx.cands.get(s) ?? null) : null
}

function validKeyForCand(c: SraCand, key: unknown, allowLen: boolean): boolean {
  const ks = strOf(key)
  if (c.kind === 'obj') {
    return ks !== null && c.keySet.has(ks)
  }
  return (allowLen && ks === 'length') || arrIdxOf(key, c.len) >= 0
}

function verifyExpr(ir: IR, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) {
    return
  }

  const op = ir[0]

  if (op === 'seq') {
    verifyList(ir, 1, ir.length - 1, ctx)
    if (isIR(ir[ir.length - 1])) {
      verifyExpr(ir[ir.length - 1] as IR, ctx)
    }
    return
  }

  if ((op === 'local' || op === 'stepLocal') && typeof ir[1] === 'number') {
    ctx.cands.delete(ir[1])
    return
  }

  if (op === 'get' && ir.length === 3) {
    const c = localCand(ir[1], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx) || !validKeyForCand(c, ir[2], true)) {
        ctx.cands.delete(c.slot)
      }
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
      if (!ok) {
        ctx.cands.delete(c.slot)
      }
      return
    }
  }

  if (op === 'in' && ir.length === 3) {
    const c = localCand(ir[2], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx) || c.kind !== 'obj' || !validKeyForCand(c, ir[1], false)) {
        ctx.cands.delete(c.slot)
      }
      return
    }
  }

  if ((op === 'typeof' || op === 'isArray') && ir.length === 2) {
    const c = localCand(ir[1], ctx)
    if (c) {
      if (!checkLiveRange(c, ctx)) {
        ctx.cands.delete(c.slot)
      }
      return
    }
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      verifyExpr(ir[i] as IR, ctx)
    }
  }
}

function verifyCandInitOrSet(
  st: IR,
  container: unknown[] | null,
  idx: number,
  ctx: VerifyCtx,
): void {
  const c = typeof st[1] === 'number' ? ctx.cands.get(st[1]) : undefined
  if (!c) {
    return
  }

  if (st[0] === 'init') {
    if (c.container !== container || c.initIdx !== idx || !isIR(st[2])) {
      ctx.cands.delete(c.slot)
      return
    }
    const inner =
      (st[2][0] === 'asObject' || st[2][0] === 'asArray') && isIR(st[2][1]) ? st[2][1] : st[2]
    const step = inner[0] === 'object' ? 2 : 1
    for (let i = inner[0] === 'object' ? 2 : 1; i < inner.length; i += step) {
      if (isIR(inner[i])) {
        verifyExpr(inner[i] as IR, ctx)
      }
    }
    return
  }

  if (c.clearIdx === idx && c.container === container) {
    return
  }

  if (!checkLiveRange(c, ctx) || !isIR(st[2])) {
    ctx.cands.delete(c.slot)
    return
  }

  if (c.kind === 'obj') {
    const obj = parseStaticObjLit(st[2])
    if (!obj || !sameKeySet(c.keySet, obj.keySet)) {
      ctx.cands.delete(c.slot)
    } else {
      for (const e of obj.entries) {
        verifyExpr(e.val, ctx)
      }
    }
  } else {
    const arr = parseStaticArrLit(st[2])
    if (!arr || arr.length !== c.len) {
      ctx.cands.delete(c.slot)
    } else {
      for (const el of arr) {
        verifyExpr(el, ctx)
      }
    }
  }
}

function verifyStmt(st: IR, container: unknown[] | null, idx: number, ctx: VerifyCtx): void {
  if (ctx.cands.size === 0) {
    return
  }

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
      if (ctx.flags.noArc || !checkLiveRange(c, ctx) || !validKeyForCand(c, st[2], false)) {
        ctx.cands.delete(c.slot)
      }
      if (isIR(st[3])) {
        verifyExpr(st[3], ctx)
      }
      return
    }
  }

  const onExpr = (e: IR): undefined => {
    verifyExpr(e, ctx)
  }
  const onStmt = (s: IR): undefined => {
    verifyStmt(s, null, -1, ctx)
  }

  if (!visitControlStmt(st, onExpr, onStmt)) {
    verifyExpr(st, ctx)
  }
}

function verifyList(list: unknown[], start: number, end: number, ctx: VerifyCtx): void {
  const prev = ctx.activeIdx.get(list)
  for (let i = start; i < end; i++) {
    ctx.activeIdx.set(list, i)
    if (isIR(list[i])) {
      verifyStmt(list[i] as IR, list, i, ctx)
    }
  }
  if (prev === undefined) {
    ctx.activeIdx.delete(list)
  } else {
    ctx.activeIdx.set(list, prev)
  }
}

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

  for (const [s] of [...c.cands]) {
    if (c.disq[s] || c.initCount[s] !== 1) {
      c.cands.delete(s)
    }
  }

  if (c.cands.size === 0) {
    return false
  }

  locateCleanupClears(c.cands)
  verifyList(fn[2], 0, fn[2].length, { cands: c.cands, flags, activeIdx: new Map() })
  if (c.cands.size === 0) {
    return false
  }

  const plans = new Map<number, SraPlan>()

  for (const cand of c.cands.values()) {
    const needed = cand.kind === 'obj' ? cand.keys.length : cand.len
    if (fn[1] + needed > 384) {
      continue
    }
    if (cand.kind === 'obj') {
      const keySlots = new Map<string, number>()
      for (const k of cand.keys) {
        keySlots.set(k, fn[1]++)
      }
      plans.set(cand.slot, { kind: 'obj', keySlots, clearIdx: cand.clearIdx })
    } else {
      const elemSlots: number[] = []
      for (let i = 0; i < cand.len; i++) {
        elemSlots.push(fn[1]++)
      }
      plans.set(cand.slot, { kind: 'arr', elemSlots, clearIdx: cand.clearIdx })
    }
  }

  if (plans.size === 0) {
    return false
  }

  fn[2] = rwList(fn[2], { fn, plans })

  return true
}

function lowerNonEscapingPodNews(
  fn: Compiled,
  podClasses: ReadonlyMap<number, PodClassInfo>,
): void {
  if (podClasses.size === 0) {
    return
  }

  const podInitCount = new Map<number, number>()
  const podSlots = new Map<number, { stmt: IR; info: PodClassInfo; args: IR[] }>()
  const bad = new Set<number>()
  const scan = (list: unknown[]): void => {
    for (const st of list) {
      if (!isIR(st)) {
        continue
      }
      if (st[0] === 'block') {
        scan(st.slice(1))
        continue
      }
      if (st[0] === 'while' || st[0] === 'do' || st[0] === 'if' || st[0] === 'each') {
        for (let i = 1; i < st.length; i++) {
          if (isIR(st[i])) {
            scan([st[i]])
          }
        }
        continue
      }
      if (st[0] === 'init' && typeof st[1] === 'number' && isIR(st[2])) {
        const ctor = matchPodConstruct(st[2])
        if (ctor) {
          const slot = st[1]
          const info = podClasses.get(ctor.gid)
          podInitCount.set(slot, (podInitCount.get(slot) ?? 0) + 1)
          if (info && ctor.args.every(isSimplePodArg)) {
            podSlots.set(slot, { stmt: st, info, args: ctor.args })
          } else {
            bad.add(slot)
          }
          for (const a of ctor.args) {
            scanExpr(a)
          }
          continue
        }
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
      for (let i = 2; i < ir.length; i++) {
        if (isIR(ir[i])) {
          scanExpr(ir[i] as IR)
        }
      }
      return
    }

    if (op === 'set' && typeof ir[1] === 'number') {
      if (!(isIR(ir[2]) && (ir[2][0] === 'undefined' || ir[2][0] === 'null'))) {
        bad.add(ir[1])
      }
      if (isIR(ir[2])) {
        scanExpr(ir[2])
      }
      return
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        scanExpr(ir[i] as IR)
      }
    }
  }
  scan(fn[2])

  for (const [slot, rec] of podSlots) {
    if (bad.has(slot) || podInitCount.get(slot) !== 1) {
      continue
    }
    rec.stmt[2] = buildPodObjLit(rec.info, rec.args)
  }
}

export function scalarReplaceAggregates(functions: Compiled[], flags: OptFlags): void {
  // Candidates never escape and only access own data properties defined in the literal,
  // so unrelated accessors or prototype mutations cannot intercept them.
  if (flags.hasProxy) {
    return
  }
  const podClasses = scanPodClasses(functions)
  for (const fn of functions) {
    if (fn.length >= 4) {
      continue
    }
    lowerNonEscapingPodNews(fn, podClasses)
    for (let iter = 0; iter < 4; iter++) {
      if (!runSraPass(fn, flags)) {
        break
      }
    }
  }
}
