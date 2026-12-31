import type { AssignmentExpression, MemberExpression, Node, UpdateExpression } from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import { isProcessEnvMember } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

const compoundAssignOps = new Set([
  '+=',
  '-=',
  '*=',
  '/=',
  '%=',
  '**=',
  '&=',
  '|=',
  '^=',
  '<<=',
  '>>=',
  '>>>=',
])
const logicalAssignOps = new Set(['&&=', '||=', '??='])

type ExprLower = (env: ScopeEnv, n: Node | null) => IR

function logicalCondition(op: string, value: IR): IR {
  if (op === '&&=') return value
  if (op === '||=') return ['!', value]
  return ['lazy', '||', ['===', value, ['null']], ['===', value, ['undefined']]]
}

function isProcessExitCodeTarget(env: ScopeEnv, target: MemberExpression): boolean {
  if (target.computed || target.property.type !== 'Identifier') return false
  if (target.property.name !== 'exitCode') return false
  if (env.builtin(target.object, 'process')) return true
  const b = env.namespace(target)
  return b?.kind === 'builtin_val' && b.op === 'process_get_exitCode'
}

function isProcessTitleTarget(env: ScopeEnv, target: MemberExpression): boolean {
  if (target.computed || target.property.type !== 'Identifier') return false
  if (target.property.name !== 'title') return false
  if (env.builtin(target.object, 'process')) return true
  const b = env.namespace(target)
  return b?.kind === 'builtin_val' && b.op === 'process_title'
}

function lowerPrivateAssignment(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression | UpdateExpression,
  expr: ExprLower,
): IR {
  if (target.property.type !== 'PrivateIdentifier') env.unit.fail(target)
  const info = env.resolvePrivate(target.property, target.property.name)
  if (
    target.object.type === 'ThisExpression' &&
    (env.home?.kind === 'ctor' || env.home?.kind === 'static_block') &&
    env.ready &&
    n.type === 'AssignmentExpression' &&
    n.operator === '=' &&
    info.kind === 'field' &&
    info.isStatic === (env.home.kind === 'static_block')
  ) {
    env.state.control = env.state.exceptions = true
    return ['defineOwn', ['str', info.mangled], expr(env, n.right)]
  }
  if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
  env.state.control = env.state.exceptions = true
  if (n.type === 'UpdateExpression') {
    return [
      'stepPriv',
      info.slot,
      info.isStatic,
      expr(env, target.object),
      ['str', info.mangled],
      n.operator === '++',
      n.prefix,
    ]
  }
  if (n.operator === '=') {
    return [
      'setPriv',
      info.slot,
      info.isStatic,
      expr(env, target.object),
      ['str', info.mangled],
      expr(env, n.right),
    ]
  }
  if (!compoundAssignOps.has(n.operator) && !logicalAssignOps.has(n.operator))
    env.unit.fail(n, `unsupported assignment ${n.operator}`)
  const objSlot = env.allocSlot()
  const base: IR = ['local', objSlot]
  const inits: IR[] = [['init', objSlot, expr(env, target.object)]]
  if (logicalAssignOps.has(n.operator)) {
    const valSlot = env.allocSlot()
    inits.push([
      'init',
      valSlot,
      ['getPriv', info.slot, info.isStatic, base, ['str', info.mangled]],
    ])
    const cond = logicalCondition(n.operator, ['local', valSlot])
    return [
      'block',
      ...inits,
      [
        'if',
        cond,
        ['setPriv', info.slot, info.isStatic, base, ['str', info.mangled], expr(env, n.right)],
      ],
    ]
  }
  const binOp = n.operator.slice(0, -1)
  return [
    'block',
    ...inits,
    [
      'setPriv',
      info.slot,
      info.isStatic,
      base,
      ['str', info.mangled],
      [
        binOp,
        ['getPriv', info.slot, info.isStatic, base, ['str', info.mangled]],
        expr(env, n.right),
      ],
    ],
  ]
}

