import type { Node, ObjectExpression, Function as OxcFunction, UnaryExpression } from 'oxc-parser'
import { builtinFunctionNames, type IR } from '../midend/ir.ts'
import { lowerInstanceof } from './lower-builtin.ts'
import { lowerFunctionExpr } from './lower-values.ts'
import { isProcessEnvMember } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

type ExprLower = (env: ScopeEnv, n: Node | null) => IR

export function lowerChain(env: ScopeEnv, root: Node, lowerExpr: ExprLower): IR {
  const steps: Node[] = []
  let cursor = root

  while (cursor.type === 'MemberExpression' || cursor.type === 'CallExpression') {
    if (
      cursor.type === 'CallExpression' &&
      cursor.optional &&
      cursor.callee.type === 'MemberExpression' &&
      !cursor.callee.optional
    ) {
      steps.unshift(cursor.callee.object)
      cursor = cursor.callee.object
      continue
    }
    if (cursor.optional) {
      steps.unshift(cursor.type === 'MemberExpression' ? cursor.object : cursor.callee)
    }
    cursor = cursor.type === 'MemberExpression' ? cursor.object : cursor.callee
  }

  function next(i: number): IR {
    const base = steps[i]
    if (!base) {
      if (
        root.type === 'CallExpression' &&
        root.optional &&
        root.callee.type === 'MemberExpression' &&
        root.callee.property.type !== 'PrivateIdentifier'
      ) {
        const objIR = lowerExpr(env, root.callee.object)
        const fnIR = lowerExpr(env, root.callee)
        const fnSlot = env.allocSlot()
        const args = root.arguments.map((a) => lowerExpr(env, a))
        return ['guard', fnSlot, fnIR, ['method', 'call', ['local', fnSlot], objIR, ...args]]
      }
      return lowerExpr(env, root)
    }
    const value = lowerExpr(env, base)
    const slot = env.allocSlot()
    env.replacements.set(base, ['local', slot])
    const result = next(i + 1)
    env.replacements.delete(base)
    return ['guard', slot, value, result]
  }

  return next(0)
}

export function lowerUnaryExpr(env: ScopeEnv, n: UnaryExpression, lowerExpr: ExprLower): IR {
  if (n.operator === 'typeof') {
    const x = n.argument
    if (x.type === 'Identifier' && !env.lookup(x.name)) {
      const b = env.unit.names.get(x.name)
      if (b?.kind === 'builtin_ctor' || (b?.kind === 'namespace' && b.call)) {
        return ['str', 'function']
      }
      if (b?.kind === 'namespace') {
        return ['str', 'object']
      }
      if (!b) {
        if (builtinFunctionNames.has(x.name)) {
          return ['str', 'function']
        }
        if (
          [
            'Math',
            'JSON',
            'console',
            'process',
            'performance',
            'crypto',
            'AbortSignal',
            'Reflect',
            'Intl',
            'navigator',
            'globalThis',
            'global',
          ].includes(x.name)
        ) {
          return ['str', 'object']
        }
        if (!['Infinity', 'NaN'].includes(x.name)) {
          return ['str', 'undefined']
        }
      }
    }
    if (x.type === 'MemberExpression' && env.namespace(x)?.kind === 'builtin_ctor') {
      return ['str', 'function']
    }
    return ['typeof', lowerExpr(env, x)]
  }

  if (n.operator === 'void') {
    return ['void', lowerExpr(env, n.argument)]
  }
  if (n.operator === 'delete') {
    return lowerDeleteExpr(env, n, lowerExpr)
  }

  if (!['!', '-', '+', '~'].includes(n.operator)) {
    env.unit.fail(n, `unsupported unary ${n.operator}`)
  }

  let op: string = n.operator
  if (n.operator === '-') {
    op = 'neg'
  } else if (n.operator === '+') {
    op = 'pos'
  }

  return [op, lowerExpr(env, n.argument)]
}

export function lowerDeleteExpr(env: ScopeEnv, n: UnaryExpression, lowerExpr: ExprLower): IR {
  const arg = n.argument

  if (arg.type === 'Identifier') {
    env.unit.fail(n, 'delete of unqualified identifier')
  }

  if (arg.type === 'MemberExpression') {
    if (arg.property.type === 'PrivateIdentifier') {
      env.unit.fail(n, 'cannot delete private member')
    }
    if (env.state.noArc) {
      env.unit.fail(n, 'property writes require ARC')
    }
    env.state.control = env.state.exceptions = true
    const key: IR = arg.computed ? lowerExpr(env, arg.property) : ['str', arg.property.name]
    if (arg.object.type === 'MemberExpression' && isProcessEnvMember(env, arg.object)) {
      return ['builtin', 'process_env_delete', key]
    }
    return ['delete', lowerExpr(env, arg.object), key]
  }

  if (arg.type === 'ChainExpression' && arg.expression.type === 'MemberExpression') {
    const m = arg.expression
    if (m.property.type === 'PrivateIdentifier') {
      env.unit.fail(n, 'cannot delete private member')
    }
    if (env.state.noArc) {
      env.unit.fail(n, 'property writes require ARC')
    }
    env.state.control = env.state.exceptions = true
    const slot = env.allocSlot()
    const key: IR = m.computed ? lowerExpr(env, m.property) : ['str', m.property.name]
    return [
      'lazy',
      '??',
      ['guard', slot, lowerExpr(env, m.object), ['delete', ['local', slot], key]],
      ['bool', true],
    ]
  }

  return ['lazy', '??', ['void', lowerExpr(env, arg)], ['bool', true]]
}

