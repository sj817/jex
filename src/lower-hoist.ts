import type {
  ArrowFunctionExpression,
  Node,
  Function as OxcFunction,
  VariableDeclaration,
} from 'oxc-parser'
import type { IR } from './ir.ts'
import { rewriteNamespaceSelfRefs } from './lower-ns.ts'
import {
  lowerFunctionExpr,
  lowerSiblingClosures,
  type SiblingClosureGroup,
  type SiblingClosureItem,
} from './lower-values.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

function walkRefs(node: unknown, refs: Set<string>, assigned: Set<string>) {
  if (!node || typeof node !== 'object') return
  if (Array.isArray(node)) {
    for (const item of node) walkRefs(item, refs, assigned)
    return
  }
  const n = node as Node
  if (n.type === 'Identifier') {
    refs.add(n.name)
    return
  }
  if (n.type === 'MemberExpression') {
    walkRefs(n.object, refs, assigned)
    if (n.computed) walkRefs(n.property, refs, assigned)
    return
  }
  if (n.type === 'Property') {
    if (n.computed) walkRefs(n.key, refs, assigned)
    walkRefs(n.value, refs, assigned)
    return
  }
  if (n.type === 'AssignmentExpression' && n.left.type === 'Identifier') {
    refs.add(n.left.name)
    assigned.add(n.left.name)
    walkRefs(n.right, refs, assigned)
    return
  }
  if (n.type === 'UpdateExpression' && n.argument.type === 'Identifier') {
    refs.add(n.argument.name)
    assigned.add(n.argument.name)
    return
  }
  for (const val of Object.values(n)) {
    if (val && typeof val === 'object') walkRefs(val, refs, assigned)
  }
}

function walkClosureRefs(node: unknown, refs: Set<string>, insideFn = false) {
  if (!node || typeof node !== 'object') return
  if (Array.isArray(node)) {
    for (const item of node) walkClosureRefs(item, refs, insideFn)
    return
  }
  const n = node as Node
  if (n.type === 'TSDeclareFunction' || n.type === 'FunctionDeclaration') return
  if (n.type === 'ArrowFunctionExpression' || n.type === 'FunctionExpression') {
    const dummy = new Set<string>()
    walkRefs(n.body, refs, dummy)
    return
  }
  for (const val of Object.values(n)) {
    if (val && typeof val === 'object') walkClosureRefs(val, refs, insideFn)
  }
}

export type NestedFnPlan = {
  before: Map<number, OxcFunction[]>
  predeclared: Set<string>
  mutated: Set<string>
  hoistedVars: Set<string>
  selfClosures: Set<string>
  siblingGroups: Map<number, SiblingClosureGroup>
  fnSiblingBuckets: Set<number>
}

function isAnonFnExpr(n: Node | null | undefined): n is ArrowFunctionExpression | OxcFunction {
  return !!n && (n.type === 'ArrowFunctionExpression' || (n.type === 'FunctionExpression' && !n.id))
}

