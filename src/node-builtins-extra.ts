import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'

function fn(
  op: string,
  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function makeEventsModule(): Exports {
  const root: Exports = new Map([
    ['once', fn('events_once', 2, true, true, 'EventEmitter requires ARC')],
  ])
  const ctor: Binding = { kind: 'builtin_ctor', name: 'EventEmitter', exports: root }
  root.set('EventEmitter', ctor)
  root.set('default', ctor)
  return root
}

function makeAssertModule(strictMode: boolean): Exports {
  const okFn = fn('assert_ok', 2)
  const root: Exports = new Map([
    ['ok', okFn],
    ['equal', fn(strictMode ? 'assert_strictEqual' : 'assert_equal', 3)],
    ['notEqual', fn(strictMode ? 'assert_notStrictEqual' : 'assert_notEqual', 3)],
    ['strictEqual', fn('assert_strictEqual', 3)],
    ['notStrictEqual', fn('assert_notStrictEqual', 3)],
    ['deepEqual', fn(strictMode ? 'assert_deepStrictEqual' : 'assert_deepEqual', 3)],
    ['notDeepEqual', fn(strictMode ? 'assert_notDeepStrictEqual' : 'assert_notDeepEqual', 3)],
    ['deepStrictEqual', fn('assert_deepStrictEqual', 3)],
    ['notDeepStrictEqual', fn('assert_notDeepStrictEqual', 3)],
    ['throws', fn('assert_throws', 3)],
    ['doesNotThrow', fn('assert_doesNotThrow', 3)],
    ['rejects', fn('assert_rejects', 3, true, true, 'Promise and async require ARC')],
    ['doesNotReject', fn('assert_doesNotReject', 3, true, true, 'Promise and async require ARC')],
    ['match', fn('assert_match', 3)],
    ['doesNotMatch', fn('assert_doesNotMatch', 3)],
    ['fail', fn('assert_fail', 1)],
    ['ifError', fn('assert_ifError', 1)],
  ])
  if (!strictMode) {
    const strictExports = makeAssertModule(true)
    root.set('strict', { kind: 'namespace', exports: strictExports, call: okFn })
  }
  root.set('default', { kind: 'namespace', exports: root, call: okFn })
  return root
}

function makeUtilModule(): Exports {
  const types: Exports = new Map([
    ['isDate', fn('util_types_isDate', 1, false)],
    ['isRegExp', fn('util_types_isRegExp', 1, false)],
    ['isMap', fn('util_types_isMap', 1, false)],
    ['isSet', fn('util_types_isSet', 1, false)],
    ['isPromise', fn('util_types_isPromise', 1, false)],
    ['isUint8Array', fn('util_types_isUint8Array', 1, false)],
    ['isNativeError', fn('util_types_isNativeError', 1, false)],
    ['isTypedArray', fn('util_types_isTypedArray', 1, false)],
    ['isArrayBufferView', fn('util_types_isArrayBufferView', 1, false)],
    ['isBoxedPrimitive', fn('util_types_isBoxedPrimitive', 1, false)],
    ['isBooleanObject', fn('util_types_isBooleanObject', 1, false)],
    ['isNumberObject', fn('util_types_isNumberObject', 1, false)],
    ['isStringObject', fn('util_types_isStringObject', 1, false)],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['format', fn('util_format', 64, false)],
    ['inspect', fn('util_inspect', 2, false)],
    ['isDeepStrictEqual', fn('util_isDeepStrictEqual', 2, false)],
    ['stripVTControlCharacters', fn('util_stripVT', 1)],
    ['promisify', fn('util_promisify', 1, true, true, 'util.promisify requires ARC')],
    ['callbackify', fn('util_callbackify', 1, true, true, 'util.callbackify requires ARC')],
    ['types', { kind: 'namespace', exports: types }],
    ['TextEncoder', { kind: 'builtin_ctor', name: 'TextEncoder' }],
    ['TextDecoder', { kind: 'builtin_ctor', name: 'TextDecoder' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeQuerystringModule(): Exports {
  const parseFn = fn('qs_parse', 4, false)
  const stringifyFn = fn('qs_stringify', 4, false)
  const root: Exports = new Map([
    ['parse', parseFn],
    ['decode', parseFn],
    ['stringify', stringifyFn],
    ['encode', stringifyFn],
    ['escape', fn('qs_escape', 1, false)],
    ['unescape', fn('qs_unescape', 1, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

export function resolveExtraBuiltinModule(name: string): Exports | null {
  if (name === 'events') return makeEventsModule()
  if (name === 'assert') return makeAssertModule(false)
  if (name === 'assert/strict') return makeAssertModule(true)
  if (name === 'util') return makeUtilModule()
  if (name === 'querystring') return makeQuerystringModule()
  return null
}