function lowerMemberStore(env: ScopeEnv, target: MemberExpression, val: IR, expr: ExprLower): IR {
  if (
    !target.computed &&
    target.property.type === 'Identifier' &&
    env.builtin(target.object, 'Error')
  ) {
    if (target.property.name === 'stackTraceLimit') {
      env.state.control = env.state.exceptions = true
      return ['discard', ['builtin', 'error_set_stackTraceLimit', val]]
    }
    if (target.property.name === 'prepareStackTrace') {
      env.state.control = env.state.exceptions = true
      return ['discard', ['builtin', 'error_set_prepareStackTrace', val]]
    }
  }
  if (isProcessExitCodeTarget(env, target)) {
    env.state.control = env.state.exceptions = true
    return ['discard', ['builtin', 'process_set_exitCode', val]]
  }
  if (isProcessTitleTarget(env, target)) {
    return ['discard', ['builtin', 'process_set_title', val]]
  }
  if (env.namespace(target)) env.unit.fail(target, 'cannot write to a module namespace')
  if (target.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(target.property, target.property.name)
    if (
      target.object.type === 'ThisExpression' &&
      (env.home?.kind === 'ctor' || env.home?.kind === 'static_block') &&
      env.ready &&
      info.kind === 'field' &&
      info.isStatic === (env.home.kind === 'static_block')
    ) {
      env.state.control = env.state.exceptions = true
      return ['defineOwn', ['str', info.mangled], val]
    }
    if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
    env.state.control = env.state.exceptions = true
    return [
      'setPriv',
      info.slot,
      info.isStatic,
      expr(env, target.object),
      ['str', info.mangled],
      val,
    ]
  }
  if (target.object.type === 'MemberExpression' && isProcessEnvMember(env, target.object)) {
    if (env.state.noArc) env.unit.fail(target, 'process.env writes require ARC')
    const key: IR = target.computed ? expr(env, target.property) : ['str', target.property.name]
    return ['discard', ['builtin', 'process_env_set', key, val]]
  }
  const field =
    !target.computed && target.property.type === 'Identifier' ? target.property.name : undefined
  if (
    target.object.type === 'ThisExpression' &&
    field !== undefined &&
    (env.home?.kind === 'ctor' || env.home?.kind === 'static_block') &&
    env.ready
  )
    return ['define', ['str', field], val]
  if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
  env.state.control = env.state.exceptions = true
  const key: IR = target.computed ? expr(env, target.property) : ['str', field ?? '']
  return ['write', expr(env, target.object), key, val]
}

export function lowerPatternAssign(env: ScopeEnv, n: Node, value: IR, expr: ExprLower): IR[] {
  if (n.type === 'AssignmentPattern')
    return lowerPatternAssign(env, n.left, ['lazy', 'default', value, expr(env, n.right)], expr)
  if (n.type === 'Identifier') return [env.storeBinding(n, value)]
  if (n.type === 'MemberExpression') return [lowerMemberStore(env, n, value, expr)]
  if (n.type !== 'ArrayPattern' && n.type !== 'ObjectPattern')
    env.unit.fail(n, 'unsupported assignment target')
  const slot = env.allocSlot()
  const base: IR = ['local', slot]
  const code: IR[] = [['init', slot, [n.type === 'ArrayPattern' ? 'asArray' : 'asObject', value]]]
  if (n.type === 'ArrayPattern') {
    n.elements.forEach((e, i) => {
      if (!e) return
      if (e.type === 'RestElement')
        code.push(
          ...lowerPatternAssign(env, e.argument, ['method', 'slice', base, ['num', i]], expr),
        )
      else code.push(...lowerPatternAssign(env, e, ['get', base, ['num', i]], expr))
    })
  } else {
    const keys: IR[] = []
    for (const p of n.properties) {
      if (p.type === 'RestElement') {
        code.push(...lowerPatternAssign(env, p.argument, ['omit', base, ...keys], expr))
        continue
      }
      if (p.computed) env.unit.fail(p, 'computed pattern key')
      const rawKey =
        p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
      const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
      if (typeof key !== 'string' || !key.isWellFormed()) env.unit.fail(p, 'expected string key')
      keys.push(['str', key])
      code.push(...lowerPatternAssign(env, p.value, ['get', base, ['str', key]], expr))
    }
  }
  code.push(['set', slot, ['undefined']])
  return code
}

