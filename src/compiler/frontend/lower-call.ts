import type { CallExpression, MemberExpression, NewExpression, Node } from 'oxc-parser'
import {
  bareNewOnlyNames,
  builtinNewOps,
  errorSubclasses,
  globalCalls,
  type IR,
  importedCtorNewOps,
  intlCtors,
  methods,
  throwingGlobalCalls,
  throwingMethods,
  timerCalls,
} from '../midend/ir.ts'
import { checkNoArcMethod, lowerBuiltinMemberCall } from './lower-builtin.ts'
import { lowerErrorCtorCall, lowerRegexLitMemberCall } from './lower-call-regex.ts'
import { lowerExpr, lowerMember } from './lower-expr.ts'
import { lowerProcessCall } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export const EXTRA_METHODS = new Set(['toLocaleLowerCase', 'toLocaleUpperCase'])
export const ATOMICS_METHODS = new Set([
  'load',
  'store',
  'add',
  'sub',
  'and',
  'or',
  'xor',
  'exchange',
  'compareExchange',
  'isLockFree',
  'wait',
  'notify',
])

function lowerErrorCtor(env: ScopeEnv, callee: Node, args: Node[]): IR | null {
  for (const name of errorSubclasses) {
    if (!env.builtin(callee, name)) {
      continue
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', `error_new_${name}`, ...args.map((a) => lowerExpr(env, a))]
  }
  return null
}

export function lowerNewExpr(env: ScopeEnv, n: NewExpression): IR {
  const errCtor = lowerErrorCtor(env, n.callee, n.arguments)
  if (errCtor) {
    return errCtor
  }

  const args = n.arguments.map((a) => lowerExpr(env, a))
  let callee = n.callee

  while (callee.type === 'TSInstantiationExpression') {
    callee = callee.expression
  }

  if (
    callee.type === 'MemberExpression' &&
    !callee.computed &&
    callee.property.type === 'Identifier' &&
    env.builtin(callee.object, 'Intl')
  ) {
    const op = intlCtors.get(callee.property.name)
    if (!op) {
      env.unit.fail(n, `unsupported new Intl.${callee.property.name}`)
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }

  for (const [name, op, arcMsg] of importedCtorNewOps) {
    if (!env.importedCtor(n.callee, name)) {
      continue
    }
    if (arcMsg && env.state.noArc) {
      env.unit.fail(n, arcMsg)
    }
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }

  for (const [name, op, throws, needsArc, arcMsg] of builtinNewOps) {
    if (!env.builtin(n.callee, name)) {
      continue
    }
    if (needsArc && env.state.noArc) {
      env.unit.fail(n, arcMsg ?? 'Promise and async require ARC')
    }
    if (throws || ((name === 'Map' || name === 'Set') && n.arguments.length)) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', op, ...args]
  }

  if (env.builtin(n.callee, 'SharedArrayBuffer')) {
    env.state.control = env.state.exceptions = true
    return [
      'invoke',
      ['get', ['builtin', 'global_this_obj'], ['str', 'SharedArrayBuffer']],
      ...args,
    ]
  }

  if (env.builtin(n.callee, 'Buffer')) {
    if (!/[\\/]node_modules[\\/]/.test(env.unit.file)) {
      env.unit.fail(n, 'use Buffer.from or Buffer.alloc instead of new Buffer')
    }
    env.state.control = env.state.exceptions = true
    if (args.length === 0) {
      return ['builtin', 'buffer_alloc', ['num', 0]]
    }
    if (args.length >= 2) {
      return ['builtin', 'buffer_from', ...args]
    }
    const arg = args[0]
    if (arg[0] === 'num') {
      return ['builtin', 'buffer_alloc', arg]
    }
    if (arg[0] === 'str') {
      return ['builtin', 'buffer_from', arg]
    }
    const tmp = env.allocSlot()
    return [
      'seq',
      ['init', tmp, arg],
      [
        'if',
        ['===', ['typeof', ['local', tmp]], ['str', 'number']],
        ['builtin', 'buffer_alloc', ['local', tmp]],
        ['builtin', 'buffer_from', ['local', tmp]],
      ],
    ]
  }

  if (env.builtin(n.callee, 'BigInt') || env.builtin(n.callee, 'Symbol')) {
    env.unit.fail(n, 'BigInt and Symbol are not constructors')
  }

  let directCtor: ReturnType<typeof env.namespace> | ReturnType<typeof env.unit.names.get>
  if (n.callee.type === 'Identifier' && !env.lookup(n.callee.name)) {
    directCtor = env.unit.names.get(n.callee.name)
  } else if (n.callee.type === 'MemberExpression') {
    directCtor = env.namespace(n.callee)
  }

  if (
    directCtor?.kind === 'builtin_ctor' &&
    !builtinNewOps.some(([nm]) => nm === directCtor.name)
  ) {
    env.unit.fail(n, `${directCtor.name} cannot be constructed directly`)
  }

  if (
    n.callee.type === 'Identifier' &&
    env.builtin(n.callee, 'Function') &&
    /[\\/]node_modules[\\/]/.test(env.unit.file)
  ) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'global_Function_disabled', ...args]
  }

  return ['invoke', ['target', 'construct', 0, lowerExpr(env, n.callee), ['str', '']], ...args]
}

