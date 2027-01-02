import type { CallExpression, MemberExpression, Node } from 'oxc-parser'
import { callbackArity, type IR } from '../midend/ir.ts'
import { importedCtorNewOps } from '../midend/ir-tables.ts'
import type { Exports } from './modules.ts'
import { resolveBuiltinModule, wrapBuiltinFn } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

const importedCtorNewOpMap = new Map<string, readonly [string, string | null]>(
  importedCtorNewOps.map(([name, op, arcMsg]) => [name, [op, arcMsg]]),
)

function makeUniqueCtorFn(env: ScopeEnv, name: string): IR {
  const key = `ctor_${name}`
  let id = env.state.builtinWrappers.get(key)
  if (id === undefined) {
    id = ++env.state.nextId
    env.state.all[id] = [0, 0, [['return', ['builtin', 'noop_ctor', ['spread', ['rest', 0]]]]]]
    env.state.builtinWrappers.set(key, id)
  }
  return ['named', id, 0]
}

export function materializeBuiltinCtor(env: ScopeEnv, site: Node, name: string): IR {
  if (name === 'Buffer') {
    const bufFns: IR[] = []
    for (const m of 'from alloc allocUnsafe allocUnsafeSlow concat isBuffer isEncoding byteLength compare of'.split(
      ' ',
    )) {
      env.state.objectMethods.add(m)
      bufFns.push(
        ['str', m],
        wrapBuiltinFn(env, site, {
          kind: 'builtin_fn',
          op: `buffer_${m}`,
          arity: 1,
          throws: true,
          needsArc: false,
        }),
      )
    }
    bufFns.push(['str', 'prototype'], ['builtin', 'proto_object'])
    return ['object', ...bufFns]
  }

  if (name === 'EventEmitter' || name === 'Stream') {
    const isStream = name === 'Stream'
    const ctorFn = isStream
      ? makeUniqueCtorFn(env, 'Stream')
      : wrapBuiltinFn(env, site, {
          kind: 'builtin_fn',
          op: 'events_emitter_new',
          arity: 0,
          throws: true,
          needsArc: true,
          arcMsg: 'EventEmitter requires ARC',
        })
    const key = isStream ? 'stream_ctor_init' : 'events_emitter_ctor_init'
    let initId = env.state.builtinWrappers.get(key)
    if (initId === undefined) {
      initId = ++env.state.nextId
      env.state.all[initId] = [
        0,
        1,
        [
          ['init', 0, ctorFn],
          ['write', ['local', 0], ['str', 'prototype'], ['builtin', 'events_emitter_proto']],
          ['return', ['local', 0]],
        ],
      ]
      env.state.builtinWrappers.set(key, initId)
    }
    return ['call', initId]
  }

  if (name === 'StringDecoder' && !env.state.noArc) {
    return ['builtin', 'string_decoder_ctor']
  }

  const ctorSpec = importedCtorNewOpMap.get(name)

  if (ctorSpec) {
    const [op, arcMsg] = ctorSpec
    if (arcMsg && env.state.noArc) {
      return makeUniqueCtorFn(env, name)
    }
    return wrapBuiltinFn(env, site, {
      kind: 'builtin_fn',
      op,
      arity: 1,
      throws: true,
      needsArc: arcMsg !== null,
      arcMsg: arcMsg ?? undefined,
    })
  }

  return makeUniqueCtorFn(env, name)
}

