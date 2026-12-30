import type { ArrowFunctionExpression, Node, Function as OxcFunction } from 'oxc-parser'
import {
  arrayCalls,
  bufferCalls,
  builtinFunctionNames,
  callbackArity,
  consoleCalls,
  errorSubclasses,
  globalCalls,
  globalCryptoCalls,
  type IR,
  jsonCalls,
  type Local,
  mathCalls,
  mathConstants,
  numberCalls,
  objectCalls,
  perfCalls,
  reflectCalls,
  type SelfFn,
  stringCalls,
  subtleCalls,
  throwingGlobalCalls,
  timerCalls,
  typedArraySpecs,
  uint8Calls,
} from './ir.ts'
import { wrapBuiltinFn } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

function wrapGlobalCall(env: ScopeEnv, site: Node, name: string): IR {
  const needsArc = name === 'queueMicrotask' || name === 'fetch' || timerCalls.has(name)
  const arcMsg =
    name === 'queueMicrotask'
      ? 'Promise and async require ARC'
      : name === 'fetch'
        ? 'fetch requires ARC'
        : timerCalls.has(name)
          ? 'timers require ARC'
          : undefined
  return wrapBuiltinFn(env, site, {
    kind: 'builtin_fn',
    op: `global_${name}`,
    arity: 1,
    throws: throwingGlobalCalls.has(name) || timerCalls.has(name),
    needsArc,
    arcMsg,
  })
}

const builtinCtorValues = new Map<string, [string, number, boolean, boolean]>([
  ['Object', ['object_call', 1, false, false]],
  ['Array', ['array_new', 1, true, false]],
  ['Date', ['date_call', 1, false, false]],
  ['RegExp', ['regex_call', 2, true, false]],
  ['Map', ['mapNew', 0, true, false]],
  ['Set', ['setNew', 0, true, false]],
  ['WeakMap', ['weakmap_new', 0, true, true]],
  ['WeakSet', ['weakset_new', 0, true, true]],
  ['Promise', ['promise_new', 1, true, true]],
  ['URL', ['url_new', 1, true, false]],
  ['URLSearchParams', ['urlparams_new', 1, true, false]],
  ['TextEncoder', ['text_encoder_new', 0, false, false]],
  ['TextDecoder', ['text_decoder_new', 1, true, false]],
  ['Uint8Array', ['uint8_new', 1, true, false]],
  ['ArrayBuffer', ['arraybuffer_new', 1, true, false]],
  ['DataView', ['dataview_new', 1, true, false]],
  ['Headers', ['headers_new', 1, true, false]],
  ['Request', ['request_new', 1, true, false]],
  ['Response', ['response_new', 1, true, false]],
  ['Event', ['event_new', 1, true, false]],
  ['EventTarget', ['event_target_new', 0, true, true]],
  ['AbortController', ['abort_controller_new', 0, true, true]],
  ['Blob', ['blob_new', 1, true, false]],
  ['File', ['file_new', 2, true, false]],
  ['FormData', ['formdata_new', 0, true, false]],
  ['Buffer', ['buffer_from', 1, true, false]],
  ['Proxy', ['proxy_new', 2, true, true]],
  ['BigInt', ['global_BigInt', 1, true, false]],
  ['Symbol', ['global_Symbol', 1, false, false]],
  ...typedArraySpecs.map(([name, tag]): [string, [string, number, boolean, boolean]] => [
    name,
    [`ta_${tag}_new`, 1, true, false],
  ]),
])

function wrapConsoleMethod(env: ScopeEnv, site: Node, prop: string): IR {
  if (prop === 'log') {
    let id = env.state.builtinWrappers.get('console_log')
    if (id === undefined) {
      id = ++env.state.nextId
      env.state.all[id] = [0, 0, [['return', ['log', ['spread', ['rest', 0]]]]]]
      env.state.builtinWrappers.set('console_log', id)
    }
    return ['named', id, 1]
  }
  return wrapBuiltinFn(env, site, {
    kind: 'builtin_fn',
    op: `console_${prop}`,
    arity: 1,
    throws: false,
    needsArc: false,
  })
}

function materializeConsole(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = [['str', 'log'], wrapConsoleMethod(env, site, 'log')]
  for (const name of consoleCalls) {
    env.state.objectMethods.add(name)
    pairs.push(['str', name], wrapConsoleMethod(env, site, name))
  }
  return ['object', ...pairs]
}

function materializeSubtle(env: ScopeEnv, site: Node): IR {
  const subtlePairs: IR[] = []
  for (const name of subtleCalls) {
    env.state.objectMethods.add(name)
    subtlePairs.push(
      ['str', name],
      wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `subtle_${name}`,
        arity: 2,
        throws: true,
        needsArc: true,
      }),
    )
  }
  return ['object', ...subtlePairs]
}

