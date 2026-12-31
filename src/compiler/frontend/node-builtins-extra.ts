import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'
import { resolveNetBuiltinModule } from './node-builtins-net.ts'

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
  const root: Exports = new Map<string, Binding | null>([
    ['once', fn('events_once', 2, true, true, 'EventEmitter requires ARC')],
    ['on', fn('events_on', 3, true, true, 'EventEmitter requires ARC')],
    ['getEventListeners', fn('events_getEventListeners', 2)],
    ['setMaxListeners', fn('events_setMaxListeners', 64)],
    ['getMaxListeners', fn('events_getMaxListeners', 1)],
    ['listenerCount', fn('events_listenerCount_static', 2)],
    ['defaultMaxListeners', { kind: 'builtin_val', op: 'events_defaultMaxListeners' }],
    ['errorMonitor', { kind: 'builtin_val', op: 'events_errorMonitor' }],
    ['captureRejectionSymbol', { kind: 'builtin_val', op: 'events_captureRejectionSymbol' }],
    ['captureRejections', { kind: 'builtin_val', op: 'events_captureRejections' }],
    [
      'addAbortListener',
      fn('events_addAbortListener', 2, true, true, 'events.addAbortListener requires ARC'),
    ],
  ])
  const ctor: Binding = { kind: 'builtin_ctor', name: 'EventEmitter', exports: root }
  root.set('EventEmitter', ctor)
  root.set('default', ctor)

  return root
}

function makeAssertModule(strictMode: boolean): Exports {
  const okFn = fn('assert_ok', 2)
  const root: Exports = new Map<string, Binding | null>([
    ['ok', okFn],
    ['equal', fn(strictMode ? 'assert_strictEqual' : 'assert_equal', 3)],
    ['notEqual', fn(strictMode ? 'assert_notStrictEqual' : 'assert_notEqual', 3)],
    ['strictEqual', fn('assert_strictEqual', 3)],
    ['notStrictEqual', fn('assert_notStrictEqual', 3)],
    ['deepEqual', fn(strictMode ? 'assert_deepStrictEqual' : 'assert_deepEqual', 3)],
    ['notDeepEqual', fn(strictMode ? 'assert_notDeepStrictEqual' : 'assert_notDeepEqual', 3)],
    ['deepStrictEqual', fn('assert_deepStrictEqual', 3)],
    ['notDeepStrictEqual', fn('assert_notDeepStrictEqual', 3)],
    ['partialDeepStrictEqual', fn('assert_partialDeepStrictEqual', 3)],
    ['throws', fn('assert_throws', 3)],
    ['doesNotThrow', fn('assert_doesNotThrow', 3)],
    ['rejects', fn('assert_rejects', 3, true, true, 'Promise and async require ARC')],
    ['doesNotReject', fn('assert_doesNotReject', 3, true, true, 'Promise and async require ARC')],
    ['match', fn('assert_match', 3)],
    ['doesNotMatch', fn('assert_doesNotMatch', 3)],
    ['fail', fn('assert_fail', 1)],
    ['ifError', fn('assert_ifError', 1)],
    ['AssertionError', { kind: 'builtin_ctor', name: 'AssertionError' }],
  ])

  if (!strictMode) {
    const strictExports = makeAssertModule(true)
    root.set('strict', { kind: 'namespace', exports: strictExports, call: okFn })
  }

  root.set('default', { kind: 'namespace', exports: root, call: okFn })

  return root
}

