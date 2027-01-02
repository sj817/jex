import type { CallExpression, MemberExpression, Node } from 'oxc-parser'
import {
  abortSignalCalls,
  arrayBufferCalls,
  arrayCalls,
  bigintStaticCalls,
  bufferCalls,
  consoleCalls,
  dateCalls,
  globalCalls,
  globalCryptoCalls,
  type IR,
  intlCtors,
  iteratorStaticCalls,
  jsonCalls,
  mapStaticCalls,
  mathCalls,
  mathConstants,
  navigatorProps,
  numberCalls,
  numberConstants,
  objectCalls,
  perfCalls,
  promiseCalls,
  reflectCalls,
  regexStaticCalls,
  responseCalls,
  stringCalls,
  subtleCalls,
  symbolStaticCalls,
  symbolWellKnown,
  throwingGlobalCalls,
  timerCalls,
  typedArraySpecs,
  uint8Calls,
  urlCalls,
  webSocketConstants,
} from '../midend/ir.ts'
import { lowerBuiltinStaticFnValue, lowerGlobalThisProp } from './lower-values.ts'
import type { ScopeEnv } from './scope.ts'

export { lowerInstanceof } from './lower-builtin-instanceof.ts'
export {
  buildTemplateObject,
  checkNoArcMethod,
  lowerImportMetaMember,
  lowerMetaProperty,
  lowerTaggedTemplate,
} from './lower-builtin-meta.ts'

export function lowerBuiltinStaticMember(env: ScopeEnv, n: MemberExpression): IR | null {
  const obj = n.object

  if (n.computed || n.property.type !== 'Identifier') {
    return null
  }

  const prop = n.property.name

  if (env.builtin(obj, 'Math')) {
    const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
    if (fnVal) {
      return fnVal
    }
    const value = mathConstants.get(prop)
    if (value === undefined) {
      env.unit.fail(n, 'unsupported Math member')
    }
    return ['num', value]
  }

  if (env.builtin(obj, 'Number')) {
    const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
    if (fnVal) {
      return fnVal
    }
    const value = numberConstants.get(prop)
    if (value === undefined) {
      env.unit.fail(n, 'unsupported Number member')
    }
    if (value === 'NaN' || value === 'Infinity') {
      return ['special', value]
    }
    if (value === '-Infinity') {
      return ['neg', ['special', 'Infinity']]
    }
    return ['num', value]
  }

  if (env.builtin(obj, 'WebSocket')) {
    const value = webSocketConstants.get(prop)
    if (value !== undefined) {
      return ['num', value]
    }
    env.unit.fail(n, `unsupported WebSocket.${prop}`)
  }

  if (env.builtin(obj, 'performance')) {
    if (prop === 'timeOrigin') {
      return ['builtin', 'perf_timeOrigin']
    }
    env.unit.fail(n, `unsupported performance.${prop}`)
  }

  if (env.builtin(obj, 'PerformanceObserver')) {
    if (prop === 'supportedEntryTypes') {
      return ['builtin', 'perf_observer_supported']
    }
    env.unit.fail(n, `unsupported PerformanceObserver.${prop}`)
  }

  if (env.builtin(obj, 'Symbol')) {
    if (symbolWellKnown.has(prop)) {
      return ['builtin', `symbol_wk_${prop}`]
    }
    if (prop === 'prototype') {
      return ['builtin', 'proto_object']
    }
    const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
    if (fnVal) {
      return fnVal
    }
    env.unit.fail(n, `unsupported Symbol.${prop}`)
  }

  if (env.builtin(obj, 'navigator')) {
    if (navigatorProps.has(prop)) {
      return ['builtin', `nav_${prop}`]
    }
    env.unit.fail(n, `unsupported navigator.${prop}`)
  }

  if (env.builtin(obj, 'globalThis') || env.builtin(obj, 'global')) {
    return lowerGlobalThisProp(env, n, prop)
  }

  if (env.builtin(obj, 'Error')) {
    if (prop === 'stackTraceLimit') {
      env.state.control = env.state.exceptions = true
      return ['builtin', 'error_get_stackTraceLimit']
    }
    if (prop === 'prepareStackTrace') {
      env.state.control = env.state.exceptions = true
      return ['builtin', 'error_get_prepareStackTrace']
    }
    const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
    if (fnVal) {
      return fnVal
    }
    env.unit.fail(n, `unsupported Error.${prop}`)
  }

  if (env.builtin(obj, 'Buffer')) {
    if (prop === 'poolSize') {
      return ['builtin', 'buffer_poolSize']
    }
    const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
    if (fnVal) {
      return fnVal
    }
    env.unit.fail(n, `unsupported Buffer.${prop}`)
  }

  if (prop === 'BYTES_PER_ELEMENT') {
    if (env.builtin(obj, 'Uint8Array')) {
      return ['num', 1]
    }
    for (const [name, , size] of typedArraySpecs) {
      if (env.builtin(obj, name)) {
        return ['num', size]
      }
    }
  }

  const fnVal = lowerBuiltinStaticFnValue(env, n, obj, prop)
  if (fnVal) {
    return fnVal
  }

  return null
}