export function materializeNamespace(
  env: ScopeEnv,
  site: Node,
  exports: Exports,
  seen = new Set<Exports>(),
): IR {
  const argvBinding = exports.get('argv')

  if (argvBinding?.kind === 'builtin_val' && argvBinding.op === 'process_argv') {
    return ['builtin', 'process_object']
  }

  if (seen.has(exports)) {
    return ['object']
  }

  seen.add(exports)
  const entries: IR[] = []

  for (const [k, b] of exports) {
    if (!b || k === 'default') {
      continue
    }
    if (b.kind === 'builtin_fn') {
      if (b.needsArc && env.state.noArc) {
        continue
      }
      env.state.objectMethods.add(k)
      entries.push(['str', k], wrapBuiltinFn(env, site, b))
    } else if (b.kind === 'builtin_val') {
      const valIr: IR = b.prop ? ['get', ['builtin', b.op], ['str', b.prop]] : ['builtin', b.op]
      entries.push(['str', k], valIr)
    } else if (b.kind === 'fn') {
      env.state.objectMethods.add(k)
      entries.push(['str', k], ['named', b.id, callbackArity(b.n.params)])
    } else if (b.kind === 'value') {
      entries.push(['str', k], ['global', b.id])
    } else if (b.kind === 'namespace') {
      entries.push(['str', k], materializeNamespace(env, site, b.exports, seen))
    } else if (b.kind === 'builtin_ctor') {
      entries.push(['str', k], materializeBuiltinCtor(env, site, b.name))
    }
  }

  return ['object', ...entries]
}

export function materializeDynamicImportNamespace(env: ScopeEnv, site: Node, exports: Exports): IR {
  const base = materializeNamespace(env, site, exports)
  if (base[0] !== 'object') {
    return base
  }
  const def = exports.get('default')
  if (def?.kind === 'value') {
    return [...base, ['str', 'default'], ['global', def.id]]
  }
  if (def?.kind === 'fn') {
    env.state.objectMethods.add('default')
    return [...base, ['str', 'default'], ['named', def.id, callbackArity(def.n.params)]]
  }
  return base
}

export function isProcessEnvMember(env: ScopeEnv, n: MemberExpression): boolean {
  if (n.computed || n.property.type !== 'Identifier' || n.property.name !== 'env') {
    return false
  }
  if (env.builtin(n.object, 'process')) {
    return true
  }
  const b = env.namespace(n)
  return b?.kind === 'builtin_val' && b.op === 'process_env'
}

