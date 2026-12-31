import type {
  ArrowFunctionExpression,
  Class,
  Expression,
  MethodDefinition,
  Node,
  Function as OxcFunction,
} from 'oxc-parser'
import type { SiblingClosureGroup, SiblingClosureItem } from './lower-values.ts'
import type { Stmt } from './modules.ts'

type WalkRefsFn = (node: unknown, refs: Set<string>, assigned: Set<string>) => void

function isAnonFnExpr(n: Node | null | undefined): n is ArrowFunctionExpression | OxcFunction {
  return !!n && (n.type === 'ArrowFunctionExpression' || (n.type === 'FunctionExpression' && !n.id))
}

function unwrapParens(n: Expression | null | undefined): Expression | null {
  let cur: Expression | null | undefined = n
  while (cur && cur.type === 'ParenthesizedExpression') cur = cur.expression
  return cur ?? null
}

function usesThisOrArgs(node: unknown): boolean {
  if (!node || typeof node !== 'object') return false
  if (Array.isArray(node)) return node.some((x) => usesThisOrArgs(x))
  const n = node as Record<string, unknown>
  if (n.type === 'ThisExpression') return true
  if (n.type === 'Identifier' && n.name === 'arguments') return true
  if (n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration') return false
  if (n.type === 'ClassBody') return false
  return Object.values(n).some((v) => v && typeof v === 'object' && usesThisOrArgs(v))
}

function isPureExpr(node: Expression | null | undefined): boolean {
  const n = unwrapParens(node)
  if (!n) return true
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
        if (w === undefined) break
        onStack[w] = false
        comp.push(w)
        if (w === v) break
      }
      sccs.push(comp)
    }
  }

  for (let i = 0; i < count; i++) {
    if (index[i] === -1) strongConnect(i)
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
  if (!hasFn) return true
  if (!hasArrow) return false
  if (!arrowUsesTA) return false
  if (!fnUsesTA) return true
  return null
}

