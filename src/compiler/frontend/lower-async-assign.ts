import type { AssignmentExpression, ForInStatement, NewExpression, Node } from 'oxc-parser'
import { errorSubclasses, type IR } from '../midend/ir.ts'
import { builtinNewOps, importedCtorNewOps, intlCtors } from '../midend/ir-tables.ts'
import type { AsyncCtx } from './lower-async-expr.ts'
import { containsAwait, lowerArgList, lowerAsyncExpr, spill } from './lower-async-expr.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerBind } from './lower-stmt.ts'
import type { Stmt } from './modules.ts'
import { isProcessEnvMember } from './node-builtins.ts'

export function lowerAsyncNew(ctx: AsyncCtx, n: NewExpression): IR {
  const { env } = ctx

  for (const errName of errorSubclasses) {
    if (env.builtin(n.callee, errName)) {
      return ['builtin', `error_new_${errName}`, ...lowerArgList(ctx, n.arguments)]
    }
  }

  if (
    n.callee.type === 'MemberExpression' &&
    !n.callee.computed &&
    n.callee.property.type === 'Identifier' &&
    env.builtin(n.callee.object, 'Intl')
  ) {
    const op = intlCtors.get(n.callee.property.name)
    if (!op) {
      env.unit.fail(n, `unsupported new Intl.${n.callee.property.name}`)
    }
    return ['builtin', op as string, ...lowerArgList(ctx, n.arguments)]
  }

  for (const [name, op] of importedCtorNewOps) {
    if (env.importedCtor(n.callee, name)) {
      return ['builtin', op, ...lowerArgList(ctx, n.arguments)]
    }
  }

  for (const [name, op] of builtinNewOps) {
    if (env.builtin(n.callee, name)) {
      return ['builtin', op, ...lowerArgList(ctx, n.arguments)]
    }
  }

  if (env.builtin(n.callee, 'Buffer')) {
    if (!/[\\/]node_modules[\\/]/.test(env.unit.file)) {
      env.unit.fail(n, 'use Buffer.from or Buffer.alloc instead of new Buffer')
    }
    const args = lowerArgList(ctx, n.arguments)
    if (args.length === 0) {
      return ['builtin', 'buffer_alloc', ['num', 0]]
    }
    if (args.length >= 2) {
      return ['builtin', 'buffer_from', ...args]
    }
    const tmp = spill(ctx, args[0])
    return [
      'if',
      ['===', ['typeof', tmp], ['str', 'number']],
      ['builtin', 'buffer_alloc', tmp],
      ['builtin', 'buffer_from', tmp],
    ]
  }

  const rawC = lowerAsyncExpr(ctx, n.callee)
  const callee = n.arguments.some((a) => containsAwait(a)) ? spill(ctx, rawC) : rawC

  return [
    'invoke',
    ['target', 'construct', 0, callee, ['str', '']],
    ...lowerArgList(ctx, n.arguments),
  ]
}

