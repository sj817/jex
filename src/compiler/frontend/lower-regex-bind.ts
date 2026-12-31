import type { Node } from 'oxc-parser'
import type { ScopeEnv } from './scope.ts'

export type RegexLit = { pattern: string; flags: string }

type RawRec = Record<string, unknown>

type AstRec = RawRec & { type: string }

const isRec = (v: unknown): v is RawRec => typeof v === 'object' && v !== null && !Array.isArray(v)
const isAstRec = (v: unknown): v is AstRec => isRec(v) && typeof v.type === 'string'

function asStaticRegexLit(raw: unknown): RegexLit | null {
  let n = raw

  while (isAstRec(n) && n.type === 'ParenthesizedExpression') {
    n = n.expression
  }

  if (!isAstRec(n) || n.type !== 'Literal') {
    return null
  }

  const rx = n.regex

  if (!isRec(rx) || typeof rx.pattern !== 'string' || typeof rx.flags !== 'string') {
    return null
  }

  if (!rx.pattern.isWellFormed() || rx.flags.includes('g') || rx.flags.includes('y')) {
    return null
  }

  return { pattern: rx.pattern, flags: rx.flags }
}

const SCOPE_TYPES = new Set([
  'BlockStatement',
  'ForStatement',
  'ForInStatement',
  'ForOfStatement',
  'SwitchStatement',
  'CatchClause',
  'FunctionDeclaration',
  'FunctionExpression',
  'ArrowFunctionExpression',
])

const isFuncType = (t: unknown): boolean =>
  t === 'FunctionDeclaration' || t === 'FunctionExpression' || t === 'ArrowFunctionExpression'

function collectPatNames(n: unknown, out: Set<string>): void {
  if (!isAstRec(n)) {
    return
  }

  if (n.type === 'Identifier' && typeof n.name === 'string') {
    out.add(n.name)
    return
  }

  if (n.type === 'AssignmentPattern') {
    collectPatNames(n.left, out)
    return
  }

  if (n.type === 'RestElement') {
    collectPatNames(n.argument, out)
    return
  }

  if (n.type === 'ArrayPattern' && Array.isArray(n.elements)) {
    for (const el of n.elements) {
      collectPatNames(el, out)
    }
  } else if (n.type === 'ObjectPattern' && Array.isArray(n.properties)) {
    for (const prop of n.properties) {
      if (isAstRec(prop)) {
        collectPatNames(prop.type === 'RestElement' ? prop.argument : prop.value, out)
      }
    }
  }
}

function collectShadowed(node: AstRec, out: Set<string>): void {
  const t = node.type

  if (t === 'CatchClause') {
    collectPatNames(node.param, out)
  }

  if (isFuncType(t) && Array.isArray(node.params)) {
    for (const param of node.params) {
      collectPatNames(param, out)
    }
  }

  const body = t === 'SwitchStatement' ? node.cases : node.body
  const list = Array.isArray(body)
    ? body
    : isAstRec(body) && Array.isArray(body.body)
      ? body.body
      : []

  for (const item of list) {
    if (!isAstRec(item)) {
      continue
    }
    if (item.type === 'VariableDeclaration' && Array.isArray(item.declarations)) {
      for (const d of item.declarations) {
        if (isAstRec(d)) {
          collectPatNames(d.id, out)
        }
      }
    } else if (
      (item.type === 'FunctionDeclaration' || item.type === 'ClassDeclaration') &&
      isAstRec(item.id) &&
      typeof item.id.name === 'string'
    ) {
      out.add(item.id.name)
    }
  }
}

function isSafeRegexRefUse(
  node: AstRec,
  parent: AstRec | null,
  grand: AstRec | null,
  initEnd: number,
): boolean {
  return Boolean(
    parent &&
      parent.type === 'MemberExpression' &&
      parent.object === node &&
      !parent.computed &&
      !parent.optional &&
      isAstRec(parent.property) &&
      parent.property.type === 'Identifier' &&
      (parent.property.name === 'test' || parent.property.name === 'exec') &&
      grand &&
      grand.type === 'CallExpression' &&
      grand.callee === parent &&
      typeof node.start === 'number' &&
      node.start > initEnd,
  )
}

function isNonExecStmt(s: unknown): boolean {
  if (!isAstRec(s)) {
    return true
  }
  const t = s.type
  if (t === 'ImportDeclaration' || t === 'FunctionDeclaration' || t.startsWith('TS')) {
    return true
  }
  return (
    t === 'VariableDeclaration' &&
    s.kind === 'const' &&
    Array.isArray(s.declarations) &&
    s.declarations.every(
      (d) => isAstRec(d) && (!d.init || (isAstRec(d.init) && d.init.type === 'Literal')),
    )
  )
}

