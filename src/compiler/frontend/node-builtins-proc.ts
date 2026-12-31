import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'

function fnBinding(
  op: string,
  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function valBinding(op: string): Binding {
  return { kind: 'builtin_val', op }
}

function makeStdinExports(): Exports {
  const msg = 'process.stdin stream requires ARC'
  return new Map([
    ['isTTY', valBinding('process_stdin_isTTY')],
    ['setEncoding', fnBinding('process_stdin_setEncoding', 1, true, true, msg)],
    ['on', fnBinding('process_stdin_on', 2, true, true, msg)],
    ['addListener', fnBinding('process_stdin_on', 2, true, true, msg)],
    ['once', fnBinding('process_stdin_once', 2, true, true, msg)],
    ['off', fnBinding('process_stdin_off', 2, true, true, msg)],
    ['removeListener', fnBinding('process_stdin_off', 2, true, true, msg)],
    ['removeAllListeners', fnBinding('process_stdin_removeAllListeners', 1, true, true, msg)],
    ['resume', fnBinding('process_stdin_resume', 0, true, true, msg)],
    ['pause', fnBinding('process_stdin_pause', 0, true, true, msg)],
    ['destroy', fnBinding('process_stdin_destroy', 1, true, true, msg)],
  ])
}

function makeOutStreamExports(prefix: 'stdout' | 'stderr'): Exports {
  const noop = fnBinding('process_stdio_event_noop', 2, false, false)
  return new Map([
    ['write', fnBinding(`process_${prefix}_write`, 3)],
    ['isTTY', valBinding(`process_${prefix}_isTTY`)],
    ['columns', valBinding(`process_${prefix}_columns`)],
    ['rows', valBinding(`process_${prefix}_rows`)],
    ['hasColors', fnBinding(`process_${prefix}_hasColors`, 0, false)],
    ['on', noop],
    ['addListener', noop],
    ['once', noop],
    ['off', noop],
    ['removeListener', noop],
    ['removeAllListeners', noop],
    ['emit', noop],
  ])
}

export function makeProcessModule(): Exports {
  const stdin = makeStdinExports()

  const stdout = makeOutStreamExports('stdout')

  const stderr = makeOutStreamExports('stderr')
  const root: Exports = new Map([
    ['argv', valBinding('process_argv')],
    ['argv0', valBinding('process_argv0')],
    ['execArgv', valBinding('process_execArgv')],
    ['env', valBinding('process_env')],
    ['platform', valBinding('process_platform')],
    ['arch', valBinding('process_arch')],
    ['pid', valBinding('process_pid')],
    ['ppid', valBinding('process_ppid')],
    ['version', valBinding('process_version')],
    ['versions', valBinding('process_versions')],
    ['release', valBinding('process_release')],
    ['features', valBinding('process_features')],
    ['execPath', valBinding('process_execPath')],
    ['title', valBinding('process_title')],
    ['defaultApp', valBinding('process_defaultApp')],
    ['type', valBinding('process_defaultApp')],
    ['browser', valBinding('process_defaultApp')],
    ['__nwjs', valBinding('process_defaultApp')],
    ['noDeprecation', valBinding('process_defaultApp')],
    ['throwDeprecation', valBinding('process_defaultApp')],
    ['traceDeprecation', valBinding('process_defaultApp')],
    ['exitCode', valBinding('process_get_exitCode')],
    ['connected', valBinding('process_connected')],
    ['send', fnBinding('process_send', 2, true, true, 'process.send requires ARC')],
    [
      'disconnect',
      fnBinding('process_disconnect', 0, true, true, 'process.disconnect requires ARC'),
    ],
    ['cwd', fnBinding('process_cwd', 0)],
    ['chdir', fnBinding('process_chdir', 1)],
    ['exit', fnBinding('process_exit', 1, false)],
    ['nextTick', fnBinding('process_nextTick', 64, true, true, 'process.nextTick requires ARC')],
    ['uptime', fnBinding('process_uptime', 0, false)],
    ['availableMemory', fnBinding('process_availableMemory', 0, false)],
    ['constrainedMemory', fnBinding('process_constrainedMemory', 0, false)],
    ['emitWarning', fnBinding('process_emitWarning', 3)],
    ['loadEnvFile', fnBinding('process_loadEnvFile', 1)],
    ['kill', fnBinding('process_kill', 2)],
    ['umask', fnBinding('process_umask', 1)],
    ['abort', fnBinding('process_abort', 0, false)],
    ['binding', fnBinding('process_binding', 1)],
    ['dlopen', fnBinding('process_dlopen', 3, true, true, 'process.dlopen requires ARC')],
    ['sourceMapsEnabled', valBinding('process_sourceMapsEnabled')],
    ['setSourceMapsEnabled', fnBinding('process_setSourceMapsEnabled', 2)],
    ['getActiveResourcesInfo', fnBinding('process_getActiveResourcesInfo', 0, false)],
    [
      'setUncaughtExceptionCaptureCallback',
      fnBinding(
        'process_setUncaughtExceptionCaptureCallback',
        1,
        true,
        true,
        'process uncaught capture requires ARC',
      ),
    ],
    [
      'hasUncaughtExceptionCaptureCallback',
      fnBinding('process_hasUncaughtExceptionCaptureCallback', 0, false),
    ],
    ['allowedNodeEnvironmentFlags', valBinding('process_allowedNodeEnvironmentFlags')],
    [
      'hrtime',
      {
        kind: 'namespace',
        call: fnBinding('process_hrtime', 1),
        exports: new Map([['bigint', fnBinding('process_hrtime_bigint', 0, false)]]),
      },
    ],
    [
      'memoryUsage',
      {
        kind: 'namespace',
        call: fnBinding('process_memoryUsage', 0, false),
        exports: new Map([['rss', fnBinding('process_memoryUsage_rss', 0, false)]]),
      },
    ],
    ['cpuUsage', fnBinding('process_cpuUsage', 1)],
    ['resourceUsage', fnBinding('process_resourceUsage', 0, false)],
    ['stdin', { kind: 'namespace', exports: stdin }],
    ['stdout', { kind: 'namespace', exports: stdout }],
    ['stderr', { kind: 'namespace', exports: stderr }],
  ])

  const evMsg = 'process events require ARC'
  const evSpecs: readonly (readonly [string, number])[] = [
    ['on', 2],
    ['addListener', 2],
    ['once', 2],
    ['prependListener', 2],
    ['prependOnceListener', 2],
    ['off', 2],
    ['removeListener', 2],
    ['removeAllListeners', 1],
    ['emit', 64],
    ['listenerCount', 1],
    ['listeners', 1],
    ['eventNames', 0],
  ]

  for (const [evName, arity] of evSpecs) {
    root.set(evName, fnBinding(`process_${evName}`, arity, true, true, evMsg))
  }

  root.set('default', { kind: 'namespace', exports: root })

  return root
}
