import type {
  AssignmentExpression,
  CallExpression,
  MemberExpression,
  NewExpression,
  Node,
} from 'oxc-parser'
import {
  abortSignalCalls,
  arrayCalls,
  bareNewOnlyNames,
  bufferCalls,
  builtinInstanceKinds,
  builtinNewOps,
  consoleCalls,
  dateCalls,
  globalCalls,
  globalCryptoCalls,
  type IR,
  jsonCalls,
  mathCalls,
  methods,
  numberCalls,
  objectCalls,
  perfCalls,
  promiseCalls,
  responseCalls,
  stringCalls,
  throwingMethods,
  uint8Calls,
  urlCalls,
} from './ir.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerBind } from './lower-stmt.ts'
import { isProcessEnvMember, lowerProcessCall } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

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
}

export class AsyncCtx {
  env: ScopeEnv
  states: AsyncState[] = []
  cur = 0
  handlers: HandlerFrame[] = []
  fins: FinFrame[] = []
  loops: LoopFrame[] = []
  temps: number[] = []

  constructor(env: ScopeEnv) {
    this.env = env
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
      last === 'asyncFinDispatch'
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
  if (!node) return false
  if (node.type === 'AwaitExpression') return true
  if (
    node.type === 'FunctionExpression' ||
    node.type === 'ArrowFunctionExpression' ||
    node.type === 'FunctionDeclaration' ||
    node.type === 'ClassDeclaration' ||
    node.type === 'ClassExpression'
  )
    return false
  for (const val of Object.values(node)) {
    if (!val || typeof val !== 'object') continue
    if (Array.isArray(val)) {
      for (const item of val) {
        if (item && typeof item === 'object' && 'type' in item && containsAwait(item as Node))
          return true
      }
    } else if ('type' in val && containsAwait(val as Node)) return true
  }
  return false
}

function spill(ctx: AsyncCtx, expr: IR): IR {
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
    ['URL', urlCalls, 'url_'],
    ['Response', responseCalls, 'response_'],
    ['AbortSignal', abortSignalCalls, 'abortsignal_'],
    ['crypto', globalCryptoCalls, 'crypto_'],
    ['console', consoleCalls, 'console_'],
  ]
  for (const [ns, set, prefix] of builtins) {
    if (!env.builtin(c.object, ns)) continue
    if (!set.has(name)) env.unit.fail(n, `unsupported ${ns}.${name}`)
    const args = lowerArgList(ctx, n.arguments)
    if (ns === 'Math') return ['math', name, ...args]
    if (ns === 'Array' && name === 'isArray') return ['isArray', ...args]
    return ['builtin', `${prefix}${name}`, ...args]
  }
  if (!methods.has(name) && !env.state.classMethods.has(name)) {
    if (c.optional) {
      const rawCallee = lowerAsyncExpr(ctx, c)
      const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawCallee) : rawCallee
      return ['invoke', callee, ...lowerArgList(ctx, n.arguments)]
    }
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (throwingMethods.has(name)) env.state.control = env.state.exceptions = true
  const rawObj = lowerAsyncExpr(ctx, c.object)
  const obj = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawObj) : rawObj
  return ['method', name, obj, ...lowerArgList(ctx, n.arguments)]
}

function lowerAsyncCall(ctx: AsyncCtx, n: CallExpression): IR {
  const { env } = ctx
  const c = n.callee
  if (env.builtin(c, 'Error')) {
    if (n.arguments.length > 1 || n.arguments[0]?.type === 'SpreadElement')
      env.unit.fail(n, 'Error accepts one message')
    return ['errorObject', n.arguments.length ? lowerAsyncExpr(ctx, n.arguments[0]) : ['undefined']]
  }
  if (env.importedCtor(c, 'EventEmitter')) env.unit.fail(n, 'EventEmitter requires new')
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
    c.object.type === 'Identifier' &&
    env.builtin(c.object, 'console') &&
    c.property.name === 'log'
  )
    return ['log', ...lowerArgList(ctx, n.arguments)]
  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => lowerArgList(ctx, n.arguments))
    if (procCall) return procCall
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
  if (env.builtin(n.callee, 'Error')) {
    if (n.arguments.length > 1 || n.arguments[0]?.type === 'SpreadElement')
      env.unit.fail(n, 'Error accepts one message')
    return ['errorObject', n.arguments.length ? lowerAsyncExpr(ctx, n.arguments[0]) : ['undefined']]
  }
  if (env.importedCtor(n.callee, 'EventEmitter'))
    return ['builtin', 'events_emitter_new', ...lowerArgList(ctx, n.arguments)]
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

