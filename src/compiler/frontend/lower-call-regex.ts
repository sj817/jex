import type { CallExpression, MemberExpression, Node } from 'oxc-parser'
import { errorSubclasses, type IR } from '../midend/ir.ts'
import { lowerExpr } from './lower-expr.ts'
import { resolveConstRegexBinding } from './lower-regex-bind.ts'
import { resolveRegexLitCall } from './regex-aot-registry.ts'
import type { ScopeEnv } from './scope.ts'

const errorCtorCallNames = [...errorSubclasses, 'DOMException'] as const

export function lowerErrorCtorCall(
  env: ScopeEnv,
  c: MemberExpression,
  name: string,
  rawArgs: Node[],
): IR | null {
  if (name !== 'call' && name !== 'apply') {
    return null
  }

  for (const errName of errorCtorCallNames) {
    if (!env.builtin(c.object, errName)) {
      continue
    }
    env.state.control = env.state.exceptions = true
    const thisArg: IR = rawArgs.length > 0 ? lowerExpr(env, rawArgs[0]) : ['undefined']
    if (name === 'call') {
      return [
        'builtin',
        'error_ctor_call',
        ['str', errName],
        thisArg,
        ...rawArgs.slice(1).map((a) => lowerExpr(env, a)),
      ]
    }
    const argsArr = rawArgs.length > 1 ? rawArgs[1] : null
    return [
      'builtin',
      'error_ctor_call',
      ['str', errName],
      thisArg,
      ...(argsArr ? ([['spread', lowerExpr(env, argsArr)]] as IR[]) : []),
    ]
  }

  return null
}

function staticRegexStr(raw: Node): string | null {
  let n = raw
  while (n.type === 'ParenthesizedExpression') {
    n = n.expression
  }
  if (n.type === 'Literal' && typeof n.value === 'string') {
    return n.value
  }
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1) {
    return n.quasis[0].value.cooked ?? null
  }
  return null
}

function asRegexLit(env: ScopeEnv, raw: Node): { pattern: string; flags: string } | null {
  let n = raw

  while (n.type === 'ParenthesizedExpression') {
    n = n.expression
  }

  if (n.type === 'Literal' && 'regex' in n && n.regex) {
    if (!n.regex.pattern.isWellFormed()) {
      env.unit.fail(n, 'invalid RegExp literal')
    }
    return { pattern: n.regex.pattern, flags: n.regex.flags }
  }

  if (
    n.type === 'NewExpression' &&
    env.builtin(n.callee, 'RegExp') &&
    n.arguments.length >= 1 &&
    n.arguments.length <= 2
  ) {
    const pat = staticRegexStr(n.arguments[0])
    if (pat === null || !pat.isWellFormed()) {
      return null
    }
    const flags = n.arguments.length === 2 ? staticRegexStr(n.arguments[1]) : ''
    if (flags === null || !flags.isWellFormed()) {
      return null
    }
    return { pattern: pat, flags }
  }

  return null
}

function emitRegexLitIR(
  kind: 'test' | 'exec' | 'search' | 'replace' | 'split',
  lit: { pattern: string; flags: string },
  rest: IR[],
): IR {
  const dispatch = resolveRegexLitCall(kind, lit.pattern, lit.flags)
  if (dispatch.useAot) {
    return [
      'builtin',
      dispatch.op,
      ['num', dispatch.id],
      ['str', lit.pattern],
      ['str', lit.flags],
      ...rest,
    ]
  }
  return ['builtin', dispatch.op, ['str', lit.pattern], ['str', lit.flags], ...rest]
}

export function lowerRegexLitMemberCall(
  env: ScopeEnv,
  n: CallExpression,
  c: MemberExpression,
  name: string,
): IR | null {
  if (c.computed || c.optional) {
    return null
  }

  if (n.arguments.some((a) => a.type === 'SpreadElement')) {
    return null
  }

  const litRecv = asRegexLit(env, c.object)
  const recvLit = litRecv ?? resolveConstRegexBinding(env, c.object)

  if (
    recvLit &&
    (name === 'test' || name === 'exec') &&
    !recvLit.flags.includes('g') &&
    !recvLit.flags.includes('y') &&
    n.arguments.length <= 1
  ) {
    const dispatch = resolveRegexLitCall(name, recvLit.pattern, recvLit.flags)
    if (!litRecv && name === 'test' && !dispatch.useAot) {
      return null
    }
    env.state.control = env.state.exceptions = true
    const argIr: IR = n.arguments[0] ? lowerExpr(env, n.arguments[0]) : ['undefined']
    return dispatch.useAot
      ? [
          'builtin',
          dispatch.op,
          ['num', dispatch.id],
          ['str', recvLit.pattern],
          ['str', recvLit.flags],
          argIr,
        ]
      : ['builtin', dispatch.op, ['str', recvLit.pattern], ['str', recvLit.flags], argIr]
  }

  if (n.arguments.length === 0) {
    return null
  }

  const argLit = asRegexLit(env, n.arguments[0])
  if (!argLit) {
    return null
  }

  if (name === 'search' && n.arguments.length === 1) {
    env.state.control = env.state.exceptions = true
    return emitRegexLitIR('search', argLit, [lowerExpr(env, c.object)])
  }

  if ((name === 'replace' || name === 'replaceAll') && n.arguments.length === 2) {
    if (name === 'replaceAll' && !argLit.flags.includes('g')) {
      return null
    }
    env.state.control = env.state.exceptions = true
    const recvIr = lowerExpr(env, c.object)
    const replIr = lowerExpr(env, n.arguments[1])
    return emitRegexLitIR('replace', argLit, [recvIr, replIr, ['bool', name === 'replaceAll']])
  }

  if (name === 'split' && n.arguments.length <= 2) {
    env.state.control = env.state.exceptions = true
    const recvIr = lowerExpr(env, c.object)
    const limIr: IR = n.arguments[1] ? lowerExpr(env, n.arguments[1]) : ['undefined']
    return emitRegexLitIR('split', argLit, [recvIr, limIr])
  }

  return null
}
