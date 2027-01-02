import type { Node } from 'oxc-parser'
import {
  abortSignalCalls,
  arrayCalls,
  bufferCalls,
  consoleCalls,
  errorSubclasses,
  globalCalls,
  type IR,
  jsonCalls,
  mathCalls,
  mathConstants,
  numberCalls,
  objectCalls,
  perfCalls,
  reflectCalls,
  stringCalls,
  throwingGlobalCalls,
  timerCalls,
  typedArraySpecs,
  uint8Calls,
} from '../midend/ir.ts'
import {
  materializeConsole,
  materializeCrypto,
  materializePerformance,
  materializeSubtle,
  wfn,
  wrapConsoleMethod,
  wrapPerfMethod,
} from './lower-values-fn.ts'
import { wrapBuiltinFn } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

function materializeAbortSignal(env: ScopeEnv, site: Node): IR {
  const pairs: IR[] = []
  for (const m of abortSignalCalls) {
    env.state.objectMethods.add(m)
    pairs.push(
      ['str', m],
      wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: `abortsignal_${m}`,
        arity: 1,
        throws: true,
        needsArc: m !== 'abort',
        arcMsg: m !== 'abort' ? 'AbortSignal requires ARC' : undefined,
      }),
    )
  }
  return ['object', ...pairs]
}
function wrapGlobalCall(env: ScopeEnv, site: Node, name: string): IR {
  const isTimer = timerCalls.has(name)
  let arcMsg: string | undefined
  if (name === 'queueMicrotask') {
    arcMsg = 'Promise and async require ARC'
  } else if (name === 'fetch') {
    arcMsg = 'fetch requires ARC'
  } else if (isTimer) {
    arcMsg = 'timers require ARC'
  }

  return wfn(
    env,
    site,
    `global_${name}`,
    1,
    throwingGlobalCalls.has(name) || isTimer,
    Boolean(arcMsg),
    arcMsg,
  )
}

const GLOBAL_SINGLETON_CTORS = new Set([
  'SharedArrayBuffer',
  'Atomics',
  'Object',
  'Array',
  'String',
  'Number',
  'Boolean',
  'Date',
  'RegExp',
  'Map',
  'Set',
])

const builtinCtorValues = new Map<string, [string, number, boolean, boolean]>([
  ['Object', ['object_call', 1, false, false]],
  ['Array', ['array_new', 1, true, false]],
  ['Date', ['date_call', 1, false, false]],
  ['RegExp', ['regex_call', 2, true, false]],
  ['Map', ['mapNew', 0, true, false]],
  ['Set', ['setNew', 0, true, false]],
  ['WeakMap', ['weakmap_new', 0, true, true]],
  ['WeakSet', ['weakset_new', 0, true, true]],
  ['WeakRef', ['weakref_new', 1, true, true]],
  ['FinalizationRegistry', ['finalization_registry_new', 1, true, true]],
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
  ...typedArraySpecs.map(([n, tag]): [string, [string, number, boolean, boolean]] => [
    n,
    [`ta_${tag}_new`, 1, true, false],
  ]),
])

