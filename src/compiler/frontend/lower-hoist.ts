import type { Node, Function as OxcFunction } from 'oxc-parser'
import { type IR, needsCell } from '../midend/ir.ts'
import {
  collectDeclNames,
  collectSelfClosures,
  placeFnDecls,
  walkClosureRefs,
  walkRefs,
} from './lower-hoist-plan.ts'
import { rewriteNamespaceSelfRefs } from './lower-ns.ts'
import {
  collectNonAdjacentSiblingGroups,
  isEs5ProtoVar,
  rewriteEs5ProtoIifes,
} from './lower-proto.ts'
import {
  lowerFunctionExpr,
  lowerSiblingClosures,
  type SiblingClosureGroup,
  type SiblingClosureItem,
} from './lower-values.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

export type NestedFnPlan = {
  before: Map<number, OxcFunction[]>
  predeclared: Set<string>
  mutated: Set<string>
  hoistedVars: Set<string>
  selfClosures: Set<string>
  siblingGroups: Map<number, SiblingClosureGroup>
  fnSiblingBuckets: Set<number>
}

export function planNestedFunctions(nodes: Stmt[]): NestedFnPlan | null {
  let stmtRefs: Set<string>[] = []
  const allAssigned = new Set<string>()

  for (const n of nodes) {
    const r = new Set<string>()
    walkRefs(n, r, allAssigned)
    stmtRefs.push(r)
  }

  rewriteEs5ProtoIifes(nodes, allAssigned, stmtRefs, walkRefs)
  const fnDecls: { fn: OxcFunction; idx: number; name: string }[] = []
  const varDeclIdx = new Map<string, { idx: number; kind: string; simple: boolean }>()

  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type === 'TSDeclareFunction') {
      continue
    }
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

  stmtRefs = nodes.map((n) => {
    const r = new Set<string>()
    walkRefs(n, r, new Set())
    return r
  })

  if (fnDecls.length) {
    rewriteNamespaceSelfRefs(nodes, fnDecls, allAssigned, stmtRefs, walkRefs)
  }

  const { siblingGroups, siblingNames } = collectNonAdjacentSiblingGroups(
    nodes,
    stmtRefs,
    allAssigned,
    walkRefs,
  )
  const selfClosures = collectSelfClosures(nodes, allAssigned, siblingNames)
  const hoistedVars = new Set<string>()

  for (let i = 0; i < nodes.length; i++) {
    const crefs = new Set<string>()
    walkClosureRefs(nodes[i], crefs)
    for (const r of crefs) {
      const vd = varDeclIdx.get(r)
      if (!vd?.simple || vd.idx < i) {
        continue
      }
      if (vd.idx === i && selfClosures.has(r)) {
        continue
      }
      if (siblingNames.has(r)) {
        continue
      }
      hoistedVars.add(r)
    }
  }

  if (!fnDecls.length && !hoistedVars.size && !selfClosures.size && !siblingGroups.size) {
    return null
  }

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
  if (!pendingFns) {
    return []
  }

  if (
    plan.fnSiblingBuckets.has(absIdx) &&
    !pendingFns.some((f) => f.id && plan.mutated.has(f.id.name))
  ) {
    const items: SiblingClosureItem[] = pendingFns.map((fn) => {
      if (!fn.id) {
        env.unit.fail(fn, 'expected named function declaration')
      }
      return { id: fn.id, fn, isConst: !plan.mutated.has(fn.id.name) }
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
  if (!id) {
    env.unit.fail(fn, 'expected named function declaration')
  }
  if (plan.mutated.has(id.name)) {
    const preInit = plan.predeclared.has(id.name) ? [] : emitInit(id, ['undefined'], false)
    const val = lowerFunctionExpr(env, { ...fn, id: null }, true)
    return [...preInit, env.storeBinding(id, val)]
  }
  const val = lowerFunctionExpr(env, fn, true)
  if (plan.predeclared.has(id.name)) {
    return [env.storeBinding(id, val)]
  }
  return emitInit(id, val, true)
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
      for (const d of n.declarations) {
        env.reserve(d.id)
      }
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
          if (d.id.type === 'Identifier' && plan.hoistedVars.has(d.id.name)) {
            pre.push(...bind(env, d.id, ['undefined'], 'let'))
          }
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
  if (!p) {
    return
  }
  if (p.type === 'Identifier') {
    if (!seen.has(p.name)) {
      seen.add(p.name)
      out.push(p.name)
    }
  } else if (p.type === 'AssignmentPattern') {
    collectPatternIdents(p.left, out, seen)
  } else if (p.type === 'RestElement') {
    collectPatternIdents(p.argument, out, seen)
  } else if (p.type === 'ArrayPattern') {
    for (const e of p.elements) {
      collectPatternIdents(e, out, seen)
    }
  } else if (p.type === 'ObjectPattern') {
    for (const prop of p.properties) {
      collectPatternIdents(prop.type === 'RestElement' ? prop.argument : prop.value, out, seen)
    }
  }
}

export function collectVarDeclNames(nodes: readonly Node[]): string[] {
  const out: string[] = []
  const seen = new Set<string>()
  const visit = (node: unknown) => {
    if (!node || typeof node !== 'object') {
      return
    }

    if (Array.isArray(node)) {
      for (const item of node) {
        visit(item)
      }
      return
    }

    const n = node as Node

    if (
      n.type === 'TSDeclareFunction' ||
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ArrowFunctionExpression' ||
      n.type === 'ClassBody'
    ) {
      return
    }

    if (n.type === 'ForOfStatement') {
      visit(n.left)
      visit(n.body)
      return
    }

    if (n.type === 'VariableDeclaration' && n.kind === 'var') {
      for (const d of n.declarations) {
        collectPatternIdents(d.id, out, seen)
      }
      return
    }

    for (const val of Object.values(n)) {
      if (val && typeof val === 'object') {
        visit(val)
      }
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
    if (paramNames.has(name) || env.current().has(name) || isEs5ProtoVar(nodes, name, walkRefs)) {
      continue
    }
    env.varDecls.add(name)
    const fakeId = { type: 'Identifier', name, start: 0, end: 0 } as Extract<
      Node,
      { type: 'Identifier' }
    >
    const ref = env.declare(fakeId, false)
    const decl: IR = ['init', ref.slot, ['undefined']]
    env.fixups.push(() => {
      if (needsCell(ref, env.state.noArc)) {
        decl[2] = ['array', ['undefined']]
      }
    })
    out.push(decl)
  }

  return out
}
