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
  type GenKind,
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
} from './ir.ts'
import {
  lowerAsyncAssign,
  lowerAsyncChain,
  lowerAsyncConditional,
  lowerAsyncEffect,
  lowerAsyncLogical,
  lowerAsyncNew,
  lowerAsyncObject,
} from './lower-async-assign.ts'
import { lowerInstanceof, lowerTaggedTemplate } from './lower-builtin.ts'
import { lowerRegexLitMemberCall } from './lower-call.ts'
import { lowerClassExpression } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerYieldExpr, nodeHasSuspend } from './lower-gen.ts'
import { isProcessEnvMember, lowerProcessCall } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export { lowerAsyncAssign, lowerAsyncEffect } from './lower-async-assign.ts'

export type AsyncState = [number, number, IR[]]
export type HandlerFrame = { pc: number; errSlot: number }
export type FinFrame = {
  startPc: number
  kindSlot: number
  valSlot: number
  depth: number
  jumps: Map<number, number>
}
export type LoopFrame = {
  breakPc: number
  continuePc: number | null
  depth: number
  iterSlot?: number
  labels?: string[]
}

export class AsyncCtx {
  env: ScopeEnv
  genKind: GenKind
  onReturn: (value: IR) => void
  states: AsyncState[] = []
  cur = 0
  handlers: HandlerFrame[] = []
  fins: FinFrame[] = []
  loops: LoopFrame[] = []
  temps: number[] = []
  pendingLabels: string[] = []
  activeLabels: { name: string; isLoop: boolean }[] = []

  constructor(env: ScopeEnv, genKind: GenKind = 'async', onReturn: (value: IR) => void = () => {}) {
    this.env = env
    this.genKind = genKind
    this.onReturn = onReturn
    this.cur = this.newState()
  }

  newState(): number {
    const h = this.handlers.at(-1)
    const id = this.states.length
    this.states.push([h ? h.pc : -1, h ? h.errSlot : -1, []])
    return id
  }

  switchTo(id: number) {
    this.cur = id
  }

  emit(stmt: IR) {
    this.states[this.cur][2].push(stmt)
  }

  isTerminated(): boolean {
    const last = this.states[this.cur][2].at(-1)?.[0]
    return (
      last === 'asyncGoto' ||
      last === 'asyncBranch' ||
      last === 'asyncAwait' ||
      last === 'asyncReturn' ||
      last === 'asyncThrow' ||
      last === 'asyncIterNext' ||
      last === 'asyncFinDispatch' ||
      last === 'genYield' ||
      last === 'genDelStep' ||
      last === 'asyncForAwaitNext' ||
      last === 'asyncForAwaitStep'
    )
  }

  allocTemp(): number {
    const slot = this.env.allocSlot()
    this.temps.push(slot)
    return slot
  }

  clearTemps(since = 0) {
    const list = this.temps.splice(since)
    if (list.length) this.emit(['asyncClear', ...list])
  }

  emitBranch(cond: IR, truePc: number, falsePc: number, since = 0) {
    const list = this.temps.splice(since)
    this.emit(['asyncBranch', cond, truePc, falsePc, ...list])
  }
}

export function containsAwait(node: Node | null | undefined): boolean {
  return nodeHasSuspend(node)
}

export function spill(ctx: AsyncCtx, expr: IR): IR {
  const slot = ctx.allocTemp()
  ctx.emit(['set', slot, expr])
  return ['local', slot]
}

export function lowerArgList(ctx: AsyncCtx, nodes: (Node | null)[]): IR[] {
  const hasAfter = nodes.map((_, i) => nodes.slice(i + 1).some((x) => containsAwait(x)))
  const out: IR[] = []
  for (const [i, arg] of nodes.entries()) {
    if (!arg) {
      out.push(['undefined'])
    } else if (arg.type === 'SpreadElement') {
      const inner = lowerAsyncExpr(ctx, arg.argument)
      out.push(['spread', hasAfter[i] ? spill(ctx, inner) : inner])
    } else {
      const val = lowerAsyncExpr(ctx, arg)
      out.push(hasAfter[i] ? spill(ctx, val) : val)
    }
  }
  return out
}

