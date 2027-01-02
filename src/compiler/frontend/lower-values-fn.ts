import type { ArrowFunctionExpression, Node, Function as OxcFunction } from 'oxc-parser'
import {
  builtinFunctionNames,
  callbackArity,
  consoleCalls,
  globalCryptoCalls,
  type IR,
  type Local,
  type SelfFn,
  subtleCalls,
} from '../midend/ir.ts'
import { wrapBuiltinFn } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export const wfn = (
  env: ScopeEnv,
  site: Node,
  op: string,
  arity: number,
  throws: boolean,
  needsArc: boolean,
  arcMsg?: string,
): IR => wrapBuiltinFn(env, site, { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg })

export function wrapConsoleMethod(env: ScopeEnv, site: Node, prop: string): IR {
  if (prop === 'log') {
    let id = env.state.builtinWrappers.get('console_log')
    if (id === undefined) {
      id = ++env.state.nextId
      env.state.all[id] = [0, 0, [['return', ['log', ['spread', ['rest', 0]]]]]]
      env.state.builtinWrappers.set('console_log', id)
    }
    return ['named', id, 1]
  }
  return wfn(env, site, `console_${prop}`, 1, false, false)
}

export function materializeConsole(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = [['str', 'log'], wrapConsoleMethod(env, site, 'log')]
  for (const name of consoleCalls) {
    env.state.objectMethods.add(name)
    pairs.push(['str', name], wrapConsoleMethod(env, site, name))
  }
  return ['object', ...pairs]
}

export function materializeSubtle(env: ScopeEnv, site: Node): IR {
  const subtlePairs: IR[] = []
  for (const name of subtleCalls) {
    env.state.objectMethods.add(name)
    subtlePairs.push(['str', name], wfn(env, site, `subtle_${name}`, 2, true, true))
  }
  return ['object', ...subtlePairs]
}

export function materializeCrypto(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = []
  for (const name of globalCryptoCalls) {
    env.state.objectMethods.add(name)
    pairs.push(
      ['str', name],
      wfn(env, site, `crypto_${name}`, 1, name === 'getRandomValues', name === 'getRandomValues'),
    )
  }
  if (!env.state.noArc) {
    pairs.push(['str', 'subtle'], materializeSubtle(env, site))
  }
  return ['object', ...pairs]
}

const perfMethodSpecs: readonly [string, number, boolean][] = [
  ['now', 0, false],
  ['mark', 2, true],
  ['measure', 3, true],
  ['getEntries', 0, false],
  ['getEntriesByName', 2, false],
  ['getEntriesByType', 1, false],
  ['clearMarks', 1, false],
  ['clearMeasures', 1, false],
]

export function wrapPerfMethod(env: ScopeEnv, site: Node, name: string): IR {
  const spec = perfMethodSpecs.find(([m]) => m === name)
  env.state.objectMethods.add(name)
  return wfn(env, site, `perf_${name}`, spec ? spec[1] : 1, spec ? spec[2] : false, false)
}

export function materializePerformance(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = [
    ['str', 'timeOrigin'],
    ['builtin', 'perf_timeOrigin'],
  ]
  for (const [name] of perfMethodSpecs) {
    pairs.push(['str', name], wrapPerfMethod(env, site, name))
  }
  return ['object', ...pairs]
}

const staticTypeofObjects = new Set(
  'Math JSON console process performance crypto AbortSignal Reflect Intl navigator globalThis global'.split(
    ' ',
  ),
)

const staticTypeofDynamic = new Set(
  'NaN Infinity Function eval addEventListener removeEventListener'.split(' '),
)

