import { localOf, type OptFlags, strOf, visitControlStmt } from './inline.ts'
import { type Compiled, type IR, isIR } from './ir.ts'
import { type AliasPlan, type NodePlan, type RingPlan, rwList } from './soa-pod-ring-rw.ts'
import { matchPodConstruct, type PodClassInfo, scanPodClasses } from './sra-pod.ts'

const mutOps = new Set(['set', 'stepLocal', 'each', 'guard'])

type RingCand = { readonly slot: number; readonly len: number; gid: number }
type NodeCand = { readonly slot: number; readonly gid: number; ownerRing: number }
type AliasCand = { readonly slot: number; readonly arrSlot: number; readonly used: Set<string> }

function fieldKeySet(info: PodClassInfo): Set<string> {
  return new Set(info.fields.map((f) => f.key))
}

function hasLocalRef(ir: IR, slot: number): boolean {
  if ((ir[0] === 'local' || ir[0] === 'stepLocal') && ir[1] === slot) {
    return true
  }
  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i]) && hasLocalRef(ir[i] as IR, slot)) {
      return true
    }
  }
  return false
}

function collectCands(
  fn: Compiled,
  podClasses: ReadonlyMap<number, PodClassInfo>,
): {
  initCount: number[]
  mutated: boolean[]
  rings: Map<number, RingCand>
  nodes: Map<number, NodeCand>
  aliases: Map<number, AliasCand>
} {
  const slots = fn[1]
  const initCount = new Array<number>(slots).fill(0)
  const mutated = new Array<boolean>(slots).fill(false)
  const rings = new Map<number, RingCand>()
  const nodes = new Map<number, NodeCand>()
  const aliases = new Map<number, AliasCand>()

  const walk = (ir: IR): void => {
    const op = ir[0]
    const s = typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < slots ? ir[1] : -1
    if (op === 'init' && s >= 0 && isIR(ir[2])) {
      initCount[s]++
      const rhs = ir[2]
      if (
        rhs[0] === 'builtin' &&
        rhs[1] === 'array_new' &&
        rhs.length === 3 &&
        isIR(rhs[2]) &&
        rhs[2][0] === 'num' &&
        typeof rhs[2][1] === 'number' &&
        Number.isInteger(rhs[2][1]) &&
        rhs[2][1] > 0 &&
        rhs[2][1] <= 4096
      ) {
        rings.set(s, { slot: s, len: rhs[2][1], gid: -1 })
      } else {
        const ctor = matchPodConstruct(rhs)
        if (ctor && podClasses.has(ctor.gid) && !ctor.args.some((a) => hasLocalRef(a, s))) {
          nodes.set(s, { slot: s, gid: ctor.gid, ownerRing: -1 })
        }
      }
      walk(rhs)
      return
    }
    if (mutOps.has(op) && s >= 0) {
      mutated[s] = true
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const st of fn[2]) {
    walk(st)
  }

  for (const [s] of [...rings]) {
    if (initCount[s] !== 1 || mutated[s]) {
      rings.delete(s)
    }
  }
  for (const [s] of [...nodes]) {
    if (initCount[s] !== 1 || mutated[s]) {
      nodes.delete(s)
    }
  }

  const walkAlias = (ir: IR): void => {
    if (
      ir[0] === 'init' &&
      typeof ir[1] === 'number' &&
      ir[1] >= 0 &&
      ir[1] < slots &&
      initCount[ir[1]] === 1 &&
      !mutated[ir[1]] &&
      isIR(ir[2]) &&
      ir[2][0] === 'get' &&
      ir[2].length === 3
    ) {
      const arrSlot = localOf(ir[2][1])
      if (rings.has(arrSlot) && ir[1] !== arrSlot) {
        aliases.set(ir[1], { slot: ir[1], arrSlot, used: new Set() })
      }
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walkAlias(ir[i] as IR)
      }
    }
  }

  for (const st of fn[2]) {
    walkAlias(st)
  }

  return { initCount, mutated, rings, nodes, aliases }
}

