import type { CallExpression, MemberExpression, NewExpression, Node } from 'oxc-parser'
import {
  abortSignalCalls,
  arrayBufferCalls,
  arrayCalls,
  bareNewOnlyNames,
  bufferCalls,
  builtinNewOps,
  consoleCalls,
  dateCalls,
  errorSubclasses,
  type GenKind,
  globalCalls,
  globalCryptoCalls,
  type IR,
  importedCtorNewOps,
  intlCtors,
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
import { lowerAsyncObject } from './lower-async-assign.ts'
import { lowerInstanceof, lowerTaggedTemplate } from './lower-builtin.ts'
import { lowerClassExpression } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerYieldExpr, nodeHasSuspend } from './lower-gen.ts'
import { isProcessEnvMember, lowerProcessCall } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export { lowerAsyncAssign } from './lower-async-assign.ts'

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

function lowerArgList(ctx: AsyncCtx, nodes: Node[]): IR[] {
  const hasAfter = nodes.map((_, i) => nodes.slice(i + 1).some((x) => containsAwait(x)))
  const out: IR[] = []
  for (const [i, arg] of nodes.entries()) {
    if (arg.type === 'SpreadElement') {
      const inner = lowerAsyncExpr(ctx, arg.argument)
      out.push(['spread', hasAfter[i] ? spill(ctx, inner) : inner])
    } else {
      const val = lowerAsyncExpr(ctx, arg)
      out.push(hasAfter[i] ? spill(ctx, val) : val)
    }
  }
  return out
}

function lowerAsyncLogical(ctx: AsyncCtx, n: Extract<Node, { type: 'LogicalExpression' }>): IR {
  const resSlot = ctx.allocTemp()
  ctx.emit(['set', resSlot, lowerAsyncExpr(ctx, n.left)])
  const rhsPc = ctx.newState()
  const joinPc = ctx.newState()
  if (n.operator === '&&') ctx.emit(['asyncBranch', ['local', resSlot], rhsPc, joinPc])
  else if (n.operator === '||') ctx.emit(['asyncBranch', ['local', resSlot], joinPc, rhsPc])
  else {
    const nonNull: IR = [
      'lazy',
      '&&',
      ['!==', ['local', resSlot], ['null']],
      ['!==', ['local', resSlot], ['undefined']],
    ]
    ctx.emit(['asyncBranch', nonNull, joinPc, rhsPc])
  }
  ctx.switchTo(rhsPc)
  const mark = ctx.temps.length
  const rval = lowerAsyncExpr(ctx, n.right)
  ctx.emit(['set', resSlot, rval])
  ctx.clearTemps(mark)
  ctx.emit(['asyncGoto', joinPc])
  ctx.switchTo(joinPc)
  return ['local', resSlot]
}

function lowerAsyncConditional(
  ctx: AsyncCtx,
  n: Extract<Node, { type: 'ConditionalExpression' }>,
): IR {
  const test = lowerAsyncExpr(ctx, n.test)
  const resSlot = ctx.allocTemp()
  const consPc = ctx.newState()
  const altPc = ctx.newState()
  const joinPc = ctx.newState()
  ctx.emit(['asyncBranch', test, consPc, altPc])
  for (const [pc, branch] of [
    [consPc, n.consequent],
    [altPc, n.alternate],
  ] as const) {
    ctx.switchTo(pc)
    const mark = ctx.temps.length
    ctx.emit(['set', resSlot, lowerAsyncExpr(ctx, branch)])
    ctx.clearTemps(mark)
    ctx.emit(['asyncGoto', joinPc])
  }
  ctx.switchTo(joinPc)
  return ['local', resSlot]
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
  if (
    (env.builtin(c.object, 'globalThis') || env.builtin(c.object, 'global')) &&
    globalCalls.has(name)
  ) {
    return ['builtin', `global_${name}`, ...lowerArgList(ctx, n.arguments)]
  }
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
  const knownObj = env.state.objectMethods.has(name)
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
  for (const [name] of importedCtorNewOps)
    if (env.importedCtor(c, name)) env.unit.fail(n, `${name} requires new`)
  for (const name of bareNewOnlyNames)
    if (env.builtin(c, name)) env.unit.fail(n, `${name} requires new`)
  if (env.builtin(c, 'Buffer')) env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  if (env.builtin(c, 'RegExp')) return ['builtin', 'regex_call', ...lowerArgList(ctx, n.arguments)]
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
  const fn =
    c.type === 'MemberExpression'
      ? ns
      : c.type === 'Identifier' && !env.lookup(c.name)
        ? env.unit.names.get(c.name)
        : undefined
  const bfn = fn?.kind === 'builtin_fn' ? fn : fn?.kind === 'namespace' ? fn.call : undefined
  if (bfn) return ['builtin', bfn.op, ...lowerArgList(ctx, n.arguments)]
  if (fn?.kind === 'fn') return ['call', fn.id, ...lowerArgList(ctx, n.arguments)]
  const rawCallee = lowerAsyncExpr(ctx, c)
  const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawCallee) : rawCallee
  return ['invoke', callee, ...lowerArgList(ctx, n.arguments)]
}