function materializeCrypto(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = []
  for (const name of globalCryptoCalls) {
    env.state.objectMethods.add(name)
    pairs.push(
      ['str', name],
      wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `crypto_${name}`,
        arity: 1,
        throws: name === 'getRandomValues',
        needsArc: name === 'getRandomValues',
      }),
    )
  }
  if (!env.state.noArc) pairs.push(['str', 'subtle'], materializeSubtle(env, site))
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

function wrapPerfMethod(env: ScopeEnv, site: Node, name: string): IR {
  const spec = perfMethodSpecs.find(([m]) => m === name)
  env.state.objectMethods.add(name)
  return wrapBuiltinFn(env, site, {
    kind: 'builtin_fn',
    op: `perf_${name}`,
    arity: spec ? spec[1] : 1,
    throws: spec ? spec[2] : false,
    needsArc: false,
  })
}

function materializePerformance(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = [
    ['str', 'timeOrigin'],
    ['builtin', 'perf_timeOrigin'],
  ]
  for (const [name] of perfMethodSpecs) pairs.push(['str', name], wrapPerfMethod(env, site, name))
  return ['object', ...pairs]
}

export function lowerGlobalIdentValue(
  env: ScopeEnv,
  n: Extract<Node, { type: 'Identifier' }>,
): IR | null {
  if (n.name === 'globalThis' || n.name === 'global') return ['builtin', 'global_this_obj']
  if (n.name === 'process') return ['builtin', 'process_object']
  if (n.name === 'performance') return materializePerformance(env, n)
  if (n.name === 'console') return materializeConsole(env, n)
  if (n.name === 'crypto') return materializeCrypto(env, n)
  if (
    (n.name === 'Function' || n.name === 'eval') &&
    /[\\/]node_modules[\\/]/.test(env.unit.file)
  ) {
    return wrapBuiltinFn(env, n, {
      kind: 'builtin_fn',
      op: 'global_Function_disabled',
      arity: 1,
      throws: true,
      needsArc: false,
    })
  }
  if (n.name === 'JSON') {
    const pairs: IR[] = []
    for (const m of jsonCalls) {
      env.state.objectMethods.add(m)
      pairs.push(
        ['str', m],
        wrapBuiltinFn(env, n, {
          kind: 'builtin_fn',
          op: `json_${m}`,
          arity: 1,
          throws: true,
          needsArc: false,
        }),
      )
    }
    return ['object', ...pairs]
  }
  if (n.name === 'Math') {
    const pairs: IR[] = []
    for (const [k, v] of mathConstants) pairs.push(['str', k], ['num', v])
    for (const m of mathCalls) {
      env.state.objectMethods.add(m)
      const fnIr = lowerBuiltinStaticFnValue(env, n, n, m)
      if (fnIr) pairs.push(['str', m], fnIr)
    }
    return ['object', ...pairs]
  }
  if (n.name === 'navigator') {
    return [
      'object',
      ['str', 'userAgent'],
      ['builtin', 'nav_userAgent'],
      ['str', 'platform'],
      ['builtin', 'nav_platform'],
      ['str', 'language'],
      ['builtin', 'nav_language'],
      ['str', 'languages'],
      ['builtin', 'nav_languages'],
      ['str', 'hardwareConcurrency'],
      ['builtin', 'nav_hardwareConcurrency'],
    ]
  }
  if (n.name === 'addEventListener' || n.name === 'removeEventListener') {
    return wrapBuiltinFn(env, n, {
      kind: 'builtin_fn',
      op: 'global_addEventListener_stub',
      arity: 2,
      throws: true,
      needsArc: false,
    })
  }
  if (n.name === 'WeakRef' || n.name === 'FinalizationRegistry') return ['undefined']
  if (n.name === 'Reflect') {
    const pairs: IR[] = []
    for (const m of reflectCalls) {
      env.state.objectMethods.add(m)
      pairs.push(
        ['str', m],
        wrapBuiltinFn(env, n, {
          kind: 'builtin_fn',
          op: `reflect_${m}`,
          arity: 2,
          throws: true,
          needsArc: false,
        }),
      )
    }
    return ['object', ...pairs]
  }
  if (globalCalls.has(n.name)) return bindCtorProtoIfKnown(n.name, wrapGlobalCall(env, n, n.name))
  if ((errorSubclasses as readonly string[]).includes(n.name)) {
    return wrapBuiltinFn(env, n, {
      kind: 'builtin_fn',
      op: `error_new_${n.name}`,
      arity: 1,
      throws: true,
      needsArc: false,
    })
  }
  const ctor = lowerBuiltinCtorValue(env, n, n.name)
  if (ctor) return ctor
  return null
}

