import type { CallExpression, MemberExpression, NewExpression, Node } from 'oxc-parser'
import {
  bareNewOnlyNames,
  builtinNewOps,
  errorSubclasses,
  globalCalls,
  type IR,
  importedCtorNewOps,
  intlCtors,
  methods,
  throwingGlobalCalls,
  throwingMethods,
  timerCalls,
} from '../midend/ir.ts'
import { checkNoArcMethod, lowerBuiltinMemberCall } from './lower-builtin.ts'
import { lowerExpr, lowerMember } from './lower-expr.ts'
import { lowerProcessCall } from './node-builtins.ts'
import { resolveRegexLitCall } from './regex-aot-registry.ts'
import type { ScopeEnv } from './scope.ts'

function lowerErrorCtor(env: ScopeEnv, callee: Node, args: Node[]): IR | null {
  for (const name of errorSubclasses) {
    if (!env.builtin(callee, name)) continue
    env.state.control = env.state.exceptions = true
    return ['builtin', `error_new_${name}`, ...args.map((a) => lowerExpr(env, a))]
  }
  return null
}

export function lowerNewExpr(env: ScopeEnv, n: NewExpression): IR {
  const errCtor = lowerErrorCtor(env, n.callee, n.arguments)
  if (errCtor) return errCtor
  const args = n.arguments.map((a) => lowerExpr(env, a))
  let callee = n.callee
  while (callee.type === 'TSInstantiationExpression') callee = callee.expression
  if (
    callee.type === 'MemberExpression' &&
    !callee.computed &&
    callee.property.type === 'Identifier' &&
    env.builtin(callee.object, 'Intl')
  ) {
    const op = intlCtors.get(callee.property.name)
    if (!op) env.unit.fail(n, `unsupported new Intl.${callee.property.name}`)
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  for (const [name, op, arcMsg] of importedCtorNewOps) {
    if (!env.importedCtor(n.callee, name)) continue
    if (arcMsg && env.state.noArc) env.unit.fail(n, arcMsg)
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  for (const [name, op, throws, needsArc, arcMsg] of builtinNewOps) {
    if (!env.builtin(n.callee, name)) continue
    if (needsArc && env.state.noArc) env.unit.fail(n, arcMsg ?? 'Promise and async require ARC')
    if (throws || ((name === 'Map' || name === 'Set') && n.arguments.length))
      env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  if (env.builtin(n.callee, 'Buffer'))
    env.unit.fail(n, 'use Buffer.from or Buffer.alloc instead of new Buffer')
  if (env.builtin(n.callee, 'BigInt') || env.builtin(n.callee, 'Symbol'))
    env.unit.fail(n, 'BigInt and Symbol are not constructors')
  const directCtor =
    n.callee.type === 'Identifier' && !env.lookup(n.callee.name)
      ? env.unit.names.get(n.callee.name)
      : n.callee.type === 'MemberExpression'
        ? env.namespace(n.callee)
        : undefined
  if (directCtor?.kind === 'builtin_ctor' && !builtinNewOps.some(([nm]) => nm === directCtor.name))
    env.unit.fail(n, `${directCtor.name} cannot be constructed directly`)
  if (
    n.callee.type === 'Identifier' &&
    env.builtin(n.callee, 'Function') &&
    /[\\/]node_modules[\\/]/.test(env.unit.file)
  ) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'global_Function_disabled', ...args]
  }
  return ['invoke', ['target', 'construct', 0, lowerExpr(env, n.callee), ['str', '']], ...args]
}

const errorCtorCallNames = [...errorSubclasses, 'DOMException'] as const

function lowerErrorCtorCall(
  env: ScopeEnv,
  c: MemberExpression,
  name: string,
  rawArgs: Node[],
): IR | null {
  if (name !== 'call' && name !== 'apply') return null
  for (const errName of errorCtorCallNames) {
    if (!env.builtin(c.object, errName)) continue
    env.state.control = env.state.exceptions = true
    const thisArg: IR = rawArgs.length > 0 ? lowerExpr(env, rawArgs[0]) : ['undefined']
    if (name === 'call') {
      return [
        'builtin',
        'error_ctor_call',
        ['str', errName],
        thisArg,
        ...rawArgs.slice(1).map((a) => lowerExpr(env, a)),
      ]
    }
    const argsArr = rawArgs.length > 1 ? rawArgs[1] : null
    return [
      'builtin',
      'error_ctor_call',
      ['str', errName],
      thisArg,
      ...(argsArr ? ([['spread', lowerExpr(env, argsArr)]] as IR[]) : []),
    ]
  }
  return null
}

function staticRegexStr(raw: Node): string | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') n = n.expression
  if (n.type === 'Literal' && typeof n.value === 'string') return n.value
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1)
    return n.quasis[0].value.cooked ?? null
  return null
}

