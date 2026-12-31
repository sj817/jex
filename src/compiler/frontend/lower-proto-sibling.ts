import type { ArrowFunctionExpression, Expression, Node, Function as OxcFunction } from 'oxc-parser'
import type { SiblingClosureGroup, SiblingClosureItem } from './lower-values.ts'
import type { Stmt } from './modules.ts'

export type WalkRefsFn = (node: unknown, refs: Set<string>, assigned: Set<string>) => void

function isAnonFnExpr(n: Node | null | undefined): n is ArrowFunctionExpression | OxcFunction {
  return !!n && (n.type === 'ArrowFunctionExpression' || (n.type === 'FunctionExpression' && !n.id))
}

export function unwrapParens(n: Expression | null | undefined): Expression | null {
  let cur: Expression | null | undefined = n
  while (cur && cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  return cur ?? null
}

function usesThisOrArgs(node: unknown): boolean {
  if (!node || typeof node !== 'object') {
    return false
  }
  if (Array.isArray(node)) {
    return node.some((x) => usesThisOrArgs(x))
  }
  const n = node as Record<string, unknown>
  if (n.type === 'ThisExpression') {
    return true
  }
  if (n.type === 'Identifier' && n.name === 'arguments') {
    return true
  }
  if (n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration') {
    return false
  }
  if (n.type === 'ClassBody') {
    return false
  }
  return Object.values(n).some((v) => v && typeof v === 'object' && usesThisOrArgs(v))
}

function isPureExpr(node: Expression | null | undefined): boolean {
  const n = unwrapParens(node)
  if (!n) {
    return true
  }

  switch (n.type) {
    case 'Literal':
    case 'Identifier':
    case 'ArrowFunctionExpression':
    case 'FunctionExpression':
      return true
    case 'UnaryExpression':
      return isPureExpr(n.argument)
    case 'BinaryExpression':
      return n.left.type !== 'PrivateIdentifier' && isPureExpr(n.left) && isPureExpr(n.right)
    case 'ArrayExpression':
      return n.elements.every((el) => !el || (el.type !== 'SpreadElement' && isPureExpr(el)))
    case 'ObjectExpression':
      return n.properties.every((p) => p.type === 'Property' && !p.computed && isPureExpr(p.value))
    default:
      return false
  }
}

function isSafeIntervening(stmt: Stmt): boolean {
  if (
    stmt.type === 'TSTypeAliasDeclaration' ||
    stmt.type === 'TSInterfaceDeclaration' ||
    stmt.type === 'EmptyStatement' ||
    stmt.type === 'TSDeclareFunction'
  ) {
    return true
  }
  if (stmt.type === 'VariableDeclaration' && (stmt.kind === 'const' || stmt.kind === 'let')) {
    return stmt.declarations.every((d) => isPureExpr(d.init))
  }
  return false
}

type CandStmt = {
  idx: number
  items: SiblingClosureItem[]
  names: Set<string>
  bodyRefs: Set<string>
}

function computeSccs(count: number, adj: number[][]): number[][] {
  let nextIdx = 0
  const index = new Array<number>(count).fill(-1)
  const low = new Array<number>(count).fill(0)
  const onStack = new Array<boolean>(count).fill(false)
  const stack: number[] = []
  const sccs: number[][] = []

  const strongConnect = (v: number) => {
    index[v] = nextIdx
    low[v] = nextIdx
    nextIdx++
    stack.push(v)
    onStack[v] = true

    for (const w of adj[v]) {
      if (index[w] === -1) {
        strongConnect(w)
        low[v] = Math.min(low[v], low[w])
      } else if (onStack[w]) {
        low[v] = Math.min(low[v], index[w])
      }
    }

    if (low[v] === index[v]) {
      const comp: number[] = []
      while (true) {
        const w = stack.pop()
        if (w === undefined) {
          break
        }
        onStack[w] = false
        comp.push(w)
        if (w === v) {
          break
        }
      }
      sccs.push(comp)
    }
  }

  for (let i = 0; i < count; i++) {
    if (index[i] === -1) {
      strongConnect(i)
    }
  }

  return sccs
}

function resolveGroupIsArrow(items: SiblingClosureItem[]): boolean | null {
  let hasArrow = false
  let hasFn = false
  let arrowUsesTA = false
  let fnUsesTA = false

  for (const it of items) {
    const usesTA = () => usesThisOrArgs(it.fn.params) || usesThisOrArgs(it.fn.body)
    if (it.fn.type === 'ArrowFunctionExpression') {
      hasArrow = true
      arrowUsesTA = arrowUsesTA || usesTA()
    } else {
      hasFn = true
      fnUsesTA = fnUsesTA || usesTA()
    }
  }

  if (!hasFn) {
    return true
  }
  if (!hasArrow) {
    return false
  }
  if (!arrowUsesTA) {
    return false
  }
  if (!fnUsesTA) {
    return true
  }

  return null
}

function extractCand(
  n: Stmt,
  idx: number,
  allAssigned: Set<string>,
  walkRefs: WalkRefsFn,
): CandStmt | null {
  if (n.type !== 'VariableDeclaration' || (n.kind !== 'let' && n.kind !== 'const')) {
    return null
  }

  const items: SiblingClosureItem[] = []
  const names = new Set<string>()
  const bodyRefs = new Set<string>()

  for (const d of n.declarations) {
    if (d.id.type !== 'Identifier' || allAssigned.has(d.id.name) || !isAnonFnExpr(d.init)) {
      return null
    }
    if (d.init.async || d.init.generator) {
      return null
    }
    items.push({ id: d.id, fn: d.init, isConst: n.kind === 'const' })
    names.add(d.id.name)
    walkRefs(d.init.body, bodyRefs, new Set())
  }

  return items.length ? { idx, items, names, bodyRefs } : null
}

function hasForwardRef(items: SiblingClosureItem[], names: Set<string>, walkRefs: WalkRefsFn) {
  const seen = new Set<string>()
  for (const item of items) {
    seen.add(item.id.name)
    const r = new Set<string>()
    walkRefs(item.fn.body, r, new Set())
    for (const ref of r) {
      if (names.has(ref) && !seen.has(ref)) {
        return true
      }
    }
  }
  return false
}

type GroupPlan = { indices: number[]; items: SiblingClosureItem[]; isArrow: boolean }

function buildGroupPlans(
  nodes: Stmt[],
  stmtRefs: Set<string>[],
  cands: CandStmt[],
  sccs: number[][],
  walkRefs: WalkRefsFn,
): GroupPlan[] {
  const plans: GroupPlan[] = []

  for (const comp of sccs) {
    const sorted = comp.map((ci) => cands[ci]).sort((a, b) => a.idx - b.idx)
    const items: SiblingClosureItem[] = sorted.flatMap((c) => c.items)
    if (items.length < 2) {
      continue
    }
    const names = new Set(items.map((x) => x.id.name))
    if (!hasForwardRef(items, names, walkRefs)) {
      continue
    }
    const isArrow = resolveGroupIsArrow(items)
    if (isArrow === null) {
      continue
    }
    const minIdx = sorted[0].idx
    const maxIdx = sorted[sorted.length - 1].idx
    const hasAny = (r: Set<string>) => {
      for (const nm of names) {
        if (r.has(nm)) {
          return true
        }
      }
      return false
    }
    if (stmtRefs.slice(0, minIdx).some(hasAny)) {
      continue
    }
    const idxSet = new Set(sorted.map((c) => c.idx))
    let safe = true
    for (let m = minIdx + 1; m < maxIdx; m++) {
      if (!idxSet.has(m) && (!isSafeIntervening(nodes[m]) || hasAny(stmtRefs[m]))) {
        safe = false
        break
      }
    }
    if (!safe) {
      continue
    }
    plans.push({ indices: sorted.map((c) => c.idx), items, isArrow })
  }

  return plans.sort((a, b) => b.indices[0] - a.indices[0])
}

export function collectNonAdjacentSiblingGroups(
  nodes: Stmt[],
  stmtRefs: Set<string>[],
  allAssigned: Set<string>,
  walkRefs: WalkRefsFn,
): { siblingGroups: Map<number, SiblingClosureGroup>; siblingNames: Set<string> } {
  const siblingGroups = new Map<number, SiblingClosureGroup>()
  const siblingNames = new Set<string>()
  const cands: CandStmt[] = []
  const nameToCand = new Map<string, number>()

  for (let i = 0; i < nodes.length; i++) {
    const c = extractCand(nodes[i], i, allAssigned, walkRefs)
    if (!c) {
      continue
    }
    const ci = cands.length
    cands.push(c)
    for (const nm of c.names) {
      nameToCand.set(nm, ci)
    }
  }

  if (!cands.length) {
    return { siblingGroups, siblingNames }
  }

  const adj: number[][] = cands.map((c) => {
    const out = new Set<number>()
    for (const r of c.bodyRefs) {
      const target = nameToCand.get(r)
      if (target !== undefined) {
        out.add(target)
      }
    }
    return [...out]
  })
  const plans = buildGroupPlans(nodes, stmtRefs, cands, computeSccs(cands.length, adj), walkRefs)
  const usedRange = new Set<number>()

  for (const p of plans) {
    const minIdx = p.indices[0]
    const maxIdx = p.indices[p.indices.length - 1]
    if (
      Array.from({ length: maxIdx - minIdx + 1 }, (_, k) => minIdx + k).some((m) =>
        usedRange.has(m),
      )
    ) {
      continue
    }
    for (let m = minIdx; m <= maxIdx; m++) {
      usedRange.add(m)
    }
    const idxSet = new Set(p.indices)
    const interNodes: Stmt[] = []
    const interRefs: Set<string>[] = []
    const sccNodes: Stmt[] = []
    const sccRefs: Set<string>[] = []
    for (let m = minIdx; m <= maxIdx; m++) {
      if (idxSet.has(m)) {
        sccNodes.push(nodes[m])
        sccRefs.push(stmtRefs[m])
      } else {
        interNodes.push(nodes[m])
        interRefs.push(stmtRefs[m])
      }
    }
    nodes.splice(minIdx, maxIdx - minIdx + 1, ...interNodes, ...sccNodes)
    stmtRefs.splice(minIdx, maxIdx - minIdx + 1, ...interRefs, ...sccRefs)
    siblingGroups.set(minIdx + interNodes.length, {
      count: sccNodes.length,
      isArrow: p.isArrow,
      items: p.items,
    })
    for (const it of p.items) {
      siblingNames.add(it.id.name)
    }
  }

  return { siblingGroups, siblingNames }
}