function lowerBuiltinCtorValue(env: ScopeEnv, site: Node, name: string, opt = false): IR | null {
  const ctorSpec = builtinCtorValues.get(name)
  if (!ctorSpec || (opt && env.state.noArc && ctorSpec[3])) return null
  const [op, arity, throws, needsArc] = ctorSpec
  return bindCtorProtoIfKnown(
    name,
    wrapBuiltinFn(env, site, { kind: 'builtin_fn', op, arity, throws, needsArc }),
  )
}

function bindCtorProtoIfKnown(name: string, fnIr: IR): IR {
  const protoOp = protoSentinelMap.get(name)
  return protoOp ? ['builtin', 'proto_bind_ctor', fnIr, ['builtin', protoOp]] : fnIr
}

export function lowerGlobalThisProp(env: ScopeEnv, n: Node, prop: string): IR {
  if (prop === 'undefined') return ['undefined']
  if (prop === 'NaN' || prop === 'Infinity') return ['special', prop]
  if (prop === 'process') return ['builtin', 'process_object']
  if (prop === 'performance') return materializePerformance(env, n)
  if (prop === 'console') return materializeConsole(env, n)
  if (prop === 'crypto') return materializeCrypto(env, n)
  if (globalCalls.has(prop)) return wrapGlobalCall(env, n, prop)
  const ctor = lowerBuiltinCtorValue(env, n, prop, true)
  if (ctor) return ctor
  return ['get', ['builtin', 'global_this_obj'], ['str', prop]]
}

const protoSentinelSpecs: readonly [string, string][] = [
  ['Object', 'proto_object'],
  ['Array', 'proto_array'],
  ['String', 'proto_string'],
  ['Number', 'proto_number'],
  ['Function', 'proto_function'],
  ['Boolean', 'proto_object'],
  ['RegExp', 'proto_regexp'],
  ['Date', 'proto_date'],
  ['Map', 'proto_map'],
  ['Set', 'proto_set'],
  ['WeakMap', 'proto_weakmap'],
  ['WeakSet', 'proto_weakset'],
  ['BigInt', 'proto_object'],
  ['Symbol', 'proto_object'],
  ['Buffer', 'proto_object'],
  ['Uint8Array', 'proto_object'],
  ...typedArraySpecs.map(([name]): [string, string] => [name, 'proto_object']),
]

const protoSentinelMap = new Map<string, string>(protoSentinelSpecs)

export function lowerBuiltinStaticFnValue(
  env: ScopeEnv,
  site: Node,
  obj: Node,
  prop: string,
): IR | null {
  if (env.builtin(obj, 'console') && (prop === 'log' || consoleCalls.has(prop)))
    return wrapConsoleMethod(env, site, prop)
  if (env.builtin(obj, 'performance') && perfCalls.has(prop)) return wrapPerfMethod(env, site, prop)
  if (env.builtin(obj, 'crypto') && prop === 'subtle') return materializeSubtle(env, site)
  if (env.builtin(obj, 'Math') && mathCalls.has(prop)) {
    const key = `math_${prop}`
    let id = env.state.builtinWrappers.get(key)
    if (id === undefined) {
      id = ++env.state.nextId
      env.state.all[id] = [0, 0, [['return', ['math', prop, ['spread', ['rest', 0]]]]]]
      env.state.builtinWrappers.set(key, id)
    }
    return ['named', id, 1]
  }
  if (env.builtin(obj, 'Array')) {
    if (prop === 'isArray') {
      let id = env.state.builtinWrappers.get('array_isArray')
      if (id === undefined) {
        id = ++env.state.nextId
        env.state.all[id] = [1, 0, [['return', ['isArray', ['parameter', 0]]]]]
        env.state.builtinWrappers.set('array_isArray', id)
      }
      return ['named', id, 1]
    }
    if (arrayCalls.has(prop))
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `array_${prop}`,
        arity: 1,
        throws: true,
        needsArc: false,
      })
  }
  if (env.builtin(obj, 'Error')) {
    if (prop === 'captureStackTrace') {
      if (env.state.noArc) env.unit.fail(site, 'Error.captureStackTrace requires ARC')
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: 'error_captureStackTrace',
        arity: 2,
        throws: true,
        needsArc: true,
      })
    }
    if (prop === 'isError')
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: 'error_isError',
        arity: 1,
        throws: false,
        needsArc: false,
      })
    if (prop === 'prototype') return ['builtin', 'proto_object']
  }
  if (prop === 'prototype') {
    if (env.importedCtor(obj, 'EventEmitter') || env.importedCtor(obj, 'Stream'))
      return ['builtin', 'events_emitter_proto']
    for (const [ns, op] of protoSentinelSpecs) if (env.builtin(obj, ns)) return ['builtin', op]
  }
  const specs: [string, Set<string>, string, boolean][] = [
    ['Object', objectCalls, 'object_', true],
    ['JSON', jsonCalls, 'json_', true],
    ['Number', numberCalls, 'number_', false],
    ['String', stringCalls, 'string_', prop === 'fromCodePoint' || prop === 'raw'],
    ['Buffer', bufferCalls, 'buffer_', true],
    ['Uint8Array', uint8Calls, 'uint8_', true],
    ['Reflect', reflectCalls, 'reflect_', true],
  ]
  for (const [ns, set, prefix, throws] of specs) {
    if (env.builtin(obj, ns) && set.has(prop))
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `${prefix}${prop}`,
        arity: 1,
        throws,
        needsArc: false,
      })
  }
  return null
}