function extractCand(
  n: Stmt,
  idx: number,
  allAssigned: Set<string>,
  walkRefs: WalkRefsFn,
): CandStmt | null {
  if (n.type !== 'VariableDeclaration' || (n.kind !== 'let' && n.kind !== 'const')) return null
  const items: SiblingClosureItem[] = []
  const names = new Set<string>()
  const bodyRefs = new Set<string>()
  for (const d of n.declarations) {
    if (d.id.type !== 'Identifier' || allAssigned.has(d.id.name) || !isAnonFnExpr(d.init)) {
      return null
    }
    if (d.init.async || d.init.generator) return null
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
      if (names.has(ref) && !seen.has(ref)) return true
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
    if (items.length < 2) continue
    const names = new Set(items.map((x) => x.id.name))
    if (!hasForwardRef(items, names, walkRefs)) continue
    const isArrow = resolveGroupIsArrow(items)
    if (isArrow === null) continue
    const minIdx = sorted[0].idx
    const maxIdx = sorted[sorted.length - 1].idx
    const hasAny = (r: Set<string>) => {
      for (const nm of names) if (r.has(nm)) return true
      return false
    }
    if (stmtRefs.slice(0, minIdx).some(hasAny)) continue
    const idxSet = new Set(sorted.map((c) => c.idx))
    let safe = true
    for (let m = minIdx + 1; m < maxIdx; m++) {
      if (!idxSet.has(m) && (!isSafeIntervening(nodes[m]) || hasAny(stmtRefs[m]))) {
        safe = false
        break
      }
    }
    if (!safe) continue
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
    if (!c) continue
    const ci = cands.length
    cands.push(c)
    for (const nm of c.names) nameToCand.set(nm, ci)
  }
  if (!cands.length) return { siblingGroups, siblingNames }
  const adj: number[][] = cands.map((c) => {
    const out = new Set<number>()
    for (const r of c.bodyRefs) {
      const target = nameToCand.get(r)
      if (target !== undefined) out.add(target)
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
    )
      continue
    for (let m = minIdx; m <= maxIdx; m++) usedRange.add(m)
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
    for (const it of p.items) siblingNames.add(it.id.name)
  }
  return { siblingGroups, siblingNames }
}
function makeMethod(
  keyName: string,
  fn: OxcFunction,
  kind: 'constructor' | 'method',
): MethodDefinition {
  const key = { type: 'Identifier' as const, name: keyName, start: fn.start, end: fn.end }
  const value = {
    type: 'FunctionExpression' as const,
    id: null,
    generator: fn.generator,
    async: fn.async,
    params: fn.params,
    body: fn.body,
    start: fn.start,
    end: fn.end,
  } as OxcFunction
  return {
    type: 'MethodDefinition',
    key,
    value,
    kind,
    computed: false,
    static: false,
    start: fn.start,
    end: fn.end,
  } as MethodDefinition
}

function makeClassDecl(
  name: string,
  ctorFn: OxcFunction,
  methods: { key: string; fn: OxcFunction }[],
): Class {
  const body: MethodDefinition[] = [makeMethod('constructor', ctorFn, 'constructor')]
  for (const m of methods) body.push(makeMethod(m.key, m.fn, 'method'))
  return {
    type: 'ClassDeclaration',
    decorators: [],
    id: { type: 'Identifier', name, start: ctorFn.start, end: ctorFn.end },
    superClass: null,
    body: { type: 'ClassBody', body, start: ctorFn.start, end: ctorFn.end },
    start: ctorFn.start,
    end: ctorFn.end,
  } as Class
}

function isProtoAliasInit(init: Expression | null | undefined, ctorName: string): boolean {
  const p = unwrapParens(init)
  return (
    !!p &&
    p.type === 'MemberExpression' &&
    !p.computed &&
    p.object.type === 'Identifier' &&
    p.object.name === ctorName &&
    p.property.type === 'Identifier' &&
    p.property.name === 'prototype'
  )
}

function matchProtoMethodAssign(
  expr: Expression,
  protoName: string,
): { key: string; fn: OxcFunction } | null {
  const e = unwrapParens(expr)
  if (e?.type !== 'AssignmentExpression' || e.operator !== '=') return null
  if (e.left.type !== 'MemberExpression' || e.left.computed) return null
  if (e.left.object.type !== 'Identifier' || e.left.object.name !== protoName) return null
  if (e.left.property.type !== 'Identifier') return null
  const rhs = unwrapParens(e.right)
  if (rhs?.type !== 'FunctionExpression' || rhs.async || rhs.generator) return null
  return { key: e.left.property.name, fn: rhs }
}

function tryConvertProtoIife(outerName: string, init: Expression | null): Class | null {
  const call = unwrapParens(init)
  if (call?.type !== 'CallExpression' || call.arguments.length !== 0) return null
  const callee = unwrapParens(call.callee)
  if (callee?.type !== 'FunctionExpression' || callee.async || callee.generator) return null
  if (callee.params.length !== 0 || !callee.body) return null
  const stmts = callee.body.body
  if (stmts.length < 3) return null
  const ctor = stmts[0]
  if (ctor.type !== 'FunctionDeclaration' || !ctor.id || !ctor.body) return null
  const ctorName = ctor.id.name
  const protoDecl = stmts[1]
  if (protoDecl.type !== 'VariableDeclaration' || protoDecl.declarations.length !== 1) return null
  const pd = protoDecl.declarations[0]
  if (pd.id.type !== 'Identifier' || !isProtoAliasInit(pd.init, ctorName)) return null
  const protoName = pd.id.name
  const methods: { key: string; fn: OxcFunction }[] = []
  const collect = (expr: Expression): boolean => {
    const m = matchProtoMethodAssign(expr, protoName)
    if (!m) return false
    methods.push(m)
    return true
  }
  for (let i = 2; i < stmts.length - 1; i++) {
    const s = stmts[i]
    if (s.type !== 'ExpressionStatement') return null
    const ex = unwrapParens(s.expression)
    if (!ex) return null
    if (ex.type === 'SequenceExpression') {
      if (!ex.expressions.every(collect)) return null
    } else if (!collect(ex)) return null
  }
  const ret = stmts[stmts.length - 1]
  if (ret.type !== 'ReturnStatement' || !ret.argument) return null
  const retExpr = unwrapParens(ret.argument)
  if (!retExpr) return null
  if (retExpr.type === 'Identifier' && retExpr.name === ctorName) {
    return methods.length ? makeClassDecl(outerName, ctor, methods) : null
  }
  if (retExpr.type === 'SequenceExpression' && retExpr.expressions.length >= 2) {
    const last = unwrapParens(retExpr.expressions[retExpr.expressions.length - 1])
    if (last?.type !== 'Identifier' || last.name !== ctorName) return null
    for (let i = 0; i < retExpr.expressions.length - 1; i++) {
      if (!collect(retExpr.expressions[i])) return null
    }
    return methods.length ? makeClassDecl(outerName, ctor, methods) : null
  }
  return null
}

function hasOuterCapture(cls: Class, outerNames: Set<string>, walkRefs: WalkRefsFn): boolean {
  const selfName = cls.id?.name ?? ''
  for (const m of cls.body.body) {
    if (m.type !== 'MethodDefinition' || !m.value.body) continue
    const refs = new Set<string>()
    walkRefs(m.value.body, refs, new Set())
    const locals = new Set<string>()
    walkRefs(m.value.params, locals, new Set())
    const collectLocals = (node: unknown) => {
      if (!node || typeof node !== 'object') return
      if (Array.isArray(node)) return node.forEach(collectLocals)
      const n = node as Record<string, unknown>
      if (
        (n.type === 'VariableDeclarator' || n.type === 'FunctionDeclaration') &&
        (n.id as Node | null)?.type === 'Identifier'
      ) {
        locals.add((n.id as Extract<Node, { type: 'Identifier' }>).name)
      }
      for (const v of Object.values(n)) if (v && typeof v === 'object') collectLocals(v)
    }
    collectLocals(m.value.body)
    for (const r of refs) {
      if (r !== selfName && !locals.has(r) && outerNames.has(r)) return true
    }
  }
  return false
}

function matchDirectProtoCtor(
  nodes: readonly Node[],
  i: number,
  name?: string,
): {
  ctorName: string
  protoName: string
  fn: OxcFunction
  endIdx: number
  methods: { key: string; fn: OxcFunction }[]
} | null {
  if (i + 2 >= nodes.length) return null
  const s0 = nodes[i] as Stmt
  const s1 = nodes[i + 1] as Stmt
  if (s0.type !== 'VariableDeclaration' || s0.kind !== 'var' || s0.declarations.length !== 1)
    return null
  if (s1.type !== 'VariableDeclaration' || s1.kind !== 'var' || s1.declarations.length !== 1)
    return null
  const d0 = s0.declarations[0]
  const d1 = s1.declarations[0]
  const fn = unwrapParens(d0.init)
  if (d0.id.type !== 'Identifier' || fn?.type !== 'FunctionExpression' || fn.async || fn.generator)
    return null
  if (name && d0.id.name !== name) return null
  if (d1.id.type !== 'Identifier' || !isProtoAliasInit(d1.init, d0.id.name)) return null
  const methods: { key: string; fn: OxcFunction }[] = []
  let j = i + 2
  while (j < nodes.length) {
    const sj = nodes[j] as Stmt
    if (sj.type !== 'ExpressionStatement') break
    const m = matchProtoMethodAssign(sj.expression, d1.id.name)
    if (!m) break
    methods.push(m)
    j++
  }
  return methods.length
    ? { ctorName: d0.id.name, protoName: d1.id.name, fn, endIdx: j, methods }
    : null
}

function rewriteDirectProtoCtors(
  nodes: Stmt[],
  allAssigned: Set<string>,
  stmtRefs: Set<string>[],
  declCount: Map<string, number>,
  walkRefs: WalkRefsFn,
): void {
  const outerNames = new Set(declCount.keys())
  let i = 0
  while (i + 2 < nodes.length) {
    const hit = matchDirectProtoCtor(nodes, i)
    if (
      !hit ||
      allAssigned.has(hit.ctorName) ||
      declCount.get(hit.ctorName) !== 1 ||
      allAssigned.has(hit.protoName) ||
      declCount.get(hit.protoName) !== 1
    ) {
      i++
      continue
    }
    let protoUsedAfter = false
    for (let k = hit.endIdx; k < nodes.length; k++)
      if (stmtRefs[k].has(hit.protoName)) protoUsedAfter = true
    if (protoUsedAfter) {
      i++
      continue
    }
    const cls = makeClassDecl(hit.ctorName, hit.fn, hit.methods)
    if (hasOuterCapture(cls, outerNames, walkRefs)) {
      i++
      continue
    }
    const r = new Set<string>()
    walkRefs(cls, r, new Set())
    nodes.splice(i, hit.endIdx - i, cls)
    stmtRefs.splice(i, hit.endIdx - i, r)
    i++
  }
}

export function rewriteEs5ProtoIifes(
  nodes: Stmt[],
  allAssigned: Set<string>,
  stmtRefs: Set<string>[],
  walkRefs: WalkRefsFn,
): void {
  const declCount = new Map<string, number>()
  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') continue
    for (const d of n.declarations)
      if (d.id.type === 'Identifier') declCount.set(d.id.name, (declCount.get(d.id.name) ?? 0) + 1)
  }
  const outerNames = new Set(declCount.keys())
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type !== 'VariableDeclaration' || n.kind !== 'var') continue
    const replaced: Stmt[] = []
    let changed = false
    for (const d of n.declarations) {
      if (
        d.id.type === 'Identifier' &&
        !allAssigned.has(d.id.name) &&
        declCount.get(d.id.name) === 1
      ) {
        const cls = tryConvertProtoIife(d.id.name, d.init)
        if (cls && !hasOuterCapture(cls, outerNames, walkRefs)) {
          replaced.push(cls)
          changed = true
          continue
        }
      }
      replaced.push({ ...n, declarations: [d] })
    }
    if (!changed) continue
    const newRefs = replaced.map((st) => {
      const r = new Set<string>()
      walkRefs(st, r, new Set())
      return r
    })
    nodes.splice(i, 1, ...replaced)
    stmtRefs.splice(i, 1, ...newRefs)
    i += replaced.length - 1
  }
  rewriteDirectProtoCtors(nodes, allAssigned, stmtRefs, declCount, walkRefs)
}

export function isEs5ProtoVar(
  nodes: readonly Node[],
  name: string,
  walkRefs?: WalkRefsFn,
): boolean {
  const outerNames = new Set<string>()
  for (const n of nodes) {
    const st = n as Stmt
    if (st.type !== 'VariableDeclaration') continue
    for (const d of st.declarations) if (d.id.type === 'Identifier') outerNames.add(d.id.name)
  }
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i] as Stmt
    if (n.type !== 'VariableDeclaration' || n.kind !== 'var') continue
    for (const d of n.declarations) {
      if (d.id.type === 'Identifier' && d.id.name === name) {
        const cls = tryConvertProtoIife(name, d.init)
        if (cls && (!walkRefs || !hasOuterCapture(cls, outerNames, walkRefs))) return true
      }
    }
    const hit = matchDirectProtoCtor(nodes, i, name)
    if (hit) {
      const cls = makeClassDecl(name, hit.fn, hit.methods)
      if (!walkRefs || !hasOuterCapture(cls, outerNames, walkRefs)) return true
    }
  }
  return false
}