function asRegexLit(env: ScopeEnv, raw: Node): { pattern: string; flags: string } | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') n = n.expression
  if (n.type === 'Literal' && 'regex' in n && n.regex) {
    if (!n.regex.pattern.isWellFormed()) env.unit.fail(n, 'invalid RegExp literal')
    return { pattern: n.regex.pattern, flags: n.regex.flags }
  }
  if (
    n.type === 'NewExpression' &&
    env.builtin(n.callee, 'RegExp') &&
    n.arguments.length >= 1 &&
    n.arguments.length <= 2
  ) {
    const pat = staticRegexStr(n.arguments[0])
    if (pat === null || !pat.isWellFormed()) return null
    const flags = n.arguments.length === 2 ? staticRegexStr(n.arguments[1]) : ''
    if (flags === null || !flags.isWellFormed()) return null
    return { pattern: pat, flags }
  }
  return null
}

type RegexLit = { pattern: string; flags: string }
type AstRec = Record<string, unknown>
const isAstRec = (v: unknown): v is AstRec =>
  typeof v === 'object' && v !== null && !Array.isArray(v) && typeof (v as AstRec).type === 'string'
function asStaticRegexLit(raw: unknown): RegexLit | null {
  let n = raw
  while (isAstRec(n) && n.type === 'ParenthesizedExpression') n = n.expression
  if (!isAstRec(n) || n.type !== 'Literal') return null
  const rx = n.regex
  if (!isAstRec(rx) || typeof rx.pattern !== 'string' || typeof rx.flags !== 'string') return null
  if (!rx.pattern.isWellFormed() || rx.flags.includes('g') || rx.flags.includes('y')) return null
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
  if (!isAstRec(n)) return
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
    for (const el of n.elements) collectPatNames(el, out)
  } else if (n.type === 'ObjectPattern' && Array.isArray(n.properties)) {
    for (const prop of n.properties) {
      if (isAstRec(prop))
        collectPatNames(prop.type === 'RestElement' ? prop.argument : prop.value, out)
    }
  }
}
function collectShadowed(node: AstRec, out: Set<string>): void {
  const t = node.type
  if (t === 'CatchClause') collectPatNames(node.param, out)
  if (isFuncType(t) && Array.isArray(node.params))
    for (const param of node.params) collectPatNames(param, out)
  const body = t === 'SwitchStatement' ? node.cases : node.body
  const list = Array.isArray(body)
    ? body
    : isAstRec(body) && Array.isArray(body.body)
      ? body.body
      : []
  for (const item of list) {
    if (!isAstRec(item)) continue
    if (item.type === 'VariableDeclaration' && Array.isArray(item.declarations)) {
      for (const d of item.declarations) if (isAstRec(d)) collectPatNames(d.id, out)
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
function checkSafeRegexRefs(
  node: unknown,
  target: string,
  initEnd: number,
  safe: Node[],
  parent: AstRec | null,
  grand: AstRec | null,
  isRoot: boolean,
): boolean {
  if (Array.isArray(node))
    return node.every((ch) => checkSafeRegexRefs(ch, target, initEnd, safe, parent, grand, false))
  if (!isAstRec(node)) return true
  const t = node.type
  if (t === 'Literal' || t === 'MetaProperty' || (typeof t === 'string' && t.startsWith('TS')))
    return true
  if (!isRoot && SCOPE_TYPES.has(t as string)) {
    const shadowed = new Set<string>()
    collectShadowed(node, shadowed)
    if (shadowed.has(target)) return true
  }
  if (t === 'Identifier') {
    if (node.name !== target) return true
    if (!isSafeRegexRefUse(node, parent, grand, initEnd)) return false
    safe.push(node as unknown as Node)
    return true
  }
  for (const [k, v] of Object.entries(node)) {
    if (k === 'type' || k === 'start' || k === 'end' || k === 'loc' || k === 'span') continue
    if (
      k === 'id' &&
      (t === 'VariableDeclarator' ||
        isFuncType(t) ||
        t === 'ClassDeclaration' ||
        t === 'ClassExpression')
    )
      continue
    if (
      k === 'label' &&
      (t === 'LabeledStatement' || t === 'BreakStatement' || t === 'ContinueStatement')
    )
      continue
    if (k === 'property' && t === 'MemberExpression' && !node.computed) continue
    if (
      k === 'key' &&
      (t === 'Property' || t === 'MethodDefinition' || t === 'PropertyDefinition') &&
      !node.computed &&
      !node.shorthand
    )
      continue
    if (!checkSafeRegexRefs(v, target, initEnd, safe, node, parent, false)) return false
  }
  return true
}
function indexConstRegexStmts(
  stmts: readonly unknown[],
  out: Map<Node, RegexLit>,
  isModule: boolean,
): void {
  for (const raw of stmts) {
    if (!isAstRec(raw)) continue
    if (
      isModule &&
      (raw.type === 'ExportNamedDeclaration' || raw.type === 'ExportDefaultDeclaration')
    )
      continue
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
        )
          continue
        const lit = asStaticRegexLit(d.init)
        if (!lit || !isAstRec(d.init) || typeof d.init.end !== 'number') continue
        const safe: Node[] = []
        if (checkSafeRegexRefs(stmts, d.id.name, d.init.end, safe, null, null, true)) {
          for (const ref of safe) out.set(ref, lit)
        }
      }
      continue
    }
    walkConstRegexScopes(raw, out)
  }
}
function walkConstRegexScopes(node: unknown, out: Map<Node, RegexLit>): void {
  if (Array.isArray(node)) {
    for (const item of node) walkConstRegexScopes(item, out)
    return
  }
  if (
    !isAstRec(node) ||
    node.type === 'Literal' ||
    (typeof node.type === 'string' && node.type.startsWith('TS'))
  )
    return
  if (node.type === 'BlockStatement' && Array.isArray(node.body)) {
    indexConstRegexStmts(node.body, out, false)
    return
  }
  for (const [k, v] of Object.entries(node)) {
    if (k === 'type' || k === 'start' || k === 'end' || k === 'loc' || k === 'span') continue
    walkConstRegexScopes(v, out)
  }
}
const constRegexCache = new WeakMap<object, Map<Node, RegexLit>>()
function resolveConstRegexBinding(env: ScopeEnv, raw: Node): RegexLit | null {
  if (raw.type !== 'Identifier') return null
  const ref = env.lookup(raw.name)
  if (ref) {
    if (ref.pending || !ref.constant) return null
  } else {
    const b = env.unit.names.get(raw.name)
    if (b?.kind !== 'value' || b.mutable || !env.unit.own.has(raw.name)) return null
  }
  let map = constRegexCache.get(env.unit)
  if (!map) {
    map = new Map()
    indexConstRegexStmts(env.unit.body, map, true)
    constRegexCache.set(env.unit, map)
  }
  return map.get(raw) ?? null
}
function emitRegexLitIR(
  kind: 'test' | 'exec' | 'search' | 'replace' | 'split',
  lit: { pattern: string; flags: string },
  rest: IR[],
): IR {
  const dispatch = resolveRegexLitCall(kind, lit.pattern, lit.flags)
  if (dispatch.useAot) {
    return [
      'builtin',
      dispatch.op,
      ['num', dispatch.id],
      ['str', lit.pattern],
      ['str', lit.flags],
      ...rest,
    ]
  }
  return ['builtin', dispatch.op, ['str', lit.pattern], ['str', lit.flags], ...rest]
}