function lowerMemberCall(env: ScopeEnv, n: CallExpression, c: MemberExpression, name: string): IR {
  const errCtorCall = lowerErrorCtorCall(env, c, name, n.arguments)
  if (errCtorCall) {
    return errCtorCall
  }

  const regexCall = lowerRegexLitMemberCall(env, n, c, name)
  if (regexCall) {
    return regexCall
  }

  const args = n.arguments.map((a) => lowerExpr(env, a))
  const builtinCall = lowerBuiltinMemberCall(env, n, c.object, name, args)
  if (builtinCall) {
    return builtinCall
  }

  if (
    (name === 'bind' || name === 'call' || name === 'apply') &&
    c.object.type === 'MemberExpression' &&
    !c.object.optional &&
    c.object.property.type !== 'PrivateIdentifier'
  ) {
    env.state.control = env.state.exceptions = true
    const [recvObj, memberKey] = lowerMember(env, c.object)
    return ['method', name, ['builtin', 'get_callable_member', recvObj, memberKey], ...args]
  }

  if (env.builtin(c.object, 'Atomics') && ATOMICS_METHODS.has(name)) {
    env.state.control = env.state.exceptions = true
    return ['invoke', lowerExpr(env, c), ...args]
  }

  const knownObj = env.state.objectMethods.has(name) || env.state.hasDynamicMethods
  const isExtra = EXTRA_METHODS.has(name) || ATOMICS_METHODS.has(name)

  if (!methods.has(name) && !env.state.classMethods.has(name) && !knownObj && !isExtra) {
    if (c.optional) {
      return ['invoke', lowerExpr(env, c), ...args]
    }
    if (c.object.type === 'MemberExpression') {
      env.state.control = env.state.exceptions = true
      return ['method', name, lowerExpr(env, c.object), ...args]
    }
    env.unit.fail(n, `unsupported method .${name}`)
  }

  if (env.state.noArc && !env.state.classMethods.has(name) && !knownObj) {
    checkNoArcMethod(env, n, name)
  }

  if (throwingMethods.has(name) || knownObj || ATOMICS_METHODS.has(name)) {
    env.state.control = env.state.exceptions = true
  }

  return ['method', name, lowerExpr(env, c.object), ...args]
}