function collectSiblingGroups(
  nodes: Stmt[],
  stmtRefs: Set<string>[],
  allAssigned: Set<string>,
): { siblingGroups: Map<number, SiblingClosureGroup>; siblingNames: Set<string> } {
  const siblingGroups = new Map<number, SiblingClosureGroup>()
  const siblingNames = new Set<string>()
  const extract = (n: Stmt): { isArrow: boolean; items: SiblingClosureItem[] } | null => {
    if (n.type !== 'VariableDeclaration' || (n.kind !== 'let' && n.kind !== 'const')) return null
    const items: SiblingClosureItem[] = []
    let mode: boolean | null = null
    for (const d of n.declarations) {
      if (d.id.type !== 'Identifier' || allAssigned.has(d.id.name) || !isAnonFnExpr(d.init))
        return null
      if (d.init.async || d.init.generator) return null
      const isArrow = d.init.type === 'ArrowFunctionExpression'
      if (mode === null) mode = isArrow
      else if (mode !== isArrow) return null
      items.push({ id: d.id, fn: d.init, isConst: n.kind === 'const' })
    }
    return mode === null ? null : { isArrow: mode, items }
  }
  let i = 0
  while (i < nodes.length) {
    const first = extract(nodes[i])
    if (!first) {
      i++
      continue
    }
    const items: SiblingClosureItem[] = [...first.items]
    let j = i + 1
    while (j < nodes.length) {
      const next = extract(nodes[j])
      if (!next || next.isArrow !== first.isArrow) break
      items.push(...next.items)
      j++
    }
    if (items.length >= 2) {
      const names = new Set(items.map((x) => x.id.name))
      let usedBefore = false
      for (let b = 0; b < i; b++) {
        for (const nm of names) if (stmtRefs[b].has(nm)) usedBefore = true
      }
      let hasForward = false
      if (!usedBefore) {
        const seen = new Set<string>()
        for (const item of items) {
          seen.add(item.id.name)
          const r = new Set<string>()
          walkRefs(item.fn.body, r, new Set())
          for (const ref of r) if (names.has(ref) && !seen.has(ref)) hasForward = true
        }
      }
      if (hasForward) {
        siblingGroups.set(i, { count: j - i, isArrow: first.isArrow, items })
        for (const nm of names) siblingNames.add(nm)
      }
    }
    i = j
  }
  return { siblingGroups, siblingNames }
}

function collectSelfClosures(
  nodes: Stmt[],
  allAssigned: Set<string>,
  siblingNames: Set<string>,
): Set<string> {
  const varInits = new Map<string, number>()
  for (const n of nodes) {
    if (n.type === 'VariableDeclaration' && n.kind === 'var') {
      for (const d of n.declarations) {
        if (d.id.type === 'Identifier' && d.init)
          varInits.set(d.id.name, (varInits.get(d.id.name) ?? 0) + 1)
      }
    }
  }
  const selfClosures = new Set<string>()
  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') continue
    if (n.kind !== 'const' && n.kind !== 'let' && n.kind !== 'var') continue
    for (const d of n.declarations) {
      if (
        d.id.type !== 'Identifier' ||
        !d.init ||
        (d.init.type !== 'ArrowFunctionExpression' && d.init.type !== 'FunctionExpression')
      )
        continue
      const name = d.id.name
      if (siblingNames.has(name) || allAssigned.has(name)) continue
      if (n.kind === 'var' && varInits.get(name) !== 1) continue
      const bodyRefs = new Set<string>()
      walkRefs(d.init.body, bodyRefs, new Set())
      if (bodyRefs.has(name)) selfClosures.add(name)
    }
  }
  return selfClosures
}

function collectDeclNames(d: VariableDeclaration): string[] {
  const names: string[] = []
  const visit = (p: Node | null | undefined) => {
    if (!p) return
    if (p.type === 'Identifier') names.push(p.name)
    else if (p.type === 'AssignmentPattern') visit(p.left)
    else if (p.type === 'RestElement') visit(p.argument)
    else if (p.type === 'ArrayPattern') for (const e of p.elements) visit(e)
    else if (p.type === 'ObjectPattern')
      for (const prop of p.properties)
        visit(prop.type === 'RestElement' ? prop.argument : prop.value)
  }
  for (const item of d.declarations) visit(item.id)
  return names
}

function orderByDeps(fns: OxcFunction[], refsMap: Map<string, Set<string>>): OxcFunction[] {
  const byName = new Map<string, OxcFunction>()
  for (const f of fns) if (f.id) byName.set(f.id.name, f)
  const visited = new Set<string>()
  const out: OxcFunction[] = []
  const visit = (name: string) => {
    if (visited.has(name)) return
    visited.add(name)
    const refs = refsMap.get(name)
    if (refs) {
      for (const r of refs) if (r !== name && byName.has(r)) visit(r)
    }
    const fn = byName.get(name)
    if (fn) out.push(fn)
  }
  for (const f of fns) if (f.id) visit(f.id.name)
  return out
}