export function lowerRegexLitMemberCall(
  env: ScopeEnv,
  n: CallExpression,
  c: MemberExpression,
  name: string,
): IR | null {
  if (c.computed || c.optional) return null
  if (n.arguments.some((a) => a.type === 'SpreadElement')) return null
  const recvLit = asRegexLit(env, c.object) ?? resolveConstRegexBinding(env, c.object)
  if (
    recvLit &&
    (name === 'test' || name === 'exec') &&
    !recvLit.flags.includes('g') &&
    !recvLit.flags.includes('y') &&
    n.arguments.length <= 1
  ) {
    env.state.control = env.state.exceptions = true
    const argIr: IR = n.arguments[0] ? lowerExpr(env, n.arguments[0]) : ['undefined']
    return emitRegexLitIR(name, recvLit, [argIr])
  }
  if (n.arguments.length === 0) return null
  const argLit = asRegexLit(env, n.arguments[0])
  if (!argLit) return null
  if (name === 'search' && n.arguments.length === 1) {
    env.state.control = env.state.exceptions = true
    return emitRegexLitIR('search', argLit, [lowerExpr(env, c.object)])
  }
  if ((name === 'replace' || name === 'replaceAll') && n.arguments.length === 2) {
    if (name === 'replaceAll' && !argLit.flags.includes('g')) return null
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

function lowerMemberCall(env: ScopeEnv, n: CallExpression, c: MemberExpression, name: string): IR {
  const errCtorCall = lowerErrorCtorCall(env, c, name, n.arguments)
  if (errCtorCall) return errCtorCall
  const regexCall = lowerRegexLitMemberCall(env, n, c, name)
  if (regexCall) return regexCall
  const args = n.arguments.map((a) => lowerExpr(env, a))
  const builtinCall = lowerBuiltinMemberCall(env, n, c.object, name, args)
  if (builtinCall) return builtinCall
  if (
    (name === 'bind' || name === 'call' || name === 'apply') &&
    c.object.type === 'MemberExpression' &&
    !c.object.optional &&
    c.object.property.type !== 'PrivateIdentifier'
  ) {
    env.state.control = env.state.exceptions = true
    const [recvObj, memberKey] = lowerMember(env, c.object)
    return ['method', name, ['builtin', 'get_callable_member', recvObj, memberKey], ...args]
  }
  const knownObj = env.state.objectMethods.has(name) || env.state.hasDynamicMethods
  if (!methods.has(name) && !env.state.classMethods.has(name) && !knownObj) {
    if (c.optional) return ['invoke', lowerExpr(env, c), ...args]
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (env.state.noArc && !env.state.classMethods.has(name) && !knownObj)
    checkNoArcMethod(env, n, name)
  if (throwingMethods.has(name) || knownObj) env.state.control = env.state.exceptions = true
  return ['method', name, lowerExpr(env, c.object), ...args]
}

function lowerDirectBuiltinCall(env: ScopeEnv, n: CallExpression): IR | null {
  let c = n.callee
  while (c.type === 'TSInstantiationExpression') c = c.expression
  const errCtor = lowerErrorCtor(env, c, n.arguments)
  if (errCtor) return errCtor
  if (env.importedCtor(c, 'SlowBuffer')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'buffer_alloc_unsafe_slow', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  for (const [name] of importedCtorNewOps) {
    if (name === 'TestSpecReporter' || name === 'SlowBuffer') continue
    if (env.importedCtor(c, name)) env.unit.fail(n, `${name} requires new`)
  }
  for (const name of bareNewOnlyNames)
    if (env.builtin(c, name)) env.unit.fail(n, `${name} requires new`)
  if (env.builtin(c, 'Buffer')) env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  if (env.builtin(c, 'RegExp')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'regex_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Date')) {
    return ['builtin', 'date_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Array')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'array_new', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Object')) {
    return ['builtin', 'object_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (c.type === 'Identifier' && env.builtin(c, c.name) && globalCalls.has(c.name)) {
    if (c.name === 'queueMicrotask' && env.state.noArc)
      env.unit.fail(n, 'Promise and async require ARC')
    else if (c.name === 'fetch' && env.state.noArc) env.unit.fail(n, 'fetch requires ARC')
    else if (timerCalls.has(c.name) && env.state.noArc) env.unit.fail(n, 'timers require ARC')
    if (throwingGlobalCalls.has(c.name) || timerCalls.has(c.name))
      env.state.control = env.state.exceptions = true
    return ['builtin', `global_${c.name}`, ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  return null
}

export function lowerCallExpr(env: ScopeEnv, n: CallExpression): IR {
  const direct = lowerDirectBuiltinCall(env, n)
  if (direct) return direct
  let c = n.callee
  while (c.type === 'TSInstantiationExpression') c = c.expression
  if (c.type === 'Super') {
    if (!env.home?.derived || env.home.kind !== 'ctor' || env.ready)
      env.unit.fail(n, 'unexpected super()')
    const args = n.arguments.map((a) => lowerExpr(env, a))
    env.ready = true
    return ['invoke', ['target', 'base', env.home.slot, ['undefined'], ['str', '']], ...args]
  }
  if (c.type === 'MemberExpression' && c.object.type === 'Super') {
    if (!env.home?.derived || !env.ready || c.computed || c.property.type !== 'Identifier')
      env.unit.fail(c, 'expected super.method()')
    return [
      'invoke',
      ['target', 'parent_method', env.home.slot, ['receiver'], ['str', c.property.name]],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }
  if (env.replacements.has(c))
    return ['invoke', lowerExpr(env, c), ...n.arguments.map((a) => lowerExpr(env, a))]
  if (
    c.type === 'MemberExpression' &&
    !c.computed &&
    env.builtin(c.object, 'console') &&
    c.property.type === 'Identifier' &&
    c.property.name === 'log'
  )
    return ['log', ...n.arguments.map((a) => lowerExpr(env, a))]
  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => n.arguments.map((a) => lowerExpr(env, a)))
    if (procCall) return procCall
  }
  if (c.type === 'MemberExpression' && !c.computed && c.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(c.property, c.property.name)
    env.state.control = env.state.exceptions = true
    return [
      'callPriv',
      info.slot,
      info.isStatic,
      lowerExpr(env, c.object),
      ['str', info.mangled],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }
  const ns = c.type === 'MemberExpression' ? env.namespace(c) : undefined
  if (!ns && c.type === 'MemberExpression' && !c.computed && c.property.type === 'Identifier')
    return lowerMemberCall(env, n, c, c.property.name)
  if (c.type === 'MemberExpression' && c.computed && !c.optional) {
    env.state.control = env.state.exceptions = true
    return [
      'builtin',
      'call_computed',
      lowerExpr(env, c.object),
      lowerExpr(env, c.property),
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }
  const fn =
    c.type === 'MemberExpression'
      ? ns
      : c.type === 'Identifier' && !env.lookup(c.name)
        ? env.unit.names.get(c.name)
        : undefined
  const args = n.arguments.map((a) => lowerExpr(env, a))
  const bfn =
    fn?.kind === 'builtin_fn'
      ? fn
      : fn?.kind === 'namespace' || fn?.kind === 'builtin_ctor'
        ? fn.call
        : undefined
  if (bfn) {
    if (bfn.needsArc && env.state.noArc)
      env.unit.fail(n, bfn.arcMsg ?? 'Promise and async require ARC')
    if (bfn.throws) env.state.control = env.state.exceptions = true
    return ['builtin', bfn.op, ...args]
  }
  if (fn?.kind !== 'fn') {
    if (c.type === 'Identifier' && !env.lookup(c.name) && !env.unit.names.has(c.name)) {
      if (c.name === 'addEventListener' || c.name === 'removeEventListener') {
        env.state.control = env.state.exceptions = true
        return ['builtin', 'global_addEventListener_stub', ...args]
      }
      if (c.name === 'Function' && /[\\/]node_modules[\\/]/.test(env.unit.file)) {
        env.state.control = env.state.exceptions = true
        return ['builtin', 'global_Function_disabled', ...args]
      }
      env.unit.fail(n, `unsupported call ${c.name}`)
    }
    return ['invoke', lowerExpr(env, c), ...args]
  }
  return ['call', fn.id, ...args]
}