function lowerDirectBuiltinCall(env: ScopeEnv, n: CallExpression): IR | null {
  let c = n.callee

  while (c.type === 'TSInstantiationExpression') {
    c = c.expression
  }

  const errCtor = lowerErrorCtor(env, c, n.arguments)
  if (errCtor) {
    return errCtor
  }

  if (env.importedCtor(c, 'SlowBuffer')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'buffer_alloc_unsafe_slow', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  for (const [name] of importedCtorNewOps) {
    if (name === 'TestSpecReporter' || name === 'SlowBuffer') {
      continue
    }
    if (env.importedCtor(c, name)) {
      env.unit.fail(n, `${name} requires new`)
    }
  }

  for (const name of bareNewOnlyNames) {
    if (env.builtin(c, name)) {
      env.unit.fail(n, `${name} requires new`)
    }
  }

  if (env.builtin(c, 'Buffer')) {
    env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  }

  if (env.builtin(c, 'RegExp')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'regex_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (env.builtin(c, 'Date')) {
    return ['builtin', 'date_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (env.builtin(c, 'Array')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'array_new', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (env.builtin(c, 'Object')) {
    return ['builtin', 'object_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (c.type === 'Identifier' && env.builtin(c, c.name) && globalCalls.has(c.name)) {
    if (c.name === 'queueMicrotask' && env.state.noArc) {
      env.unit.fail(n, 'Promise and async require ARC')
    } else if (c.name === 'fetch' && env.state.noArc) {
      env.unit.fail(n, 'fetch requires ARC')
    } else if (timerCalls.has(c.name) && env.state.noArc) {
      env.unit.fail(n, 'timers require ARC')
    }
    if (throwingGlobalCalls.has(c.name) || timerCalls.has(c.name)) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', `global_${c.name}`, ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  return null
}

export function lowerCallExpr(env: ScopeEnv, n: CallExpression): IR {
  const direct = lowerDirectBuiltinCall(env, n)
  if (direct) {
    return direct
  }

  let c = n.callee

  while (c.type === 'TSInstantiationExpression') {
    c = c.expression
  }

  if (c.type === 'Super') {
    if (!env.home?.derived || env.home.kind !== 'ctor' || env.ready) {
      env.unit.fail(n, 'unexpected super()')
    }
    const args = n.arguments.map((a) => lowerExpr(env, a))
    env.ready = true
    return ['invoke', ['target', 'base', env.home.slot, ['undefined'], ['str', '']], ...args]
  }

  if (c.type === 'MemberExpression' && c.object.type === 'Super') {
    if (!env.home?.derived || !env.ready || c.computed || c.property.type !== 'Identifier') {
      env.unit.fail(c, 'expected super.method()')
    }
    return [
      'invoke',
      ['target', 'parent_method', env.home.slot, ['receiver'], ['str', c.property.name]],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }

  if (env.replacements.has(c)) {
    return ['invoke', lowerExpr(env, c), ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (
    c.type === 'MemberExpression' &&
    !c.computed &&
    env.builtin(c.object, 'console') &&
    c.property.type === 'Identifier' &&
    c.property.name === 'log'
  ) {
    return ['log', ...n.arguments.map((a) => lowerExpr(env, a))]
  }

  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => n.arguments.map((a) => lowerExpr(env, a)))
    if (procCall) {
      return procCall
    }
  }

  if (c.type === 'MemberExpression' && !c.computed && c.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(c.property, c.property.name)
    env.state.control = env.state.exceptions = true
    return [
      'callPriv',
      info.slot,
      info.isStatic,
      lowerExpr(env, c.object),
      ['str', info.mangled],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }

  const ns = c.type === 'MemberExpression' ? env.namespace(c) : undefined

  if (!ns && c.type === 'MemberExpression' && !c.computed && c.property.type === 'Identifier') {
    return lowerMemberCall(env, n, c, c.property.name)
  }

  if (c.type === 'MemberExpression' && c.computed && !c.optional) {
    env.state.control = env.state.exceptions = true
    return [
      'builtin',
      'call_computed',
      lowerExpr(env, c.object),
      lowerExpr(env, c.property),
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }

  let fn: typeof ns
  if (c.type === 'MemberExpression') {
    fn = ns
  } else if (c.type === 'Identifier' && !env.lookup(c.name)) {
    fn = env.unit.names.get(c.name)
  }
  const args = n.arguments.map((a) => lowerExpr(env, a))
  let bfn: Extract<NonNullable<typeof fn>, { kind: 'builtin_fn' }> | undefined
  if (fn?.kind === 'builtin_fn') {
    bfn = fn
  } else if (fn?.kind === 'namespace' || fn?.kind === 'builtin_ctor') {
    bfn = fn.call
  }

  if (bfn) {
    if (bfn.needsArc && env.state.noArc) {
      env.unit.fail(n, bfn.arcMsg ?? 'Promise and async require ARC')
    }
    if (bfn.throws) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', bfn.op, ...args]
  }

  if (fn?.kind !== 'fn') {
    if (c.type === 'Identifier' && !env.lookup(c.name) && !env.unit.names.has(c.name)) {
      if (c.name === 'addEventListener' || c.name === 'removeEventListener') {
        env.state.control = env.state.exceptions = true
        return ['builtin', 'global_addEventListener_stub', ...args]
      }
      if (c.name === 'require' && env.unit.file.includes('node_modules')) {
        env.state.control = env.state.exceptions = true
        let id = env.state.builtinWrappers.get('esm_require_missing')
        if (id === undefined) {
          id = ++env.state.nextId
          env.state.all[id] = [0, 0, [['throw', ['str', 'require is not defined in ESM']]]]
          env.state.builtinWrappers.set('esm_require_missing', id)
        }
        return ['call', id]
      }
      if (c.name === 'Function' && /[\\/]node_modules[\\/]/.test(env.unit.file)) {
        env.state.control = env.state.exceptions = true
        return ['builtin', 'global_Function_disabled', ...args]
      }
      env.unit.fail(n, `unsupported call ${c.name}`)
    }
    return ['invoke', lowerExpr(env, c), ...args]
  }

  return ['call', fn.id, ...args]
}

export { lowerRegexLitMemberCall } from './lower-call-regex.ts'