function lowerMemberAssignment(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression | UpdateExpression,
  expr: ExprLower,
): IR {
  if (n.type === 'AssignmentExpression' && n.operator === '=')
    return lowerMemberStore(env, target, expr(env, n.right), expr)
  if (
    !target.computed &&
    target.property.type === 'Identifier' &&
    env.builtin(target.object, 'Error')
  ) {
    if (target.property.name === 'stackTraceLimit')
      env.unit.fail(n, 'Error.stackTraceLimit only supports = assignment')
    if (target.property.name === 'prepareStackTrace')
      env.unit.fail(n, 'Error.prepareStackTrace only supports = assignment')
  }
  if (isProcessExitCodeTarget(env, target))
    env.unit.fail(n, 'process.exitCode only supports = assignment')
  if (isProcessTitleTarget(env, target))
    env.unit.fail(n, 'process.title only supports = assignment')
  if (env.namespace(target)) env.unit.fail(target, 'cannot write to a module namespace')
  if (target.property.type === 'PrivateIdentifier')
    return lowerPrivateAssignment(env, target, n, expr)
  if (target.object.type === 'MemberExpression' && isProcessEnvMember(env, target.object)) {
    if (env.state.noArc) env.unit.fail(target, 'process.env writes require ARC')
    env.unit.fail(n, 'process.env only supports = assignment')
  }
  const field =
    !target.computed && target.property.type === 'Identifier' ? target.property.name : undefined
  if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
  if (n.type === 'UpdateExpression') {
    const key: IR = target.computed ? expr(env, target.property) : ['str', field ?? '']
    return ['stepField', expr(env, target.object), key, n.operator === '++', n.prefix]
  }
  if (!compoundAssignOps.has(n.operator) && !logicalAssignOps.has(n.operator))
    env.unit.fail(n, `unsupported assignment ${n.operator}`)
  const objSlot = env.allocSlot()
  const base: IR = ['local', objSlot]
  const inits: IR[] = [['init', objSlot, expr(env, target.object)]]
  let key: IR
  if (target.computed) {
    const keySlot = env.allocSlot()
    inits.push(['init', keySlot, expr(env, target.property)])
    key = ['local', keySlot]
  } else {
    key = ['str', field ?? '']
  }
  if (logicalAssignOps.has(n.operator)) {
    const valSlot = env.allocSlot()
    inits.push(['init', valSlot, ['get', base, key]])
    const cond = logicalCondition(n.operator, ['local', valSlot])
    return ['block', ...inits, ['if', cond, ['write', base, key, expr(env, n.right)]]]
  }
  const binOp = n.operator.slice(0, -1)
  return ['block', ...inits, ['write', base, key, [binOp, ['get', base, key], expr(env, n.right)]]]
}

export function lowerAssignment(
  env: ScopeEnv,
  n: AssignmentExpression | UpdateExpression,
  expr: ExprLower,
): IR {
  const target = n.type === 'UpdateExpression' ? n.argument : n.left
  if (
    n.type === 'AssignmentExpression' &&
    n.operator === '=' &&
    (target.type === 'ArrayPattern' || target.type === 'ObjectPattern')
  )
    return ['block', ...lowerPatternAssign(env, target, expr(env, n.right), expr)]
  if (target.type === 'MemberExpression') return lowerMemberAssignment(env, target, n, expr)
  if (target.type !== 'Identifier') return env.unit.fail(target)
  if (n.type === 'UpdateExpression') return env.stepVariable(target, n.operator === '++', n.prefix)
  const op = n.operator
  if (op === '=') return env.storeBinding(target, expr(env, n.right))
  if (logicalAssignOps.has(op)) {
    const store = env.storeBinding(target, expr(env, n.right))
    if (op === '??=') {
      const slot = env.allocSlot()
      return [
        'block',
        ['init', slot, expr(env, target)],
        ['if', logicalCondition(op, ['local', slot]), store],
      ]
    }
    return ['if', logicalCondition(op, expr(env, target)), store]
  }
  if (!compoundAssignOps.has(op)) env.unit.fail(n, `unsupported assignment ${op}`)
  const binOp = op.slice(0, -1)
  return env.storeBinding(target, [binOp, expr(env, target), expr(env, n.right)])
}

