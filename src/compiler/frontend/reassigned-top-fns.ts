import type { Node, Function as OxcFunction, Program } from 'oxc-parser'
import { visitorKeys } from 'oxc-parser'

type Stmt = Program['body'][number]

function isNode(x: unknown): x is Node {
  return Boolean(x && typeof x === 'object' && typeof (x as Node).type === 'string')
}

function collectPatternNames(n: Node, out: Set<string>, targets: Set<string>) {
  if (n.type === 'Identifier') {
    if (targets.has(n.name)) {
      out.add(n.name)
    }
    return
  }

  if (n.type === 'AssignmentPattern') {
    collectPatternNames(n.left, out, targets)
    return
  }

  if (n.type === 'RestElement') {
    collectPatternNames(n.argument, out, targets)
    return
  }

  if (n.type === 'ArrayPattern') {
    for (const el of n.elements) {
      if (el) {
        collectPatternNames(el, out, targets)
      }
    }
    return
  }

  if (n.type === 'ObjectPattern') {
    for (const prop of n.properties) {
      collectPatternNames(prop.type === 'RestElement' ? prop.argument : prop.value, out, targets)
    }
  }
}

function collectAssignedNames(body: readonly Stmt[], targets: Set<string>): Set<string> {
  const hit = new Set<string>()
  const visit = (n: Node) => {
    if (n.type === 'AssignmentExpression') {
      collectPatternNames(n.left, hit, targets)
    } else if (n.type === 'UpdateExpression') {
      collectPatternNames(n.argument, hit, targets)
    } else if (
      (n.type === 'ForOfStatement' || n.type === 'ForInStatement') &&
      n.left.type !== 'VariableDeclaration'
    ) {
      collectPatternNames(n.left, hit, targets)
    }

    const keys = visitorKeys[n.type]
    if (!keys) {
      return
    }
    const rec = n as unknown as Record<string, unknown>

    for (const k of keys) {
      const val = rec[k]
      if (Array.isArray(val)) {
        for (const item of val) {
          if (isNode(item)) {
            visit(item)
          }
        }
      } else if (isNode(val)) {
        visit(val)
      }
    }
  }

  for (const stmt of body) {
    visit(stmt)
  }

  return hit
}

function fnDeclToVarDecl(fn: OxcFunction): Stmt {
  if (!fn.id) {
    throw Error('expected named function declaration')
  }
  const id = fn.id
  const init = {
    ...fn,
    type: 'FunctionExpression' as const,
    id: null,
  }
  return {
    type: 'VariableDeclaration',
    kind: 'var',
    declare: false,
    start: fn.start,
    end: fn.end,
    declarations: [
      {
        type: 'VariableDeclarator',
        id,
        init,
        definite: false,
        start: fn.start,
        end: fn.end,
      },
    ],
  } as unknown as Stmt
}

function unwrapObjectSetProto(expr: Node): Node | null {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  while (cur.type === 'LogicalExpression' && cur.operator === '||') {
    cur = cur.left
    while (cur.type === 'ParenthesizedExpression') {
      cur = cur.expression
    }
  }
  if (
    cur.type === 'MemberExpression' &&
    !cur.computed &&
    cur.object.type === 'Identifier' &&
    cur.object.name === 'Object' &&
    cur.property.type === 'Identifier' &&
    cur.property.name === 'setPrototypeOf'
  ) {
    return cur
  }
  return null
}

