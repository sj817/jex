import type { Comment } from 'oxc-parser'
import type { Compiled, FnMeta, IR } from './ir.ts'

const FN_REF_OPS = new Set(['call', 'named', 'closure', 'selfClosure', 'bindClosure'])
const PURE_OPS = new Set([
  'num',
  'str',
  'bool',
  'null',
  'undefined',
  'bigint',
  'special',
  'closure',
  'selfClosure',
  'bindClosure',
  'named',
  'global',
])
const PURE_UNARY_BINARY = new Set([
  '+',
  '-',
  '*',
  '/',
  '%',
  '**',
  '&',
  '|',
  '^',
  '<<',
  '>>',
  '>>>',
  '~',
  '!',
  'neg',
  'pos',
  '===',
  '!==',
  '==',
  '!=',
  '<',
  '<=',
  '>',
  '>=',
  '?:',
  'typeof',
])
const PURE_BUILTINS = new Set([
  'regex_new',
  'setNew',
  'mapNew',
  'weakmap_new',
  'weakset_new',
  'symbol_for',
  'global_Symbol',
  'object_freeze',
])
const PURE_OBJ_ENTRIES = new Set(['prop', 'getter', 'setter', 'method', 'spread'])
const NO_SIDE_EFFECTS_RE = /^[@#]__NO_SIDE_EFFECTS__$/
const BETWEEN_PURE_FN_RE = /^(?:\s|export\b|default\b|async\b)*$/

export function collectNoSideEffectsRanges(
  code: string,
  comments: readonly Comment[] | undefined,
): number[] {
  if (!comments || comments.length === 0 || code.length === 0) return []
  const ends: number[] = []
  for (const c of comments) {
    if (NO_SIDE_EFFECTS_RE.test(c.value.trim())) ends.push(c.end)
  }
  return ends
}

export function hasNoSideEffectsAnnotation(
  code: string,
  commentEnds: readonly number[],
  nodeStart: number,
): boolean {
  for (let i = commentEnds.length - 1; i >= 0; i--) {
    const end = commentEnds[i]
    if (end > nodeStart) continue
    const gap = code.slice(end, nodeStart)
    if (BETWEEN_PURE_FN_RE.test(gap)) return true
    if (gap.length > 64) break
  }
  return false
}

function isPureExpr(ir: unknown, pureFnIds: ReadonlySet<number>): boolean {
  if (!Array.isArray(ir)) return true
  const op = ir[0]
  if (typeof op !== 'string') return false
  if (PURE_OPS.has(op)) return true
  if (op === 'array' || op === 'object' || op === 'template') {
    for (let i = 1; i < ir.length; i++) {
      const item = ir[i]
      if (Array.isArray(item) && typeof item[0] === 'string' && PURE_OBJ_ENTRIES.has(item[0])) {
        if (!item.slice(1).every((x) => isPureExpr(x, pureFnIds))) return false
      } else if (!isPureExpr(item, pureFnIds)) return false
    }
    return true
  }
  if (op === 'builtin') {
    return (
      typeof ir[1] === 'string' &&
      PURE_BUILTINS.has(ir[1]) &&
      ir.slice(2).every((x) => isPureExpr(x, pureFnIds))
    )
  }
  if (op === 'call') {
    return (
      typeof ir[1] === 'number' &&
      pureFnIds.has(ir[1]) &&
      ir.slice(2).every((x) => isPureExpr(x, pureFnIds))
    )
  }
  if (PURE_UNARY_BINARY.has(op)) return ir.slice(1).every((x) => isPureExpr(x, pureFnIds))
  return false
}

interface PureGlobalInit {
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

function scanRefs(
  node: unknown,
  liveFns: Set<number>,
  fnQueue: number[],
  liveGlobals: Set<number>,
  gQueue: number[],
): void {
  if (!Array.isArray(node)) return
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
  for (let i = 1; i < node.length; i++) scanRefs(node[i], liveFns, fnQueue, liveGlobals, gQueue)
}

function dropDeadPureInits(
  topBlocks: IR[],
  pureInits: Map<number, PureGlobalInit[]>,
  liveGlobals: ReadonlySet<number>,
): { blocks: IR[]; removedGlobals: number } {
  const droppedByBlock = new Map<number, Set<number>>()
  let removedGlobals = 0
  for (const [gid, list] of pureInits) {
    if (liveGlobals.has(gid)) continue
    removedGlobals++
    for (const item of list) {
      let set = droppedByBlock.get(item.blockIdx)
      if (!set) {
        set = new Set()
        droppedByBlock.set(item.blockIdx, set)
      }
      set.add(item.stmtIdx)
    }
  }
  if (droppedByBlock.size === 0) return { blocks: topBlocks, removedGlobals: 0 }
  const nextBlocks: IR[] = []
  for (let b = 0; b < topBlocks.length; b++) {
    const blk = topBlocks[b]
    const dropped = droppedByBlock.get(b)
    if (!dropped || blk[0] !== 'block') {
      nextBlocks.push(blk)
      continue
    }
    const kept: IR = ['block']
    for (let s = 1; s < blk.length; s++) if (!dropped.has(s)) kept.push(blk[s])
    if (kept.length > 1) nextBlocks.push(kept)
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
      if (mapped !== undefined) ir[1] = mapped
      else {
        const next = functions.length
        ids.set(old, next)
        functions.push(all[old])
        fnMeta.push(allMeta[old] ?? ['', entryMeta[1], 1])
        ir[1] = next
      }
    }
    for (const item of ir) if (Array.isArray(item)) rewrite(item)
  }
  for (const fn of functions) {
    for (const stmt of fn[2]) rewrite(stmt)
    if (fn[3]) for (const st of fn[3]) for (const stmt of st[2]) rewrite(stmt)
  }
  return { functions, fnMeta, removed: nextId - ids.size }
}

export function treeShake(
  entry: Compiled,
  entryMeta: FnMeta,
  all: readonly Compiled[],
  allMeta: readonly FnMeta[],
  nextId: number,
  pureFnIds: ReadonlySet<number>,
  hasTopAwait: boolean,
): TreeShakeResult {
  if (hasTopAwait) {
    return {
      ...compactReachableFunctions(entry, entryMeta, all, allMeta, nextId),
      removedGlobals: 0,
    }
  }
  const pureInits = new Map<number, PureGlobalInit[]>()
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
        stmt[0] === 'globalInit' &&
        typeof stmt[1] === 'number' &&
        isPureExpr(stmt[2], pureFnIds)
      ) {
        const list = pureInits.get(stmt[1]) ?? []
        list.push({ blockIdx: b, stmtIdx: s, rhs: stmt[2] })
        pureInits.set(stmt[1], list)
      } else if (Array.isArray(stmt)) rootStmts.push(stmt)
    }
  }
  const liveFns = new Set<number>()
  const liveGlobals = new Set<number>()
  const fnQueue: number[] = []
  const gQueue: number[] = []
  for (const stmt of rootStmts) scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
  while (fnQueue.length > 0 || gQueue.length > 0) {
    while (fnQueue.length > 0) {
      const id = fnQueue.pop()
      const fn = id !== undefined ? all[id] : undefined
      if (!fn) continue
      for (const stmt of fn[2]) scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
      if (fn[3])
        for (const st of fn[3])
          for (const stmt of st[2]) scanRefs(stmt, liveFns, fnQueue, liveGlobals, gQueue)
    }
    while (gQueue.length > 0) {
      const gid = gQueue.pop()
      const list = gid !== undefined ? pureInits.get(gid) : undefined
      if (!list) continue
      for (const item of list) scanRefs(item.rhs, liveFns, fnQueue, liveGlobals, gQueue)
    }
  }
  const pruned = dropDeadPureInits(topBlocks, pureInits, liveGlobals)
  entry[2] = pruned.blocks
  return {
    ...compactReachableFunctions(entry, entryMeta, all, allMeta, nextId),
    removedGlobals: pruned.removedGlobals,
  }
}
