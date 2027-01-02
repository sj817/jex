import type { CallExpression, MemberExpression, Node } from 'oxc-parser'
import {
  abortSignalCalls,
  arrayBufferCalls,
  arrayCalls,
  bareNewOnlyNames,
  bufferCalls,
  consoleCalls,
  dateCalls,
  errorSubclasses,
  globalCalls,
  globalCryptoCalls,
  type IR,
  importedCtorNewOps,
  iteratorStaticCalls,
  jsonCalls,
  mathCalls,
  methods,
  numberCalls,
  objectCalls,
  perfCalls,
  promiseCalls,
  reflectCalls,
  responseCalls,
  stringCalls,
  subtleCalls,
  throwingMethods,
  typedArraySpecs,
  uint8Calls,
  urlCalls,
} from '../midend/ir.ts'
import type { AsyncCtx } from './lower-async-expr.ts'
import { lowerInstanceof } from './lower-builtin.ts'
import { ATOMICS_METHODS, EXTRA_METHODS, lowerRegexLitMemberCall } from './lower-call.ts'
import { isProcessEnvMember, lowerProcessCall } from './node-builtins.ts'

export type AsyncCallOps = {
  containsAwait: (node: Node | null | undefined) => boolean
  spill: (ctx: AsyncCtx, expr: IR) => IR
  lowerArgList: (ctx: AsyncCtx, nodes: (Node | null)[]) => IR[]
  lowerAsyncExpr: (ctx: AsyncCtx, n: Node | null) => IR
}

function lowerAsyncCallableMemberCall(
  ctx: AsyncCtx,
  n: CallExpression,
  c: MemberExpression,
  name: string,
  ops: AsyncCallOps,
): IR | null {
  if (
    (name !== 'bind' && name !== 'call' && name !== 'apply') ||
    c.object.type !== 'MemberExpression' ||
    c.object.optional ||
    c.object.property.type === 'PrivateIdentifier'
  ) {
    return null
  }

  const rawRecv = ops.lowerAsyncExpr(ctx, c.object.object)
  const keyHasAwait = c.object.computed && ops.containsAwait(c.object.property)
  const argsHaveAwait = n.arguments.some((a) => ops.containsAwait(a))
  const recvObj = keyHasAwait || argsHaveAwait ? ops.spill(ctx, rawRecv) : rawRecv
  const rawKey: IR = c.object.computed
    ? ops.lowerAsyncExpr(ctx, c.object.property)
    : ['str', c.object.property.name]
  const memberKey = argsHaveAwait ? ops.spill(ctx, rawKey) : rawKey

  return [
    'method',
    name,
    ['builtin', 'get_callable_member', recvObj, memberKey],
    ...ops.lowerArgList(ctx, n.arguments),
  ]
}

const ASYNC_BUILTIN_NS: [string, Set<string>, string][] = [
  ['Math', mathCalls, 'math'],
  ['JSON', jsonCalls, 'json_'],
  ['Object', objectCalls, 'object_'],
  ['Array', arrayCalls, 'array_'],
  ['String', stringCalls, 'string_'],
  ['Number', numberCalls, 'number_'],
  ['Date', dateCalls, 'date_'],
  ['Promise', promiseCalls, 'promise_'],
  ['performance', perfCalls, 'perf_'],
  ['Uint8Array', uint8Calls, 'uint8_'],
  ['Buffer', bufferCalls, 'buffer_'],
  ['ArrayBuffer', arrayBufferCalls, 'arraybuffer_'],
  ['URL', urlCalls, 'url_'],
  ['Response', responseCalls, 'response_'],
  ['AbortSignal', abortSignalCalls, 'abortsignal_'],
  ['crypto', globalCryptoCalls, 'crypto_'],
  ['console', consoleCalls, 'console_'],
  ...typedArraySpecs.map(([ta, tag]): [string, Set<string>, string] => [
    ta,
    uint8Calls,
    `ta_${tag}_`,
  ]),
]

const ASYNC_STRICT_NS: [string, Set<string>, string][] = [
  ['Reflect', reflectCalls, 'reflect_'],
  ['Iterator', iteratorStaticCalls, 'iter_'],
]

