import type { Compiled, FnMeta, IR } from './ir.ts'
import { inferPureFactoryFns, isPureExpr } from './tree-shake-pure.ts'

export { collectNoSideEffectsRanges, hasNoSideEffectsAnnotation } from './tree-shake-pure.ts'

const FN_REF_OPS = new Set(['call', 'named', 'closure', 'selfClosure', 'bindClosure'])

interface IndexedInit {
  readonly blockIdx: number
  readonly stmtIdx: number
  readonly rhs: unknown
}

export interface TreeShakeResult {
  readonly functions: Compiled[]
  readonly fnMeta: FnMeta[]
  readonly removed: number
  readonly removedGlobals: number
}

function getProtoWriteTargetFn(stmt: IR): number | null {
  if (stmt[0] !== 'write' || !Array.isArray(stmt[1]) || !Array.isArray(stmt[2])) {
    return null
  }

  if (stmt[2][0] !== 'str') {
    return null
  }

  const target = stmt[1]

  if (target[0] === 'named' && typeof target[1] === 'number' && stmt[2][1] === 'prototype') {
    return target[1]
  }

  if (
    target[0] === 'get' &&
    Array.isArray(target[1]) &&
    target[1][0] === 'named' &&
    typeof target[1][1] === 'number' &&
    Array.isArray(target[2]) &&
    target[2][0] === 'str' &&
    target[2][1] === 'prototype'
  ) {
    return target[1][1]
  }

  return null
}

function scanRefs(
  node: unknown,
  liveFns: Set<number>,
  fnQueue: number[],
  liveGlobals: Set<number>,
  gQueue: number[],
): void {
  if (!Array.isArray(node)) {
    return
  }

  const op = node[0]

  if (typeof op === 'string' && FN_REF_OPS.has(op) && typeof node[1] === 'number') {
    if (!liveFns.has(node[1])) {
      liveFns.add(node[1])
      fnQueue.push(node[1])
    }
  }

  if (
    (op === 'global' || op === 'globalSet' || op === 'stepGlobal') &&
    typeof node[1] === 'number'
  ) {
    if (!liveGlobals.has(node[1])) {
      liveGlobals.add(node[1])
      gQueue.push(node[1])
    }
  }

  for (let i = 1; i < node.length; i++) {
    scanRefs(node[i], liveFns, fnQueue, liveGlobals, gQueue)
  }
}

function dropIndexedStmts(
  topBlocks: IR[],
  pureInits: Map<number, IndexedInit[]>,
  liveGlobals: ReadonlySet<number>,
  fnProtoInits: Map<number, IndexedInit[]>,
  liveFns: ReadonlySet<number>,
): { blocks: IR[]; removedGlobals: number } {
  const droppedByBlock = new Map<number, Set<number>>()
  const markDrop = (item: IndexedInit): void => {
    let set = droppedByBlock.get(item.blockIdx)
    if (!set) {
      set = new Set()
      droppedByBlock.set(item.blockIdx, set)
    }
    set.add(item.stmtIdx)
  }
  let removedGlobals = 0

  for (const [gid, list] of pureInits) {
    if (liveGlobals.has(gid)) {
      continue
    }
    removedGlobals++
    for (const item of list) {
      markDrop(item)
    }
  }

  for (const [fnId, list] of fnProtoInits) {
    if (liveFns.has(fnId)) {
      continue
    }
    for (const item of list) {
      markDrop(item)
    }
  }

  if (droppedByBlock.size === 0) {
    return { blocks: topBlocks, removedGlobals: 0 }
  }

  const nextBlocks: IR[] = []

  for (let b = 0; b < topBlocks.length; b++) {
    const blk = topBlocks[b]
    const dropped = droppedByBlock.get(b)
    if (!dropped || blk[0] !== 'block') {
      nextBlocks.push(blk)
      continue
    }
    const kept: IR = ['block']
    for (let s = 1; s < blk.length; s++) {
      if (!dropped.has(s)) {
        kept.push(blk[s])
      }
    }
    if (kept.length > 1) {
      nextBlocks.push(kept)
    }
  }

  return { blocks: nextBlocks, removedGlobals }
}