function lowerAsyncNew(ctx: AsyncCtx, n: NewExpression): IR {
  const { env } = ctx
  for (const errName of errorSubclasses) {
    if (env.builtin(n.callee, errName))
      return ['builtin', `error_new_${errName}`, ...lowerArgList(ctx, n.arguments)]
  }
  if (
    n.callee.type === 'MemberExpression' &&
    !n.callee.computed &&
    n.callee.property.type === 'Identifier' &&
    env.builtin(n.callee.object, 'Intl')
  ) {
    const op = intlCtors.get(n.callee.property.name)
    if (!op) env.unit.fail(n, `unsupported new Intl.${n.callee.property.name}`)
    return ['builtin', op as string, ...lowerArgList(ctx, n.arguments)]
  }
  for (const [name, op] of importedCtorNewOps) {
    if (env.importedCtor(n.callee, name)) return ['builtin', op, ...lowerArgList(ctx, n.arguments)]
  }
  for (const [name, op] of builtinNewOps) {
    if (env.builtin(n.callee, name)) return ['builtin', op, ...lowerArgList(ctx, n.arguments)]
  }
  if (env.builtin(n.callee, 'Buffer'))
    env.unit.fail(n, 'use Buffer.from or Buffer.alloc instead of new Buffer')
  const rawC = lowerAsyncExpr(ctx, n.callee)
  const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawC) : rawC
  return [
    'invoke',
    ['target', 'construct', 0, callee, ['str', '']],
    ...lowerArgList(ctx, n.arguments),
  ]
}

function lowerAsyncChain(ctx: AsyncCtx, root: Node): IR {
  const steps: Node[] = []
  let cursor = root
  while (cursor.type === 'MemberExpression' || cursor.type === 'CallExpression') {
    if (cursor.optional)
      steps.unshift(cursor.type === 'MemberExpression' ? cursor.object : cursor.callee)
    cursor = cursor.type === 'MemberExpression' ? cursor.object : cursor.callee
  }
  const resSlot = ctx.allocTemp()
  const joinPc = ctx.newState()
  function next(i: number) {
    const base = steps[i]
    if (!base) {
      ctx.emit(['set', resSlot, lowerAsyncExpr(ctx, root)])
      ctx.emit(['asyncGoto', joinPc])
      return
    }
    const baseSlot = ctx.allocTemp()
    ctx.emit(['set', baseSlot, lowerAsyncExpr(ctx, base)])
    const contPc = ctx.newState()
    const nilPc = ctx.newState()
    const ok: IR = [
      'lazy',
      '&&',
      ['!==', ['local', baseSlot], ['null']],
      ['!==', ['local', baseSlot], ['undefined']],
    ]
    ctx.emit(['asyncBranch', ok, contPc, nilPc])
    ctx.switchTo(nilPc)
    ctx.emit(['set', resSlot, ['undefined']])
    ctx.emit(['asyncGoto', joinPc])
    ctx.switchTo(contPc)
    ctx.env.replacements.set(base, ['local', baseSlot])
    next(i + 1)
    ctx.env.replacements.delete(base)
  }
  next(0)
  ctx.switchTo(joinPc)
  return ['local', resSlot]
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

export function lowerAsyncExpr(ctx: AsyncCtx, n: Node | null): IR {
  if (!n) throw Error('missing expression')
  const rep = ctx.env.replacements.get(n)
  if (rep) return rep
  if (!containsAwait(n)) return lowerExpr(ctx.env, n)
  switch (n.type) {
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
    case 'ParenthesizedExpression':
      return lowerAsyncExpr(ctx, n.expression)
    case 'UnaryExpression': {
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
          const key: IR = arg.computed
            ? lowerAsyncExpr(ctx, arg.property)
            : ['str', arg.property.name]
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
    case 'ArrayExpression': {
      if (n.elements.some((e) => !e)) ctx.env.unit.fail(n, 'expected dense array')
      return ['array', ...lowerArgList(ctx, n.elements as Node[])]
    }
    case 'ObjectExpression':
      return lowerAsyncObject(ctx, n)
    case 'ClassExpression': {
      const isErrBase =
        n.superClass &&
        (errorSubclasses.some((en) => ctx.env.builtin(n.superClass as Node, en)) ||
          ctx.env.importedCtor(n.superClass, 'EventEmitter'))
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