export function lowerAsyncAssign(ctx: AsyncCtx, n: AssignmentExpression): void {
  const { env } = ctx
  if (n.operator === '=' && (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')) {
    const val = lowerAsyncExpr(ctx, n.right)
    for (const stmt of lowerBind(env, n.left, val, 'assign')) ctx.emit(stmt)
    return
  }
  if (n.operator === '&&=' || n.operator === '||=' || n.operator === '??=') {
    const rhsPc = ctx.newState()
    const joinPc = ctx.newState()
    if (n.left.type === 'Identifier') {
      const ref = env.lookup(n.left.name)
      const lhs = ref && !ref.pending ? env.load(ref) : lowerExpr(env, n.left)
      const curSlot = ctx.allocTemp()
      ctx.emit(['set', curSlot, lhs])
      const goRhs: IR =
        n.operator === '&&='
          ? ['local', curSlot]
          : n.operator === '||='
            ? ['!', ['local', curSlot]]
            : [
                'lazy',
                '||',
                ['===', ['local', curSlot], ['null']],
                ['===', ['local', curSlot], ['undefined']],
              ]
      ctx.emit(['asyncBranch', goRhs, rhsPc, joinPc])
      ctx.switchTo(rhsPc)
      ctx.emit(env.storeBinding(n.left, lowerAsyncExpr(ctx, n.right)))
      ctx.emit(['asyncGoto', joinPc])
      ctx.switchTo(joinPc)
      return
    }
    env.unit.fail(n, 'async logical member assignment is not supported')
  }
  if (n.left.type === 'Identifier') {
    const rhs = lowerAsyncExpr(ctx, n.right)
    if (n.operator === '=') {
      ctx.emit(env.storeBinding(n.left, rhs))
      return
    }
    const cur = lowerExpr(env, n.left)
    ctx.emit(env.storeBinding(n.left, [n.operator.slice(0, -1), cur, rhs]))
    return
  }
  if (n.left.type === 'MemberExpression') {
    if (n.left.property.type === 'PrivateIdentifier') env.unit.fail(n.left)
    if (n.left.object.type === 'MemberExpression' && isProcessEnvMember(env, n.left.object)) {
      if (n.operator !== '=') env.unit.fail(n, 'process.env only supports = assignment')
      const keyRaw: IR = n.left.computed
        ? lowerAsyncExpr(ctx, n.left.property)
        : ['str', n.left.property.name]
      const key = containsAwait(n.right) ? spill(ctx, keyRaw) : keyRaw
      ctx.emit(['discard', ['builtin', 'process_env_set', key, lowerAsyncExpr(ctx, n.right)]])
      return
    }
    const objRaw = lowerAsyncExpr(ctx, n.left.object)
    const needObjSpill = containsAwait(n.left.property) || containsAwait(n.right)
    const obj = needObjSpill ? spill(ctx, objRaw) : objRaw
    const keyRaw: IR = n.left.computed
      ? lowerAsyncExpr(ctx, n.left.property)
      : ['str', n.left.property.name]
    const key = containsAwait(n.right) ? spill(ctx, keyRaw) : keyRaw
    const rhs = lowerAsyncExpr(ctx, n.right)
    const finalVal: IR =
      n.operator === '=' ? rhs : [n.operator.slice(0, -1), ['get', obj, key], rhs]
    ctx.emit(['write', obj, key, finalVal])
    return
  }
  env.unit.fail(n)
}

function lowerAsyncObject(ctx: AsyncCtx, n: Extract<Node, { type: 'ObjectExpression' }>): IR {
  const keys = new Set<string>()
  const pairs: IR[] = []
  for (const [i, p] of n.properties.entries()) {
    const later = n.properties.slice(i + 1).some((x) => containsAwait(x))
    if (p.type === 'SpreadElement') {
      const val = lowerAsyncExpr(ctx, p.argument)
      pairs.push(['spread', later ? spill(ctx, val) : val])
      continue
    }
    if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init')
      ctx.env.unit.fail(p, 'expected plain data property')
    const rawKey =
      p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
    const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
    if (typeof key !== 'string' || !key.isWellFormed() || key === '__proto__' || keys.has(key))
      ctx.env.unit.fail(p, 'expected unique string key without __proto__')
    keys.add(key)
    const val = lowerAsyncExpr(ctx, p.value)
    pairs.push(['str', key], later ? spill(ctx, val) : val)
  }
  return ['object', ...pairs]
}

export function lowerAsyncExpr(ctx: AsyncCtx, n: Node | null): IR {
  if (!n) throw Error('missing expression')
  const rep = ctx.env.replacements.get(n)
  if (rep) return rep
  if (!containsAwait(n)) return lowerExpr(ctx.env, n)
  switch (n.type) {
    case 'AwaitExpression': {
      const val = lowerAsyncExpr(ctx, n.argument)
      const dst = ctx.allocTemp()
      const resumePc = ctx.newState()
      ctx.emit(['asyncAwait', val, resumePc])
      ctx.switchTo(resumePc)
      ctx.emit(['asyncResume', dst])
      return ['local', dst]
    }
    case 'TSAsExpression':
    case 'TSSatisfiesExpression':
    case 'TSNonNullExpression':
    case 'TSTypeAssertion':
    case 'ParenthesizedExpression':
      return lowerAsyncExpr(ctx, n.expression)
    case 'UnaryExpression': {
      if (n.operator === 'typeof') return ['typeof', lowerAsyncExpr(ctx, n.argument)]
      if (n.operator === 'void') return ['void', lowerAsyncExpr(ctx, n.argument)]
      if (!['!', '-', '+', '~'].includes(n.operator))
        ctx.env.unit.fail(n, `unsupported unary ${n.operator}`)
      const op = n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : n.operator
      return [op, lowerAsyncExpr(ctx, n.argument)]
    }
    case 'BinaryExpression': {
      if (n.left.type === 'PrivateIdentifier') return ctx.env.unit.fail(n)
      const rawL = lowerAsyncExpr(ctx, n.left)
      const left = containsAwait(n.right) ? spill(ctx, rawL) : rawL
      if (n.operator === 'instanceof') {
        if (ctx.env.builtin(n.right, 'Error')) return ['isError', left]
        for (const [name, kind] of builtinInstanceKinds) {
          if (ctx.env.builtin(n.right, name)) return ['isKind', kind, left]
        }
        if (ctx.env.builtin(n.right, 'Buffer')) return ['isBuffer', left]
        if (ctx.env.builtin(n.right, 'TextEncoder')) return ['isTextEncoder', left]
        if (ctx.env.builtin(n.right, 'TextDecoder')) return ['isTextDecoder', left]
        if (ctx.env.builtin(n.right, 'Event')) return ['isEvent', left]
        if (ctx.env.builtin(n.right, 'CustomEvent')) return ['isCustomEvent', left]
        if (ctx.env.importedCtor(n.right, 'EventEmitter')) return ['isKind', 'event_emitter', left]
        if (ctx.env.builtin(n.right, 'Object')) return ['isObjectInstance', left]
        return ['instance', left, lowerAsyncExpr(ctx, n.right)]
      }
      return [n.operator, left, lowerAsyncExpr(ctx, n.right)]
    }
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
      if (n.property.type === 'PrivateIdentifier') ctx.env.unit.fail(n)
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