function placeFnDecls(
  fnDecls: { fn: OxcFunction; idx: number; name: string }[],
  varDeclIdx: Map<string, { idx: number; kind: string; simple: boolean }>,
  stmtRefs: Set<string>[],
  allAssigned: Set<string>,
  hoistedVars: Set<string>,
) {
  const fnNames = new Set(fnDecls.map((f) => f.name))
  const fnRefs = new Map<string, Set<string>>()
  for (const f of fnDecls) fnRefs.set(f.name, stmtRefs[f.idx])

  const before = new Map<number, OxcFunction[]>()
  const predeclared = new Set<string>()
  const mutated = new Set<string>()
  const placedIdx = new Map<string, number>()
  const extFirstUse = new Map<string, number>()

  for (const f of fnDecls) {
    if (allAssigned.has(f.name)) mutated.add(f.name)
    let firstUse = f.idx
    for (let i = 0; i < f.idx; i++) {
      if (stmtRefs[i].has(f.name)) {
        firstUse = i
        break
      }
    }
    extFirstUse.set(f.name, firstUse)
    let depIdx = -1
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd && vd.idx < firstUse) depIdx = Math.max(depIdx, vd.idx)
    }
    const target = firstUse < f.idx ? Math.max(depIdx + 1, 0) : f.idx
    placedIdx.set(f.name, target)
  }

  // Co-locate mutually referencing FunctionDeclarations at the latest safe target
  // so they can share one acyclic sibling closure environment.
  let changed = true
  while (changed) {
    changed = false
    for (const a of fnDecls) {
      for (const b of fnDecls) {
        if (a.name === b.name) continue
        if (!fnRefs.get(a.name)?.has(b.name) || !fnRefs.get(b.name)?.has(a.name)) continue
        const pa = placedIdx.get(a.name) ?? 0
        const pb = placedIdx.get(b.name) ?? 0
        const hi = Math.max(pa, pb)
        if (pa !== hi && hi <= (extFirstUse.get(a.name) ?? hi)) {
          placedIdx.set(a.name, hi)
          changed = true
        }
        if (pb !== hi && hi <= (extFirstUse.get(b.name) ?? hi)) {
          placedIdx.set(b.name, hi)
          changed = true
        }
      }
    }
  }

  for (const f of fnDecls) {
    const target = placedIdx.get(f.name) ?? f.idx
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd?.simple && vd.idx >= target) hoistedVars.add(r)
    }
    const bucket = before.get(target) ?? []
    bucket.push(f.fn)
    before.set(target, bucket)
  }

  const fnSiblingBuckets = new Set<number>()
  for (const [idx, bucket] of before) {
    const ordered = orderByDeps(bucket, fnRefs)
    before.set(idx, ordered)
    const bucketNames = new Set(ordered.map((f) => f.id?.name ?? ''))
    let hasMutualInBucket = false
    const seen = new Set<string>()
    for (const fn of ordered) {
      const name = fn.id?.name ?? ''
      for (const r of fnRefs.get(name) ?? []) {
        if (r === name || !fnNames.has(r)) continue
        const rIdx = placedIdx.get(r) ?? 0
        if (rIdx === idx && !seen.has(r) && bucketNames.has(r)) hasMutualInBucket = true
        else if (rIdx > idx) predeclared.add(r)
      }
      seen.add(name)
    }
    if (
      hasMutualInBucket &&
      ordered.every(
        (f) =>
          f.id &&
          !f.async &&
          !f.generator &&
          !mutated.has(f.id.name) &&
          !predeclared.has(f.id.name),
      )
    ) {
      fnSiblingBuckets.add(idx)
    } else if (hasMutualInBucket) {
      const seen2 = new Set<string>()
      for (const fn of ordered) {
        const name = fn.id?.name ?? ''
        for (const r of fnRefs.get(name) ?? []) {
          if (r !== name && bucketNames.has(r) && !seen2.has(r)) predeclared.add(r)
        }
        seen2.add(name)
      }
    }
  }
  return { before, predeclared, mutated, fnSiblingBuckets }
}