export function lowerGlobalIdentValue(
  env: ScopeEnv,
  n: Extract<Node, { type: 'Identifier' }>,
): IR | null {
  if (n.name === 'globalThis' || n.name === 'global') {
    return ['builtin', 'global_this_obj']
  }

  if (n.name === 'process') {
    return ['builtin', 'process_object']
  }
  if (n.name === 'performance') {
    return materializePerformance(env, n)
  }
  if (n.name === 'console') {
    return materializeConsole(env, n)
  }
  if (n.name === 'crypto') {
    return materializeCrypto(env, n)
  }
  if (n.name === 'AbortSignal') {
    return materializeAbortSignal(env, n)
  }
  if (GLOBAL_SINGLETON_CTORS.has(n.name)) {
    return ['get', ['builtin', 'global_this_obj'], ['str', n.name]]
  }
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
    for (const [k, v] of mathConstants) {
      pairs.push(['str', k], ['num', v])
    }
    for (const m of mathCalls) {
      env.state.objectMethods.add(m)
      const fnIr = lowerBuiltinStaticFnValue(env, n, n, m)
      if (fnIr) {
        pairs.push(['str', m], fnIr)
      }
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

  if (globalCalls.has(n.name)) {
    return bindCtorProtoIfKnown(n.name, wrapGlobalCall(env, n, n.name))
  }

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
  if (ctor) {
    return ctor
  }

  return null
}

function lowerBuiltinCtorValue(env: ScopeEnv, site: Node, name: string, opt = false): IR | null {
  const ctorSpec = builtinCtorValues.get(name)
  if (!ctorSpec || (opt && env.state.noArc && ctorSpec[3])) {
    return null
  }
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
  if (prop === 'undefined') {
    return ['undefined']
  }
  if (prop === 'NaN' || prop === 'Infinity') {
    return ['special', prop]
  }
  if (prop === 'process') {
    return ['builtin', 'process_object']
  }
  if (prop === 'performance') {
    return materializePerformance(env, n)
  }
  if (prop === 'console') {
    return materializeConsole(env, n)
  }
  if (prop === 'crypto') {
    return materializeCrypto(env, n)
  }
  if (prop === 'AbortSignal') {
    return materializeAbortSignal(env, n)
  }
  if (globalCalls.has(prop)) {
    return wrapGlobalCall(env, n, prop)
  }
  const ctor = lowerBuiltinCtorValue(env, n, prop, true)
  if (ctor) {
    return ctor
  }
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
  if (env.builtin(obj, 'console') && (prop === 'log' || consoleCalls.has(prop))) {
    return wrapConsoleMethod(env, site, prop)
  }

  if (env.builtin(obj, 'Symbol') && (prop === 'for' || prop === 'keyFor')) {
    return wrapBuiltinFn(env, site, {
      kind: 'builtin_fn',
      op: `symbol_${prop}`,
      arity: 1,
      throws: prop === 'keyFor',
      needsArc: true,
      arcMsg: `Symbol.${prop} requires ARC`,
    })
  }
  if (env.builtin(obj, 'performance') && perfCalls.has(prop)) {
    return wrapPerfMethod(env, site, prop)
  }

  if (env.builtin(obj, 'crypto') && prop === 'subtle') {
    return materializeSubtle(env, site)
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

  if (env.builtin(obj, 'AbortSignal') && abortSignalCalls.has(prop)) {
    if (env.state.noArc && prop !== 'abort') {
      env.unit.fail(site, 'AbortSignal requires ARC')
    }
    return wrapBuiltinFn(env, site, {
      kind: 'builtin_fn',
      op: `abortsignal_${prop}`,
      arity: 1,
      throws: true,
      needsArc: prop !== 'abort',
      arcMsg: prop !== 'abort' ? 'AbortSignal requires ARC' : undefined,
    })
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

  if (env.builtin(obj, 'Error')) {
    if (prop === 'captureStackTrace') {
      if (env.state.noArc) {
        env.unit.fail(site, 'Error.captureStackTrace requires ARC')
      }
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: 'error_captureStackTrace',
        arity: 2,
        throws: true,
        needsArc: true,
      })
    }
    if (prop === 'isError') {
      return wrapBuiltinFn(env, site, {
        kind: 'builtin_fn',
        op: 'error_isError',
        arity: 1,
        throws: false,
        needsArc: false,
      })
    }
    if (prop === 'prototype') {
      return ['builtin', 'proto_object']
    }
  }

  if (prop === 'prototype') {
    if (env.importedCtor(obj, 'EventEmitter') || env.importedCtor(obj, 'Stream')) {
      return ['builtin', 'events_emitter_proto']
    }
    for (const [ns, op] of protoSentinelSpecs) {
      if (env.builtin(obj, ns)) {
        return ['builtin', op]
      }
    }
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

export {
  evalStaticTypeofGuard,
  isFalsyTypeofChain,
  lowerFunctionExpr,
  lowerSiblingClosures,
  type SiblingClosureGroup,
  type SiblingClosureItem,
} from './lower-values-fn.ts'
