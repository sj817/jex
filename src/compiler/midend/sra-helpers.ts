import { hasSlotOp, localOf, OBJECT_PROTO_KEYS, type OptFlags, strOf } from './inline.ts'
import { type Compiled, type IR, isIR, words } from './ir.ts'

const slotWriteOps = words('set stepLocal init')
const slotRefOps = words('local set stepLocal')

export type ObjLitInfo = {
  readonly keys: string[]
  readonly keySet: ReadonlySet<string>
  readonly entries: readonly { key: string; val: IR; isFinal: boolean }[]
}

export type SraCand =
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

export type SraPlan =
  | {
      readonly kind: 'obj'
      readonly keySlots: ReadonlyMap<string, number>
      readonly clearIdx: number
    }
  | { readonly kind: 'arr'; readonly elemSlots: readonly number[]; readonly clearIdx: number }

export type CollectCtx = {
  readonly slots: number
  readonly initCount: number[]
  readonly disq: boolean[]
  readonly cands: Map<number, SraCand>
}

export type VerifyCtx = {
  readonly cands: Map<number, SraCand>
  readonly flags: OptFlags
  readonly activeIdx: Map<unknown[], number>
}

export type RewriteCtx = {
  readonly fn: Compiled
  readonly plans: ReadonlyMap<number, SraPlan>
}

export function parseStaticObjLit(raw: IR): ObjLitInfo | null {
  const ir = raw[0] === 'asObject' && raw.length === 2 && isIR(raw[1]) ? raw[1] : raw

  if (ir[0] !== 'object' || (ir.length - 1) % 2 !== 0) {
    return null
  }

  const lastIdx = new Map<string, number>()
  const pairs: { key: string; val: IR }[] = []

  for (let i = 1; i < ir.length; i += 2) {
    const k = strOf(ir[i])
    const v = ir[i + 1]
    if (k === null || !isIR(v) || k.startsWith('\x00') || OBJECT_PROTO_KEYS.has(k)) {
      return null
    }
    lastIdx.set(k, pairs.length)
    pairs.push({ key: k, val: v })
  }

  if (lastIdx.size > 16) {
    return null
  }

  const keys = [...lastIdx.keys()]

  return {
    keys,
    keySet: new Set(keys),
    entries: pairs.map((p, idx) => ({ ...p, isFinal: lastIdx.get(p.key) === idx })),
  }
}

export function parseStaticArrLit(raw: IR): IR[] | null {
  const ir = raw[0] === 'asArray' && raw.length === 2 && isIR(raw[1]) ? raw[1] : raw
  if (ir[0] !== 'array' || ir.length < 2 || ir.length - 1 > 12) {
    return null
  }
  const elems: IR[] = []
  for (let i = 1; i < ir.length; i++) {
    const ch = ir[i]
    if (!isIR(ch) || ch[0] === 'spread' || ch[0] === 'hole') {
      return null
    }
    elems.push(ch)
  }
  return elems
}

export const arrIdxOf = (key: unknown, len: number): number =>
  isIR(key) &&
  key[0] === 'num' &&
  typeof key[1] === 'number' &&
  Number.isInteger(key[1]) &&
  key[1] >= 0 &&
  key[1] < len
    ? key[1]
    : -1

function checkAliasMemberOnly(ir: IR, tmp: number, src: number): number {
  if (hasSlotOp(ir, src, slotWriteOps)) {
    return -1
  }
  const op = ir[0]
  if (op === 'local' && ir[1] === tmp) {
    return -1
  }
  const isBase = (op === 'get' || op === 'write' || op === 'stepField') && localOf(ir[1]) === tmp
  let n = isBase ? 1 : 0
  for (let k = isBase ? 2 : 1; k < ir.length; k++) {
    if (!isIR(ir[k])) {
      continue
    }
    const sub = checkAliasMemberOnly(ir[k] as IR, tmp, src)
    if (sub < 0) {
      return -1
    }
    n += sub
  }
  return n
}

function replaceLocalSlot(ir: IR, from: number, to: number): void {
  if (ir[0] === 'local' && ir[1] === from) {
    ir[1] = to
    return
  }
  for (let i = 1; i < ir.length; i++) {
    if (isIR(ir[i])) {
      replaceLocalSlot(ir[i] as IR, from, to)
    }
  }
}

export function foldCopyAliasesInFn(fn: Compiled): void {
  const slots = fn[1]
  const refCounts = new Array<number>(slots).fill(0)
  const mutated = new Array<boolean>(slots).fill(false)
  const initCount = new Array<number>(slots).fill(0)
  const countWalk = (ir: IR): void => {
    const [op, s] = ir

    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'local') {
        refCounts[s]++
      } else if (op === 'init') {
        initCount[s]++
      } else if (op === 'set' || op === 'stepLocal' || op === 'each' || op === 'guard') {
        mutated[s] = true
      }
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        countWalk(ir[i] as IR)
      }
    }
  }

  for (const s of fn[2]) {
    countWalk(s)
  }

  const tryFoldList = (list: unknown[], start: number, end: number): void => {
    for (let i = start; i < end; i++) {
      const st = list[i]
      if (!isIR(st) || st[0] !== 'init' || typeof st[1] !== 'number') {
        continue
      }
      const [tmp, src] = [st[1], localOf(st[2])]
      if (src < 0 || tmp === src || initCount[tmp] !== 1 || mutated[tmp] || refCounts[tmp] === 0) {
        continue
      }
      let innerRefs = 0
      let ok = true
      for (let j = i + 1; j < end && ok; j++) {
        const sub = isIR(list[j]) ? checkAliasMemberOnly(list[j] as IR, tmp, src) : 0
        if (sub < 0) {
          ok = false
        } else {
          innerRefs += sub
        }
      }
      if (!ok || innerRefs !== refCounts[tmp]) {
        continue
      }
      for (let j = i + 1; j < end; j++) {
        if (isIR(list[j])) {
          replaceLocalSlot(list[j] as IR, tmp, src)
        }
      }
      list.splice(i, 1)
      end--
      i--
    }
  }
  const visit = (ir: IR): void => {
    if (ir[0] === 'block') {
      tryFoldList(ir, 1, ir.length)
    } else if (ir[0] === 'seq') {
      tryFoldList(ir, 1, ir.length - 1)
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        visit(ir[i] as IR)
      }
    }
  }

  for (const s of fn[2]) {
    visit(s)
  }
}

export function collectFromList(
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
      if (inSw || c.initCount[s] > 1 || !isIR(st[2]) || hasSlotOp(st[2], s, slotRefOps)) {
        c.disq[s] = true
        c.cands.delete(s)
      } else {
        const obj = parseStaticObjLit(st[2])
        const arr = obj ? null : parseStaticArrLit(st[2])
        if (obj) {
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
        } else if (arr) {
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
    collectFromList(ir, 1, ir.length, inSw, c)
    return
  }

  if (op === 'seq') {
    collectFromList(ir, 1, ir.length - 1, inSw, c)
    if (isIR(ir[ir.length - 1])) {
      collectNode(ir[ir.length - 1] as IR, inSw, c)
    }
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

export function locateCleanupClears(cands: Map<number, SraCand>): void {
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

export {
  buildPodObjLit,
  isSimplePodArg,
  matchPodConstruct,
  type PodClassInfo,
  type PodField,
  scanPodClasses,
} from './sra-pod.ts'
