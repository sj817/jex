import type {
  BinaryExpression,
  Node,
  TSEnumDeclaration,
  TSEnumMember,
  UnaryExpression,
} from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import { ensureContainerBinding } from './lower-ts.ts'
import type { ScopeEnv } from './scope.ts'

type EnumVal = number | string

function unwrapEnumExpr(n: Node): Node {
  let cur = n
  while (
    cur.type === 'ParenthesizedExpression' ||
    cur.type === 'TSAsExpression' ||
    cur.type === 'TSSatisfiesExpression' ||
    cur.type === 'TSNonNullExpression' ||
    cur.type === 'TSTypeAssertion'
  ) {
    cur = cur.expression
  }
  return cur
}

function evalUnaryEnum(op: UnaryExpression['operator'], val: EnumVal): number | null {
  if (op === '+') {
    return Number(val)
  }
  if (op === '-') {
    return -Number(val)
  }
  if (op === '~') {
    return ~Number(val)
  }
  return null
}

function evalBinaryEnum(
  op: BinaryExpression['operator'],
  left: EnumVal,
  right: EnumVal,
): EnumVal | null {
  if (op === '+') {
    if (typeof left === 'string' || typeof right === 'string') {
      return `${left}${right}`
    }
    return left + right
  }

  const l = Number(left)
  const r = Number(right)

  switch (op) {
    case '-':
      return l - r
    case '*':
      return l * r
    case '/':
      return l / r
    case '%':
      return l % r
    case '**':
      return l ** r
    case '<<':
      return l << r
    case '>>':
      return l >> r
    case '>>>':
      return l >>> r
    case '&':
      return l & r
    case '|':
      return l | r
    case '^':
      return l ^ r
    default:
      return null
  }
}

function evalEnumConstExpr(
  node: Node,
  enumName: string,
  members: Map<string, EnumVal>,
): EnumVal | null {
  const n = unwrapEnumExpr(node)

  if (n.type === 'Literal') {
    if (typeof n.value === 'number' || typeof n.value === 'string') {
      return n.value
    }
    return null
  }

  if (n.type === 'Identifier') {
    const found = members.get(n.name)
    return found === undefined ? null : found
  }

  if (n.type === 'MemberExpression') {
    const obj = unwrapEnumExpr(n.object)
    if (obj.type === 'Identifier' && obj.name === enumName) {
      let key: string | null = null
      if (!n.computed && n.property.type === 'Identifier') {
        key = n.property.name
      } else if (n.computed && n.property.type === 'Literal') {
        key = String(n.property.value)
      }
      if (key !== null && members.has(key)) {
        return members.get(key) ?? null
      }
    }
    return null
  }

  if (n.type === 'TemplateLiteral' && n.expressions.length === 0) {
    return n.quasis[0]?.value.cooked ?? null
  }

  if (n.type === 'UnaryExpression') {
    const arg = evalEnumConstExpr(n.argument, enumName, members)
    return arg === null ? null : evalUnaryEnum(n.operator, arg)
  }

  if (n.type === 'BinaryExpression') {
    const left = evalEnumConstExpr(n.left, enumName, members)
    const right = evalEnumConstExpr(n.right, enumName, members)
    if (left === null || right === null) {
      return null
    }
    return evalBinaryEnum(n.operator, left, right)
  }

  return null
}

function enumMemberKey(env: ScopeEnv, m: TSEnumMember): string {
  if (m.id.type === 'Identifier') {
    return m.id.name
  }
  if (
    m.id.type === 'Literal' &&
    (typeof m.id.value === 'string' || typeof m.id.value === 'number')
  ) {
    return String(m.id.value)
  }
  return env.unit.fail(m.id, 'unsupported enum member name')
}

function lowerEnumBody(
  env: ScopeEnv,
  n: TSEnumDeclaration,
  enumRef: IR,
  lowerExpr: (env: ScopeEnv, node: Node) => IR,
): IR[] {
  const out: IR[] = []
  const values = new Map<string, EnumVal>()
  let nextNum: number | null = 0

  for (const member of n.body.members) {
    const key = enumMemberKey(env, member)
    if (member.initializer) {
      const evaluated = evalEnumConstExpr(member.initializer, n.id.name, values)
      if (typeof evaluated === 'number') {
        values.set(key, evaluated)
        nextNum = evaluated + 1
        out.push(['write', enumRef, ['str', key], ['num', evaluated]])
        out.push(['write', enumRef, ['str', String(evaluated)], ['str', key]])
      } else if (typeof evaluated === 'string') {
        values.set(key, evaluated)
        nextNum = null
        out.push(['write', enumRef, ['str', key], ['str', evaluated]])
      } else {
        nextNum = null
        const valSlot = env.allocSlot()
        const valRef: IR = ['local', valSlot]
        out.push(['init', valSlot, lowerExpr(env, member.initializer)])
        out.push(['write', enumRef, ['str', key], valRef])
        out.push([
          'if',
          ['===', ['typeof', valRef], ['str', 'number']],
          ['write', enumRef, valRef, ['str', key]],
        ])
      }
      continue
    }
    if (nextNum === null) {
      env.unit.fail(member, 'enum member must have initializer')
    }
    const val = nextNum
    nextNum = val + 1
    values.set(key, val)
    out.push(['write', enumRef, ['str', key], ['num', val]])
    out.push(['write', enumRef, ['str', String(val)], ['str', key]])
  }

  return out
}

export function lowerEnumDecl(
  env: ScopeEnv,
  n: TSEnumDeclaration,
  lowerExpr: (env: ScopeEnv, node: Node) => IR,
  targetObj?: IR,
): IR[] {
  if (n.declare) {
    return []
  }
  const { ref, init } = ensureContainerBinding(env, n.id, targetObj)
  return [...init, ...lowerEnumBody(env, n, ref, lowerExpr)]
}