function tryRewriteExtendStaticsDecl(decl: Node): void {
  if (
    decl.type !== 'VariableDeclarator' ||
    decl.id.type !== 'Identifier' ||
    !decl.init ||
    decl.init.type !== 'FunctionExpression' ||
    !decl.init.body ||
    decl.init.async ||
    decl.init.generator ||
    decl.init.params.length !== 2
  ) {
    return
  }

  const [p0, p1] = decl.init.params
  if (p0.type !== 'Identifier' || p1.type !== 'Identifier') {
    return
  }

  const stmts = decl.init.body.body
  if (stmts.length !== 2) {
    return
  }

  const [s0, s1] = stmts
  if (
    s0.type !== 'ExpressionStatement' ||
    s0.expression.type !== 'AssignmentExpression' ||
    s0.expression.operator !== '=' ||
    s0.expression.left.type !== 'Identifier' ||
    s0.expression.left.name !== decl.id.name
  ) {
    return
  }

  const setProto = unwrapObjectSetProto(s0.expression.right)
  if (!setProto) {
    return
  }

  if (
    s1.type !== 'ReturnStatement' ||
    !s1.argument ||
    s1.argument.type !== 'CallExpression' ||
    s1.argument.callee.type !== 'Identifier' ||
    s1.argument.callee.name !== decl.id.name ||
    s1.argument.arguments.length !== 2
  ) {
    return
  }

  const [a0, a1] = s1.argument.arguments
  if (
    a0.type !== 'Identifier' ||
    a0.name !== p0.name ||
    a1.type !== 'Identifier' ||
    a1.name !== p1.name
  ) {
    return
  }

  stmts.splice(0, 2, {
    type: 'ReturnStatement',
    start: s1.start,
    end: s1.end,
    argument: {
      type: 'CallExpression',
      start: s1.argument.start,
      end: s1.argument.end,
      callee: setProto,
      arguments: [a0, a1],
      optional: false,
    },
  } as unknown as Stmt)
}

export function rewriteExtendStatics(body: readonly Stmt[]): void {
  const visit = (n: Node) => {
    if (n.type === 'VariableDeclarator') {
      tryRewriteExtendStaticsDecl(n)
    }

    const keys = visitorKeys[n.type]
    if (!keys) {
      return
    }
    const rec = n as unknown as Record<string, unknown>

    for (const k of keys) {
      const val = rec[k]
      if (Array.isArray(val)) {
        for (const item of val) {
          if (isNode(item)) {
            visit(item)
          }
        }
      } else if (isNode(val)) {
        visit(val)
      }
    }
  }

  for (const stmt of body) {
    visit(stmt)
  }
}

export function rewriteReassignedTopFns(body: Stmt[]) {
  rewriteExtendStatics(body)
  const topFnNames = new Set<string>()

  for (const n of body) {
    if (n.type === 'FunctionDeclaration' && n.id && n.body && !n.declare) {
      topFnNames.add(n.id.name)
    } else if (
      n.type === 'ExportNamedDeclaration' &&
      n.declaration?.type === 'FunctionDeclaration' &&
      n.declaration.id &&
      n.declaration.body &&
      !n.declaration.declare
    ) {
      topFnNames.add(n.declaration.id.name)
    } else if (
      n.type === 'ExportDefaultDeclaration' &&
      n.declaration.type === 'FunctionDeclaration' &&
      n.declaration.id &&
      n.declaration.body &&
      !n.declaration.declare
    ) {
      topFnNames.add(n.declaration.id.name)
    }
  }

  if (topFnNames.size === 0) {
    return
  }

  const reassigned = collectAssignedNames(body, topFnNames)
  if (reassigned.size === 0) {
    return
  }

  const hoisted: Stmt[] = []
  const rest: Stmt[] = []

  for (const n of body) {
    if (
      n.type === 'FunctionDeclaration' &&
      n.id &&
      n.body &&
      !n.declare &&
      reassigned.has(n.id.name)
    ) {
      hoisted.push(fnDeclToVarDecl(n))
    } else if (
      n.type === 'ExportNamedDeclaration' &&
      n.declaration?.type === 'FunctionDeclaration' &&
      n.declaration.id &&
      n.declaration.body &&
      !n.declaration.declare &&
      reassigned.has(n.declaration.id.name)
    ) {
      hoisted.push({
        ...n,
        declaration: fnDeclToVarDecl(n.declaration),
      } as unknown as Stmt)
    } else if (
      n.type === 'ExportDefaultDeclaration' &&
      n.declaration.type === 'FunctionDeclaration' &&
      n.declaration.id &&
      n.declaration.body &&
      !n.declaration.declare &&
      reassigned.has(n.declaration.id.name)
    ) {
      hoisted.push(fnDeclToVarDecl(n.declaration))
      rest.push({
        ...n,
        declaration: n.declaration.id,
      } as unknown as Stmt)
    } else {
      rest.push(n)
    }
  }

  if (hoisted.length > 0) {
    body.splice(0, body.length, ...hoisted, ...rest)
  }
}