export function lowerAsyncAssign(ctx: AsyncCtx, n: AssignmentExpression, discard = false): IR {
  const { env } = ctx

  if (n.operator === '=' && (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')) {
    const val = spill(ctx, lowerAsyncExpr(ctx, n.right))
    for (const stmt of lowerBind(env, n.left, val, 'assign')) {
      ctx.emit(stmt)
    }
    return val
  }

  if (n.operator === '&&=' || n.operator === '||=' || n.operator === '??=') {
    const rhsPc = ctx.newState()
    const joinPc = ctx.newState()
    if (n.left.type === 'Identifier') {
      const ref = env.lookup(n.left.name)
      const lhs = ref && !ref.pending ? env.load(ref) : lowerExpr(env, n.left)
      const curSlot = ctx.allocTemp()
      ctx.emit(['set', curSlot, lhs])
      let goRhs: IR
      if (n.operator === '&&=') {
        goRhs = ['local', curSlot]
      } else if (n.operator === '||=') {
        goRhs = ['!', ['local', curSlot]]
      } else {
        goRhs = [
          'lazy',
          '||',
          ['===', ['local', curSlot], ['null']],
          ['===', ['local', curSlot], ['undefined']],
        ]
      }
      ctx.emit(['asyncBranch', goRhs, rhsPc, joinPc])
      ctx.switchTo(rhsPc)
      ctx.emit(['set', curSlot, lowerAsyncExpr(ctx, n.right)])
      ctx.emit(env.storeBinding(n.left, ['local', curSlot]))
      ctx.emit(['asyncGoto', joinPc])
      ctx.switchTo(joinPc)
      return ['local', curSlot]
    }
    env.unit.fail(n, 'async logical member assignment is not supported')
  }

  if (n.left.type === 'Identifier') {
    const rhs = lowerAsyncExpr(ctx, n.right)
    const finalVal: IR =
      n.operator === '=' ? rhs : [n.operator.slice(0, -1), lowerExpr(env, n.left), rhs]
    if (discard) {
      ctx.emit(env.storeBinding(n.left, finalVal))
      return ['undefined']
    }
    const res = spill(ctx, finalVal)
    ctx.emit(env.storeBinding(n.left, res))
    return res
  }

  if (n.left.type === 'MemberExpression') {
    if (n.left.property.type === 'PrivateIdentifier') {
      const info = env.resolvePrivate(n.left.property, n.left.property.name)
      const objRaw = lowerAsyncExpr(ctx, n.left.object)
      const obj = containsAwait(n.right) ? spill(ctx, objRaw) : objRaw
      const rhs = lowerAsyncExpr(ctx, n.right)
      const finalVal: IR =
        n.operator === '='
          ? rhs
          : [
              n.operator.slice(0, -1),
              ['getPriv', info.slot, info.isStatic, obj, ['str', info.mangled]],
              rhs,
            ]
      const res = spill(ctx, finalVal)
      ctx.emit(['setPriv', info.slot, info.isStatic, obj, ['str', info.mangled], res])
      return res
    }
    if (
      !n.left.computed &&
      n.left.property.type === 'Identifier' &&
      n.left.property.name === 'stackTraceLimit' &&
      env.builtin(n.left.object, 'Error')
    ) {
      if (n.operator !== '=') {
        env.unit.fail(n, 'Error.stackTraceLimit only supports = assignment')
      }
      const res = spill(ctx, lowerAsyncExpr(ctx, n.right))
      ctx.emit(['discard', ['builtin', 'error_set_stackTraceLimit', res]])
      return res
    }
    if (
      !n.left.computed &&
      n.left.property.type === 'Identifier' &&
      n.left.property.name === 'title' &&
      (env.builtin(n.left.object, 'process') ||
        (env.namespace(n.left)?.kind === 'builtin_val' &&
          (env.namespace(n.left) as { kind: 'builtin_val'; op: string }).op === 'process_title'))
    ) {
      if (n.operator !== '=') {
        env.unit.fail(n, 'process.title only supports = assignment')
      }
      const res = spill(ctx, lowerAsyncExpr(ctx, n.right))
      ctx.emit(['discard', ['builtin', 'process_set_title', res]])
      return res
    }
    if (n.left.object.type === 'MemberExpression' && isProcessEnvMember(env, n.left.object)) {
      if (n.operator !== '=') {
        env.unit.fail(n, 'process.env only supports = assignment')
      }
      const keyRaw: IR = n.left.computed
        ? lowerAsyncExpr(ctx, n.left.property)
        : ['str', n.left.property.name]
      const key = containsAwait(n.right) ? spill(ctx, keyRaw) : keyRaw
      const res = spill(ctx, lowerAsyncExpr(ctx, n.right))
      ctx.emit(['discard', ['builtin', 'process_env_set', key, res]])
      return res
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
    const res = spill(ctx, finalVal)
    ctx.emit(['write', obj, key, res])
    return res
  }

  return env.unit.fail(n)
}

export function lowerAsyncEffect(ctx: AsyncCtx, n: Node): void {
  const mark = ctx.temps.length
  const expr = n.type === 'ParenthesizedExpression' ? n.expression : n

  if (expr.type === 'SequenceExpression') {
    for (const sub of expr.expressions) {
      lowerAsyncEffect(ctx, sub)
    }
    ctx.clearTemps(mark)
    return
  }

  if (expr.type === 'AssignmentExpression') {
    lowerAsyncAssign(ctx, expr, true)
  } else {
    ctx.emit(['discard', lowerAsyncExpr(ctx, expr)])
  }

  ctx.clearTemps(mark)
}

export function lowerAsyncObject(
  ctx: AsyncCtx,
  n: Extract<Node, { type: 'ObjectExpression' }>,
): IR {
  const keys = new Set<string>()
  const pairs: IR[] = []

  for (const [i, p] of n.properties.entries()) {
    const later = n.properties.slice(i + 1).some((x) => containsAwait(x))
    if (p.type === 'SpreadElement') {
      const val = lowerAsyncExpr(ctx, p.argument)
      pairs.push(['spread', later ? spill(ctx, val) : val])
      continue
    }
    if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init') {
      ctx.env.unit.fail(p, 'expected plain data property')
    }
    let rawKey: unknown = null
    if (p.key.type === 'Identifier') {
      rawKey = p.key.name
    } else if (p.key.type === 'Literal') {
      rawKey = p.key.value
    }
    const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
    if (typeof key !== 'string' || !key.isWellFormed() || key === '__proto__' || keys.has(key)) {
      ctx.env.unit.fail(p, 'expected unique string key without __proto__')
    }
    keys.add(key)
    const val = lowerAsyncExpr(ctx, p.value)
    pairs.push(['str', key], later ? spill(ctx, val) : val)
  }

  return ['object', ...pairs]
}

export function lowerAsyncForIn(
  ctx: AsyncCtx,
  n: ForInStatement,
  lowerAsyncBlock: (ctx: AsyncCtx, body: Stmt) => void,
  clearScopeSlots: (ctx: AsyncCtx) => void,
) {
  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    const left = n.left
    const isDecl = left.type === 'VariableDeclaration'

    if (isDecl && left.kind !== 'const' && left.kind !== 'let' && left.kind !== 'var') {
      ctx.env.unit.fail(n, 'expected for-in with let, const or var')
    }

    const pattern = isDecl ? left.declarations[0].id : left

    if (isDecl && left.kind !== 'var') {
      ctx.env.reserve(pattern)
    }

    const mark = ctx.temps.length
    const src: IR = ['builtin', 'forin_keys', lowerAsyncExpr(ctx, n.right)]
    const iterSlot = ctx.env.allocSlot()
    const elemSlot = ctx.env.allocSlot()
    ctx.emit(['asyncIterInit', iterSlot, src])
    ctx.clearTemps(mark)
    const headPc = ctx.newState()
    const bodyPc = ctx.newState()
    const afterPc = ctx.newState()
    ctx.emit(['asyncGoto', headPc])
    ctx.switchTo(headPc)
    ctx.emit(['asyncIterNext', iterSlot, elemSlot, bodyPc, afterPc])
    ctx.switchTo(bodyPc)
    ctx.loops.push({
      breakPc: afterPc,
      continuePc: headPc,
      depth: ctx.fins.length,
      iterSlot,
      labels,
    })
    let bindKind: 'const' | 'let' | 'assign' = 'assign'
    if (isDecl && left.kind === 'const') {
      bindKind = 'const'
    } else if (isDecl && left.kind === 'let') {
      bindKind = 'let'
    }

    if (!isDecl && pattern.type === 'MemberExpression') {
      ctx.emit([
        'write',
        lowerAsyncExpr(ctx, pattern.object),
        pattern.computed
          ? lowerAsyncExpr(ctx, pattern.property)
          : ['str', pattern.property.type === 'Identifier' ? pattern.property.name : ''],
        ['local', elemSlot],
      ])
    } else {
      for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], bindKind)) {
        ctx.emit(s)
      }
    }

    ctx.emit(['asyncClear', elemSlot])
    lowerAsyncBlock(ctx, n.body)
    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) {
      ctx.emit(['asyncGoto', headPc])
    }
    ctx.loops.pop()
    ctx.switchTo(afterPc)
    ctx.emit(['asyncClear', iterSlot, elemSlot])
  })
}

