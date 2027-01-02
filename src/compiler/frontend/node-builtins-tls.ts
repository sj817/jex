import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'
import { constantNames } from './node-constants-names.ts'

function fn(
  op: string,
  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function makeModuleBuiltin(): Exports {
  const smCtor: Binding = { kind: 'builtin_ctor', name: 'SourceMap' }

  const root: Exports = new Map<string, Binding | null>([
    ['builtinModules', { kind: 'builtin_val', op: 'mod_builtinModules' }],
    ['isBuiltin', fn('mod_isBuiltin', 1, false)],
    ['findPackageJSON', fn('mod_findPackageJSON', 2)],
    ['createRequire', fn('mod_createRequire', 1, true, true, 'runtime createRequire requires ARC')],
    ['_extensions', { kind: 'builtin_val', op: 'mod_extensions' }],
    ['_cache', { kind: 'builtin_val', op: 'mod_cache' }],
    ['wrapper', { kind: 'builtin_val', op: 'mod_wrapper' }],
    ['wrap', fn('mod_wrap', 1, false)],
    ['_nodeModulePaths', fn('mod_nodeModulePaths', 1)],
    ['_resolveFilename', fn('mod_resolveFilename', 4)],
    ['syncBuiltinESMExports', fn('mod_syncBuiltinESMExports', 0, false)],
    ['constants', { kind: 'builtin_val', op: 'mod_constants' }],
    ['enableCompileCache', fn('mod_enableCompileCache', 1)],
    ['getCompileCacheDir', fn('mod_getCompileCacheDir', 0, false)],
    ['flushCompileCache', fn('mod_flushCompileCache', 0, false)],
    ['findSourceMap', fn('mod_findSourceMap', 1, false)],
    ['SourceMap', smCtor],
    ['stripTypeScriptTypes', fn('mod_stripTypeScriptTypes', 2)],
    ['registerHooks', fn('mod_registerHooks', 1, true, true, 'module.registerHooks requires ARC')],
    ['register', fn('mod_register', 3)],
  ])
  const ctor: Binding = { kind: 'builtin_ctor', name: 'NodeModule', exports: root }
  root.set('Module', ctor)
  root.set('default', ctor)

  return root
}

function makeTtyModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['isatty', fn('tty_isatty', 1, false)],
    ['ReadStream', { kind: 'builtin_ctor', name: 'TtyReadStream' }],
    ['WriteStream', { kind: 'builtin_ctor', name: 'TtyWriteStream' }],
  ])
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
    ['count', fn('console_count', 1, false)],
    ['countReset', fn('console_countReset', 1, false)],
    ['group', fn('console_group', 64, false)],
    ['groupCollapsed', fn('console_groupCollapsed', 64, false)],
    ['groupEnd', fn('console_groupEnd', 0, false)],
    ['table', fn('console_table', 2, false)],
    ['clear', fn('console_clear', 0, false)],
    ['trace', fn('console_trace', 64, false)],
    ['dirxml', fn('console_dirxml', 64, false)],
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
    ['bytes', fn('sc_bytes', 1, true, true, msg)],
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
    ['tracingChannel', fn('dc_tracingChannel', 1, true, true, msg)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeAsyncHooksModule(): Exports {
  const arcMsg = 'node:async_hooks requires ARC'
  const alsExports: Exports = new Map<string, Binding | null>([
    ['snapshot', fn('als_snapshot', 0, true, true, arcMsg)],
    ['bind', fn('als_bind', 1, true, true, arcMsg)],
  ])
  const resExports: Exports = new Map<string, Binding | null>([
    ['bind', fn('als_resource_bind', 3, true, true, arcMsg)],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['AsyncLocalStorage', { kind: 'builtin_ctor', name: 'AsyncLocalStorage', exports: alsExports }],
    ['AsyncResource', { kind: 'builtin_ctor', name: 'AsyncResource', exports: resExports }],
    ['createHook', fn('als_createHook', 1, true, true, arcMsg)],
    ['executionAsyncId', fn('als_executionAsyncId', 0, false)],
    ['triggerAsyncId', fn('als_triggerAsyncId', 0, false)],
    ['executionAsyncResource', fn('als_executionAsyncResource', 0, false)],
    ['asyncWrapProviders', { kind: 'builtin_val', op: 'als_asyncWrapProviders' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeConstantsModule(): Exports {
  const root: Exports = new Map<string, Binding | null>()
  for (const k of constantNames) {
    root.set(k, { kind: 'builtin_val', op: 'constants_all', prop: k })
  }
  root.set('default', { kind: 'builtin_val', op: 'constants_all' })
  return root
}

function makeWorkerThreadsModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['isMainThread', { kind: 'builtin_val', op: 'wt_isMainThread' }],
    ['threadId', { kind: 'builtin_val', op: 'wt_threadId' }],
    ['Worker', { kind: 'builtin_ctor', name: 'Worker' }],
    ['workerData', { kind: 'builtin_val', op: 'wt_workerData' }],
    ['parentPort', { kind: 'builtin_val', op: 'wt_parentPort' }],
    ['resourceLimits', { kind: 'builtin_val', op: 'wt_resourceLimits' }],
    ['SHARE_ENV', { kind: 'builtin_val', op: 'wt_SHARE_ENV' }],
    ['MessageChannel', { kind: 'builtin_ctor', name: 'MessageChannel' }],
    ['MessagePort', { kind: 'builtin_ctor', name: 'MessagePort' }],
    ['BroadcastChannel', { kind: 'builtin_ctor', name: 'BroadcastChannel' }],
    ['getEnvironmentData', fn('wt_getEnvironmentData', 1, false)],
    [
      'setEnvironmentData',
      fn('wt_setEnvironmentData', 2, true, true, 'worker_threads.setEnvironmentData requires ARC'),
    ],
    [
      'receiveMessageOnPort',
      fn(
        'wt_receiveMessageOnPort',
        1,
        true,
        true,
        'worker_threads.receiveMessageOnPort requires ARC',
      ),
    ],
    ['markAsUncloneable', fn('wt_markAsUncloneable', 1, false)],
    ['markAsUntransferable', fn('wt_markAsUntransferable', 1, false)],
    ['isMarkedAsUntransferable', fn('wt_isMarkedAsUntransferable', 1, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeTlsModule(): Exports {
  const msg = 'node:tls requires ARC'

  const root: Exports = new Map<string, Binding | null>([
    ['createServer', fn('tls_createServer', 2, true, true, msg)],
    ['Server', { kind: 'builtin_ctor', name: 'TlsServer' }],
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
      ['only', fn('test_run_only', 3, true, true, msg)],
      ['expectFailure', fn('test_run_expectFailure', 3, true, true, msg)],
    ]),
  }
  const descNs: Binding = {
    kind: 'namespace',
    call: descCall,
    exports: new Map([
      ['skip', fn('test_describe_skip', 3, true, true, msg)],
      ['todo', fn('test_describe_todo', 3, true, true, msg)],
      ['only', fn('test_describe_only', 3, true, true, msg)],
      ['expectFailure', fn('test_describe_expectFailure', 3, true, true, msg)],
    ]),
  }
  const root: Exports = new Map<string, Binding | null>([
    ['test', testNs],
    ['it', testNs],
    ['describe', descNs],
    ['suite', descNs],
    ['skip', fn('test_run_skip', 3, true, true, msg)],
    ['todo', fn('test_run_todo', 3, true, true, msg)],
    ['only', fn('test_run_only', 3, true, true, msg)],
    ['expectFailure', fn('test_run_expectFailure', 3, true, true, msg)],
    ['before', fn('test_before', 1, true, true, msg)],
    ['after', fn('test_after', 1, true, true, msg)],
    ['beforeEach', fn('test_beforeEach', 1, true, true, msg)],
    ['afterEach', fn('test_afterEach', 1, true, true, msg)],
    [
      'snapshot',
      {
        kind: 'namespace',
        exports: new Map<string, Binding | null>([
          [
            'setDefaultSnapshotSerializers',
            fn('test_snapshot_setDefaultSerializers', 1, true, true, msg),
          ],
          ['setResolveSnapshotPath', fn('test_snapshot_setResolvePath', 1, true, true, msg)],
        ]),
      },
    ],
    [
      'mock',
      {
        kind: 'namespace',
        exports: new Map<string, Binding | null>([
          ['fn', fn('test_mock_fn', 3, true, true, msg)],
          ['method', fn('test_mock_method', 4, true, true, msg)],
          ['reset', fn('test_mock_reset', 0, true, true, msg)],
          ['restoreAll', fn('test_mock_restoreAll', 0, true, true, msg)],
        ]),
      },
    ],
  ])
  root.set('default', { kind: 'namespace', exports: root, call: testCall })

  return root
}

function makeTestReportersModule(): Exports {
  const msg = 'node:test requires ARC'
  const specFn = fn('test_rep_spec', 1, true, true, msg)
  const root: Exports = new Map<string, Binding | null>([
    ['tap', fn('test_rep_tap', 1, true, true, msg)],
    ['dot', fn('test_rep_dot', 1, true, true, msg)],
    ['spec', { kind: 'builtin_ctor', name: 'TestSpecReporter', call: specFn }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeV8Module(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['serialize', fn('v8_serialize', 1)],
    ['deserialize', fn('v8_deserialize', 1)],
    ['getHeapStatistics', fn('v8_getHeapStatistics', 0, false)],
    ['getHeapSpaceStatistics', fn('v8_getHeapSpaceStatistics', 0, false)],
    ['cachedDataVersionTag', fn('v8_cachedDataVersionTag', 0, false)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeSqliteModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['DatabaseSync', { kind: 'builtin_ctor', name: 'DatabaseSync' }],
    ['StatementSync', { kind: 'builtin_ctor', name: 'StatementSync' }],
    ['Session', { kind: 'builtin_ctor', name: 'Session' }],
    ['backup', fn('sqlite_backup', 3, true, true, 'sqlite.backup requires ARC')],
    ['constants', { kind: 'builtin_val', op: 'sqlite_constants' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

export function resolveTlsBuiltinModule(name: string): Exports | null {
  if (name === 'stream/consumers') {
    return makeStreamConsumersModule()
  }
  if (name === 'module') {
    return makeModuleBuiltin()
  }
  if (name === 'tty') {
    return makeTtyModule()
  }
  if (name === 'console') {
    return makeConsoleModule()
  }
  if (name === 'punycode') {
    return makePunycodeModule()
  }
  if (name === 'diagnostics_channel') {
    return makeDiagnosticsChannelModule()
  }
  if (name === 'async_hooks') {
    return makeAsyncHooksModule()
  }
  if (name === 'constants') {
    return makeConstantsModule()
  }
  if (name === 'worker_threads') {
    return makeWorkerThreadsModule()
  }
  if (name === 'tls') {
    return makeTlsModule()
  }
  if (name === 'v8') {
    return makeV8Module()
  }
  if (name === 'node:test') {
    return makeTestModule()
  }
  if (name === 'node:test/reporters') {
    return makeTestReportersModule()
  }
  if (name === 'node:sqlite') {
    return makeSqliteModule()
  }
  if (name === 'jex:ffi' || name === 'node:ffi') {
    const root: Exports = new Map<string, Binding | null>([
      ['dlopen', fn('ffi_dlopen', 2, true)],
      ['callSymbol', fn('ffi_callSymbol', 4, true)],
      ['close', fn('ffi_close', 1, false)],
    ])
    root.set('default', { kind: 'namespace', exports: root })
    return root
  }

  return null
}