function checkSafeRegexRefs(
  node: unknown,
  target: string,
  initEnd: number,
  safe: Node[],
  parent: AstRec | null,
  grand: AstRec | null,
  isRoot: boolean,
  hasPriorExec = false,
  inHoistedFn = false,
): boolean {
  if (Array.isArray(node)) {
    return node.every((ch) =>
      checkSafeRegexRefs(
        ch,
        target,
        initEnd,
        safe,
        parent,
        grand,
        false,
        hasPriorExec,
        inHoistedFn ||
          (isRoot && hasPriorExec && isAstRec(ch) && ch.type === 'FunctionDeclaration'),
      ),
    )
  }

  if (!isAstRec(node)) {
    return true
  }

  const t = node.type

  if (t === 'Literal' || t === 'MetaProperty' || (typeof t === 'string' && t.startsWith('TS'))) {
    return true
  }

  if (!isRoot && SCOPE_TYPES.has(t as string)) {
    const shadowed = new Set<string>()
    collectShadowed(node, shadowed)
    if (shadowed.has(target)) {
      return true
    }
  }

  if (t === 'Identifier') {
    if (node.name !== target) {
      return true
    }
    if (inHoistedFn || !isSafeRegexRefUse(node, parent, grand, initEnd)) {
      return false
    }
    safe.push(node as unknown as Node)
    return true
  }

  for (const [k, v] of Object.entries(node)) {
    if (k === 'type' || k === 'start' || k === 'end' || k === 'loc' || k === 'span') {
      continue
    }
    if (
      k === 'id' &&
      (t === 'VariableDeclarator' ||
        isFuncType(t) ||
        t === 'ClassDeclaration' ||
        t === 'ClassExpression')
    ) {
      continue
    }
    if (
      k === 'label' &&
      (t === 'LabeledStatement' || t === 'BreakStatement' || t === 'ContinueStatement')
    ) {
      continue
    }
    if (k === 'property' && t === 'MemberExpression' && !node.computed) {
      continue
    }
    if (
      k === 'key' &&
      (t === 'Property' || t === 'MethodDefinition' || t === 'PropertyDefinition') &&
      !node.computed &&
      !node.shorthand
    ) {
      continue
    }
    if (
      !checkSafeRegexRefs(v, target, initEnd, safe, node, parent, false, hasPriorExec, inHoistedFn)
    ) {
      return false
    }
  }

  return true
}

function indexConstRegexStmts(
  stmts: readonly unknown[],
  out: Map<Node, RegexLit>,
  isModule: boolean,
): void {
  let hasPriorExec = false
  for (const raw of stmts) {
    const stmtExec = !isNonExecStmt(raw)
    if (!isAstRec(raw)) {
      continue
    }
    if (
      isModule &&
      (raw.type === 'ExportNamedDeclaration' || raw.type === 'ExportDefaultDeclaration')
    ) {
      continue
    }
    if (
      raw.type === 'VariableDeclaration' &&
      raw.kind === 'const' &&
      Array.isArray(raw.declarations)
    ) {
      for (const d of raw.declarations) {
        if (
          !isAstRec(d) ||
          !isAstRec(d.id) ||
          d.id.type !== 'Identifier' ||
          typeof d.id.name !== 'string'
        ) {
          continue
        }
        const lit = asStaticRegexLit(d.init)
        if (!lit || !isAstRec(d.init) || typeof d.init.end !== 'number') {
          continue
        }
        const safe: Node[] = []
        if (
          checkSafeRegexRefs(stmts, d.id.name, d.init.end, safe, null, null, true, hasPriorExec)
        ) {
          for (const ref of safe) {
            out.set(ref, lit)
          }
        }
      }
      if (stmtExec) {
        hasPriorExec = true
      }
      continue
    }
    if (stmtExec) {
      hasPriorExec = true
    }
    walkConstRegexScopes(raw, out)
  }
}

function walkConstRegexScopes(node: unknown, out: Map<Node, RegexLit>): void {
  if (Array.isArray(node)) {
    for (const item of node) {
      walkConstRegexScopes(item, out)
    }
    return
  }

  if (
    !isAstRec(node) ||
    node.type === 'Literal' ||
    (typeof node.type === 'string' && node.type.startsWith('TS'))
  ) {
    return
  }

  if (node.type === 'BlockStatement' && Array.isArray(node.body)) {
    indexConstRegexStmts(node.body, out, false)
    return
  }

  for (const [k, v] of Object.entries(node)) {
    if (k === 'type' || k === 'start' || k === 'end' || k === 'loc' || k === 'span') {
      continue
    }
    walkConstRegexScopes(v, out)
  }
}

const constRegexCache = new WeakMap<object, Map<Node, RegexLit>>()

export function resolveConstRegexBinding(env: ScopeEnv, raw: Node): RegexLit | null {
  while (raw.type === 'ParenthesizedExpression') {
    raw = raw.expression
  }

  if (raw.type !== 'Identifier') {
    return null
  }

  const ref = env.lookup(raw.name)

  if (ref) {
    if (ref.pending || !ref.constant) {
      return null
    }
  } else {
    const b = env.unit.names.get(raw.name)
    if (b?.kind !== 'value' || b.mutable || !env.unit.own.has(raw.name)) {
      return null
    }
  }

  let map = constRegexCache.get(env.unit)

  if (!map) {
    map = new Map()
    indexConstRegexStmts(env.unit.body, map, true)
    constRegexCache.set(env.unit, map)
  }

  return map.get(raw) ?? null
}
