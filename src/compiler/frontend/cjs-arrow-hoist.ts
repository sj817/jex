import {
  type ArrowFunctionExpression,
  type Node,
  type Program,
  type VariableDeclaration,
  visitorKeys,
} from 'oxc-parser'
import {
  collectMutatedTopVars,
  type Edit,
  isNode,
  isShadowed,
  propKey,
  scopeOf,
  unwrap,
} from './cjs-helpers.ts'

function hasFreeArrowMeta(fn: ArrowFunctionExpression): boolean {
  if (!fn.body) {
    return false
  }
  let found = false

  const visit = (n: Node, allowFnScope: boolean): void => {
    if (found || n.type.startsWith('TS')) {
      return
    }
    if (
      n.type === 'ThisExpression' ||
      (n.type === 'Super' && !allowFnScope) ||
      (n.type === 'Identifier' && n.name === 'arguments' && !allowFnScope) ||
      (n.type === 'MetaProperty' &&
        n.meta.name === 'new' &&
        n.property.name === 'target' &&
        !allowFnScope)
    ) {
      if (!allowFnScope) {
        found = true
      }
      return
    }
    if (
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ArrowFunctionExpression'
    ) {
      const nextAllow = n.type === 'ArrowFunctionExpression' ? allowFnScope : true
      for (const p of n.params) {
        visit(p, nextAllow)
      }
      if (n.body) {
        visit(n.body, nextAllow)
      }
      return
    }
    const rec = n as unknown as Record<string, unknown>
    for (const k of visitorKeys[n.type] ?? []) {
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x, allowFnScope)
        }
      }
    }
  }

  for (const p of fn.params) {
    visit(p, false)
  }
  visit(fn.body, false)
  return found
}

function collectArrowDisqualifiers(
  ast: Program,
  candidates: ReadonlyMap<string, number>,
): Set<string> {
  const bad = new Set<string>()

  const visit = (n: Node, sc: Set<string>[]): void => {
    if (n.type.startsWith('TS')) {
      return
    }
    if (
      n.type === 'NewExpression' &&
      n.callee.type === 'Identifier' &&
      candidates.has(n.callee.name) &&
      !isShadowed(sc, n.callee.name)
    ) {
      bad.add(n.callee.name)
    }
    if (
      n.type === 'MemberExpression' &&
      !n.optional &&
      n.object.type === 'Identifier' &&
      candidates.has(n.object.name) &&
      !isShadowed(sc, n.object.name) &&
      propKey(n.property, n.computed) === 'prototype'
    ) {
      bad.add(n.object.name)
    }
    if (n.type === 'Identifier' && candidates.has(n.name) && !isShadowed(sc, n.name)) {
      const declStart = candidates.get(n.name)
      if (declStart !== undefined && n.start < declStart) {
        bad.add(n.name)
      }
    }

    const add = scopeOf(n)
    if (add) {
      sc.push(add)
    }
    const rec = n as unknown as Record<string, unknown>
    for (const k of visitorKeys[n.type] ?? []) {
      if (k === 'label' || (n.type === 'MemberExpression' && !n.computed && k === 'property')) {
        continue
      }
      if (k === 'id' && n.type !== 'VariableDeclarator') {
        continue
      }
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x, sc)
        }
      }
    }
    if (add) {
      sc.pop()
    }
  }

  for (const stmt of ast.body) {
    visit(stmt, [new Set()])
  }

  return bad
}

function pushHoistEdits(
  stmt: VariableDeclaration,
  name: string,
  init: ArrowFunctionExpression,
  source: string,
  edits: Edit[],
): boolean {
  if (init.async || !init.body) {
    return false
  }
  const rawHead = source.slice(init.start, init.body.start)
  const arrowIdx = rawHead.lastIndexOf('=>')
  if (arrowIdx < 0) {
    return false
  }
  let paramsText = rawHead.slice(0, arrowIdx).trim()
  if (!paramsText.startsWith('(')) {
    paramsText = `(${paramsText})`
  }
  if (init.expression) {
    edits.push(
      { start: stmt.start, end: init.body.start, text: `function ${name}${paramsText} { return (` },
      { start: init.body.end, end: stmt.end, text: '); }' },
    )
    return true
  }
  edits.push({
    start: stmt.start,
    end: init.body.start,
    text: `function ${name}${paramsText} `,
  })
  return true
}

export function hoistTopArrowFunctions(
  ast: Program,
  source: string,
  edits: Edit[],
  skip: Set<Node>,
): number {
  const mutated = collectMutatedTopVars(ast)
  const candidates = new Map<string, number>()
  const targets: { stmt: VariableDeclaration; name: string; init: ArrowFunctionExpression }[] = []

  for (const stmt of ast.body) {
    if (
      stmt.type !== 'VariableDeclaration' ||
      stmt.kind !== 'const' ||
      stmt.declarations.length !== 1 ||
      skip.has(stmt)
    ) {
      continue
    }
    const decl = stmt.declarations[0]
    if (decl.id.type !== 'Identifier' || !decl.init) {
      continue
    }
    const name = decl.id.name
    if (mutated.has(name)) {
      continue
    }
    const init = unwrap(decl.init)
    if (init.type !== 'ArrowFunctionExpression' || init.async) {
      continue
    }
    if (hasFreeArrowMeta(init)) {
      continue
    }
    candidates.set(name, stmt.start)
    targets.push({ stmt, name, init })
  }

  if (targets.length === 0) {
    return 0
  }

  const bad = collectArrowDisqualifiers(ast, candidates)
  let hoisted = 0

  for (const { stmt, name, init } of targets) {
    if (bad.has(name)) {
      continue
    }
    if (!pushHoistEdits(stmt, name, init, source, edits)) {
      continue
    }
    hoisted++
  }

  return hoisted
}