function unwrapParens(n: Node): Node {
  let cur = n
  while (cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  return cur
}

function staticTypeofIdent(env: ScopeEnv, name: string): string | null {
  if (env.lookup(name) || env.classSelfs.has(name) || env.unit.names.has(name)) {
    return null
  }
  if (staticTypeofDynamic.has(name)) {
    return null
  }
  if (staticTypeofObjects.has(name)) {
    return 'object'
  }
  if (builtinFunctionNames.has(name)) {
    return 'function'
  }
  return 'undefined'
}

function extractTypeofCmp(a: Node, b: Node): [string, string] | null {
  const lhs = unwrapParens(a)
  const rhs = unwrapParens(b)

  if (lhs.type !== 'UnaryExpression' || lhs.operator !== 'typeof') {
    return null
  }

  const arg = unwrapParens(lhs.argument)
  if (arg.type !== 'Identifier') {
    return null
  }
  if (rhs.type === 'Literal' && typeof rhs.value === 'string') {
    return [arg.name, rhs.value]
  }

  if (rhs.type === 'TemplateLiteral' && !rhs.expressions.length && rhs.quasis.length === 1) {
    const cooked = rhs.quasis[0].value.cooked
    if (typeof cooked === 'string') {
      return [arg.name, cooked]
    }
  }

  return null
}

export function evalStaticTypeofGuard(env: ScopeEnv, raw: Node): boolean | null {
  const n = unwrapParens(raw)

  if (n.type === 'UnaryExpression' && n.operator === '!') {
    const inner = evalStaticTypeofGuard(env, n.argument)
    return inner === null ? null : !inner
  }

  if (n.type === 'LogicalExpression' && (n.operator === '&&' || n.operator === '||')) {
    const left = evalStaticTypeofGuard(env, n.left)
    if (n.operator === '&&') {
      if (left === false) {
        return false
      }
      return left === true ? evalStaticTypeofGuard(env, n.right) : null
    }
    if (left === true) {
      return true
    }
    return left === false ? evalStaticTypeofGuard(env, n.right) : null
  }

  if (n.type !== 'BinaryExpression') {
    return null
  }

  const eq = n.operator === '===' || n.operator === '=='
  const neq = n.operator === '!==' || n.operator === '!='

  if (!eq && !neq) {
    return null
  }

  const pair = extractTypeofCmp(n.left, n.right) ?? extractTypeofCmp(n.right, n.left)
  if (!pair) {
    return null
  }

  const actual = staticTypeofIdent(env, pair[0])

  if (actual === null) {
    return null
  }
  return eq ? actual === pair[1] : actual !== pair[1]
}

export function isFalsyTypeofChain(env: ScopeEnv, raw: Node): boolean {
  const n = unwrapParens(raw)
  if (evalStaticTypeofGuard(env, n) === false) {
    return true
  }
  return (
    n.type === 'LogicalExpression' &&
    n.operator === '&&' &&
    (isFalsyTypeofChain(env, n.left) || isFalsyTypeofChain(env, n.right))
  )
}

export type SiblingClosureItem = {
  id: Extract<Node, { type: 'Identifier' }>
  fn: ArrowFunctionExpression | OxcFunction
  isConst: boolean
}

export type SiblingClosureGroup = {
  count: number
  isArrow: boolean
  items: SiblingClosureItem[]
}

export function lowerSiblingClosures(
  env: ScopeEnv,
  group: SiblingClosureGroup,
  bind: (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[],
): IR[] {
  const selfFns = new Map<string, SelfFn>()
  const ids: number[] = []
  const arities: number[] = []

  for (const item of group.items) {
    const id = ++env.state.nextId
    const arity = callbackArity(item.fn.params)
    ids.push(id)
    arities.push(arity)
    const [line, col] = env.unit.locOf(item.fn.start)
    env.state.fnMeta[id] = [item.id.name, env.unit.file, line, col]
    if (item.isConst) {
      selfFns.set(item.id.name, { name: item.id.name, id, arity })
    }
  }

  const sharedCaptures: IR[] = []
  const sharedCaptured = new Map<string, Local>()

  for (let k = 0; k < group.items.length; k++) {
    const fn = group.items[k].fn
    if (!fn.body) {
      env.unit.fail(fn, 'expected a function body')
    }
    env.state.all[ids[k]] = env.state.compile(
      env.unit,
      fn.params,
      fn.body.type === 'BlockStatement' ? fn.body.body : fn.body,
      {
        outer: group.isArrow
          ? (name) => env.lookup(name, true)
          : (name) => (name === '#this' ? undefined : env.lookup(name, true)),
        captures: sharedCaptures,
        sharedCaptured,
        privates: env.privates,
        classSelfs: env.classSelfs,
        selfFns,
        hasThis: !group.isArrow,
        hasArguments: !group.isArrow,
      },
    )
  }

  const envSlot = env.allocSlot()
  const out: IR[] = [['init', envSlot, ['array', ...sharedCaptures]]]

  for (let k = 0; k < group.items.length; k++) {
    const item = group.items[k]
    out.push(
      ...bind(
        env,
        item.id,
        ['bindClosure', ids[k], arities[k], ['local', envSlot]],
        item.isConst ? 'const' : 'let',
      ),
    )
  }

  out.push(['set', envSlot, ['undefined']])

  return out
}

export function lowerFunctionExpr(
  env: ScopeEnv,
  n: ArrowFunctionExpression | OxcFunction,
  hasThis = false,
  selfName?: string,
): IR {
  if (!n.body || (n.type === 'ArrowFunctionExpression' && n.generator)) {
    env.unit.fail(n, 'expected a function body')
  }

  if (n.async && env.state.noArc) {
    env.unit.fail(n, 'Promise and async require ARC')
  }

  if (n.generator && env.state.noArc) {
    env.unit.fail(n, 'generators require ARC')
  }

  const id = ++env.state.nextId
  const arity = callbackArity(n.params)
  const ownName =
    n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration' ? n.id?.name : ''
  const fnName = ownName || selfName || ''
  const [fnLine, fnCol] = env.unit.locOf(n.start)
  env.state.fnMeta[id] = [fnName, env.unit.file, fnLine, fnCol]
  const captures: IR[] = []
  env.state.all[id] = env.state.compile(
    env.unit,
    n.params,
    n.body.type === 'BlockStatement' ? n.body.body : n.body,
    {
      outer:
        n.type === 'ArrowFunctionExpression'
          ? (name) => env.lookup(name, true)
          : (name) => (name === '#this' ? undefined : env.lookup(name, true)),
      captures,
      privates: env.privates,
      classSelfs: env.classSelfs,
      selfFn: fnName ? { name: fnName, id, arity } : undefined,
      selfFns:
        ownName && selfName && ownName !== selfName
          ? new Map([[selfName, { name: selfName, id, arity }]])
          : undefined,
      hasThis: hasThis || n.type !== 'ArrowFunctionExpression',
      hasArguments: n.type !== 'ArrowFunctionExpression',
      isAsync: n.async,
      isGenerator: n.generator,
    },
  )

  return ['closure', id, arity, ...captures]
}