function makeUtilTypesExports(): Exports {
  return new Map([
    ['isDate', fn('util_types_isDate', 1, false)],
    ['isRegExp', fn('util_types_isRegExp', 1, false)],
    ['isMap', fn('util_types_isMap', 1, false)],
    ['isSet', fn('util_types_isSet', 1, false)],
    ['isPromise', fn('util_types_isPromise', 1, false)],
    ['isUint8Array', fn('util_types_isUint8Array', 1, false)],
    ['isNativeError', fn('util_types_isNativeError', 1, false)],
    ['isTypedArray', fn('util_types_isTypedArray', 1, false)],
    ['isArrayBufferView', fn('util_types_isArrayBufferView', 1, false)],
    ['isArrayBuffer', fn('util_types_isArrayBuffer', 1, false)],
    ['isAnyArrayBuffer', fn('util_types_isAnyArrayBuffer', 1, false)],
    ['isDataView', fn('util_types_isDataView', 1, false)],
    ['isBoxedPrimitive', fn('util_types_isBoxedPrimitive', 1, false)],
    ['isBooleanObject', fn('util_types_isBooleanObject', 1, false)],
    ['isNumberObject', fn('util_types_isNumberObject', 1, false)],
    ['isStringObject', fn('util_types_isStringObject', 1, false)],
    ['isBigInt64Array', fn('util_types_isBigInt64Array', 1, false)],
    ['isBigUint64Array', fn('util_types_isBigUint64Array', 1, false)],
    ['isBigIntObject', fn('util_types_isBigIntObject', 1, false)],
    ['isSymbolObject', fn('util_types_isSymbolObject', 1, false)],
    ['isWeakMap', fn('util_types_isWeakMap', 1, false)],
    ['isWeakSet', fn('util_types_isWeakSet', 1, false)],
    ['isAsyncFunction', fn('util_types_isAsyncFunction', 1, false)],
    ['isGeneratorFunction', fn('util_types_isGeneratorFunction', 1, false)],
    ['isGeneratorObject', fn('util_types_isGeneratorObject', 1, false)],
    ['isMapIterator', fn('util_types_isMapIterator', 1, false)],
    ['isSetIterator', fn('util_types_isSetIterator', 1, false)],
    ['isInt8Array', fn('util_types_isInt8Array', 1, false)],
    ['isUint8ClampedArray', fn('util_types_isUint8ClampedArray', 1, false)],
    ['isInt16Array', fn('util_types_isInt16Array', 1, false)],
    ['isUint16Array', fn('util_types_isUint16Array', 1, false)],
    ['isInt32Array', fn('util_types_isInt32Array', 1, false)],
    ['isUint32Array', fn('util_types_isUint32Array', 1, false)],
    ['isFloat32Array', fn('util_types_isFloat32Array', 1, false)],
    ['isFloat64Array', fn('util_types_isFloat64Array', 1, false)],
    ['isKeyObject', fn('util_types_isKeyObject', 1, false)],
    ['isCryptoKey', fn('util_types_isCryptoKey', 1, false)],
    ['isArgumentsObject', fn('util_types_isArgumentsObject', 1, false)],
    ['isExternal', fn('util_types_isExternal', 1, false)],
    ['isModuleNamespaceObject', fn('util_types_isModuleNamespaceObject', 1, false)],
    ['isProxy', fn('util_types_isProxy', 1, false)],
    ['isSharedArrayBuffer', fn('util_types_isSharedArrayBuffer', 1, false)],
    ['isFloat16Array', fn('util_types_isFloat16Array', 1, false)],
  ])
}