type VerifyRingCtx = {
  readonly podClasses: ReadonlyMap<number, PodClassInfo>
  readonly keySets: ReadonlyMap<number, Set<string>>
  readonly rings: Map<number, RingCand>
  readonly nodes: Map<number, NodeCand>
  readonly aliases: Map<number, AliasCand>
}

function dropRing(slot: number, ctx: VerifyRingCtx): void {
  ctx.rings.delete(slot)
  for (const [s, n] of [...ctx.nodes]) {
    if (n.ownerRing === slot) {
      ctx.nodes.delete(s)
    }
  }
  for (const [s, a] of [...ctx.aliases]) {
    if (a.arrSlot === slot) {
      ctx.aliases.delete(s)
    }
  }
}

function verifyExpr(ir: IR, ctx: VerifyRingCtx): void {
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

  if ((op === 'local' || op === 'stepLocal') && typeof ir[1] === 'number') {
    const s = ir[1]
    if (ctx.rings.has(s)) {
      dropRing(s, ctx)
    }
    const node = ctx.nodes.get(s)
    if (node) {
      ctx.nodes.delete(s)
      if (node.ownerRing >= 0) {
        dropRing(node.ownerRing, ctx)
      }
    }
    const al = ctx.aliases.get(s)
    if (al) {
      dropRing(al.arrSlot, ctx)
    }
    return
  }

  if (op === 'get' && ir.length === 3) {
    const s = localOf(ir[1])
    const ks = strOf(ir[2])
    if (ctx.rings.has(s)) {
      if (ks !== 'length') {
        dropRing(s, ctx)
      }
      return
    }
    const node = ctx.nodes.get(s)
    if (node) {
      if (ks === null || !ctx.keySets.get(node.gid)?.has(ks)) {
        ctx.nodes.delete(s)
        if (node.ownerRing >= 0) {
          dropRing(node.ownerRing, ctx)
        }
      }
      return
    }
    const al = ctx.aliases.get(s)
    if (al) {
      const ring = ctx.rings.get(al.arrSlot)
      if (!ring || ks === null) {
        dropRing(al.arrSlot, ctx)
      } else {
        al.used.add(ks)
      }
      return
    }
  }

  if (op === 'stepField' && ir.length === 5) {
    const s = localOf(ir[1])
    const ks = strOf(ir[2])
    const node = ctx.nodes.get(s)
    if (node) {
      if (ks === null || !ctx.keySets.get(node.gid)?.has(ks)) {
        ctx.nodes.delete(s)
        if (node.ownerRing >= 0) {
          dropRing(node.ownerRing, ctx)
        }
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

function bindRingGid(ring: RingCand, gid: number, ctx: VerifyRingCtx): boolean {
  if (!ctx.podClasses.has(gid)) {
    dropRing(ring.slot, ctx)
    return false
  }
  if (ring.gid === -1) {
    ring.gid = gid
    return true
  }
  if (ring.gid !== gid) {
    dropRing(ring.slot, ctx)
    return false
  }
  return true
}

function verifyStmt(st: IR, ctx: VerifyRingCtx): void {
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
    const s = st[1]
    if (ctx.rings.has(s)) {
      return
    }
    const node = ctx.nodes.get(s)
    if (node) {
      const ctor = matchPodConstruct(st[2])
      if (ctor) {
        for (const a of ctor.args) {
          verifyExpr(a, ctx)
        }
      }
      return
    }
    const al = ctx.aliases.get(s)
    if (al && st[2][0] === 'get' && st[2].length === 3 && isIR(st[2][2])) {
      verifyExpr(st[2][2], ctx)
      return
    }
  }

  if (op === 'write' && st.length === 4 && isIR(st[2]) && isIR(st[3])) {
    const s = localOf(st[1])
    const ring = ctx.rings.get(s)
    if (ring) {
      verifyExpr(st[2], ctx)
      const ctor = matchPodConstruct(st[3])
      if (ctor) {
        if (bindRingGid(ring, ctor.gid, ctx)) {
          for (const a of ctor.args) {
            verifyExpr(a, ctx)
          }
        }
        return
      }
      const nSlot = localOf(st[3])
      const node = ctx.nodes.get(nSlot)
      if (node && (node.ownerRing === -1 || node.ownerRing === ring.slot)) {
        if (bindRingGid(ring, node.gid, ctx)) {
          node.ownerRing = ring.slot
        }
        return
      }
      dropRing(ring.slot, ctx)
      verifyExpr(st[3], ctx)
      return
    }
    const node = ctx.nodes.get(s)
    if (node) {
      const ks = strOf(st[2])
      if (ks === null || !ctx.keySets.get(node.gid)?.has(ks)) {
        ctx.nodes.delete(s)
        if (node.ownerRing >= 0) {
          dropRing(node.ownerRing, ctx)
        }
      }
      verifyExpr(st[3], ctx)
      return
    }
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

function runPodRingFn(
  fn: Compiled,
  podClasses: ReadonlyMap<number, PodClassInfo>,
  keySets: ReadonlyMap<number, Set<string>>,
): void {
  const { rings, nodes, aliases } = collectCands(fn, podClasses)
  if (rings.size === 0) {
    return
  }

  const vCtx: VerifyRingCtx = { podClasses, keySets, rings, nodes, aliases }
  for (const st of fn[2]) {
    verifyStmt(st, vCtx)
  }

  for (const [s, ring] of [...rings]) {
    if (ring.gid < 0 || !podClasses.has(ring.gid)) {
      dropRing(s, vCtx)
    }
  }
  for (const [s, node] of [...nodes]) {
    if (node.ownerRing < 0 || !rings.has(node.ownerRing)) {
      nodes.delete(s)
    }
  }
  for (const [s, al] of [...aliases]) {
    const ring = rings.get(al.arrSlot)
    const ks = ring ? keySets.get(ring.gid) : undefined
    if (!ring || !ks || ![...al.used].every((k) => ks.has(k))) {
      if (ring) {
        dropRing(ring.slot, vCtx)
      }
      aliases.delete(s)
    }
  }
  if (rings.size === 0) {
    return
  }

  let needed = 0
  for (const ring of rings.values()) {
    needed += podClasses.get(ring.gid)?.fields.length ?? 0
  }
  for (const node of nodes.values()) {
    needed += podClasses.get(node.gid)?.fields.length ?? 0
  }
  for (const al of aliases.values()) {
    needed += al.used.size
  }
  if (fn[1] + needed > 384) {
    return
  }

  const ringPlans = new Map<number, RingPlan>()
  for (const ring of rings.values()) {
    const info = podClasses.get(ring.gid)
    if (!info) {
      continue
    }
    const colSlots = new Map<string, number>()
    for (const f of info.fields) {
      colSlots.set(f.key, fn[1]++)
    }
    ringPlans.set(ring.slot, { len: ring.len, info, colSlots })
  }

  const nodePlans = new Map<number, NodePlan>()
  for (const node of nodes.values()) {
    const info = podClasses.get(node.gid)
    if (!info || !ringPlans.has(node.ownerRing)) {
      continue
    }
    const fieldSlots = new Map<string, number>()
    for (const f of info.fields) {
      fieldSlots.set(f.key, fn[1]++)
    }
    nodePlans.set(node.slot, { info, fieldSlots })
  }

  const aliasPlans = new Map<number, AliasPlan>()
  for (const al of aliases.values()) {
    if (!ringPlans.has(al.arrSlot)) {
      continue
    }
    const fieldSlots = new Map<string, number>()
    for (const k of al.used) {
      fieldSlots.set(k, fn[1]++)
    }
    aliasPlans.set(al.slot, { arrSlot: al.arrSlot, fieldSlots })
  }

  fn[2] = rwList(fn[2], { fn, rings: ringPlans, nodes: nodePlans, aliases: aliasPlans })
}

export function decomposePodRingArrays(functions: Compiled[], flags: OptFlags): void {
  if (flags.noArc || flags.hasProxy || flags.hasAccessorsOrProtoTrap) {
    return
  }
  const podClasses = scanPodClasses(functions)
  if (podClasses.size === 0) {
    return
  }
  const keySets = new Map<number, Set<string>>()
  for (const [gid, info] of podClasses) {
    keySets.set(gid, fieldKeySet(info))
  }
  for (const fn of functions) {
    if (fn.length < 4) {
      runPodRingFn(fn, podClasses, keySets)
    }
  }
}
