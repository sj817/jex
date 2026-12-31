import type { AssignmentExpression, MemberExpression, Node } from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import {
  compoundAssignOps,
  type ExprLower,
  isProcessExitCodeTarget,
  isProcessTitleTarget,
  logicalAssignOps,
  logicalCondition,
  lowerAssignment,
  lowerPatternAssign,
} from './lower-assign.ts'
import { isProcessEnvMember } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

type BindLower = (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[]

function lowerPrivateAssignExpr(
  env: ScopeEnv,
  target: MemberExpression,
  n: AssignmentExpression,
  expr: ExprLower,
): IR {
  if (target.property.type !== 'PrivateIdentifier') {
    env.unit.fail(target)
  }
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

  if (env.state.noArc) {
    env.unit.fail(target, 'property writes require ARC')
  }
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

  if (!compoundAssignOps.has(n.operator)) {
    env.unit.fail(n, `unsupported assignment ${n.operator}`)
  }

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
      if (n.operator !== '=') {
        env.unit.fail(n, 'Error.stackTraceLimit only supports = assignment')
      }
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
      if (n.operator !== '=') {
        env.unit.fail(n, 'Error.prepareStackTrace only supports = assignment')
      }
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
    if (n.operator !== '=') {
      env.unit.fail(n, 'process.exitCode only supports = assignment')
    }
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
    if (n.operator !== '=') {
      env.unit.fail(n, 'process.title only supports = assignment')
    }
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
  if (special) {
    return special
  }

  if (env.namespace(target)) {
    env.unit.fail(target, 'cannot write to a module namespace')
  }

  if (target.property.type === 'PrivateIdentifier') {
    return lowerPrivateAssignExpr(env, target, n, expr)
  }

  if (target.object.type === 'MemberExpression' && isProcessEnvMember(env, target.object)) {
    if (env.state.noArc) {
      env.unit.fail(target, 'process.env writes require ARC')
    }
    if (n.operator !== '=') {
      env.unit.fail(n, 'process.env only supports = assignment')
    }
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

  if (env.state.noArc) {
    env.unit.fail(target, 'property writes require ARC')
  }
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

  if (!compoundAssignOps.has(n.operator)) {
    env.unit.fail(n, `unsupported assignment ${n.operator}`)
  }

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

  if (target.type === 'MemberExpression') {
    return lowerMemberAssignExpr(env, target, n, expr)
  }

  if (target.type !== 'Identifier') {
    return env.unit.fail(target)
  }

  return ['seq', lowerAssignment(env, n, expr), expr(env, target)]
}
