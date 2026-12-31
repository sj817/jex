import type { Node } from 'oxc-parser'
import type { AsyncCtx } from './lower-async-expr.ts'
import { nodeHasSuspend } from './lower-gen.ts'

const STRUCT_BLOCKED = new Set([
  'ReturnStatement',
  'ThrowStatement',
  'TryStatement',
  'LabeledStatement',
  'ForOfStatement',
  'ForInStatement',
])

function hasStructuredBlocker(
  node: Node | null | undefined,
  inLoop = false,
  inSwitch = false,
): boolean {
  if (!node) {
    return false
  }
  if (node.type === 'BreakStatement') {
    return (!inLoop && !inSwitch) || !!node.label
  }

  if (node.type === 'ContinueStatement') {
    return !inLoop || !!node.label
  }
  if (STRUCT_BLOCKED.has(node.type)) {
    return true
  }
  if (
    node.type === 'VariableDeclaration' &&
    (node.kind === 'using' || node.kind === 'await using')
  ) {
    return true
  }

  if (
    node.type === 'FunctionExpression' ||
    node.type === 'ArrowFunctionExpression' ||
    node.type === 'FunctionDeclaration' ||
    node.type === 'ClassDeclaration' ||
    node.type === 'ClassExpression'
  ) {
    return false
  }

  const isLoop =
    node.type === 'WhileStatement' ||
    node.type === 'DoWhileStatement' ||
    node.type === 'ForStatement'
  const isSwitch = node.type === 'SwitchStatement'

  for (const [k, val] of Object.entries(node)) {
    if (!val || typeof val !== 'object') {
      continue
    }
    const childInLoop = inLoop || (isLoop && k === 'body')
    const childInSwitch = inSwitch || (isSwitch && k === 'cases')
    if (Array.isArray(val)) {
      for (const item of val) {
        if (
          item &&
          typeof item === 'object' &&
          'type' in item &&
          hasStructuredBlocker(item as Node, childInLoop, childInSwitch)
        ) {
          return true
        }
      }
    } else if ('type' in val && hasStructuredBlocker(val as Node, childInLoop, childInSwitch)) {
      return true
    }
  }

  return false
}

export function canStayStructured(ctx: AsyncCtx, n: Node): boolean {
  if (ctx.env.pendingLoopLabels.length > 0) {
    return false
  }
  return !nodeHasSuspend(n) && !hasStructuredBlocker(n)
}
