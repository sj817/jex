import type { CallExpression, MemberExpression, Node } from 'oxc-parser'
import { errorSubclasses, type IR } from '../midend/ir.ts'
import { lowerExpr } from './lower-expr.ts'
import { resolveConstRegexBinding } from './lower-regex-bind.ts'
import { resolveRegexLitCall } from './regex-aot-registry.ts'
import type { ScopeEnv } from './scope.ts'

const errorCtorCallNames = [...errorSubclasses, 'DOMException'] as const

type RegexLit = { pattern: string; flags: string }
type RawRec = Record<string, unknown>
type AstRec = RawRec & { type: string }

const isRec = (v: unknown): v is RawRec => typeof v === 'object' && v !== null && !Array.isArray(v)
const isAstRec = (v: unknown): v is AstRec => isRec(v) && typeof v.type === 'string'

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

const isFuncType = (t: string): boolean =>
  t === 'FunctionDeclaration' || t === 'FunctionExpression' || t === 'ArrowFunctionExpression'

const isNonRefKey = (t: string, k: string, n: AstRec): boolean =>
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
  (k === 'property' && t === 'MemberExpression' && !n.computed) ||
  (k === 'key' &&
    (t === 'Property' || t === 'MethodDefinition' || t === 'PropertyDefinition') &&
    !n.computed &&
    !n.shorthand)

export function lowerErrorCtorCall(
  env: ScopeEnv,
  c: MemberExpression,
  name: string,
  rawArgs: Node[],
): IR | null {
  if (name !== 'call' && name !== 'apply') {
    return null
  }
  for (const errName of errorCtorCallNames) {
    if (!env.builtin(c.object, errName)) {
      continue
    }
    env.state.control = env.state.exceptions = true
    const thisArg: IR = rawArgs.length > 0 ? lowerExpr(env, rawArgs[0]) : ['undefined']
    let rest: IR[] = []
    if (name === 'call') {
      rest = rawArgs.slice(1).map((a) => lowerExpr(env, a))
    } else if (rawArgs.length > 1) {
      rest = [['spread', lowerExpr(env, rawArgs[1])]]
    }
    return ['builtin', 'error_ctor_call', ['str', errName], thisArg, ...rest]
  }
  return null
}

function staticRegexStr(raw: Node): string | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') {
    n = n.expression
  }
  if (n.type === 'Literal' && typeof n.value === 'string') {
    return n.value
  }
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1) {
    return n.quasis[0].value.cooked ?? null
  }
  return null
}

function asRegexLit(env: ScopeEnv, raw: Node): RegexLit | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') {
    n = n.expression
  }
  if (n.type === 'Literal' && 'regex' in n && n.regex) {
    if (!n.regex.pattern.isWellFormed()) {
      env.unit.fail(n, 'invalid RegExp literal')
    }
    return { pattern: n.regex.pattern, flags: n.regex.flags }
  }
  if (
    n.type === 'NewExpression' &&
    env.builtin(n.callee, 'RegExp') &&
    n.arguments.length >= 1 &&
    n.arguments.length <= 2
  ) {
    const pat = staticRegexStr(n.arguments[0])
    if (pat === null || !pat.isWellFormed()) {
      return null
    }
    const flags = n.arguments.length === 2 ? staticRegexStr(n.arguments[1]) : ''
    if (flags === null || !flags.isWellFormed()) {
      return null
    }
    return { pattern: pat, flags }
  }
  return null
}

