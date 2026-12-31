import { hasSlotOp, localOf, OBJECT_PROTO_KEYS, sameKeySet, strOf } from './inline.ts'
import { type Compiled, type IR, isIR, loopCoreEnd, words } from './ir.ts'

export const mutOps = words('set stepLocal init each guard')
export const refOps = words('local set stepLocal')

export type StaticObj = {
  readonly keys: string[]
  readonly keySet: ReadonlySet<string>
  readonly pairs: readonly { key: string; val: IR }[]
}

export type SoaCand = {
  readonly slot: number
  keys: string[] | null
  keySet: Set<string> | null
  readonly usedKeys: Set<string>
}

export type SoaAlias = {
  readonly slot: number
  readonly arrSlot: number
  readonly idxSlot: number
  readonly loopBody: IR
}

export type SoaPlan = {
  readonly keys: readonly string[]
  readonly keySlots: ReadonlyMap<string, number>
  readonly firstSlot: number
}

export function parseDistinctObjLit(ir: IR): StaticObj | null {
  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) {
    return null
  }

  const keys: string[] = []
  const keySet = new Set<string>()
  const pairs: { key: string; val: IR }[] = []

  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    const v = ir[i + 1]
    if (
      k === null ||
      !isIR(v) ||
      k.startsWith('\x00') ||
      OBJECT_PROTO_KEYS.has(k) ||
      keySet.has(k)
    ) {
      return null
    }
    keySet.add(k)
    keys.push(k)
    pairs.push({ key: k, val: v })
  }

  return keys.length >= 1 && keys.length <= 8 ? { keys, keySet, pairs } : null
}

function isNonNegIntExpr(ir: IR, good: ReadonlySet<number>, depth: number): boolean {
  if (ir[0] === 'num') {
    return typeof ir[1] === 'number' && Number.isInteger(ir[1]) && ir[1] >= 0 && ir[1] <= 0x3fffffff
  }
  if (ir[0] === 'local') {
    return typeof ir[1] === 'number' && good.has(ir[1])
  }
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

export function findNonNegIntSlots(fn: Compiled): Set<number> {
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
      } else if (op === 'set' && isIR(ir[2])) {
        writes[s].push(ir[2])
      } else if (op === 'stepLocal') {
        if (ir[2] !== true) {
          bad[s] = true
        }
      } else if (op === 'each' || op === 'guard') {
        bad[s] = true
      }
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

  const good = new Set<number>()

  for (let s = 0; s < slots; s++) {
    if (inited[s] && !bad[s]) {
      good.add(s)
    }
  }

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

export function matchInBoundsWhile(st: IR, nonNeg: ReadonlySet<number>): [number, number] | null {
  if (st[0] !== 'while' || !isIR(st[1]) || !isIR(st[2])) {
    return null
  }

  const cond = st[1]

  if (cond[0] !== '<' || cond.length !== 3) {
    return null
  }

  const idxSlot = localOf(cond[1])

  if (idxSlot < 0 || !nonNeg.has(idxSlot) || hasSlotOp(st[2], idxSlot, mutOps)) {
    return null
  }

  const b = cond[2]

  if (!isIR(b) || b[0] !== 'get' || b.length !== 3 || strOf(b[2]) !== 'length') {
    return null
  }

  const arrSlot = localOf(b[1])

  return arrSlot >= 0 ? [arrSlot, idxSlot] : null
}

export const matchLocalGetLocal = (ir: unknown): [number, number] | null => {
  if (!isIR(ir) || ir[0] !== 'get' || ir.length !== 3) {
    return null
  }
  const [a, i] = [localOf(ir[1]), localOf(ir[2])]
  return a >= 0 && i >= 0 ? [a, i] : null
}

export type CollectCtx = {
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
    if (!obj) {
      return null
    }
    if (!keySet) {
      keys = obj.keys
      keySet = new Set(obj.keys)
    } else if (!sameKeySet(keySet, obj.keySet)) {
      return null
    }
  }
  return { slot, keys, keySet, usedKeys: new Set() }
}

export function collectList(
  list: unknown[],
  start: number,
  end: number,
  inSw: boolean,
  c: CollectCtx,
): void {
  for (let i = start; i < end; i++) {
    const st = list[i]
    if (!isIR(st)) {
      continue
    }
    if (st[0] === 'init' && typeof st[1] === 'number' && st[1] >= 0 && st[1] < c.slots) {
      const s = st[1]
      c.initCount[s]++
      if (
        inSw ||
        c.initCount[s] > 1 ||
        !isIR(st[2]) ||
        st[2][0] !== 'array' ||
        hasSlotOp(st[2], s, refOps)
      ) {
        c.cands.delete(s)
      } else {
        const cand = buildInitCand(s, st[2])
        if (cand) {
          c.cands.set(s, cand)
        }
      }
      if (isIR(st[2])) {
        collectNode(st[2], inSw, c)
      }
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
    if (isIR(ir[ir.length - 1])) {
      collectNode(ir[ir.length - 1] as IR, inSw, c)
    }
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
    if (isIR(ir[1])) {
      collectNode(ir[1], inSw, c)
    }
    for (let i = 2; i < ir.length; i++) {
      const br = ir[i]
      if (!isIR(br)) {
        continue
      }
      if (isIR(br[1]) && br[1][0] !== 'none') {
        collectNode(br[1], inSw, c)
      }
      if (isIR(br[2])) {
        collectNode(br[2], true, c)
      }
    }
    return
  }

  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      collectNode(ir[i] as IR, inSw, c)
    }
  }
}

export type AliasCtx = {
  readonly cands: ReadonlyMap<number, SoaCand>
  readonly initCount: readonly number[]
  readonly mutated: readonly boolean[]
  readonly nonNeg: ReadonlySet<number>
  readonly aliases: Map<number, SoaAlias>
  readonly inBounds: Map<number, Map<number, IR>>
}

export function collectAliasesStmt(st: IR, inSw: boolean, ctx: AliasCtx): void {
  const op = st[0]

  if (op === 'block' || op === 'seq') {
    const end = op === 'seq' ? st.length - 1 : st.length
    for (let i = 1; i < end; i++) {
      if (isIR(st[i])) {
        collectAliasesItem(st[i] as IR, inSw, ctx)
      }
    }
    if (op === 'seq' && isIR(st[end])) {
      collectAliasesStmt(st[end] as IR, inSw, ctx)
    }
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
      if (prev === undefined) {
        m.delete(idxSlot)
      } else {
        m.set(idxSlot, prev)
      }
      if (loopCoreEnd(st) === 4 && isIR(st[3])) {
        collectAliasesStmt(st[3], inSw, ctx)
      }
      return
    }
  }

  if (op === 'switch') {
    for (let i = 2; i < st.length; i++) {
      const br = st[i]
      if (isIR(br) && isIR(br[2])) {
        collectAliasesStmt(br[2], true, ctx)
      }
    }
    return
  }

  for (let i = 1; i < st.length; i++) {
    if (isIR(st[i])) {
      collectAliasesStmt(st[i] as IR, inSw, ctx)
    }
  }
}

export function collectAliasesItem(st: IR, inSw: boolean, ctx: AliasCtx): void {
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