function lowerAsyncCallableMemberCall(
  ctx: AsyncCtx,
  n: CallExpression,
  c: MemberExpression,
  name: string,
): IR | null {
  if (
    (name !== 'bind' && name !== 'call' && name !== 'apply') ||
    c.object.type !== 'MemberExpression' ||
    c.object.optional ||
    c.object.property.type === 'PrivateIdentifier'
  )
    return null
  const rawRecv = lowerAsyncExpr(ctx, c.object.object)
  const keyHasAwait = c.object.computed && containsAwait(c.object.property)
  const argsHaveAwait = n.arguments.some((a) => containsAwait(a))
  const recvObj = keyHasAwait || argsHaveAwait ? spill(ctx, rawRecv) : rawRecv
  const rawKey: IR = c.object.computed
    ? lowerAsyncExpr(ctx, c.object.property)
    : ['str', c.object.property.name]
  const memberKey = argsHaveAwait ? spill(ctx, rawKey) : rawKey
  return [
    'method',
    name,
    ['builtin', 'get_callable_member', recvObj, memberKey],
    ...lowerArgList(ctx, n.arguments),
  ]
}

function lowerAsyncMemberCall(
  ctx: AsyncCtx,
  n: CallExpression,
  c: MemberExpression,
  name: string,
): IR {
  const { env } = ctx
  if (
    c.object.type === 'MemberExpression' &&
    !c.object.computed &&
    c.object.property.type === 'Identifier' &&
    c.object.property.name === 'subtle' &&
    env.builtin(c.object.object, 'crypto')
  ) {
    if (!subtleCalls.has(name)) env.unit.fail(n, `unsupported crypto.subtle.${name}`)
    return ['builtin', `subtle_${name}`, ...lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(c.object, 'Error')) {
    if (name === 'isError' || name === 'captureStackTrace')
      return ['builtin', `error_${name}`, ...lowerArgList(ctx, n.arguments)]
    env.unit.fail(n, `unsupported Error.${name}`)
  }
  if (env.builtin(c.object, 'Intl')) {
    if (name === 'getCanonicalLocales' || name === 'supportedValuesOf')
      return ['builtin', `intl_${name}`, ...lowerArgList(ctx, n.arguments)]
    if (name === 'NumberFormat' || name === 'DateTimeFormat' || name === 'Collator')
      return ['builtin', `intl_${name}_new`, ...lowerArgList(ctx, n.arguments)]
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
    return [
      'builtin',
      c.object.property.name === 'toString' ? 'objproto_toString_call' : 'objproto_hasOwn_call',
      ...lowerArgList(ctx, n.arguments),
    ]
  }
  if (env.builtin(c.object, 'Reflect')) {
    if (!reflectCalls.has(name)) env.unit.fail(n, `unsupported Reflect.${name}`)
    return ['builtin', `reflect_${name}`, ...lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(c.object, 'Iterator')) {
    if (!iteratorStaticCalls.has(name)) env.unit.fail(n, `unsupported Iterator.${name}`)
    return ['builtin', `iter_${name}`, ...lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(c.object, 'Proxy')) {
    if (name !== 'revocable') env.unit.fail(n, `unsupported Proxy.${name}`)
    return ['builtin', 'proxy_revocable', ...lowerArgList(ctx, n.arguments)]
  }
  if (
    (env.builtin(c.object, 'globalThis') || env.builtin(c.object, 'global')) &&
    globalCalls.has(name)
  )
    return ['builtin', `global_${name}`, ...lowerArgList(ctx, n.arguments)]
  const builtins: [string, Set<string>, string][] = [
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
  for (const [ns, set, prefix] of builtins) {
    if (!env.builtin(c.object, ns)) continue
    if (!set.has(name)) env.unit.fail(n, `unsupported ${ns}.${name}`)
    const args = lowerArgList(ctx, n.arguments)
    if (ns === 'Math') return ['math', name, ...args]
    if (ns === 'Array' && name === 'isArray') return ['isArray', ...args]
    return ['builtin', `${prefix}${name}`, ...args]
  }
  const boundCall = lowerAsyncCallableMemberCall(ctx, n, c, name)
  if (boundCall) return boundCall
  if (!containsAwait(c.object) && !n.arguments.some((a) => containsAwait(a))) {
    const regexCall = lowerRegexLitMemberCall(env, n, c, name)
    if (regexCall) return regexCall
  }
  const knownObj = env.state.objectMethods.has(name) || env.state.hasDynamicMethods
  if (!methods.has(name) && !env.state.classMethods.has(name) && !knownObj) {
    if (c.optional) {
      const rawCallee = lowerAsyncExpr(ctx, c)
      const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawCallee) : rawCallee
      return ['invoke', callee, ...lowerArgList(ctx, n.arguments)]
    }
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (throwingMethods.has(name) || knownObj) env.state.control = env.state.exceptions = true
  const rawObj = lowerAsyncExpr(ctx, c.object)
  const obj = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawObj) : rawObj
  return ['method', name, obj, ...lowerArgList(ctx, n.arguments)]
}

function lowerAsyncCall(ctx: AsyncCtx, n: CallExpression): IR {
  const { env } = ctx
  const c = n.callee
  for (const errName of errorSubclasses) {
    if (env.builtin(c, errName))
      return ['builtin', `error_new_${errName}`, ...lowerArgList(ctx, n.arguments)]
  }
  if (env.importedCtor(c, 'SlowBuffer')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'buffer_alloc_unsafe_slow', ...lowerArgList(ctx, n.arguments)]
  }
  for (const [name] of importedCtorNewOps)
    if (name !== 'TestSpecReporter' && name !== 'SlowBuffer' && env.importedCtor(c, name))
      env.unit.fail(n, `${name} requires new`)
  for (const name of bareNewOnlyNames)
    if (env.builtin(c, name)) env.unit.fail(n, `${name} requires new`)
  if (env.builtin(c, 'Buffer')) env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  if (env.builtin(c, 'RegExp')) return ['builtin', 'regex_call', ...lowerArgList(ctx, n.arguments)]
  if (env.builtin(c, 'Array')) return ['builtin', 'array_new', ...lowerArgList(ctx, n.arguments)]
  if (env.builtin(c, 'Object')) return ['builtin', 'object_call', ...lowerArgList(ctx, n.arguments)]
  if (c.type === 'Identifier' && env.builtin(c, c.name) && globalCalls.has(c.name))
    return ['builtin', `global_${c.name}`, ...lowerArgList(ctx, n.arguments)]
  if (c.type === 'MemberExpression' && c.object.type === 'Super') {
    if (!env.home?.derived || !env.ready || c.computed || c.property.type !== 'Identifier')
      return env.unit.fail(c, 'expected super.method()')
    return [
      'invoke',
      ['target', 'parent_method', env.home.slot, ['receiver'], ['str', c.property.name]],
      ...lowerArgList(ctx, n.arguments),
    ]
  }
  if (env.replacements.has(c))
    return ['invoke', lowerAsyncExpr(ctx, c), ...lowerArgList(ctx, n.arguments)]
  if (
    c.type === 'MemberExpression' &&
    !c.computed &&
    env.builtin(c.object, 'console') &&
    c.property.type === 'Identifier' &&
    c.property.name === 'log'
  )
    return ['log', ...lowerArgList(ctx, n.arguments)]
  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => lowerArgList(ctx, n.arguments))
    if (procCall) return procCall
  }
  if (c.type === 'MemberExpression' && !c.computed && c.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(c.property, c.property.name)
    const rawObj = lowerAsyncExpr(ctx, c.object)
    const obj = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawObj) : rawObj
    return [
      'callPriv',
      info.slot,
      info.isStatic,
      obj,
      ['str', info.mangled],
      ...lowerArgList(ctx, n.arguments),
    ]
  }
  const ns = c.type === 'MemberExpression' ? env.namespace(c) : undefined
  if (!ns && c.type === 'MemberExpression' && !c.computed && c.property.type === 'Identifier')
    return lowerAsyncMemberCall(ctx, n, c, c.property.name)
  if (c.type === 'MemberExpression' && c.computed && !c.optional) {
    const argsHaveAwait = n.arguments.some((a) => containsAwait(a))
    const rawObj = lowerAsyncExpr(ctx, c.object)
    const obj = containsAwait(c.property) || argsHaveAwait ? spill(ctx, rawObj) : rawObj
    const rawKey = lowerAsyncExpr(ctx, c.property)
    const key = argsHaveAwait ? spill(ctx, rawKey) : rawKey
    return ['builtin', 'call_computed', obj, key, ...lowerArgList(ctx, n.arguments)]
  }
  const fn =
    c.type === 'MemberExpression'
      ? ns
      : c.type === 'Identifier' && !env.lookup(c.name)
        ? env.unit.names.get(c.name)
        : undefined
  const bfn =
    fn?.kind === 'builtin_fn'
      ? fn
      : fn?.kind === 'namespace' || fn?.kind === 'builtin_ctor'
        ? fn.call
        : undefined
  if (bfn) return ['builtin', bfn.op, ...lowerArgList(ctx, n.arguments)]
  if (fn?.kind === 'fn') return ['call', fn.id, ...lowerArgList(ctx, n.arguments)]
  const rawCallee = lowerAsyncExpr(ctx, c)
  const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawCallee) : rawCallee
  return ['invoke', callee, ...lowerArgList(ctx, n.arguments)]
}

