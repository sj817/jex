import type { Node, Function as OxcFunction, VariableDeclaration } from 'oxc-parser'
import type { IR } from './ir.ts'
import { lowerFunctionExpr } from './lower-values.ts'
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
    assigned.add(n.left.name)
    walkRefs(n.right, refs, assigned)
    return
  }
  if (n.type === 'UpdateExpression' && n.argument.type === 'Identifier') {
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
  if (n.type === 'FunctionDeclaration') return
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

export function planNestedFunctions(nodes: Stmt[]): NestedFnPlan | null {
  const fnDecls: { fn: OxcFunction; idx: number; name: string }[] = []
  const varDeclIdx = new Map<string, { idx: number; kind: string; simple: boolean }>()
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type === 'FunctionDeclaration' && n.id) {
      fnDecls.push({ fn: n, idx: i, name: n.id.name })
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
  const hoistedVars = new Set<string>()
  for (let i = 0; i < nodes.length; i++) {
    const crefs = new Set<string>()
    walkClosureRefs(nodes[i], crefs)
    for (const r of crefs) {
      const vd = varDeclIdx.get(r)
      if (vd?.simple && vd.idx >= i) hoistedVars.add(r)
    }
  }
  if (!fnDecls.length && !hoistedVars.size) return null

  const fnNames = new Set(fnDecls.map((f) => f.name))
  const stmtRefs: Set<string>[] = []
  const allAssigned = new Set<string>()
  for (const n of nodes) {
    const r = new Set<string>()
    walkRefs(n, r, allAssigned)
    stmtRefs.push(r)
  }
  const fnRefs = new Map<string, Set<string>>()
  for (const f of fnDecls) fnRefs.set(f.name, stmtRefs[f.idx])

  const before = new Map<number, OxcFunction[]>()
  const predeclared = new Set<string>()
  const mutated = new Set<string>()
  const placedIdx = new Map<string, number>()

  for (const f of fnDecls) {
    if (allAssigned.has(f.name)) mutated.add(f.name)
    let firstUse = f.idx
    for (let i = 0; i < f.idx; i++) {
      if (stmtRefs[i].has(f.name)) {
        firstUse = i
        break
      }
    }
    let depIdx = -1
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd && vd.idx < firstUse) depIdx = Math.max(depIdx, vd.idx)
    }
    const target = firstUse < f.idx ? Math.max(depIdx + 1, 0) : f.idx
    placedIdx.set(f.name, target)
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd?.simple && vd.idx >= target) hoistedVars.add(r)
    }
    const bucket = before.get(target) ?? []
    bucket.push(f.fn)
    before.set(target, bucket)
  }

  for (const [idx, bucket] of before) {
    const ordered = orderByDeps(bucket, fnRefs)
    before.set(idx, ordered)
    const seen = new Set<string>()
    for (const fn of ordered) {
      const name = fn.id?.name ?? ''
      const refs = fnRefs.get(name)
      if (refs) {
        for (const r of refs) {
          if (r === name || !fnNames.has(r)) continue
          const rIdx = placedIdx.get(r) ?? 0
          if (rIdx > idx || (rIdx === idx && !seen.has(r))) predeclared.add(r)
        }
      }
      seen.add(name)
    }
  }
  return { before, predeclared, mutated, hoistedVars }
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
  if (plan && env.moduleScope()) plan.hoistedVars.clear()
  const pre: IR[] = []
  for (const n of nodes) {
    if (n.type === 'VariableDeclaration' && n.kind !== 'var') {
      for (const d of n.declarations) env.reserve(d.id)
    } else if (n.type === 'FunctionDeclaration' && n.id) {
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
      } else if (n.type === 'FunctionDeclaration' && n.id && plan.predeclared.has(n.id.name)) {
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