export function planNestedFunctions(nodes: Stmt[]): NestedFnPlan | null {
  const fnDecls: { fn: OxcFunction; idx: number; name: string }[] = []
  const varDeclIdx = new Map<string, { idx: number; kind: string; simple: boolean }>()
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type === 'TSDeclareFunction') continue
    if (n.type === 'FunctionDeclaration' && n.id && n.body && !n.declare) {
      fnDecls.push({ fn: n, idx: i, name: n.id.name })
    } else if (n.type === 'ClassDeclaration' && n.id) {
      varDeclIdx.set(n.id.name, { idx: i, kind: 'let', simple: true })
    } else if (n.type === 'VariableDeclaration' && (n.kind === 'let' || n.kind === 'const')) {
      for (const item of n.declarations) {
        if (item.id.type === 'Identifier') {
          varDeclIdx.set(item.id.name, { idx: i, kind: n.kind, simple: true })
        } else {
          for (const name of collectDeclNames({ ...n, declarations: [item] })) {
            varDeclIdx.set(name, { idx: i, kind: n.kind, simple: false })
          }
        }
      }
    }
  }
  const stmtRefs: Set<string>[] = []
  const allAssigned = new Set<string>()
  for (const n of nodes) {
    const r = new Set<string>()
    walkRefs(n, r, allAssigned)
    stmtRefs.push(r)
  }
  if (fnDecls.length) rewriteNamespaceSelfRefs(nodes, fnDecls, allAssigned, stmtRefs, walkRefs)
  const { siblingGroups, siblingNames } = collectSiblingGroups(nodes, stmtRefs, allAssigned)
  const selfClosures = collectSelfClosures(nodes, allAssigned, siblingNames)
  const hoistedVars = new Set<string>()
  for (let i = 0; i < nodes.length; i++) {
    const crefs = new Set<string>()
    walkClosureRefs(nodes[i], crefs)
    for (const r of crefs) {
      const vd = varDeclIdx.get(r)
      if (!vd?.simple || vd.idx < i) continue
      if (vd.idx === i && selfClosures.has(r)) continue
      if (siblingNames.has(r)) continue
      hoistedVars.add(r)
    }
  }
  if (!fnDecls.length && !hoistedVars.size && !selfClosures.size && !siblingGroups.size) return null

  const { before, predeclared, mutated, fnSiblingBuckets } = placeFnDecls(
    fnDecls,
    varDeclIdx,
    stmtRefs,
    allAssigned,
    hoistedVars,
  )
  return {
    before,
    predeclared,
    mutated,
    hoistedVars,
    selfClosures,
    siblingGroups,
    fnSiblingBuckets,
  }
}