function lowerAsyncBinary(ctx: AsyncCtx, n: Extract<Node, { type: 'BinaryExpression' }>): IR {
  if (n.left.type === 'PrivateIdentifier') {
    if (n.operator !== 'in') return ctx.env.unit.fail(n)
    const info = ctx.env.resolvePrivate(n.left, n.left.name)
    return ['hasPriv', info.slot, info.isStatic, lowerAsyncExpr(ctx, n.right)]
  }
  const rawL = lowerAsyncExpr(ctx, n.left)
  const left = containsAwait(n.right) ? spill(ctx, rawL) : rawL
  if (n.operator === 'in') {
    if (n.right.type === 'MemberExpression' && isProcessEnvMember(ctx.env, n.right))
      return ['builtin', 'process_env_has', left]
    return ['in', left, lowerAsyncExpr(ctx, n.right)]
  }
  if (n.operator === 'instanceof')
    return lowerInstanceof(ctx.env, n.left, n.right, (_, node) =>
      node === n.left ? left : lowerAsyncExpr(ctx, node),
    )
  return [n.operator, left, lowerAsyncExpr(ctx, n.right)]
}

function lowerAsyncUnary(ctx: AsyncCtx, n: Extract<Node, { type: 'UnaryExpression' }>): IR {
  if (n.operator === 'typeof') return ['typeof', lowerAsyncExpr(ctx, n.argument)]
  if (n.operator === 'void') return ['void', lowerAsyncExpr(ctx, n.argument)]
  if (n.operator === 'delete') {
    const arg = n.argument
    if (arg.type === 'Identifier') ctx.env.unit.fail(n, 'delete of unqualified identifier')
    if (arg.type === 'MemberExpression') {
      if (arg.property.type === 'PrivateIdentifier')
        ctx.env.unit.fail(n, 'cannot delete private member')
      const rawO = lowerAsyncExpr(ctx, arg.object)
      const obj = arg.computed && containsAwait(arg.property) ? spill(ctx, rawO) : rawO
      const key: IR = arg.computed ? lowerAsyncExpr(ctx, arg.property) : ['str', arg.property.name]
      if (arg.object.type === 'MemberExpression' && isProcessEnvMember(ctx.env, arg.object))
        return ['builtin', 'process_env_delete', key]
      return ['delete', obj, key]
    }
    return ['lazy', '??', ['void', lowerAsyncExpr(ctx, arg)], ['bool', true]]
  }
  if (!['!', '-', '+', '~'].includes(n.operator))
    ctx.env.unit.fail(n, `unsupported unary ${n.operator}`)
  const op = n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : n.operator
  return [op, lowerAsyncExpr(ctx, n.argument)]
}

