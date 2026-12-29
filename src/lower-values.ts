import type { ArrowFunctionExpression, Node, Function as OxcFunction } from 'oxc-parser'
import {
  arrayCalls,
  callbackArity,
  consoleCalls,
  errorSubclasses,
  globalCalls,
  globalCryptoCalls,
  type IR,
  jsonCalls,
  mathCalls,
  numberCalls,
  objectCalls,
  stringCalls,
  subtleCalls,
  throwingGlobalCalls,
  timerCalls,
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
  if (!env.state.noArc) {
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
    pairs.push(['str', 'subtle'], ['object', ...subtlePairs])
  }
  return ['object', ...pairs]
}

export function lowerGlobalIdentValue(
  env: ScopeEnv,
  n: Extract<Node, { type: 'Identifier' }>,
): IR | null {
  if (n.name === 'process') return ['builtin', 'process_object']
  if (n.name === 'console') return materializeConsole(env, n)
  if (n.name === 'crypto') return materializeCrypto(env, n)
  if (globalCalls.has(n.name)) return wrapGlobalCall(env, n, n.name)
  if ((errorSubclasses as readonly string[]).includes(n.name)) {
    return wrapBuiltinFn(env, n, {
      kind: 'builtin_fn',
      op: `error_new_${n.name}`,
      arity: 1,
      throws: true,
      needsArc: false,
    })
  }
  const ctorSpec = builtinCtorValues.get(n.name)
  if (ctorSpec) {
    const [op, arity, throws, needsArc] = ctorSpec
    return wrapBuiltinFn(env, n, { kind: 'builtin_fn', op, arity, throws, needsArc })
  }
  return null
}

export function lowerGlobalThisProp(env: ScopeEnv, n: Node, prop: string): IR {
  if (prop === 'undefined') return ['undefined']
  if (prop === 'NaN' || prop === 'Infinity') return ['special', prop]
  if (prop === 'process') return ['builtin', 'process_object']
  if (prop === 'console') return materializeConsole(env, n)
  if (prop === 'crypto') return materializeCrypto(env, n)
  if (globalCalls.has(prop)) return wrapGlobalCall(env, n, prop)
  return ['undefined']
}

export function lowerBuiltinStaticFnValue(
  env: ScopeEnv,
  site: Node,
  obj: Node,
  prop: string,
): IR | null {
  if (env.builtin(obj, 'console') && (prop === 'log' || consoleCalls.has(prop))) {
    return wrapConsoleMethod(env, site, prop)
  }
  if (env.builtin(obj, 'crypto') && prop === 'subtle') {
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
    if (arrayCalls.has(prop)) {
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `array_${prop}`,
        arity: 1,
        throws: true,
        needsArc: false,
      })
    }
  }
  if (prop === 'prototype') {
    for (const [ns, op] of [
      ['Object', 'proto_object'],
      ['Array', 'proto_array'],
      ['String', 'proto_string'],
      ['Number', 'proto_number'],
      ['Function', 'proto_function'],
    ] as const) {
      if (env.builtin(obj, ns)) return ['builtin', op]
    }
  }
  const specs: [string, Set<string>, string, boolean][] = [
    ['Object', objectCalls, 'object_', true],
    ['JSON', jsonCalls, 'json_', true],
    ['Number', numberCalls, 'number_', false],
    ['String', stringCalls, 'string_', prop === 'fromCodePoint' || prop === 'raw'],
  ]
  for (const [ns, set, prefix, throws] of specs) {
    if (env.builtin(obj, ns) && set.has(prop)) {
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `${prefix}${prop}`,
        arity: 1,
        throws,
        needsArc: false,
      })
    }
  }
  return null
}

export function lowerFunctionExpr(
  env: ScopeEnv,
  n: ArrowFunctionExpression | OxcFunction,
  hasThis = false,
): IR {
  if (!n.body || (n.type === 'ArrowFunctionExpression' && n.generator))
    env.unit.fail(n, 'expected a function body')
  if (n.async && env.state.noArc) env.unit.fail(n, 'Promise and async require ARC')
  if (n.generator && env.state.noArc) env.unit.fail(n, 'generators require ARC')
  const id = ++env.state.nextId
  const arity = callbackArity(n.params)
  const fnName =
    n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration' ? n.id?.name : ''
  env.state.fnMeta[id] = [fnName ?? '', env.unit.file, env.unit.lineOf(n.start)]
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