function lowerEs2025MemberCall(
  env: ScopeEnv,
  n: CallExpression,
  obj: Node,
  name: string,
  args: IR[],
): IR | null {
  if (env.builtin(obj, 'Intl')) {
    if (name === 'getCanonicalLocales' || name === 'supportedValuesOf') {
      env.state.control = env.state.exceptions = true
      return ['builtin', `intl_${name}`, ...args]
    }
    if (name === 'NumberFormat' || name === 'DateTimeFormat' || name === 'Collator') {
      env.state.control = env.state.exceptions = true
      return ['builtin', `intl_${name}_new`, ...args]
    }
    if (intlCtors.has(name)) {
      env.unit.fail(n, `Intl.${name} requires new`)
    }
    env.unit.fail(n, `unsupported Intl.${name}`)
  }

  if (env.builtin(obj, 'Error')) {
    if (name === 'isError') {
      return ['builtin', 'error_isError', ...args]
    }
    if (name === 'captureStackTrace') {
      if (env.state.noArc) {
        env.unit.fail(n, 'Error.captureStackTrace requires ARC')
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', 'error_captureStackTrace', ...args]
    }
    env.unit.fail(n, `unsupported Error.${name}`)
  }

  if (
    name === 'call' &&
    obj.type === 'MemberExpression' &&
    !obj.computed &&
    obj.property.type === 'Identifier' &&
    (obj.property.name === 'toString' || obj.property.name === 'hasOwnProperty') &&
    obj.object.type === 'MemberExpression' &&
    !obj.object.computed &&
    obj.object.property.type === 'Identifier' &&
    obj.object.property.name === 'prototype' &&
    env.builtin(obj.object.object, 'Object')
  ) {
    env.state.control = env.state.exceptions = true
    return [
      'builtin',
      obj.property.name === 'toString' ? 'objproto_toString_call' : 'objproto_hasOwn_call',
      ...args,
    ]
  }

  if (env.builtin(obj, 'Reflect')) {
    if (!reflectCalls.has(name)) {
      env.unit.fail(n, `unsupported Reflect.${name}`)
    }
    if (
      env.state.noArc &&
      (name === 'set' ||
        name === 'deleteProperty' ||
        name === 'defineProperty' ||
        name === 'setPrototypeOf')
    ) {
      env.unit.fail(n, `Reflect.${name} requires ARC`)
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', `reflect_${name}`, ...args]
  }

  if (env.builtin(obj, 'Iterator')) {
    if (!iteratorStaticCalls.has(name)) {
      env.unit.fail(n, `unsupported Iterator.${name}`)
    }
    if (env.state.noArc) {
      env.unit.fail(n, 'Iterator helpers require ARC')
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', `iter_${name}`, ...args]
  }

  if (env.builtin(obj, 'Proxy')) {
    if (name !== 'revocable') {
      env.unit.fail(n, `unsupported Proxy.${name}`)
    }
    if (env.state.noArc) {
      env.unit.fail(n, 'Proxy requires ARC')
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', 'proxy_revocable', ...args]
  }

  if ((env.builtin(obj, 'globalThis') || env.builtin(obj, 'global')) && globalCalls.has(name)) {
    if (name === 'queueMicrotask' && env.state.noArc) {
      env.unit.fail(n, 'Promise and async require ARC')
    } else if (name === 'fetch' && env.state.noArc) {
      env.unit.fail(n, 'fetch requires ARC')
    } else if (timerCalls.has(name) && env.state.noArc) {
      env.unit.fail(n, 'timers require ARC')
    }
    if (throwingGlobalCalls.has(name) || timerCalls.has(name)) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', `global_${name}`, ...args]
  }

  return null
}

function lowerObjectStaticCall(env: ScopeEnv, n: CallExpression, name: string, args: IR[]): IR {
  if (!objectCalls.has(name)) {
    env.unit.fail(n, `unsupported Object.${name}`)
  }

  if (
    env.state.noArc &&
    name === 'assign' &&
    !(n.arguments.length > 0 && n.arguments[0].type === 'ObjectExpression')
  ) {
    env.unit.fail(n, 'Object.assign mutation requires ARC')
  }

  if (
    env.state.noArc &&
    (name === 'defineProperty' || name === 'defineProperties' || name === 'setPrototypeOf')
  ) {
    env.unit.fail(n, `Object.${name} requires ARC`)
  }

  if (
    name !== 'is' &&
    name !== 'isFrozen' &&
    name !== 'isSealed' &&
    name !== 'isExtensible' &&
    name !== 'freeze' &&
    name !== 'seal' &&
    name !== 'preventExtensions'
  ) {
    env.state.control = env.state.exceptions = true
  }

  return ['builtin', `object_${name}`, ...args]
}

export function lowerBuiltinMemberCall(
  env: ScopeEnv,
  n: CallExpression,
  obj: Node,
  name: string,
  args: IR[],
): IR | null {
  if (env.builtin(obj, 'Math')) {
    if (!mathCalls.has(name)) {
      env.unit.fail(n, `unsupported Math.${name}`)
    }
    return ['math', name, ...args]
  }

  const es2025 = lowerEs2025MemberCall(env, n, obj, name, args)
  if (es2025) {
    return es2025
  }
  if (env.builtin(obj, 'Object')) {
    return lowerObjectStaticCall(env, n, name, args)
  }

  if (env.builtin(obj, 'Array')) {
    if (!arrayCalls.has(name)) {
      env.unit.fail(n, `unsupported Array.${name}`)
    }
    if (name === 'isArray') {
      return ['isArray', ...args]
    }
    if (name === 'fromAsync') {
      if (env.state.noArc) {
        env.unit.fail(n, 'Array.fromAsync requires ARC')
      }
      env.state.control = env.state.exceptions = true
    } else if (name === 'from') {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', `array_${name}`, ...args]
  }

  if (env.builtin(obj, 'AbortSignal')) {
    if (!abortSignalCalls.has(name)) {
      env.unit.fail(n, `unsupported AbortSignal.${name}`)
    }
    if (env.state.noArc && name !== 'abort') {
      env.unit.fail(n, 'AbortSignal requires ARC')
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', `abortsignal_${name}`, ...args]
  }

  if (
    obj.type === 'MemberExpression' &&
    !obj.computed &&
    obj.property.type === 'Identifier' &&
    obj.property.name === 'subtle' &&
    env.builtin(obj.object, 'crypto')
  ) {
    if (!subtleCalls.has(name)) {
      env.unit.fail(n, `unsupported crypto.subtle.${name}`)
    }
    if (env.state.noArc) {
      env.unit.fail(n, 'WebCrypto subtle requires ARC')
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', `subtle_${name}`, ...args]
  }

  if (env.builtin(obj, 'crypto')) {
    if (!globalCryptoCalls.has(name)) {
      env.unit.fail(n, `unsupported crypto.${name}`)
    }
    if (env.state.noArc && name === 'getRandomValues') {
      env.unit.fail(n, 'crypto.getRandomValues requires ARC')
    }
    if (name === 'getRandomValues') {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', `crypto_${name}`, ...args]
  }

  const tables: [string, Set<string>, string, boolean, boolean][] = [
    ['Map', mapStaticCalls, 'map_', true, false],
    ['RegExp', regexStaticCalls, 'regex_', true, false],
    ['BigInt', bigintStaticCalls, 'bigint_', true, false],
    ['Symbol', symbolStaticCalls, 'symbol_', true, false],
    ['JSON', jsonCalls, 'json_', true, false],
    ['String', stringCalls, 'string_', name === 'fromCodePoint' || name === 'raw', false],
    ['Number', numberCalls, 'number_', false, false],
    ['Date', dateCalls, 'date_', false, false],
    ['Promise', promiseCalls, 'promise_', true, true],
    ['performance', perfCalls, 'perf_', name !== 'now', false],
    ['Uint8Array', uint8Calls, 'uint8_', true, false],
    ['Buffer', bufferCalls, 'buffer_', true, false],
    ['ArrayBuffer', arrayBufferCalls, 'arraybuffer_', false, false],
    ['URL', urlCalls, 'url_', name === 'createObjectURL', false],
    ['Response', responseCalls, 'response_', true, false],
    ['console', consoleCalls, 'console_', false, false],
    ...typedArraySpecs.map(([ta, tag]): [string, Set<string>, string, boolean, boolean] => [
      ta,
      uint8Calls,
      `ta_${tag}_`,
      true,
      false,
    ]),
  ]

  for (const [ns, set, prefix, throws, needsArc] of tables) {
    if (!env.builtin(obj, ns)) {
      continue
    }
    if (needsArc && env.state.noArc) {
      env.unit.fail(n, 'Promise and async require ARC')
    }
    if (!set.has(name)) {
      env.unit.fail(n, `unsupported ${ns}.${name}`)
    }
    if (throws) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', `${prefix}${name}`, ...args]
  }

  return null
}