export function lowerProcessMember(
  env: ScopeEnv,
  n: MemberExpression,
  expr: (env: ScopeEnv, x: Node | null) => IR,
): IR | null {
  const obj = n.object

  if (obj.type === 'MemberExpression' && isProcessEnvMember(env, obj)) {
    if (n.property.type === 'PrivateIdentifier') {
      env.unit.fail(n)
    }
    const key: IR = n.computed ? expr(env, n.property) : ['str', n.property.name]
    return ['builtin', 'process_env_get', key]
  }

  if (
    obj.type === 'MemberExpression' &&
    env.builtin(obj.object, 'process') &&
    !obj.computed &&
    obj.property.type === 'Identifier' &&
    obj.property.name === 'argv' &&
    n.computed &&
    n.property.type === 'Literal' &&
    typeof n.property.value === 'number' &&
    Number.isSafeInteger(n.property.value) &&
    n.property.value >= 2
  ) {
    return ['argv', n.property.value - 1]
  }

  if (
    obj.type === 'MemberExpression' &&
    !obj.computed &&
    obj.property.type === 'Identifier' &&
    env.builtin(obj.object, 'process') &&
    (obj.property.name === 'stdin' ||
      obj.property.name === 'stdout' ||
      obj.property.name === 'stderr') &&
    !n.computed &&
    n.property.type === 'Identifier' &&
    (n.property.name === 'isTTY' ||
      ((obj.property.name === 'stdout' || obj.property.name === 'stderr') &&
        (n.property.name === 'columns' || n.property.name === 'rows')))
  ) {
    return ['builtin', `process_${obj.property.name}_${n.property.name}`]
  }

  if (env.builtin(obj, 'process') && !n.computed && n.property.type === 'Identifier') {
    const prop = n.property.name
    if (prop === 'exitCode') {
      return ['builtin', 'process_get_exitCode']
    }
    if (
      prop === 'defaultApp' ||
      prop === 'type' ||
      prop === 'browser' ||
      prop === '__nwjs' ||
      prop === 'noDeprecation' ||
      prop === 'throwDeprecation' ||
      prop === 'traceDeprecation'
    ) {
      return ['undefined']
    }

    if (prop === 'connected') {
      return ['builtin', 'process_connected']
    }
    if (prop === 'send') {
      return ['builtin', 'process_get_send']
    }
    if (prop === 'getBuiltinModule') {
      return ['named', getBuiltinModuleDynId(env, n), 1]
    }
    if (prop === 'stdin' || prop === 'stdout' || prop === 'stderr') {
      return ['get', ['builtin', 'process_object'], ['str', prop]]
    }
    if (
      [
        'cwd',
        'chdir',
        'exit',
        'nextTick',
        'uptime',
        'hrtime',
        'memoryUsage',
        'cpuUsage',
        'resourceUsage',
        'emitWarning',
        'kill',
        'umask',
        'abort',
        'binding',
        'dlopen',
        'setSourceMapsEnabled',
      ].includes(prop)
    ) {
      return wrapBuiltinFn(env, n, {
        kind: 'builtin_fn',
        op: `process_${prop}`,
        arity: ({ cwd: 0, uptime: 0, abort: 0, dlopen: 2 } as Record<string, number>)[prop] ?? 1,
        throws: true,
        needsArc: prop === 'nextTick' || prop === 'dlopen',
        arcMsg: prop === 'dlopen' ? 'process.dlopen requires ARC' : undefined,
      })
    }
    if (
      [
        'argv',
        'argv0',
        'execArgv',
        'env',
        'platform',
        'arch',
        'pid',
        'ppid',
        'version',
        'versions',
        'release',
        'features',
        'execPath',
        'title',
        'allowedNodeEnvironmentFlags',
        'sourceMapsEnabled',
      ].includes(prop)
    ) {
      return ['builtin', `process_${prop}`]
    }
    if (procEvents.has(prop)) {
      return wrapBuiltinFn(env, n, {
        kind: 'builtin_fn',
        op: `process_${prop}`,
        arity:
          ({ eventNames: 0, listeners: 1, listenerCount: 1 } as Record<string, number>)[prop] ?? 2,
        throws: true,
        needsArc: true,
        arcMsg: 'process events require ARC',
      })
    }
    env.unit.fail(n, `unsupported process.${prop}`)
  }

  return null
}

function getBuiltinModuleDynId(env: ScopeEnv, site: Node): number {
  const key = 'process_get_builtin_module_dyn'
  let id = env.state.builtinWrappers.get(key)
  if (id === undefined) {
    id = ++env.state.nextId
    const stmts: IR[] = [['init', 0, ['parameter', 0]]]
    for (const m of DYNAMIC_BUILTIN_MODULES) {
      const mod = resolveBuiltinModule(m)
      if (!mod) {
        continue
      }
      stmts.push([
        'if',
        [
          'lazy',
          '||',
          ['===', ['local', 0], ['str', m]],
          ['===', ['local', 0], ['str', `node:${m}`]],
        ],
        ['return', materializeNamespace(env, site, mod)],
      ])
    }
    stmts.push(['return', ['undefined']])
    env.state.all[id] = [1, 1, stmts]
    env.state.builtinWrappers.set(key, id)
  }
  return id
}

const DYNAMIC_BUILTIN_MODULES =
  'crypto buffer util path path/posix path/win32 url os events fs querystring string_decoder'.split(
    ' ',
  )

const procEvents = new Set([
  'on',
  'addListener',
  'once',
  'prependListener',
  'prependOnceListener',
  'off',
  'removeListener',
  'removeAllListeners',
  'emit',
  'listenerCount',
  'listeners',
  'eventNames',
])

