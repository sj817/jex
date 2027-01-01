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
  let list: unknown[] = []
  if (Array.isArray(body)) {
    list = body
  } else if (isAstRec(body) && Array.isArray(body.body)) {
    list = body.body
  }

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

const isNonRefKey = (t: string, k: string, node: AstRec): boolean =>
  k === 'type' ||
  k === 'start' ||
  k === 'end' ||
  k === 'loc' ||
  k === 'span' ||
  (k === 'id' &&
    (t === 'VariableDeclarator' ||
      isFuncType(t) ||
      t === 'ClassDeclaration' ||
      t === 'ClassExpression')) ||
  (k === 'label' &&
    (t === 'LabeledStatement' || t === 'BreakStatement' || t === 'ContinueStatement')) ||
  (k === 'property' && t === 'MemberExpression' && !node.computed) ||
  (k === 'key' &&
    (t === 'Property' || t === 'MethodDefinition' || t === 'PropertyDefinition') &&
    !node.computed &&
    !node.shorthand)

function collectRefNames(node: unknown, out: Set<string>, skipTopFn: boolean): void {
  if (Array.isArray(node)) {
    for (const item of node) {
      collectRefNames(item, out, skipTopFn)
    }
    return
  }
  if (!isAstRec(node)) {
    return
  }
  const t = node.type
  if (
    t === 'Literal' ||
    t === 'MetaProperty' ||
    t.startsWith('TS') ||
    (skipTopFn && t === 'FunctionDeclaration')
  ) {
    return
  }
  if (t === 'Identifier' && typeof node.name === 'string') {
    out.add(node.name)
    return
  }
  for (const [k, v] of Object.entries(node)) {
    if (!isNonRefKey(t, k, node)) {
      collectRefNames(v, out, false)
    }
  }
}

const fnDeclName = (n: unknown): string | null =>
  isAstRec(n) &&
  n.type === 'FunctionDeclaration' &&
  isAstRec(n.id) &&
  n.id.type === 'Identifier' &&
  typeof n.id.name === 'string'
    ? n.id.name
    : null

function computeUnsafeHoistedFns(
  stmts: readonly unknown[],
  sIdx: number,
  dIdx: number,
): Set<string> {
  const fnDecls = new Map<string, AstRec[]>()
  for (const raw of stmts) {
    const name = fnDeclName(raw)
    if (name && isAstRec(raw)) {
      const list = fnDecls.get(name)
      list ? list.push(raw) : fnDecls.set(name, [raw])
    }
  }
  const prior = new Set<string>()
  for (let i = 0; i < sIdx; i++) {
    collectRefNames(stmts[i], prior, true)
  }
  const cur = stmts[sIdx]
  if (dIdx > 0 && isAstRec(cur) && Array.isArray(cur.declarations)) {
    for (let j = 0; j < dIdx; j++) {
      const prev = cur.declarations[j]
      if (isAstRec(prev) && prev.init) {
        collectRefNames(prev.init, prior, false)
      }
    }
  }
  const queue = [...prior].filter((n) => fnDecls.has(n))
  const unsafe = new Set(queue)
  while (queue.length > 0) {
    const refs = new Set<string>()
    for (const d of fnDecls.get(queue.pop() ?? '') ?? []) {
      collectRefNames(d.body, refs, false)
    }
    for (const ref of refs) {
      if (fnDecls.has(ref) && !unsafe.has(ref)) {
        unsafe.add(ref)
        queue.push(ref)
      }
    }
  }
  return unsafe
}

const isUnsafeHoistedFn = (ch: unknown, unsafeFns: ReadonlySet<string> | null): boolean =>
  Boolean(
    unsafeFns &&
      isAstRec(ch) &&
      ch.type === 'FunctionDeclaration' &&
      (fnDeclName(ch) === null || unsafeFns.has(fnDeclName(ch) ?? '')),
  )

function checkSafeRegexRefs(
  node: unknown,
  target: string,
  initEnd: number,
  safe: Node[],
  parent: AstRec | null,
  grand: AstRec | null,
  isRoot: boolean,
  unsafeFns: ReadonlySet<string> | null = null,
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
        unsafeFns,
        inHoistedFn || (isRoot && isUnsafeHoistedFn(ch, unsafeFns)),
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
    if (isNonRefKey(t, k, node)) {
      continue
    }
    if (
      !checkSafeRegexRefs(v, target, initEnd, safe, node, parent, false, unsafeFns, inHoistedFn)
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
  for (let stmtIdx = 0; stmtIdx < stmts.length; stmtIdx++) {
    const raw = stmts[stmtIdx]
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
      let declPriorExec = hasPriorExec
      for (let declIdx = 0; declIdx < raw.declarations.length; declIdx++) {
        const d = raw.declarations[declIdx]
        const isLitInit =
          isAstRec(d) && (!d.init || (isAstRec(d.init) && d.init.type === 'Literal'))
        if (
          !isAstRec(d) ||
          !isAstRec(d.id) ||
          d.id.type !== 'Identifier' ||
          typeof d.id.name !== 'string'
        ) {
          declPriorExec = declPriorExec || !isLitInit
          continue
        }
        const lit = asStaticRegexLit(d.init)
        if (!lit || !isAstRec(d.init) || typeof d.init.end !== 'number') {
          declPriorExec = declPriorExec || !isLitInit
          continue
        }
        const unsafeFns = declPriorExec ? computeUnsafeHoistedFns(stmts, stmtIdx, declIdx) : null
        const safe: Node[] = []
        if (checkSafeRegexRefs(stmts, d.id.name, d.init.end, safe, null, null, true, unsafeFns)) {
          for (const ref of safe) {
            out.set(ref, lit)
          }
        }
        declPriorExec = true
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
    if (k !== 'type' && k !== 'start' && k !== 'end' && k !== 'loc' && k !== 'span') {
      walkConstRegexScopes(v, out)
    }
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
    for (const fn of env.unit.functions) {
      walkConstRegexScopes(fn.n, map)
    }
    constRegexCache.set(env.unit, map)
  }

  return map.get(raw) ?? null
}