const binaryOps = new Set([
  '+',
  '-',
  '*',
  '/',
  '%',
  '**',
  '&',
  '|',
  '^',
  '<<',
  '>>',
  '>>>',
  '<',
  '<=',
  '>',
  '>=',
  '==',
  '!=',
  '===',
  '!==',
])

export function lowerBinaryExpr(
  env: ScopeEnv,
  n: Extract<Node, { type: 'BinaryExpression' }>,
  lowerExpr: ExprLower,
): IR {
  if (n.left.type === 'PrivateIdentifier') {
    if (n.operator !== 'in') {
      return env.unit.fail(n)
    }
    env.state.control = env.state.exceptions = true
    const info = env.resolvePrivate(n.left, n.left.name)
    return ['hasPriv', info.slot, info.isStatic, lowerExpr(env, n.right)]
  }

  if (n.operator === 'in') {
    env.state.control = env.state.exceptions = true
    if (n.right.type === 'MemberExpression' && isProcessEnvMember(env, n.right)) {
      return ['builtin', 'process_env_has', lowerExpr(env, n.left)]
    }
    if (
      env.builtin(n.right, 'Error') &&
      n.left.type === 'Literal' &&
      typeof n.left.value === 'string' &&
      (n.left.value === 'captureStackTrace' ||
        n.left.value === 'isError' ||
        n.left.value === 'stackTraceLimit' ||
        n.left.value === 'prepareStackTrace')
    ) {
      return ['bool', true]
    }
    return ['in', lowerExpr(env, n.left), lowerExpr(env, n.right)]
  }

  if (n.operator === 'instanceof') {
    return lowerInstanceof(env, n.left, n.right, lowerExpr)
  }

  if (
    (n.operator === '===' || n.operator === '!==' || n.operator === '==' || n.operator === '!=') &&
    (env.builtin(n.left, 'globalThis') || env.builtin(n.left, 'global')) &&
    (env.builtin(n.right, 'globalThis') || env.builtin(n.right, 'global'))
  ) {
    return ['bool', n.operator === '===' || n.operator === '==']
  }

  if (!binaryOps.has(n.operator)) {
    env.unit.fail(n, `unsupported operator ${n.operator}`)
  }

  return [n.operator, lowerExpr(env, n.left), lowerExpr(env, n.right)]
}

export function lowerObjectExpr(env: ScopeEnv, n: ObjectExpression, lowerExpr: ExprLower): IR {
  const seen = new Set<string>()
  const pairs: IR[] = []

  for (const p of n.properties) {
    if (p.type === 'SpreadElement') {
      pairs.push(lowerExpr(env, p))
      continue
    }
    if (p.type !== 'Property') {
      env.unit.fail(p, 'expected property')
    }
    const isAccessor = p.kind === 'get' || p.kind === 'set'
    if (isAccessor) {
      if (p.computed) {
        env.unit.fail(p, 'computed accessor keys are not supported')
      }
      if (p.value.type !== 'FunctionExpression' || p.value.async || p.value.generator) {
        env.unit.fail(p, 'expected synchronous accessor function')
      }
      env.state.hasAccessors = env.state.control = env.state.exceptions = true
    } else if (p.kind !== 'init') {
      env.unit.fail(p, 'expected plain data property')
    }
    if (p.computed) {
      env.state.control = env.state.exceptions = true
      const val =
        p.method && p.value.type === 'FunctionExpression'
          ? lowerFunctionExpr(env, p.value, true)
          : lowerExpr(env, p.value)
      pairs.push(lowerExpr(env, p.key), val)
      continue
    }
    let rawKey: unknown = null
    if (p.key.type === 'Identifier') {
      rawKey = p.key.name
    } else if (p.key.type === 'Literal') {
      rawKey = p.key.value
    }
    const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
    if (typeof key !== 'string' || !key.isWellFormed()) {
      env.unit.fail(p, 'expected unique string key')
    }
    if (key === '__proto__' && !isAccessor) {
      if (seen.has('__proto__')) {
        env.unit.fail(p, 'duplicate __proto__ property')
      }
      seen.add('__proto__')
      env.state.control = env.state.exceptions = true
      pairs.push(['str', '\x00proto'], lowerExpr(env, p.value))
      continue
    }
    if (key === '__proto__') {
      env.unit.fail(p, 'expected unique string key without __proto__')
    }
    if (isAccessor) {
      const accTag = `${p.kind}:${key}`
      if (seen.has(accTag) || seen.has(`val:${key}`)) {
        env.unit.fail(p, 'duplicate or conflicting accessor')
      }
      seen.add(accTag)
      const fnExpr = lowerFunctionExpr(env, p.value as OxcFunction, true)
      pairs.push(['str', `\x00${p.kind === 'get' ? 'g' : 's'}:${key}`], fnExpr)
    } else {
      if (seen.has(`val:${key}`) || seen.has(`get:${key}`) || seen.has(`set:${key}`)) {
        env.unit.fail(p, 'expected unique string key without __proto__')
      }
      seen.add(`val:${key}`)
      const val =
        p.method && p.value.type === 'FunctionExpression'
          ? lowerFunctionExpr(env, p.value, true)
          : lowerExpr(env, p.value)
      pairs.push(['str', key], val)
    }
  }

  return ['object', ...pairs]
}