function collectPatNames(n: unknown, out: Set<string>): void {
  if (!isAstRec(n)) {
    return
  }
  if (n.type === 'Identifier' && typeof n.name === 'string') {
    out.add(n.name)
  } else if (n.type === 'AssignmentPattern') {
    collectPatNames(n.left, out)
  } else if (n.type === 'RestElement') {
    collectPatNames(n.argument, out)
  } else if (n.type === 'ArrayPattern' && Array.isArray(n.elements)) {
    for (const el of n.elements) {
      collectPatNames(el, out)
    }
  } else if (n.type === 'ObjectPattern' && Array.isArray(n.properties)) {
    for (const p of n.properties) {
      if (isAstRec(p)) {
        collectPatNames(p.type === 'RestElement' ? p.argument : p.value, out)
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

function collectRefNames(node: unknown, out: Set<string>): void {
  if (Array.isArray(node)) {
    for (const item of node) {
      collectRefNames(item, out)
    }
    return
  }
  if (!isAstRec(node) || node.type === 'Literal' || node.type === 'MetaProperty') {
    return
  }
  if (node.type === 'Identifier' && typeof node.name === 'string') {
    out.add(node.name)
    return
  }
  for (const [k, v] of Object.entries(node)) {
    if (!isNonRefKey(node.type, k, node)) {
      collectRefNames(v, out)
    }
  }
}

function isSafeMemberCallUse(
  n: AstRec,
  p: AstRec | null,
  g: AstRec | null,
  initEnd: number,
  checkPos: boolean,
): boolean {
  const m =
    p?.type === 'MemberExpression' &&
    p.object === n &&
    !p.computed &&
    !p.optional &&
    isAstRec(p.property) &&
    p.property.type === 'Identifier'
      ? p.property.name
      : null
  return (
    (m === 'test' || m === 'exec') &&
    g?.type === 'CallExpression' &&
    g.callee === p &&
    (!checkPos || (typeof n.start === 'number' && n.start > initEnd))
  )
}

function checkNodeSafeRefs(
  node: unknown,
  target: string,
  initEnd: number,
  checkPos: boolean,
  parent: AstRec | null,
  grand: AstRec | null,
  isRoot: boolean,
): boolean {
  if (Array.isArray(node)) {
    return node.every((ch) =>
      checkNodeSafeRefs(ch, target, initEnd, checkPos, parent, grand, false),
    )
  }
  if (!isAstRec(node) || node.type === 'Literal' || node.type === 'MetaProperty') {
    return true
  }
  if (!isRoot && SCOPE_TYPES.has(node.type)) {
    const shadowed = new Set<string>()
    collectShadowed(node, shadowed)
    if (shadowed.has(target)) {
      return true
    }
  }
  if (node.type === 'Identifier') {
    return node.name !== target || isSafeMemberCallUse(node, parent, grand, initEnd, checkPos)
  }
  return Object.entries(node).every(
    ([k, v]) =>
      isNonRefKey(node.type, k, node) ||
      checkNodeSafeRefs(v, target, initEnd, checkPos, node, parent, false),
  )
}

function collectUnsafeHoistedFnNames(
  stmts: readonly unknown[],
  fnNodes: readonly AstRec[],
  stmtIdx: number,
  declIdx: number,
): Set<string> {
  const fnDecls = new Map<string, AstRec[]>()
  for (const fn of fnNodes) {
    const id = isAstRec(fn.id) && fn.id.type === 'Identifier' ? fn.id.name : null
    if (typeof id === 'string') {
      const list = fnDecls.get(id)
      list ? list.push(fn) : fnDecls.set(id, [fn])
    }
  }
  const prior = new Set<string>()
  for (let i = 0; i < stmtIdx; i++) {
    collectRefNames(stmts[i], prior)
  }
  const cur = stmts[stmtIdx]
  if (declIdx > 0 && isAstRec(cur) && Array.isArray(cur.declarations)) {
    for (let j = 0; j < declIdx; j++) {
      const prev = cur.declarations[j]
      if (isAstRec(prev) && prev.init) {
        collectRefNames(prev.init, prior)
      }
    }
  }
  const queue = [...prior].filter((n) => fnDecls.has(n))
  const unsafe = new Set<string>(queue)
  while (queue.length > 0) {
    const refs = new Set<string>()
    for (const fn of fnDecls.get(queue.pop() ?? '') ?? []) {
      collectRefNames(fn.body, refs)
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

const moduleConstRegexCache = new WeakMap<object, Map<string, RegexLit>>()

function buildModuleConstRegexMap(env: ScopeEnv): Map<string, RegexLit> {
  const out = new Map<string, RegexLit>()
  const stmts = env.unit.body
  const fnNodes = env.unit.functions.map((e) => e.n as unknown).filter(isAstRec)

  for (let stmtIdx = 0; stmtIdx < stmts.length; stmtIdx++) {
    const raw: unknown = stmts[stmtIdx]
    if (
      !isAstRec(raw) ||
      raw.type !== 'VariableDeclaration' ||
      raw.kind !== 'const' ||
      !Array.isArray(raw.declarations)
    ) {
      continue
    }
    for (let declIdx = 0; declIdx < raw.declarations.length; declIdx++) {
      const d = raw.declarations[declIdx]
      if (
        !isAstRec(d) ||
        !isAstRec(d.id) ||
        d.id.type !== 'Identifier' ||
        typeof d.id.name !== 'string' ||
        !isAstRec(d.init) ||
        typeof d.init.end !== 'number'
      ) {
        continue
      }
      const target = d.id.name
      const b = env.unit.names.get(target)
      if (b?.kind !== 'value' || b.mutable || !env.unit.own.has(target)) {
        continue
      }
      const lit = asRegexLit(env, d.init as unknown as Node)
      if (!lit || lit.flags.includes('g') || lit.flags.includes('y')) {
        continue
      }
      if (!checkNodeSafeRefs(stmts, target, d.init.end, true, null, null, true)) {
        continue
      }
      const unsafeFns = collectUnsafeHoistedFnNames(stmts, fnNodes, stmtIdx, declIdx)
      let safe = true
      for (const fn of fnNodes) {
        const fnName = isAstRec(fn.id) && fn.id.type === 'Identifier' ? fn.id.name : null
        if (typeof fnName === 'string' && unsafeFns.has(fnName)) {
          const fnRefs = new Set<string>()
          collectRefNames(fn.body, fnRefs)
          if (fnRefs.has(target)) {
            safe = false
            break
          }
          continue
        }
        if (!checkNodeSafeRefs(fn, target, d.init.end, false, null, null, false)) {
          safe = false
          break
        }
      }
      if (safe) {
        out.set(target, lit)
      }
    }
  }
  return out
}

function resolveModuleConstRegex(env: ScopeEnv, raw: Node): RegexLit | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') {
    n = n.expression
  }
  if (n.type !== 'Identifier' || env.lookup(n.name)) {
    return null
  }
  let map = moduleConstRegexCache.get(env.unit)
  if (!map) {
    map = buildModuleConstRegexMap(env)
    moduleConstRegexCache.set(env.unit, map)
  }
  return map.get(n.name) ?? null
}

function emitRegexLitIR(
  kind: 'test' | 'exec' | 'search' | 'replace' | 'split',
  lit: RegexLit,
  rest: IR[],
): IR {
  const d = resolveRegexLitCall(kind, lit.pattern, lit.flags)
  return d.useAot
    ? ['builtin', d.op, ['num', d.id], ['str', lit.pattern], ['str', lit.flags], ...rest]
    : ['builtin', d.op, ['str', lit.pattern], ['str', lit.flags], ...rest]
}

export function lowerRegexLitMemberCall(
  env: ScopeEnv,
  n: CallExpression,
  c: MemberExpression,
  name: string,
): IR | null {
  if (c.computed || c.optional || n.arguments.some((a) => a.type === 'SpreadElement')) {
    return null
  }

  const litRecv = asRegexLit(env, c.object)
  const recvLit =
    litRecv ?? resolveConstRegexBinding(env, c.object) ?? resolveModuleConstRegex(env, c.object)

  if (
    recvLit &&
    (name === 'test' || name === 'exec') &&
    !recvLit.flags.includes('g') &&
    !recvLit.flags.includes('y') &&
    n.arguments.length <= 1
  ) {
    const dispatch = resolveRegexLitCall(name, recvLit.pattern, recvLit.flags)
    if (!litRecv && name === 'test' && !dispatch.useAot) {
      return null
    }
    env.state.control = env.state.exceptions = true
    const argIr: IR = n.arguments[0] ? lowerExpr(env, n.arguments[0]) : ['undefined']
    return dispatch.useAot
      ? [
          'builtin',
          dispatch.op,
          ['num', dispatch.id],
          ['str', recvLit.pattern],
          ['str', recvLit.flags],
          argIr,
        ]
      : ['builtin', dispatch.op, ['str', recvLit.pattern], ['str', recvLit.flags], argIr]
  }

  if (n.arguments.length === 0) {
    return null
  }

  const argLit = asRegexLit(env, n.arguments[0])
  if (!argLit) {
    return null
  }

  if (name === 'search' && n.arguments.length === 1) {
    env.state.control = env.state.exceptions = true
    return emitRegexLitIR('search', argLit, [lowerExpr(env, c.object)])
  }

  if (name === 'match' && n.arguments.length === 1 && !argLit.flags.includes('g')) {
    env.state.control = env.state.exceptions = true
    return emitRegexLitIR('exec', argLit, [lowerExpr(env, c.object)])
  }

  if ((name === 'replace' || name === 'replaceAll') && n.arguments.length === 2) {
    if (name === 'replaceAll' && !argLit.flags.includes('g')) {
      return null
    }
    env.state.control = env.state.exceptions = true
    const recvIr = lowerExpr(env, c.object)
    const replIr = lowerExpr(env, n.arguments[1])
    return emitRegexLitIR('replace', argLit, [recvIr, replIr, ['bool', name === 'replaceAll']])
  }

  if (name === 'split' && n.arguments.length <= 2) {
    env.state.control = env.state.exceptions = true
    const recvIr = lowerExpr(env, c.object)
    const limIr: IR = n.arguments[1] ? lowerExpr(env, n.arguments[1]) : ['undefined']
    return emitRegexLitIR('split', argLit, [recvIr, limIr])
  }

  return null
}
