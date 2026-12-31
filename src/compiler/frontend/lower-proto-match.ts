import type { Class, Expression, MethodDefinition, Node, Function as OxcFunction } from 'oxc-parser'
import { unwrapParens, type WalkRefsFn } from './lower-proto-sibling.ts'

export function makeMethod(
  keyName: string,
  fn: OxcFunction,
  kind: 'constructor' | 'method',
): MethodDefinition {
  const key = { type: 'Identifier' as const, name: keyName, start: fn.start, end: fn.end }
  const value = {
    type: 'FunctionExpression' as const,
    id: null,
    generator: fn.generator,
    async: fn.async,
    params: fn.params,
    body: fn.body,
    start: fn.start,
    end: fn.end,
  } as OxcFunction

  return {
    type: 'MethodDefinition',
    key,
    value,
    kind,
    computed: false,
    static: false,
    start: fn.start,
    end: fn.end,
  } as MethodDefinition
}

export function makeClassDecl(
  name: string,
  ctorFn: OxcFunction,
  methods: { key: string; fn: OxcFunction }[],
): Class {
  const body: MethodDefinition[] = [makeMethod('constructor', ctorFn, 'constructor')]
  for (const m of methods) {
    body.push(makeMethod(m.key, m.fn, 'method'))
  }
  return {
    type: 'ClassDeclaration',
    decorators: [],
    id: { type: 'Identifier', name, start: ctorFn.start, end: ctorFn.end },
    superClass: null,
    body: { type: 'ClassBody', body, start: ctorFn.start, end: ctorFn.end },
    start: ctorFn.start,
    end: ctorFn.end,
  } as Class
}

export function isProtoAliasInit(init: Expression | null | undefined, ctorName: string): boolean {
  const p = unwrapParens(init)
  return (
    !!p &&
    p.type === 'MemberExpression' &&
    !p.computed &&
    p.object.type === 'Identifier' &&
    p.object.name === ctorName &&
    p.property.type === 'Identifier' &&
    p.property.name === 'prototype'
  )
}

export function matchProtoMethodAssign(
  expr: Expression,
  protoName: string,
): { key: string; fn: OxcFunction } | null {
  const e = unwrapParens(expr)

  if (e?.type !== 'AssignmentExpression' || e.operator !== '=') {
    return null
  }

  if (e.left.type !== 'MemberExpression' || e.left.computed) {
    return null
  }

  if (e.left.object.type !== 'Identifier' || e.left.object.name !== protoName) {
    return null
  }

  if (e.left.property.type !== 'Identifier') {
    return null
  }

  const rhs = unwrapParens(e.right)

  if (rhs?.type !== 'FunctionExpression' || rhs.async || rhs.generator) {
    return null
  }

  return { key: e.left.property.name, fn: rhs }
}

export function tryConvertProtoIife(outerName: string, init: Expression | null): Class | null {
  const call = unwrapParens(init)

  if (call?.type !== 'CallExpression' || call.arguments.length !== 0) {
    return null
  }

  const callee = unwrapParens(call.callee)

  if (callee?.type !== 'FunctionExpression' || callee.async || callee.generator) {
    return null
  }

  if (callee.params.length !== 0 || !callee.body) {
    return null
  }

  const stmts = callee.body.body
  if (stmts.length < 3) {
    return null
  }

  const ctor = stmts[0]

  if (ctor.type !== 'FunctionDeclaration' || !ctor.id || !ctor.body) {
    return null
  }

  const ctorName = ctor.id.name
  const protoDecl = stmts[1]

  if (protoDecl.type !== 'VariableDeclaration' || protoDecl.declarations.length !== 1) {
    return null
  }

  const pd = protoDecl.declarations[0]

  if (pd.id.type !== 'Identifier' || !isProtoAliasInit(pd.init, ctorName)) {
    return null
  }

  const protoName = pd.id.name
  const methods: { key: string; fn: OxcFunction }[] = []
  const collect = (expr: Expression): boolean => {
    const m = matchProtoMethodAssign(expr, protoName)
    if (!m) {
      return false
    }
    methods.push(m)
    return true
  }

  for (let i = 2; i < stmts.length - 1; i++) {
    const s = stmts[i]
    if (s.type !== 'ExpressionStatement') {
      return null
    }
    const ex = unwrapParens(s.expression)
    if (!ex) {
      return null
    }
    if (ex.type === 'SequenceExpression') {
      if (!ex.expressions.every(collect)) {
        return null
      }
    } else if (!collect(ex)) {
      return null
    }
  }

  const ret = stmts[stmts.length - 1]

  if (ret.type !== 'ReturnStatement' || !ret.argument) {
    return null
  }

  const retExpr = unwrapParens(ret.argument)
  if (!retExpr) {
    return null
  }
  if (retExpr.type === 'Identifier' && retExpr.name === ctorName) {
    return methods.length ? makeClassDecl(outerName, ctor, methods) : null
  }

  if (retExpr.type === 'SequenceExpression' && retExpr.expressions.length >= 2) {
    const last = unwrapParens(retExpr.expressions[retExpr.expressions.length - 1])
    if (last?.type !== 'Identifier' || last.name !== ctorName) {
      return null
    }
    for (let i = 0; i < retExpr.expressions.length - 1; i++) {
      if (!collect(retExpr.expressions[i])) {
        return null
      }
    }
    return methods.length ? makeClassDecl(outerName, ctor, methods) : null
  }

  return null
}

export function hasOuterCapture(
  cls: Class,
  outerNames: Set<string>,
  walkRefs: WalkRefsFn,
): boolean {
  const selfName = cls.id?.name ?? ''

  for (const m of cls.body.body) {
    if (m.type !== 'MethodDefinition' || !m.value.body) {
      continue
    }
    const refs = new Set<string>()
    walkRefs(m.value.body, refs, new Set())
    const locals = new Set<string>()
    walkRefs(m.value.params, locals, new Set())
    const collectLocals = (node: unknown) => {
      if (!node || typeof node !== 'object') {
        return
      }

      if (Array.isArray(node)) {
        return node.forEach(collectLocals)
      }

      const n = node as Record<string, unknown>

      if (
        (n.type === 'VariableDeclarator' || n.type === 'FunctionDeclaration') &&
        (n.id as Node | null)?.type === 'Identifier'
      ) {
        locals.add((n.id as Extract<Node, { type: 'Identifier' }>).name)
      }

      for (const v of Object.values(n)) {
        if (v && typeof v === 'object') {
          collectLocals(v)
        }
      }
    }
    collectLocals(m.value.body)
    for (const r of refs) {
      if (r !== selfName && !locals.has(r) && outerNames.has(r)) {
        return true
      }
    }
  }

  return false
}