type BindLower = (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[]

function lowerPrivateAssignExpr(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression,
  expr: ExprLower,
): IR {
  if (target.property.type !== 'PrivateIdentifier') env.unit.fail(target)
  const info = env.resolvePrivate(target.property, target.property.name)
  const valSlot = env.allocSlot()
  if (
    target.object.type === 'ThisExpression' &&
    (env.home?.kind === 'ctor' || env.home?.kind === 'static_block') &&
    env.ready &&
    n.operator === '=' &&
    info.kind === 'field' &&
    info.isStatic === (env.home.kind === 'static_block')
  ) {
    env.state.control = env.state.exceptions = true
    return [
      'seq',
      ['init', valSlot, expr(env, n.right)],
      ['defineOwn', ['str', info.mangled], ['local', valSlot]],
      ['local', valSlot],
    ]
  }
  if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
  env.state.control = env.state.exceptions = true
  const objSlot = env.allocSlot()
  const base: IR = ['local', objSlot]
  if (n.operator === '=') {
    return [
      'seq',
      ['init', objSlot, expr(env, target.object)],
      ['init', valSlot, expr(env, n.right)],
      ['setPriv', info.slot, info.isStatic, base, ['str', info.mangled], ['local', valSlot]],
      ['local', valSlot],
    ]
  }
  if (logicalAssignOps.has(n.operator)) {
    return [
      'seq',
      ['init', objSlot, expr(env, target.object)],
      ['init', valSlot, ['getPriv', info.slot, info.isStatic, base, ['str', info.mangled]]],
      [
        'if',
        logicalCondition(n.operator, ['local', valSlot]),
        [
          'block',
          ['set', valSlot, expr(env, n.right)],
          ['setPriv', info.slot, info.isStatic, base, ['str', info.mangled], ['local', valSlot]],
        ],
      ],
      ['local', valSlot],
    ]
  }
  if (!compoundAssignOps.has(n.operator)) env.unit.fail(n, `unsupported assignment ${n.operator}`)
  const binOp = n.operator.slice(0, -1)
  return [
    'seq',
    ['init', objSlot, expr(env, target.object)],
    [
      'init',
      valSlot,
      [
        binOp,
        ['getPriv', info.slot, info.isStatic, base, ['str', info.mangled]],
        expr(env, n.right),
      ],
    ],
    ['setPriv', info.slot, info.isStatic, base, ['str', info.mangled], ['local', valSlot]],
    ['local', valSlot],
  ]
}

function lowerSpecialMemberAssignExpr(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression,
  expr: ExprLower,
): IR | null {
  if (
    !target.computed &&
    target.property.type === 'Identifier' &&
    env.builtin(target.object, 'Error')
  ) {
    if (target.property.name === 'stackTraceLimit') {
      if (n.operator !== '=') env.unit.fail(n, 'Error.stackTraceLimit only supports = assignment')
      env.state.control = env.state.exceptions = true
      const valSlot = env.allocSlot()
      return [
        'seq',
        ['init', valSlot, expr(env, n.right)],
        ['discard', ['builtin', 'error_set_stackTraceLimit', ['local', valSlot]]],
        ['local', valSlot],
      ]
    }
    if (target.property.name === 'prepareStackTrace') {
      if (n.operator !== '=') env.unit.fail(n, 'Error.prepareStackTrace only supports = assignment')
      env.state.control = env.state.exceptions = true
      const valSlot = env.allocSlot()
      return [
        'seq',
        ['init', valSlot, expr(env, n.right)],
        ['discard', ['builtin', 'error_set_prepareStackTrace', ['local', valSlot]]],
        ['local', valSlot],
      ]
    }
  }
  if (isProcessExitCodeTarget(env, target)) {
    if (n.operator !== '=') env.unit.fail(n, 'process.exitCode only supports = assignment')
    env.state.control = env.state.exceptions = true
    const valSlot = env.allocSlot()
    return [
      'seq',
      ['init', valSlot, expr(env, n.right)],
      ['discard', ['builtin', 'process_set_exitCode', ['local', valSlot]]],
      ['local', valSlot],
    ]
  }
  if (isProcessTitleTarget(env, target)) {
    if (n.operator !== '=') env.unit.fail(n, 'process.title only supports = assignment')
    const valSlot = env.allocSlot()
    return [
      'seq',
      ['init', valSlot, expr(env, n.right)],
      ['discard', ['builtin', 'process_set_title', ['local', valSlot]]],
      ['local', valSlot],
    ]
  }
  return null
}

function lowerMemberAssignExpr(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression,
  expr: ExprLower,
): IR {
  const special = lowerSpecialMemberAssignExpr(env, target, n, expr)
  if (special) return special
  if (env.namespace(target)) env.unit.fail(target, 'cannot write to a module namespace')
  if (target.property.type === 'PrivateIdentifier')
    return lowerPrivateAssignExpr(env, target, n, expr)
  if (target.object.type === 'MemberExpression' && isProcessEnvMember(env, target.object)) {
    if (env.state.noArc) env.unit.fail(target, 'process.env writes require ARC')
    if (n.operator !== '=') env.unit.fail(n, 'process.env only supports = assignment')
    const keySlot = env.allocSlot()
    const valSlot = env.allocSlot()
    const keyIr: IR = target.computed ? expr(env, target.property) : ['str', target.property.name]
    return [
      'seq',
      ['init', keySlot, keyIr],
      ['init', valSlot, expr(env, n.right)],
      ['discard', ['builtin', 'process_env_set', ['local', keySlot], ['local', valSlot]]],
      ['local', valSlot],
    ]
  }
  const field =
    !target.computed && target.property.type === 'Identifier' ? target.property.name : undefined
  const own = target.object.type === 'ThisExpression' && field !== undefined
  if (
    own &&
    (env.home?.kind === 'ctor' || env.home?.kind === 'static_block') &&
    env.ready &&
    n.operator === '='
  ) {
    const valSlot = env.allocSlot()
    return [
      'seq',
      ['init', valSlot, expr(env, n.right)],
      ['define', ['str', field], ['local', valSlot]],
      ['local', valSlot],
    ]
  }
  if (env.state.noArc) env.unit.fail(target, 'property writes require ARC')
  env.state.control = env.state.exceptions = true
  const objSlot = env.allocSlot()
  const base: IR = ['local', objSlot]
  const inits: IR[] = [['init', objSlot, expr(env, target.object)]]
  let key: IR
  if (target.computed) {
    const keySlot = env.allocSlot()
    inits.push(['init', keySlot, expr(env, target.property)])
    key = ['local', keySlot]
  } else {
    key = ['str', field ?? '']
  }
  const valSlot = env.allocSlot()
  if (n.operator === '=') {
    return [
      'seq',
      ...inits,
      ['init', valSlot, expr(env, n.right)],
      ['write', base, key, ['local', valSlot]],
      ['local', valSlot],
    ]
  }
  if (logicalAssignOps.has(n.operator)) {
    return [
      'seq',
      ...inits,
      ['init', valSlot, ['get', base, key]],
      [
        'if',
        logicalCondition(n.operator, ['local', valSlot]),
        ['block', ['set', valSlot, expr(env, n.right)], ['write', base, key, ['local', valSlot]]],
      ],
      ['local', valSlot],
    ]
  }
  if (!compoundAssignOps.has(n.operator)) env.unit.fail(n, `unsupported assignment ${n.operator}`)
  const binOp = n.operator.slice(0, -1)
  return [
    'seq',
    ...inits,
    ['init', valSlot, [binOp, ['get', base, key], expr(env, n.right)]],
    ['write', base, key, ['local', valSlot]],
    ['local', valSlot],
  ]
}

export function lowerAssignmentExpr(
  env: ScopeEnv,
  n: AssignmentExpression,
  expr: ExprLower,
  _bind: BindLower,
): IR {
  const target = n.left
  if (n.operator === '=' && (target.type === 'ArrayPattern' || target.type === 'ObjectPattern')) {
    const valSlot = env.allocSlot()
    return [
      'seq',
      ['init', valSlot, expr(env, n.right)],
      ...lowerPatternAssign(env, target, ['local', valSlot], expr),
      ['local', valSlot],
    ]
  }
  if (target.type === 'MemberExpression') return lowerMemberAssignExpr(env, target, n, expr)
  if (target.type !== 'Identifier') return env.unit.fail(target)
  return ['seq', lowerAssignment(env, n, expr), expr(env, target)]
}