function lowerAsyncStaticCall(
  ctx: AsyncCtx,
  n: CallExpression,
  c: MemberExpression,
  name: string,
  ops: AsyncCallOps,
): IR | null {
  const { env } = ctx
  if (
    c.object.type === 'MemberExpression' &&
    !c.object.computed &&
    c.object.property.type === 'Identifier' &&
    c.object.property.name === 'subtle' &&
    env.builtin(c.object.object, 'crypto')
  ) {
    if (!subtleCalls.has(name)) {
      env.unit.fail(n, `unsupported crypto.subtle.${name}`)
    }
    return ['builtin', `subtle_${name}`, ...ops.lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(c.object, 'Error')) {
    if (name === 'isError' || name === 'captureStackTrace') {
      return ['builtin', `error_${name}`, ...ops.lowerArgList(ctx, n.arguments)]
    }
    env.unit.fail(n, `unsupported Error.${name}`)
  }
  if (env.builtin(c.object, 'Intl')) {
    if (name === 'getCanonicalLocales' || name === 'supportedValuesOf') {
      return ['builtin', `intl_${name}`, ...ops.lowerArgList(ctx, n.arguments)]
    }
    if (name === 'NumberFormat' || name === 'DateTimeFormat' || name === 'Collator') {
      return ['builtin', `intl_${name}_new`, ...ops.lowerArgList(ctx, n.arguments)]
    }
    env.unit.fail(n, `unsupported Intl.${name}`)
  }
  if (
    name === 'call' &&
    c.object.type === 'MemberExpression' &&
    !c.object.computed &&
    c.object.property.type === 'Identifier' &&
    (c.object.property.name === 'toString' || c.object.property.name === 'hasOwnProperty') &&
    c.object.object.type === 'MemberExpression' &&
    !c.object.object.computed &&
    c.object.object.property.type === 'Identifier' &&
    c.object.object.property.name === 'prototype' &&
    env.builtin(c.object.object.object, 'Object')
  ) {
    const fn =
      c.object.property.name === 'toString' ? 'objproto_toString_call' : 'objproto_hasOwn_call'
    return ['builtin', fn, ...ops.lowerArgList(ctx, n.arguments)]
  }
  for (const [ns, set, prefix] of ASYNC_STRICT_NS) {
    if (!env.builtin(c.object, ns)) {
      continue
    }
    if (!set.has(name)) {
      env.unit.fail(n, `unsupported ${ns}.${name}`)
    }
    return ['builtin', `${prefix}${name}`, ...ops.lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(c.object, 'Proxy')) {
    if (name !== 'revocable') {
      env.unit.fail(n, `unsupported Proxy.${name}`)
    }
    return ['builtin', 'proxy_revocable', ...ops.lowerArgList(ctx, n.arguments)]
  }
  if (
    (env.builtin(c.object, 'globalThis') || env.builtin(c.object, 'global')) &&
    globalCalls.has(name)
  ) {
    return ['builtin', `global_${name}`, ...ops.lowerArgList(ctx, n.arguments)]
  }
  for (const [ns, set, prefix] of ASYNC_BUILTIN_NS) {
    if (!env.builtin(c.object, ns)) {
      continue
    }
    if (!set.has(name)) {
      env.unit.fail(n, `unsupported ${ns}.${name}`)
    }
    const args = ops.lowerArgList(ctx, n.arguments)
    if (ns === 'Math') {
      return ['math', name, ...args]
    }
    if (ns === 'Array' && name === 'isArray') {
      return ['isArray', ...args]
    }
    return ['builtin', `${prefix}${name}`, ...args]
  }
  return null
}

function lowerAsyncMemberCall(
  ctx: AsyncCtx,
  n: CallExpression,
  c: MemberExpression,
  name: string,
  ops: AsyncCallOps,
): IR {
  const { env } = ctx
  const stat = lowerAsyncStaticCall(ctx, n, c, name, ops)
  if (stat) {
    return stat
  }
  const boundCall = lowerAsyncCallableMemberCall(ctx, n, c, name, ops)
  if (boundCall) {
    return boundCall
  }
  const argsHaveAwait = n.arguments.some((a) => ops.containsAwait(a))
  if (!ops.containsAwait(c.object) && !argsHaveAwait) {
    const regexCall = lowerRegexLitMemberCall(env, n, c, name)
    if (regexCall) {
      return regexCall
    }
  }
  if (env.builtin(c.object, 'Atomics') && ATOMICS_METHODS.has(name)) {
    env.state.control = env.state.exceptions = true
    const rawCallee = ops.lowerAsyncExpr(ctx, c)
    const callee = argsHaveAwait ? ops.spill(ctx, rawCallee) : rawCallee
    return ['invoke', callee, ...ops.lowerArgList(ctx, n.arguments)]
  }
  const knownObj = env.state.objectMethods.has(name) || env.state.hasDynamicMethods
  const isExtra = EXTRA_METHODS.has(name) || ATOMICS_METHODS.has(name)
  if (!methods.has(name) && !env.state.classMethods.has(name) && !knownObj && !isExtra) {
    if (c.optional) {
      const rawCallee = ops.lowerAsyncExpr(ctx, c)
      const callee = argsHaveAwait ? ops.spill(ctx, rawCallee) : rawCallee
      return ['invoke', callee, ...ops.lowerArgList(ctx, n.arguments)]
    }
    if (c.object.type === 'MemberExpression') {
      env.state.control = env.state.exceptions = true
      const rawObj = ops.lowerAsyncExpr(ctx, c.object)
      const obj = argsHaveAwait ? ops.spill(ctx, rawObj) : rawObj
      return ['method', name, obj, ...ops.lowerArgList(ctx, n.arguments)]
    }
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (throwingMethods.has(name) || knownObj || ATOMICS_METHODS.has(name)) {
    env.state.control = env.state.exceptions = true
  }
  const rawObj = ops.lowerAsyncExpr(ctx, c.object)
  const obj = argsHaveAwait ? ops.spill(ctx, rawObj) : rawObj
  return ['method', name, obj, ...ops.lowerArgList(ctx, n.arguments)]
}

export function lowerAsyncCall(ctx: AsyncCtx, n: CallExpression, ops: AsyncCallOps): IR {
  const { env } = ctx
  const c = n.callee

  for (const errName of errorSubclasses) {
    if (env.builtin(c, errName)) {
      return ['builtin', `error_new_${errName}`, ...ops.lowerArgList(ctx, n.arguments)]
    }
  }

  if (env.importedCtor(c, 'SlowBuffer')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'buffer_alloc_unsafe_slow', ...ops.lowerArgList(ctx, n.arguments)]
  }

  for (const [name] of importedCtorNewOps) {
    if (name !== 'TestSpecReporter' && name !== 'SlowBuffer' && env.importedCtor(c, name)) {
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
    return ['builtin', 'regex_call', ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (env.builtin(c, 'Array')) {
    return ['builtin', 'array_new', ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (env.builtin(c, 'Object')) {
    return ['builtin', 'object_call', ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (c.type === 'Identifier' && env.builtin(c, c.name) && globalCalls.has(c.name)) {
    return ['builtin', `global_${c.name}`, ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (c.type === 'MemberExpression' && c.object.type === 'Super') {
    if (!env.home?.derived || !env.ready || c.computed || c.property.type !== 'Identifier') {
      return env.unit.fail(c, 'expected super.method()')
    }
    return [
      'invoke',
      ['target', 'parent_method', env.home.slot, ['receiver'], ['str', c.property.name]],
      ...ops.lowerArgList(ctx, n.arguments),
    ]
  }

  if (env.replacements.has(c)) {
    return ['invoke', ops.lowerAsyncExpr(ctx, c), ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (
    c.type === 'MemberExpression' &&
    !c.computed &&
    env.builtin(c.object, 'console') &&
    c.property.type === 'Identifier' &&
    c.property.name === 'log'
  ) {
    return ['log', ...ops.lowerArgList(ctx, n.arguments)]
  }

  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => ops.lowerArgList(ctx, n.arguments))
    if (procCall) {
      return procCall
    }
  }

  if (c.type === 'MemberExpression' && !c.computed && c.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(c.property, c.property.name)
    const rawObj = ops.lowerAsyncExpr(ctx, c.object)
    const obj = n.arguments.some((a) => ops.containsAwait(a)) ? ops.spill(ctx, rawObj) : rawObj
    return [
      'callPriv',
      info.slot,
      info.isStatic,
      obj,
      ['str', info.mangled],
      ...ops.lowerArgList(ctx, n.arguments),
    ]
  }

  const ns = c.type === 'MemberExpression' ? env.namespace(c) : undefined

  if (!ns && c.type === 'MemberExpression' && !c.computed && c.property.type === 'Identifier') {
    return lowerAsyncMemberCall(ctx, n, c, c.property.name, ops)
  }

  if (c.type === 'MemberExpression' && c.computed && !c.optional) {
    const argsHaveAwait = n.arguments.some((a) => ops.containsAwait(a))
    const rawObj = ops.lowerAsyncExpr(ctx, c.object)
    const obj = ops.containsAwait(c.property) || argsHaveAwait ? ops.spill(ctx, rawObj) : rawObj
    const rawKey = ops.lowerAsyncExpr(ctx, c.property)
    const key = argsHaveAwait ? ops.spill(ctx, rawKey) : rawKey
    return ['builtin', 'call_computed', obj, key, ...ops.lowerArgList(ctx, n.arguments)]
  }

  let fn: typeof ns
  if (c.type === 'MemberExpression') {
    fn = ns
  } else if (c.type === 'Identifier' && !env.lookup(c.name)) {
    fn = env.unit.names.get(c.name)
  }
  let bfn: Extract<NonNullable<typeof fn>, { kind: 'builtin_fn' }> | undefined
  if (fn?.kind === 'builtin_fn') {
    bfn = fn
  } else if (fn?.kind === 'namespace' || fn?.kind === 'builtin_ctor') {
    bfn = fn.call
  }
  if (bfn) {
    return ['builtin', bfn.op, ...ops.lowerArgList(ctx, n.arguments)]
  }
  if (fn?.kind === 'fn') {
    return ['call', fn.id, ...ops.lowerArgList(ctx, n.arguments)]
  }

  const rawCallee = ops.lowerAsyncExpr(ctx, c)
  const callee = n.arguments.some((a) => ops.containsAwait(a))
    ? ops.spill(ctx, rawCallee)
    : rawCallee

  return ['invoke', callee, ...ops.lowerArgList(ctx, n.arguments)]
}

export function lowerAsyncBinary(
  ctx: AsyncCtx,
  n: Extract<Node, { type: 'BinaryExpression' }>,
  ops: AsyncCallOps,
): IR {
  if (n.left.type === 'PrivateIdentifier') {
    if (n.operator !== 'in') {
      return ctx.env.unit.fail(n)
    }
    const info = ctx.env.resolvePrivate(n.left, n.left.name)
    return ['hasPriv', info.slot, info.isStatic, ops.lowerAsyncExpr(ctx, n.right)]
  }

  const rawL = ops.lowerAsyncExpr(ctx, n.left)
  const left = ops.containsAwait(n.right) ? ops.spill(ctx, rawL) : rawL

  if (n.operator === 'in') {
    if (n.right.type === 'MemberExpression' && isProcessEnvMember(ctx.env, n.right)) {
      return ['builtin', 'process_env_has', left]
    }
    return ['in', left, ops.lowerAsyncExpr(ctx, n.right)]
  }

  if (n.operator === 'instanceof') {
    return lowerInstanceof(ctx.env, n.left, n.right, (_, node) =>
      node === n.left ? left : ops.lowerAsyncExpr(ctx, node),
    )
  }

  return [n.operator, left, ops.lowerAsyncExpr(ctx, n.right)]
}

export function lowerAsyncUnary(
  ctx: AsyncCtx,
  n: Extract<Node, { type: 'UnaryExpression' }>,
  ops: AsyncCallOps,
): IR {
  if (n.operator === 'typeof') {
    return ['typeof', ops.lowerAsyncExpr(ctx, n.argument)]
  }

  if (n.operator === 'void') {
    return ['void', ops.lowerAsyncExpr(ctx, n.argument)]
  }

  if (n.operator === 'delete') {
    const arg = n.argument
    if (arg.type === 'Identifier') {
      ctx.env.unit.fail(n, 'delete of unqualified identifier')
    }
    if (arg.type === 'MemberExpression') {
      if (arg.property.type === 'PrivateIdentifier') {
        ctx.env.unit.fail(n, 'cannot delete private member')
      }
      const rawO = ops.lowerAsyncExpr(ctx, arg.object)
      const obj = arg.computed && ops.containsAwait(arg.property) ? ops.spill(ctx, rawO) : rawO
      const key: IR = arg.computed
        ? ops.lowerAsyncExpr(ctx, arg.property)
        : ['str', arg.property.name]
      if (arg.object.type === 'MemberExpression' && isProcessEnvMember(ctx.env, arg.object)) {
        return ['builtin', 'process_env_delete', key]
      }
      return ['delete', obj, key]
    }
    return ['lazy', '??', ['void', ops.lowerAsyncExpr(ctx, arg)], ['bool', true]]
  }

  if (!['!', '-', '+', '~'].includes(n.operator)) {
    ctx.env.unit.fail(n, `unsupported unary ${n.operator}`)
  }

  let op: string = n.operator
  if (n.operator === '-') {
    op = 'neg'
  } else if (n.operator === '+') {
    op = 'pos'
  }

  return [op, ops.lowerAsyncExpr(ctx, n.argument)]
}