function makeUtilTypesModule(): Exports {
  const root = makeUtilTypesExports()
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeUtilModule(): Exports {
  const types = makeUtilTypesExports()
  const root: Exports = new Map<string, Binding | null>([
    ['format', fn('util_format', 64, false)],
    ['inspect', fn('util_inspect', 2, false)],
    ['isArray', fn('util_isArray', 1, false)],
    ['inherits', fn('util_inherits', 2)],
    ['convertProcessSignalToExitCode', fn('util_convertProcessSignalToExitCode', 1)],
    ['diff', fn('util_diff', 2)],
    ['markPromiseAsHandled', fn('util_markPromiseAsHandled', 1)],
    ['debounce', fn('util_debounce', 3, true, true, 'util.debounce requires ARC')],
    ['throttle', fn('util_throttle', 4, true, true, 'util.throttle requires ARC')],
    ['getCallSites', fn('util_getCallSites', 1, true)],
    ['isDeepStrictEqual', fn('util_isDeepStrictEqual', 2, false)],
    ['stripVTControlCharacters', fn('util_stripVT', 1)],
    ['styleText', fn('util_styleText', 3)],
    ['deprecate', fn('util_deprecate', 3, true, true, 'util.deprecate requires ARC')],
    ['debuglog', fn('util_debuglog', 2)],
    ['debug', fn('util_debuglog', 2)],
    ['getSystemErrorName', fn('util_getSystemErrorName', 1)],
    ['getSystemErrorMessage', fn('util_getSystemErrorMessage', 1)],
    ['getSystemErrorMap', fn('util_getSystemErrorMap', 0, false)],
    ['formatWithOptions', fn('util_formatWithOptions', 64)],
    ['toUSVString', fn('util_toUSVString', 1, false)],
    ['parseEnv', fn('util_parseEnv', 1)],
    ['MIMEType', { kind: 'builtin_ctor', name: 'MIMEType' }],
    ['MIMEParams', { kind: 'builtin_ctor', name: 'MIMEParams' }],
    ['parseArgs', fn('util_parseArgs', 1)],
    ['promisify', fn('util_promisify', 1, true, true, 'util.promisify requires ARC')],
    ['callbackify', fn('util_callbackify', 1, true, true, 'util.callbackify requires ARC')],
    ['aborted', fn('util_aborted', 2, true, true, 'util.aborted requires ARC')],
    [
      'transferableAbortSignal',
      fn('util_transferableAbortSignal', 1, true, true, 'AbortSignal requires ARC'),
    ],
    [
      'transferableAbortController',
      fn('util_transferableAbortController', 0, true, true, 'AbortController requires ARC'),
    ],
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

function makeZlibModule(): Exports {
  const cbMsg = 'callback zlib APIs require ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['gzipSync', fn('zlib_gzipSync', 2)],
    ['gunzipSync', fn('zlib_gunzipSync', 2)],
    ['deflateSync', fn('zlib_deflateSync', 2)],
    ['inflateSync', fn('zlib_inflateSync', 2)],
    ['deflateRawSync', fn('zlib_deflateRawSync', 2)],
    ['inflateRawSync', fn('zlib_inflateRawSync', 2)],
    ['unzipSync', fn('zlib_unzipSync', 2)],
    ['zstdCompressSync', fn('zlib_zstdCompressSync', 2)],
    ['zstdDecompressSync', fn('zlib_zstdDecompressSync', 2)],
    ['brotliCompressSync', fn('zlib_brotliCompressSync', 2)],
    ['brotliDecompressSync', fn('zlib_brotliDecompressSync', 2)],
    ['gzip', fn('zlib_gzip', 3, true, true, cbMsg)],
    ['gunzip', fn('zlib_gunzip', 3, true, true, cbMsg)],
    ['deflate', fn('zlib_deflate', 3, true, true, cbMsg)],
    ['inflate', fn('zlib_inflate', 3, true, true, cbMsg)],
    ['deflateRaw', fn('zlib_deflateRaw', 3, true, true, cbMsg)],
    ['inflateRaw', fn('zlib_inflateRaw', 3, true, true, cbMsg)],
    ['unzip', fn('zlib_unzip', 3, true, true, cbMsg)],
    ['zstdCompress', fn('zlib_zstdCompress', 3, true, true, cbMsg)],
    ['zstdDecompress', fn('zlib_zstdDecompress', 3, true, true, cbMsg)],
    ['brotliCompress', fn('zlib_brotliCompress', 3, true, true, cbMsg)],
    ['brotliDecompress', fn('zlib_brotliDecompress', 3, true, true, cbMsg)],
    ['crc32', fn('zlib_crc32', 2)],
    ['createGzip', fn('zlib_createGzip', 1, true, true, 'node:stream requires ARC')],
    ['createGunzip', fn('zlib_createGunzip', 1, true, true, 'node:stream requires ARC')],
    ['createDeflate', fn('zlib_createDeflate', 1, true, true, 'node:stream requires ARC')],
    ['createInflate', fn('zlib_createInflate', 1, true, true, 'node:stream requires ARC')],
    ['createDeflateRaw', fn('zlib_createDeflateRaw', 1, true, true, 'node:stream requires ARC')],
    ['createInflateRaw', fn('zlib_createInflateRaw', 1, true, true, 'node:stream requires ARC')],
    ['createUnzip', fn('zlib_createUnzip', 1, true, true, 'node:stream requires ARC')],
    [
      'createZstdCompress',
      fn('zlib_createZstdCompress', 1, true, true, 'node:stream requires ARC'),
    ],
    [
      'createZstdDecompress',
      fn('zlib_createZstdDecompress', 1, true, true, 'node:stream requires ARC'),
    ],
    [
      'createBrotliCompress',
      fn('zlib_createBrotliCompress', 1, true, true, 'node:stream requires ARC'),
    ],
    [
      'createBrotliDecompress',
      fn('zlib_createBrotliDecompress', 1, true, true, 'node:stream requires ARC'),
    ],
    ['constants', { kind: 'builtin_val', op: 'zlib_constants' }],
  ])

  for (const k of [
    'Gzip',
    'Gunzip',
    'Deflate',
    'Inflate',
    'DeflateRaw',
    'InflateRaw',
    'Unzip',
    'ZstdCompress',
    'ZstdDecompress',
    'BrotliCompress',
    'BrotliDecompress',
  ]) {
    root.set(k, {
      kind: 'builtin_ctor',
      name: `Zlib${k}`,
      call: fn(`zlib_create${k}`, 1, true, true, 'node:stream requires ARC'),
    })
  }

  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeBufferModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['Buffer', { kind: 'builtin_ctor', name: 'Buffer' }],
    ['SlowBuffer', { kind: 'builtin_ctor', name: 'SlowBuffer', call: fn('buffer_allocUnsafe', 1) }],
    ['Blob', { kind: 'builtin_ctor', name: 'Blob' }],
    ['File', { kind: 'builtin_ctor', name: 'File' }],
    ['atob', fn('global_atob', 1)],
    ['btoa', fn('global_btoa', 1)],
    ['isAscii', fn('buffer_isAscii', 1)],
    ['isUtf8', fn('buffer_isUtf8', 1)],
    ['resolveObjectURL', fn('buffer_resolveObjectURL', 1, false)],
    ['transcode', fn('buffer_transcode', 3)],
    ['kMaxLength', { kind: 'builtin_val', op: 'buffer_kMaxLength' }],
    ['kStringMaxLength', { kind: 'builtin_val', op: 'buffer_kStringMaxLength' }],
    ['constants', { kind: 'builtin_val', op: 'buffer_constants' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeStringDecoderModule(): Exports {
  const ctor: Binding = { kind: 'builtin_ctor', name: 'StringDecoder' }
  const root: Exports = new Map<string, Binding | null>([['StringDecoder', ctor]])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeChildProcessModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['execFileSync', fn('cp_execFileSync', 3)],
    ['spawnSync', fn('cp_spawnSync', 3)],
    ['execSync', fn('cp_execSync', 2)],
    ['spawn', fn('cp_spawn', 3, true, true, 'child_process.spawn requires ARC')],
    ['exec', fn('cp_exec', 3, true, true, 'child_process.exec requires ARC')],
    ['execFile', fn('cp_execFile', 4, true, true, 'child_process.execFile requires ARC')],
    ['fork', fn('cp_fork', 3, true, true, 'child_process.fork requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTimersPromisesModule(): Exports {
  const scheduler: Exports = new Map<string, Binding | null>([
    ['wait', fn('tp_scheduler_wait', 2, true, true, 'timers require ARC')],
    ['yield', fn('tp_scheduler_yield', 0, true, true, 'timers require ARC')],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['setTimeout', fn('tp_setTimeout', 3, true, true, 'timers require ARC')],
    ['setInterval', fn('tp_setInterval', 3, true, true, 'timers require ARC')],
    ['setImmediate', fn('tp_setImmediate', 2, true, true, 'timers require ARC')],
    ['scheduler', { kind: 'namespace', exports: scheduler }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTimersModule(): Exports {
  const promises = makeTimersPromisesModule()
  const root: Exports = new Map<string, Binding | null>([
    ['setTimeout', fn('global_setTimeout', 64, true, true, 'timers require ARC')],
    ['clearTimeout', fn('global_clearTimeout', 1, true, true, 'timers require ARC')],
    ['setInterval', fn('global_setInterval', 64, true, true, 'timers require ARC')],
    ['clearInterval', fn('global_clearInterval', 1, true, true, 'timers require ARC')],
    ['setImmediate', fn('global_setImmediate', 64, true, true, 'timers require ARC')],
    ['clearImmediate', fn('global_clearImmediate', 1, true, true, 'timers require ARC')],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makePerfHooksModule(): Exports {
  const perf: Exports = new Map<string, Binding | null>([
    ['now', fn('perf_now', 0, false)],
    ['timeOrigin', { kind: 'builtin_val', op: 'perf_timeOrigin' }],
    ['mark', fn('perf_mark', 2)],
    ['measure', fn('perf_measure', 3)],
    ['getEntries', fn('perf_getEntries', 0, false)],
    ['getEntriesByName', fn('perf_getEntriesByName', 2, false)],
    ['getEntriesByType', fn('perf_getEntriesByType', 1, false)],
    ['clearMarks', fn('perf_clearMarks', 1, false)],
    ['clearMeasures', fn('perf_clearMeasures', 1, false)],
  ])
  const perfObsExports: Exports = new Map<string, Binding | null>([
    ['supportedEntryTypes', { kind: 'builtin_val', op: 'perf_observer_supported' }],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['performance', { kind: 'namespace', exports: perf }],
    [
      'PerformanceObserver',
      { kind: 'builtin_ctor', name: 'PerformanceObserver', exports: perfObsExports },
    ],
    ['eventLoopUtilization', fn('perf_eventLoopUtilization', 2, false)],
    ['timerify', fn('perf_timerify', 2, true, true, 'perf_hooks.timerify requires ARC')],
    ['createHistogram', fn('perf_createHistogram', 1, true, true, 'perf_hooks requires ARC')],
    [
      'monitorEventLoopDelay',
      fn('perf_monitorEventLoopDelay', 1, true, true, 'perf_hooks requires ARC'),
    ],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

export function resolveExtraBuiltinModule(name: string): Exports | null {
  if (name === 'events') {
    return makeEventsModule()
  }
  if (name === 'assert') {
    return makeAssertModule(false)
  }
  if (name === 'assert/strict') {
    return makeAssertModule(true)
  }
  if (name === 'util' || name === 'sys') {
    return makeUtilModule()
  }

  if (name === 'util/types') {
    return makeUtilTypesModule()
  }
  if (name === 'querystring') {
    return makeQuerystringModule()
  }
  if (name === 'zlib') {
    return makeZlibModule()
  }
  if (name === 'buffer') {
    return makeBufferModule()
  }
  if (name === 'string_decoder') {
    return makeStringDecoderModule()
  }
  if (name === 'child_process') {
    return makeChildProcessModule()
  }
  if (name === 'timers') {
    return makeTimersModule()
  }
  if (name === 'timers/promises') {
    return makeTimersPromisesModule()
  }
  if (name === 'perf_hooks') {
    return makePerfHooksModule()
  }

  return resolveNetBuiltinModule(name)
}