function compactReachableFunctions(
  entry: Compiled,
  entryMeta: FnMeta,
  all: readonly Compiled[],
  allMeta: readonly FnMeta[],
  nextId: number,
): { functions: Compiled[]; fnMeta: FnMeta[]; removed: number } {
  const functions: Compiled[] = [entry]
  const fnMeta: FnMeta[] = [entryMeta]
  const ids = new Map<number, number>()
  const rewrite = (ir: IR): void => {
    if (FN_REF_OPS.has(ir[0]) && typeof ir[1] === 'number') {
      const old = ir[1]
      const mapped = ids.get(old)
      if (mapped !== undefined) {
        ir[1] = mapped
      } else {
        const next = functions.length
        ids.set(old, next)
        functions.push(all[old])
        fnMeta.push(allMeta[old] ?? ['', entryMeta[1], 1, 1])
        ir[1] = next
      }
    }
    for (const item of ir) {
      if (Array.isArray(item)) {
        rewrite(item)
      }
    }
  }

  for (const fn of functions) {
    for (const stmt of fn[2]) {
      rewrite(stmt)
    }
    if (fn[3]) {
      for (const st of fn[3]) {
        for (const stmt of st[2]) {
          rewrite(stmt)
        }
      }
    }
  }

  return { functions, fnMeta, removed: nextId - ids.size }
}

export function pruneUnreachableFunctions(
  functions: readonly Compiled[],
  fnMeta: readonly FnMeta[],
  originalTotal: number,
): { functions: Compiled[]; fnMeta: FnMeta[]; removed: number } {
  if (functions.length <= 1) {
    return { functions: [...functions], fnMeta: [...fnMeta], removed: originalTotal }
  }
  return compactReachableFunctions(functions[0], fnMeta[0], functions, fnMeta, originalTotal)
}

export function treeShake(
  entry: Compiled,
  entryMeta: FnMeta,
  all: readonly Compiled[],
  allMeta: readonly FnMeta[],
  nextId: number,
  initialPureFnIds: ReadonlySet<number>,
  hasTopAwait: boolean,
): TreeShakeResult {
  if (hasTopAwait) {
    return {
      ...compactReachableFunctions(entry, entryMeta, all, allMeta, nextId),
      removedGlobals: 0,
    }
  }

  const pureFnIds = inferPureFactoryFns(all, initialPureFnIds)
  const pureInits = new Map<number, IndexedInit[]>()
  const fnProtoInits = new Map<number, IndexedInit[]>()
  const rootStmts: IR[] = []
  const topBlocks = entry[2]

  for (let b = 0; b < topBlocks.length; b++) {
    const blk = topBlocks[b]
    if (blk[0] !== 'block') {
      rootStmts.push(blk)
      continue
    }
    for (let s = 1; s < blk.length; s++) {
      const stmt = blk[s]
      if (
        Array.isArray(stmt) &&
        (stmt[0] === 'globalInit' || stmt[0] === 'globalSet') &&
        typeof stmt[1] === 'number' &&
        isPureExpr(stmt[2], pureFnIds)
      ) {
        const list = pureInits.get(stmt[1]) ?? []
        list.push({ blockIdx: b, stmtIdx: s, rhs: stmt[2] })
        pureInits.set(stmt[1], list)
      } else if (Array.isArray(stmt)) {
        const protoFnId = getProtoWriteTargetFn(stmt)
        if (protoFnId !== null && isPureExpr(stmt[3], pureFnIds)) {
          const list = fnProtoInits.get(protoFnId) ?? []
          list.push({ blockIdx: b, stmtIdx: s, rhs: stmt[3] })
          fnProtoInits.set(protoFnId, list)
        } else {
          rootStmts.push(stmt)
        }
      }
    }
  }

  const liveFns = new Set<number>()
  const liveGlobals = new Set<number>()
  const fnQueue: number[] = []
  const gQueue: number[] = []

  for (const stmt of rootStmts) {
    scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
  }

  while (fnQueue.length > 0 || gQueue.length > 0) {
    while (fnQueue.length > 0) {
      const id = fnQueue.pop()
      if (id === undefined) {
        continue
      }
      const fn = all[id]
      if (fn) {
        for (const stmt of fn[2]) {
          scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
        }
        if (fn[3]) {
          for (const st of fn[3]) {
            for (const stmt of st[2]) {
              scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
            }
          }
        }
      }
      const pList = fnProtoInits.get(id)
      if (pList) {
        for (const item of pList) {
          scanRefs(item.rhs, liveFns, fnQueue, liveGlobals, gQueue)
        }
      }
    }
    while (gQueue.length > 0) {
      const gid = gQueue.pop()
      const list = gid !== undefined ? pureInits.get(gid) : undefined
      if (!list) {
        continue
      }
      for (const item of list) {
        scanRefs(item.rhs, liveFns, fnQueue, liveGlobals, gQueue)
      }
    }
  }

  const pruned = dropIndexedStmts(topBlocks, pureInits, liveGlobals, fnProtoInits, liveFns)
  entry[2] = pruned.blocks

  return {
    ...compactReachableFunctions(entry, entryMeta, all, allMeta, nextId),
    removedGlobals: pruned.removedGlobals,
  }
}