const staticTypeofObjects = new Set(
  'Math JSON console process performance crypto Reflect Intl navigator globalThis global'.split(
    ' ',
  ),
)
const staticTypeofDynamic = new Set(
  'NaN Infinity Function eval addEventListener removeEventListener'.split(' '),
)

function unwrapParens(n: Node): Node {
  let cur = n
  while (cur.type === 'ParenthesizedExpression') cur = cur.expression
  return cur
}

function staticTypeofIdent(env: ScopeEnv, name: string): string | null {
  if (env.lookup(name) || env.classSelfs.has(name) || env.unit.names.has(name)) return null
  if (staticTypeofDynamic.has(name)) return null
  if (staticTypeofObjects.has(name)) return 'object'
  if (builtinFunctionNames.has(name)) return 'function'
  return 'undefined'
}

function extractTypeofCmp(a: Node, b: Node): [string, string] | null {
  const lhs = unwrapParens(a)
  const rhs = unwrapParens(b)
  if (lhs.type !== 'UnaryExpression' || lhs.operator !== 'typeof') return null
  const arg = unwrapParens(lhs.argument)
  if (arg.type !== 'Identifier') return null
  if (rhs.type === 'Literal' && typeof rhs.value === 'string') return [arg.name, rhs.value]
  if (rhs.type === 'TemplateLiteral' && !rhs.expressions.length && rhs.quasis.length === 1) {
    const cooked = rhs.quasis[0].value.cooked
    if (typeof cooked === 'string') return [arg.name, cooked]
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
    if (n.operator === '&&')
      return left === false ? false : left === true ? evalStaticTypeofGuard(env, n.right) : null
    return left === true ? true : left === false ? evalStaticTypeofGuard(env, n.right) : null
  }
  if (n.type !== 'BinaryExpression') return null
  const eq = n.operator === '===' || n.operator === '=='
  const neq = n.operator === '!==' || n.operator === '!='
  if (!eq && !neq) return null
  const pair = extractTypeofCmp(n.left, n.right) ?? extractTypeofCmp(n.right, n.left)
  if (!pair) return null
  const actual = staticTypeofIdent(env, pair[0])
  return actual === null ? null : eq ? actual === pair[1] : actual !== pair[1]
}

export function isFalsyTypeofChain(env: ScopeEnv, raw: Node): boolean {
  const n = unwrapParens(raw)
  if (evalStaticTypeofGuard(env, n) === false) return true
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
    env.state.fnMeta[id] = [item.id.name, env.unit.file, env.unit.lineOf(item.fn.start)]
    selfFns.set(item.id.name, { name: item.id.name, id, arity })
  }
  const sharedCaptures: IR[] = []
  const sharedCaptured = new Map<string, Local>()
  for (let k = 0; k < group.items.length; k++) {
    const fn = group.items[k].fn
    if (!fn.body) env.unit.fail(fn, 'expected a function body')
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
  if (!n.body || (n.type === 'ArrowFunctionExpression' && n.generator))
    env.unit.fail(n, 'expected a function body')
  if (n.async && env.state.noArc) env.unit.fail(n, 'Promise and async require ARC')
  if (n.generator && env.state.noArc) env.unit.fail(n, 'generators require ARC')
  const id = ++env.state.nextId
  const arity = callbackArity(n.params)
  const ownName =
    n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration' ? n.id?.name : ''
  const fnName = ownName || selfName || ''
  env.state.fnMeta[id] = [fnName, env.unit.file, env.unit.lineOf(n.start)]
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
      hasThis: hasThis || n.type !== 'ArrowFunctionExpression',
      hasArguments: n.type !== 'ArrowFunctionExpression',
      isAsync: n.async,
      isGenerator: n.generator,
    },
  )
  return ['closure', id, arity, ...captures]
}