export function lowerProcessCall(
  env: ScopeEnv,
  n: CallExpression,
  c: MemberExpression,
  evalArgs: () => IR[],
): IR | null {
  if (c.computed || c.property.type !== 'Identifier') {
    return null
  }

  const name = c.property.name

  if (env.builtin(c.object, 'process')) {
    if (name === 'nextTick') {
      if (env.state.noArc) {
        env.unit.fail(n, 'process.nextTick requires ARC')
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', 'process_nextTick', ...evalArgs()]
    }
    if (name === 'getBuiltinModule') {
      const arg0 = n.arguments[0]
      if (!arg0) {
        return ['undefined']
      }
      if (arg0.type === 'Literal' && typeof arg0.value === 'string') {
        const mod = resolveBuiltinModule(arg0.value)
        return mod ? materializeNamespace(env, n, mod) : ['undefined']
      }
      const id = getBuiltinModuleDynId(env, n)
      const args = evalArgs()
      return args.length ? ['call', id, args[0]] : ['undefined']
    }

    if (name === 'setUncaughtExceptionCaptureCallback') {
      if (env.state.noArc) {
        env.unit.fail(n, 'process uncaught capture requires ARC')
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', 'process_setUncaughtExceptionCaptureCallback', ...evalArgs()]
    }
    if (
      name === 'cwd' ||
      name === 'chdir' ||
      name === 'hrtime' ||
      name === 'cpuUsage' ||
      name === 'emitWarning' ||
      name === 'loadEnvFile' ||
      name === 'kill' ||
      name === 'umask' ||
      name === 'setSourceMapsEnabled'
    ) {
      env.state.control = env.state.exceptions = true
      return ['builtin', `process_${name}`, ...evalArgs()]
    }
    if (
      name === 'exit' ||
      name === 'abort' ||
      name === 'uptime' ||
      name === 'memoryUsage' ||
      name === 'resourceUsage' ||
      name === 'availableMemory' ||
      name === 'constrainedMemory' ||
      name === 'getActiveResourcesInfo' ||
      name === 'hasUncaughtExceptionCaptureCallback'
    ) {
      return ['builtin', `process_${name}`, ...evalArgs()]
    }

    if (name === 'send' || name === 'disconnect') {
      if (env.state.noArc) {
        env.unit.fail(n, `process.${name} requires ARC`)
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', `process_${name}`, ...evalArgs()]
    }
    if (procEvents.has(name)) {
      if (env.state.noArc) {
        env.unit.fail(n, 'process events require ARC')
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', `process_${name}`, ...evalArgs()]
    }

    if (name === 'binding') {
      env.state.control = env.state.exceptions = true
      return ['builtin', 'process_binding', ...evalArgs()]
    }
    if (name === 'dlopen') {
      if (env.state.noArc) {
        env.unit.fail(n, 'process.dlopen requires ARC')
      }
      env.state.control = env.state.exceptions = true
      return ['builtin', 'process_dlopen', ...evalArgs()]
    }
    env.unit.fail(n, `unsupported process.${name}`)
  }

  if (
    c.object.type === 'MemberExpression' &&
    !c.object.computed &&
    c.object.property.type === 'Identifier' &&
    env.builtin(c.object.object, 'process')
  ) {
    const sub = c.object.property.name
    if (sub === 'hrtime') {
      if (name !== 'bigint') {
        env.unit.fail(n, `unsupported process.hrtime.${name}`)
      }
      return ['builtin', 'process_hrtime_bigint', ...evalArgs()]
    }
    if (sub === 'memoryUsage') {
      if (name !== 'rss') {
        env.unit.fail(n, `unsupported process.memoryUsage.${name}`)
      }
      return ['builtin', 'process_memoryUsage_rss', ...evalArgs()]
    }
    if (sub === 'stdout' || sub === 'stderr') {
      if (name !== 'write' && name !== 'hasColors') {
        env.unit.fail(n, `unsupported process.${sub}.${name}`)
      }
      return ['builtin', `process_${sub}_${name}`, ...evalArgs()]
    }
  }

  return null
}
