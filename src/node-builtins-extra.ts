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
    ['isDeepStrictEqual', fn('util_isDeepStrictEqual', 2, false)],
    ['stripVTControlCharacters', fn('util_stripVT', 1)],
    ['parseArgs', fn('util_parseArgs', 1)],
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

function makeZlibModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['gzipSync', fn('zlib_gzipSync', 2)],
    ['gunzipSync', fn('zlib_gunzipSync', 2)],
    ['deflateSync', fn('zlib_deflateSync', 2)],
    ['inflateSync', fn('zlib_inflateSync', 2)],
    ['deflateRawSync', fn('zlib_deflateRawSync', 2)],
    ['inflateRawSync', fn('zlib_inflateRawSync', 2)],
    ['unzipSync', fn('zlib_unzipSync', 2)],
    ['crc32', fn('zlib_crc32', 2)],
    ['createGzip', fn('zlib_createGzip', 1, true, true, 'node:stream requires ARC')],
    ['createGunzip', fn('zlib_createGunzip', 1, true, true, 'node:stream requires ARC')],
    ['createDeflate', fn('zlib_createDeflate', 1, true, true, 'node:stream requires ARC')],
    ['createInflate', fn('zlib_createInflate', 1, true, true, 'node:stream requires ARC')],
    ['createDeflateRaw', fn('zlib_createDeflateRaw', 1, true, true, 'node:stream requires ARC')],
    ['createInflateRaw', fn('zlib_createInflateRaw', 1, true, true, 'node:stream requires ARC')],
    ['createUnzip', fn('zlib_createUnzip', 1, true, true, 'node:stream requires ARC')],
    ['constants', { kind: 'builtin_val', op: 'zlib_constants' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeBufferModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['Buffer', { kind: 'builtin_ctor', name: 'Buffer' }],
    ['Blob', { kind: 'builtin_ctor', name: 'Blob' }],
    ['File', { kind: 'builtin_ctor', name: 'File' }],
    ['atob', fn('global_atob', 1)],
    ['btoa', fn('global_btoa', 1)],
    ['kMaxLength', { kind: 'builtin_val', op: 'buffer_kMaxLength' }],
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
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTimersPromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['setTimeout', fn('tp_setTimeout', 3, true, true, 'timers require ARC')],
    ['setImmediate', fn('tp_setImmediate', 2, true, true, 'timers require ARC')],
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
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['performance', { kind: 'namespace', exports: perf }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeStreamPromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['pipeline', fn('stream_pipeline_promise', 64, true, true, 'node:stream requires ARC')],
    ['finished', fn('stream_finished_promise', 2, true, true, 'node:stream requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeStreamModule(): Exports {
  const promises = makeStreamPromisesModule()
  const readableExports: Exports = new Map<string, Binding | null>([
    ['from', fn('stream_readable_from', 2, true, true, 'node:stream requires ARC')],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['Readable', { kind: 'builtin_ctor', name: 'Readable', exports: readableExports }],
    ['Writable', { kind: 'builtin_ctor', name: 'Writable' }],
    ['Duplex', { kind: 'builtin_ctor', name: 'Duplex' }],
    ['Transform', { kind: 'builtin_ctor', name: 'Transform' }],
    ['PassThrough', { kind: 'builtin_ctor', name: 'PassThrough' }],
    ['pipeline', fn('stream_pipeline', 64, true, true, 'node:stream requires ARC')],
    ['finished', fn('stream_finished', 3, true, true, 'node:stream requires ARC')],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeNetModule(): Exports {
  const connectFn = fn('net_connect', 3, true, true, 'node:net requires ARC')
  const root: Exports = new Map<string, Binding | null>([
    ['createServer', fn('net_createServer', 2, true, true, 'node:net requires ARC')],
    ['Server', { kind: 'builtin_ctor', name: 'Server' }],
    ['Socket', { kind: 'builtin_ctor', name: 'Socket' }],
    ['connect', connectFn],
    ['createConnection', connectFn],
    ['isIP', fn('net_isIP', 1, false)],
    ['isIPv4', fn('net_isIPv4', 1, false)],
    ['isIPv6', fn('net_isIPv6', 1, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeDgramModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['createSocket', fn('dgram_createSocket', 2, true, true, 'node:dgram requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeDnsPromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['lookup', fn('dns_lookup_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolve', fn('dns_resolve_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolve4', fn('dns_resolve4_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolve6', fn('dns_resolve6_promise', 1, true, true, 'node:dns requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeDnsModule(): Exports {
  const promises = makeDnsPromisesModule()
  const root: Exports = new Map<string, Binding | null>([
    ['lookup', fn('dns_lookup', 3, true, true, 'node:dns requires ARC')],
    ['resolve', fn('dns_resolve', 3, true, true, 'node:dns requires ARC')],
    ['resolve4', fn('dns_resolve4', 2, true, true, 'node:dns requires ARC')],
    ['resolve6', fn('dns_resolve6', 2, true, true, 'node:dns requires ARC')],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeStreamWebModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['ReadableStream', { kind: 'builtin_ctor', name: 'ReadableStream' }],
    ['WritableStream', { kind: 'builtin_ctor', name: 'WritableStream' }],
    ['TransformStream', { kind: 'builtin_ctor', name: 'TransformStream' }],
    ['CompressionStream', { kind: 'builtin_ctor', name: 'CompressionStream' }],
    ['DecompressionStream', { kind: 'builtin_ctor', name: 'DecompressionStream' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeReadlinePromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    [
      'createInterface',
      fn('rl_createInterface_promises', 2, true, true, 'node:readline requires ARC'),
    ],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeReadlineModule(): Exports {
  const promises = makeReadlinePromisesModule()
  const root: Exports = new Map<string, Binding | null>([
    ['createInterface', fn('rl_createInterface', 2, true, true, 'node:readline requires ARC')],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeHttpsModule(): Exports {
  const arcMsg = 'node:https requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['request', fn('https_request', 3, true, true, arcMsg)],
    ['get', fn('https_get', 3, true, true, arcMsg)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeModuleBuiltin(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['builtinModules', { kind: 'builtin_val', op: 'mod_builtinModules' }],
    ['isBuiltin', fn('mod_isBuiltin', 1, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTtyModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([['isatty', fn('tty_isatty', 1, false)]])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeConsoleModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['Console', { kind: 'builtin_ctor', name: 'Console' }],
    ['log', fn('console_log', 64, false)],
    ['info', fn('console_info', 64, false)],
    ['debug', fn('console_debug', 64, false)],
    ['warn', fn('console_warn', 64, false)],
    ['error', fn('console_error', 64, false)],
    ['assert', fn('console_assert', 64, false)],
    ['dir', fn('console_dir', 2, false)],
    ['time', fn('console_time', 1, false)],
    ['timeLog', fn('console_timeLog', 64, false)],
    ['timeEnd', fn('console_timeEnd', 1, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makePunycodeModule(): Exports {
  const ucs2: Exports = new Map<string, Binding | null>([
    ['decode', fn('punycode_ucs2_decode', 1)],
    ['encode', fn('punycode_ucs2_encode', 1)],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['version', { kind: 'builtin_val', op: 'punycode_version' }],
    ['encode', fn('punycode_encode', 1)],
    ['decode', fn('punycode_decode', 1)],
    ['toASCII', fn('punycode_toASCII', 1)],
    ['toUnicode', fn('punycode_toUnicode', 1)],
    ['ucs2', { kind: 'namespace', exports: ucs2 }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeStreamConsumersModule(): Exports {
  const msg = 'node:stream/consumers requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['text', fn('sc_text', 1, true, true, msg)],
    ['json', fn('sc_json', 1, true, true, msg)],
    ['buffer', fn('sc_buffer', 1, true, true, msg)],
    ['arrayBuffer', fn('sc_arrayBuffer', 1, true, true, msg)],
    ['blob', fn('sc_blob', 1, true, true, msg)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeDiagnosticsChannelModule(): Exports {
  const msg = 'node:diagnostics_channel requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['channel', fn('dc_channel', 1, true, true, msg)],
    ['hasSubscribers', fn('dc_hasSubscribers', 1, true, true, msg)],
    ['subscribe', fn('dc_subscribe', 2, true, true, msg)],
    ['unsubscribe', fn('dc_unsubscribe', 2, true, true, msg)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeAsyncHooksModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['AsyncLocalStorage', { kind: 'builtin_ctor', name: 'AsyncLocalStorage' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

const constantNames = [
  'F_OK',
  'R_OK',
  'W_OK',
  'X_OK',
  'O_RDONLY',
  'O_WRONLY',
  'O_RDWR',
  'O_CREAT',
  'O_EXCL',
  'O_TRUNC',
  'O_APPEND',
  'COPYFILE_EXCL',
  'COPYFILE_FICLONE',
  'COPYFILE_FICLONE_FORCE',
  'S_IFMT',
  'S_IFREG',
  'S_IFDIR',
  'S_IFLNK',
  'ENOENT',
  'EACCES',
  'EEXIST',
  'EINVAL',
  'EAGAIN',
  'EPIPE',
  'ECONNREFUSED',
  'ETIMEDOUT',
  'EADDRINUSE',
  'ECONNRESET',
  'EISDIR',
  'ENOTDIR',
  'ENOTEMPTY',
  'EPERM',
  'EBADF',
  'EBUSY',
  'EMFILE',
  'ENOSPC',
  'EROFS',
  'SIGHUP',
  'SIGINT',
  'SIGQUIT',
  'SIGILL',
  'SIGABRT',
  'SIGFPE',
  'SIGKILL',
  'SIGSEGV',
  'SIGTERM',
  'SIGBREAK',
  'SIGWINCH',
  'SSL_OP_NO_SSLv2',
  'SSL_OP_NO_SSLv3',
  'SSL_OP_NO_TLSv1',
  'SSL_OP_NO_TLSv1_1',
  'SSL_OP_NO_TLSv1_2',
  'SSL_OP_NO_TLSv1_3',
  'TLS1_VERSION',
  'TLS1_1_VERSION',
  'TLS1_2_VERSION',
  'TLS1_3_VERSION',
  'RSA_PKCS1_PADDING',
  'RSA_NO_PADDING',
  'RSA_PKCS1_OAEP_PADDING',
  'RSA_PKCS1_PSS_PADDING',
]

function makeConstantsModule(): Exports {
  const root: Exports = new Map<string, Binding | null>()
  for (const k of constantNames) root.set(k, { kind: 'builtin_val', op: 'constants_all', prop: k })
  root.set('default', { kind: 'builtin_val', op: 'constants_all' })
  return root
}

function makeWorkerThreadsModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['isMainThread', { kind: 'builtin_val', op: 'wt_isMainThread' }],
    ['threadId', { kind: 'builtin_val', op: 'wt_threadId' }],
    ['MessageChannel', { kind: 'builtin_ctor', name: 'MessageChannel' }],
    ['MessagePort', { kind: 'builtin_ctor', name: 'MessagePort' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTlsModule(): Exports {
  const msg = 'node:tls requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['connect', fn('tls_connect', 3, true, true, msg)],
    ['TLSSocket', { kind: 'builtin_ctor', name: 'TLSSocket' }],
    ['rootCertificates', { kind: 'builtin_val', op: 'tls_rootCertificates' }],
    ['DEFAULT_MIN_VERSION', { kind: 'builtin_val', op: 'tls_defaultMinVersion' }],
    ['DEFAULT_MAX_VERSION', { kind: 'builtin_val', op: 'tls_defaultMaxVersion' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeTestModule(): Exports {
  const msg = 'node:test requires ARC'
  const testCall = fn('test_run', 3, true, true, msg)
  const descCall = fn('test_describe', 3, true, true, msg)
  const testNs: Binding = {
    kind: 'namespace',
    call: testCall,
    exports: new Map([
      ['skip', fn('test_run_skip', 3, true, true, msg)],
      ['todo', fn('test_run_todo', 3, true, true, msg)],
    ]),
  }
  const descNs: Binding = {
    kind: 'namespace',
    call: descCall,
    exports: new Map([
      ['skip', fn('test_describe_skip', 3, true, true, msg)],
      ['todo', fn('test_describe_todo', 3, true, true, msg)],
    ]),
  }
  const root: Exports = new Map<string, Binding | null>([
    ['test', testNs],
    ['it', testNs],
    ['describe', descNs],
    ['suite', descNs],
    ['skip', fn('test_run_skip', 3, true, true, msg)],
    ['todo', fn('test_run_todo', 3, true, true, msg)],
    ['before', fn('test_before', 1, true, true, msg)],
    ['after', fn('test_after', 1, true, true, msg)],
    ['beforeEach', fn('test_beforeEach', 1, true, true, msg)],
    ['afterEach', fn('test_afterEach', 1, true, true, msg)],
  ])
  root.set('default', { kind: 'namespace', exports: root, call: testCall })
  return root
}

export function resolveExtraBuiltinModule(name: string): Exports | null {
  if (name === 'events') return makeEventsModule()
  if (name === 'assert') return makeAssertModule(false)
  if (name === 'assert/strict') return makeAssertModule(true)
  if (name === 'util') return makeUtilModule()
  if (name === 'util/types') return makeUtilTypesModule()
  if (name === 'querystring') return makeQuerystringModule()
  if (name === 'zlib') return makeZlibModule()
  if (name === 'buffer') return makeBufferModule()
  if (name === 'string_decoder') return makeStringDecoderModule()
  if (name === 'child_process') return makeChildProcessModule()
  if (name === 'timers') return makeTimersModule()
  if (name === 'timers/promises') return makeTimersPromisesModule()
  if (name === 'perf_hooks') return makePerfHooksModule()
  if (name === 'stream') return makeStreamModule()
  if (name === 'stream/promises') return makeStreamPromisesModule()
  if (name === 'stream/consumers') return makeStreamConsumersModule()
  if (name === 'stream/web') return makeStreamWebModule()
  if (name === 'net') return makeNetModule()
  if (name === 'dgram') return makeDgramModule()
  if (name === 'dns') return makeDnsModule()
  if (name === 'dns/promises') return makeDnsPromisesModule()
  if (name === 'readline') return makeReadlineModule()
  if (name === 'readline/promises') return makeReadlinePromisesModule()
  if (name === 'https') return makeHttpsModule()
  if (name === 'module') return makeModuleBuiltin()
  if (name === 'tty') return makeTtyModule()
  if (name === 'console') return makeConsoleModule()
  if (name === 'punycode') return makePunycodeModule()
  if (name === 'diagnostics_channel') return makeDiagnosticsChannelModule()
  if (name === 'async_hooks') return makeAsyncHooksModule()
  if (name === 'constants') return makeConstantsModule()
  if (name === 'worker_threads') return makeWorkerThreadsModule()
  if (name === 'tls') return makeTlsModule()
  if (name === 'node:test') return makeTestModule()
  return null
}