export function emitNestedFnBucket(
  env: ScopeEnv,
  absIdx: number,
  plan: NestedFnPlan,
  bind: (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[],
): IR[] {
  const pendingFns = plan.before.get(absIdx)
  if (!pendingFns) return []
  if (plan.fnSiblingBuckets.has(absIdx)) {
    const items: SiblingClosureItem[] = pendingFns.map((fn) => {
      if (!fn.id) env.unit.fail(fn, 'expected named function declaration')
      return { id: fn.id, fn, isConst: true }
    })
    return lowerSiblingClosures(env, { count: 0, isArrow: false, items }, bind)
  }
  const out: IR[] = []
  for (const fn of pendingFns) {
    out.push(
      ...emitNestedFnDecl(env, fn, plan, (id, val, isConst) =>
        bind(env, id, val, isConst ? 'const' : 'let'),
      ),
    )
  }
  return out
}

export function emitNestedFnDecl(
  env: ScopeEnv,
  fn: OxcFunction,
  plan: NestedFnPlan,
  emitInit: (id: Extract<Node, { type: 'Identifier' }>, val: IR, isConst: boolean) => IR[],
): IR[] {
  const id = fn.id
  if (!id) env.unit.fail(fn, 'expected named function declaration')
  const val = lowerFunctionExpr(env, fn, true)
  if (plan.predeclared.has(id.name)) return [env.storeBinding(id, val)]
  return emitInit(id, val, !plan.mutated.has(id.name))
}

export function prepareNestedFunctions(
  env: ScopeEnv,
  nodes: Stmt[],
  bind: (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[],
): { plan: NestedFnPlan | null; pre: IR[] } {
  const plan = planNestedFunctions(nodes)
  if (plan && env.moduleScope()) {
    plan.hoistedVars.clear()
    plan.siblingGroups.clear()
    plan.fnSiblingBuckets.clear()
  }
  const pre: IR[] = []
  for (const n of nodes) {
    if (n.type === 'VariableDeclaration' && n.kind !== 'var') {
      for (const d of n.declarations) env.reserve(d.id)
    } else if (n.type === 'TSDeclareFunction') {
    } else if (n.type === 'FunctionDeclaration' && n.id && n.body && !n.declare) {
      env.reserve(n.id)
    } else if (n.type === 'ClassDeclaration' && n.id && !env.moduleScope()) {
      env.reserve(n.id)
    }
  }
  if (plan) {
    for (const n of nodes) {
      if (n.type === 'VariableDeclaration' && (n.kind === 'let' || n.kind === 'const')) {
        for (const d of n.declarations) {
          if (d.id.type === 'Identifier' && plan.hoistedVars.has(d.id.name))
            pre.push(...bind(env, d.id, ['undefined'], 'let'))
        }
      } else if (n.type === 'ClassDeclaration' && n.id && plan.hoistedVars.has(n.id.name)) {
        pre.push(...bind(env, n.id, ['undefined'], 'let'))
      } else if (
        n.type === 'FunctionDeclaration' &&
        n.id &&
        n.body &&
        !n.declare &&
        plan.predeclared.has(n.id.name)
      ) {
        pre.push(...bind(env, n.id, ['undefined'], 'let'))
      }
    }
  }
  return { plan, pre }
}

function collectPatternIdents(p: Node | null | undefined, out: string[], seen: Set<string>) {
  if (!p) return
  if (p.type === 'Identifier') {
    if (!seen.has(p.name)) {
      seen.add(p.name)
      out.push(p.name)
    }
  } else if (p.type === 'AssignmentPattern') collectPatternIdents(p.left, out, seen)
  else if (p.type === 'RestElement') collectPatternIdents(p.argument, out, seen)
  else if (p.type === 'ArrayPattern') {
    for (const e of p.elements) collectPatternIdents(e, out, seen)
  } else if (p.type === 'ObjectPattern') {
    for (const prop of p.properties)
      collectPatternIdents(prop.type === 'RestElement' ? prop.argument : prop.value, out, seen)
  }
}

export function collectVarDeclNames(nodes: readonly Node[]): string[] {
  const out: string[] = []
  const seen = new Set<string>()
  const visit = (node: unknown) => {
    if (!node || typeof node !== 'object') return
    if (Array.isArray(node)) {
      for (const item of node) visit(item)
      return
    }
    const n = node as Node
    if (
      n.type === 'TSDeclareFunction' ||
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ArrowFunctionExpression' ||
      n.type === 'ClassBody'
    )
      return
    if (n.type === 'ForOfStatement') {
      visit(n.body)
      return
    }
    if (n.type === 'VariableDeclaration' && n.kind === 'var') {
      for (const d of n.declarations) collectPatternIdents(d.id, out, seen)
      return
    }
    for (const val of Object.values(n)) {
      if (val && typeof val === 'object') visit(val)
    }
  }
  visit(nodes)
  return out
}

export function hoistFunctionVars(
  env: ScopeEnv,
  nodes: readonly Node[],
  paramNames: ReadonlySet<string>,
): IR[] {
  const names = collectVarDeclNames(nodes)
  const out: IR[] = []
  for (const name of names) {
    if (paramNames.has(name) || env.current().has(name)) continue
    env.varDecls.add(name)
    const fakeId = { type: 'Identifier', name, start: 0, end: 0 } as Extract<
      Node,
      { type: 'Identifier' }
    >
    const ref = env.declare(fakeId, false)
    const decl: IR = ['init', ref.slot, ['undefined']]
    env.fixups.push(() => {
      if (ref.state.captured && !env.state.noArc) decl[2] = ['array', ['undefined']]
    })
    out.push(decl)
  }
  return out
}