export function lowerAsyncExpr(ctx: AsyncCtx, n: Node | null): IR {
  if (!n) throw Error('missing expression')
  const rep = ctx.env.replacements.get(n)
  if (rep) return rep
  if (!containsAwait(n)) return lowerExpr(ctx.env, n)
  switch (n.type) {
    case 'ImportExpression': {
      const rawSrc = lowerAsyncExpr(ctx, n.source)
      const srcIr = n.options && containsAwait(n.options) ? spill(ctx, rawSrc) : rawSrc
      const optIr: IR = n.options ? lowerAsyncExpr(ctx, n.options) : ['undefined']
      return ['builtin', 'mod_dynamic_import', srcIr, optIr]
    }
    case 'AwaitExpression': {
      if (ctx.genKind === 'gen') ctx.env.unit.fail(n, 'await requires an async function')
      const val = lowerAsyncExpr(ctx, n.argument)
      const dst = ctx.allocTemp()
      const resumePc = ctx.newState()
      ctx.emit(['asyncAwait', val, resumePc])
      ctx.switchTo(resumePc)
      ctx.emit(['asyncResume', dst])
      return ['local', dst]
    }
    case 'YieldExpression':
      return lowerYieldExpr(ctx, n, (c, v) => c.onReturn(v))
    case 'TSAsExpression':
    case 'TSSatisfiesExpression':
    case 'TSNonNullExpression':
    case 'TSTypeAssertion':
    case 'TSInstantiationExpression':
    case 'ParenthesizedExpression':
      return lowerAsyncExpr(ctx, n.expression)
    case 'UnaryExpression':
      return lowerAsyncUnary(ctx, n)
    case 'BinaryExpression':
      return lowerAsyncBinary(ctx, n)
    case 'LogicalExpression':
      return lowerAsyncLogical(ctx, n)
    case 'ConditionalExpression':
      return lowerAsyncConditional(ctx, n)
    case 'ChainExpression':
      return lowerAsyncChain(ctx, n.expression)
    case 'CallExpression':
      return lowerAsyncCall(ctx, n)
    case 'AssignmentExpression':
      return lowerAsyncAssign(ctx, n)
    case 'SequenceExpression': {
      if (!n.expressions.length) return ['undefined']
      for (const sub of n.expressions.slice(0, -1)) lowerAsyncEffect(ctx, sub)
      return lowerAsyncExpr(ctx, n.expressions[n.expressions.length - 1])
    }
    case 'NewExpression':
      return lowerAsyncNew(ctx, n)
    case 'MemberExpression': {
      if (!n.computed && n.property.type === 'PrivateIdentifier') {
        const info = ctx.env.resolvePrivate(n.property, n.property.name)
        return [
          'getPriv',
          info.slot,
          info.isStatic,
          lowerAsyncExpr(ctx, n.object),
          ['str', info.mangled],
        ]
      }
      const rawObj = lowerAsyncExpr(ctx, n.object)
      const obj = n.computed && containsAwait(n.property) ? spill(ctx, rawObj) : rawObj
      const prop: IR = n.computed ? lowerAsyncExpr(ctx, n.property) : ['str', n.property.name]
      return ['get', obj, prop]
    }
    case 'ArrayExpression':
      return ['array', ...lowerArgList(ctx, n.elements)]
    case 'ObjectExpression':
      return lowerAsyncObject(ctx, n)
    case 'ClassExpression': {
      const isErrBase =
        n.superClass &&
        (errorSubclasses.some((en) => ctx.env.builtin(n.superClass as Node, en)) ||
          ctx.env.builtin(n.superClass, 'Array') ||
          ctx.env.importedCtor(n.superClass, 'EventEmitter') ||
          ctx.env.importedCtor(n.superClass, 'AsyncResource'))
      return lowerClassExpression(
        ctx.env,
        n,
        n.superClass && !isErrBase ? lowerAsyncExpr(ctx, n.superClass) : undefined,
      )
    }
    case 'TaggedTemplateExpression': {
      const hasAfter = n.quasi.expressions.some((e) => containsAwait(e))
      return lowerTaggedTemplate(
        ctx.env,
        n,
        (t) => {
          const v = lowerAsyncExpr(ctx, t)
          return hasAfter ? spill(ctx, v) : v
        },
        () => lowerArgList(ctx, n.quasi.expressions),
      )
    }
    case 'TemplateLiteral': {
      const exprs = lowerArgList(ctx, n.expressions)
      let result: IR = ['str', '']
      for (const [i, q] of n.quasis.entries()) {
        if (!q.value.cooked?.isWellFormed()) ctx.env.unit.fail(q, 'invalid template literal')
        if (i) result = ['+', result, exprs[i - 1]]
        if (q.value.cooked) result = ['+', result, ['str', q.value.cooked]]
      }
      return result
    }
    default:
      return ctx.env.unit.fail(n)
  }
}

export function emitReturn(ctx: AsyncCtx, value: IR, clearActiveFin?: FinFrame) {
  const fin = ctx.fins.at(-1)
  if (fin) {
    ctx.emit(['set', fin.valSlot, value])
    ctx.emit(['set', fin.kindSlot, ['num', 1]])
    if (clearActiveFin) ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  if (clearActiveFin) ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
  ctx.emit(['asyncReturn', value])
}

export function emitJump(
  ctx: AsyncCtx,
  targetPc: number,
  targetDepth: number,
  clearSlots: number[] = [],
) {
  if (clearSlots.length) ctx.emit(['asyncClear', ...clearSlots])
  const fin = ctx.fins.at(-1)
  if (fin && fin.depth > targetDepth) {
    let code = fin.jumps.get(targetPc)
    if (code === undefined) {
      code = 3 + fin.jumps.size
      fin.jumps.set(targetPc, code)
    }
    ctx.emit(['set', fin.kindSlot, ['num', code]])
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  ctx.emit(['asyncGoto', targetPc])
}