export function lowerAsyncWhile(
  ctx: AsyncCtx,
  n: Extract<Stmt, { type: 'WhileStatement' | 'DoWhileStatement' }>,
  lowerAsyncBlock: (ctx: AsyncCtx, body: Stmt) => void,
) {
  const labels = ctx.pendingLabels.splice(0)
  const isDo = n.type === 'DoWhileStatement'
  const testPc = ctx.newState()
  const bodyPc = ctx.newState()
  const afterPc = ctx.newState()
  ctx.emit(['asyncGoto', isDo ? bodyPc : testPc])

  if (!isDo) {
    ctx.switchTo(testPc)
    const mark = ctx.temps.length
    ctx.emitBranch(lowerAsyncExpr(ctx, n.test), bodyPc, afterPc, mark)
  }

  ctx.switchTo(bodyPc)
  ctx.loops.push({ breakPc: afterPc, continuePc: testPc, depth: ctx.fins.length, labels })
  lowerAsyncBlock(ctx, n.body)
  if (!ctx.isTerminated()) {
    ctx.emit(['asyncGoto', testPc])
  }
  ctx.loops.pop()

  if (isDo) {
    ctx.switchTo(testPc)
    const mark = ctx.temps.length
    ctx.emitBranch(lowerAsyncExpr(ctx, n.test), bodyPc, afterPc, mark)
  }

  ctx.switchTo(afterPc)
}

export function lowerAsyncLogical(
  ctx: AsyncCtx,
  n: Extract<Node, { type: 'LogicalExpression' }>,
): IR {
  const resSlot = ctx.allocTemp()
  ctx.emit(['set', resSlot, lowerAsyncExpr(ctx, n.left)])
  const rhsPc = ctx.newState()
  const joinPc = ctx.newState()

  if (n.operator === '&&') {
    ctx.emit(['asyncBranch', ['local', resSlot], rhsPc, joinPc])
  } else if (n.operator === '||') {
    ctx.emit(['asyncBranch', ['local', resSlot], joinPc, rhsPc])
  } else {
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

export function lowerAsyncConditional(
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

export function lowerAsyncChain(ctx: AsyncCtx, root: Node): IR {
  const steps: Node[] = []
  let cursor = root

  while (cursor.type === 'MemberExpression' || cursor.type === 'CallExpression') {
    if (cursor.optional) {
      steps.unshift(cursor.type === 'MemberExpression' ? cursor.object : cursor.callee)
    }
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
