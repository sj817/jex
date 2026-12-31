import type {
  AssignmentPattern,
  Expression,
  Function as FnNode,
  IdentifierName,
  IdentifierReference,
  Node,
  Statement,
  YieldExpression,
} from 'oxc-parser'
import type { Unit } from './modules.ts'

export const MAX_CALLEE_NODES = 120

export const MAX_INLINE_DEPTH = 2
export const MAX_STMT_BUDGET = 240

export type Rec = Record<string, unknown>
type RetMode = { kind: 'tail' } | { kind: 'break'; label: string; resVar: string | null }

interface UnitSafety {
  subclassed: Set<string>
  mutatedProps: Set<string>
}

interface ParamInfo {
  name: string
  init: Expression | null
}

export interface CalleeInfo {
  name: string
  body: Statement[]
  params: ParamInfo[]
  locals: Set<string>
  hasReturn: boolean
  isSingleTailReturn: boolean
  mayFallThrough: boolean
}

export interface RewriteCtx {
  callees: Map<string, CalleeInfo>
  budget: number
  changed: boolean
}

const safetyCache = new WeakMap<Unit, UnitSafety>()

export const isNode = (v: unknown): v is Rec & { type: string } =>
  typeof v === 'object' && v !== null && typeof (v as Rec).type === 'string'
export const isId = (n: unknown): n is IdentifierName | IdentifierReference =>
  isNode(n) && n.type === 'Identifier' && typeof n.name === 'string'
const isProtoMember = (n: unknown): boolean =>
  isNode(n) &&
  n.type === 'MemberExpression' &&
  !n.computed &&
  isId(n.property) &&
  n.property.name === 'prototype'
export const nd = <T>(type: string, span: Node, props: Rec): T =>
  ({ type, ...props, start: span.start, end: span.end }) as unknown as T

export const mkId = (name: string, span: Node) =>
  nd<IdentifierReference>('Identifier', span, { name })
export const mkUndef = (span: Node) => nd<Expression>('Identifier', span, { name: 'undefined' })
export const mkExprStmt = (expression: Expression, span: Node) =>
  nd<Statement>('ExpressionStatement', span, { expression })

export const mkBlock = (body: Statement[], span: Node) =>
  nd<Statement>('BlockStatement', span, { body })
export const mkAssign = (left: Expression, operator: string, right: Expression, span: Node) =>
  nd<Expression>('AssignmentExpression', span, { operator, left, right })
export const mkLet = (name: string, init: Expression, span: Node) =>
  nd<Statement>('VariableDeclaration', span, {
    kind: 'let',
    declarations: [
      { type: 'VariableDeclarator', id: mkId(name, span), init, start: span.start, end: span.end },
    ],
  })

export function walk(v: unknown, fn: (n: Rec & { type: string }) => boolean | undefined): void {
  if (Array.isArray(v)) {
    for (const item of v) {
      walk(item, fn)
    }
    return
  }
  if (!isNode(v) || fn(v) === false) {
    return
  }
  for (const k of Object.keys(v)) {
    if (k === 'start' || k === 'end' || k === 'loc' || k === 'type') {
      continue
    }
    if (v[k] && typeof v[k] === 'object') {
      walk(v[k], fn)
    }
  }
}

export function getUnitSafety(unit: Unit): UnitSafety {
  const cached = safetyCache.get(unit)
  if (cached) {
    return cached
  }
  const subclassed = new Set<string>()

  const mutatedProps = new Set<string>()
  walk(unit.body, (n) => {
    if ((n.type === 'ClassDeclaration' || n.type === 'ClassExpression') && isId(n.superClass)) {
      subclassed.add(n.superClass.name)
    } else if (
      n.type === 'AssignmentExpression' &&
      isNode(n.left) &&
      n.left.type === 'MemberExpression'
    ) {
      if (isProtoMember(n.left.object)) {
        if (!n.left.computed && isId(n.left.property)) {
          mutatedProps.add(n.left.property.name)
        } else if (n.left.computed) {
          mutatedProps.add('*')
        }
      }
    } else if (n.type === 'CallExpression' && isNode(n.callee) && Array.isArray(n.arguments)) {
      const c = n.callee
      const isObjHelper =
        c.type === 'MemberExpression' &&
        !c.computed &&
        isId(c.object) &&
        isId(c.property) &&
        (c.object.name === 'Object' || c.object.name === 'Reflect') &&
        (c.property.name === 'assign' ||
          c.property.name === 'defineProperty' ||
          c.property.name === 'defineProperties')
      if (isObjHelper && n.arguments.length > 0 && isProtoMember(n.arguments[0])) {
        mutatedProps.add('*')
      }
    }
    return undefined
  })
  const s = { subclassed, mutatedProps }
  safetyCache.set(unit, s)
  return s
}

function parseParams(fn: FnNode): ParamInfo[] | null {
  const out: ParamInfo[] = []
  for (const p of fn.params) {
    if (p.type === 'Identifier') {
      out.push({ name: p.name, init: null })
    } else if (p.type === 'AssignmentPattern') {
      const ap = p as AssignmentPattern
      if (ap.left.type !== 'Identifier') {
        return null
      }
      out.push({ name: ap.left.name, init: ap.right })
    } else {
      return null
    }
  }
  return out
}

function isThisMethodCall(expr: unknown, target?: string): string | null {
  if (!isNode(expr) || expr.type !== 'CallExpression') {
    return null
  }
  const c = expr.callee
  if (!isNode(c) || c.type !== 'MemberExpression' || c.computed) {
    return null
  }
  if (!isNode(c.object) || c.object.type !== 'ThisExpression' || !isId(c.property)) {
    return null
  }
  if (target !== undefined && c.property.name !== target) {
    return null
  }
  return c.property.name
}

export function matchThisYieldStar(expr: unknown, callees: Map<string, CalleeInfo>) {
  if (!isNode(expr) || expr.type !== 'YieldExpression') {
    return null
  }
  const ye = expr as unknown as YieldExpression
  if (!ye.delegate || !ye.argument || ye.argument.type !== 'CallExpression') {
    return null
  }

  const name = isThisMethodCall(ye.argument)
  if (!name) {
    return null
  }
  const info = callees.get(name)
  if (!info || ye.argument.arguments.some((a) => a.type === 'SpreadElement')) {
    return null
  }
  return { info, args: ye.argument.arguments as Expression[], span: ye }
}

export function analyzeCallee(name: string, fn: FnNode): CalleeInfo | null {
  if (!fn.generator || fn.async || !fn.body) {
    return null
  }
  const params = parseParams(fn)
  if (!params) {
    return null
  }

  const locals = new Set<string>()
  let count = 0
  let ok = true
  let hasReturn = false

  let returnCount = 0
  walk(fn.body.body, (n) => {
    if (!ok || ++count > MAX_CALLEE_NODES) {
      ok = false
      return false
    }
    if (
      n.type === 'TryStatement' ||
      n.type === 'Super' ||
      n.type === 'WithStatement' ||
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression'
    ) {
      ok = false
      return false
    }
    if (n.type === 'Identifier' && n.name === 'arguments') {
      ok = false
      return false
    }
    if (n.type === 'CallExpression' && isId(n.callee) && n.callee.name === 'eval') {
      ok = false
      return false
    }
    if (n.type === 'YieldExpression' && n.delegate && isThisMethodCall(n.argument, name)) {
      ok = false
      return false
    }
    if (n.type === 'VariableDeclarator') {
      if (!isId(n.id)) {
        ok = false
        return false
      }
      locals.add(n.id.name)
    }
    if (n.type === 'ReturnStatement') {
      hasReturn = true
      returnCount++
    }
    return undefined
  })
  if (!ok) {
    return null
  }
  const body = fn.body.body
  return {
    name,
    body,
    params,
    locals,
    hasReturn,
    isSingleTailReturn: returnCount === 1 && body[body.length - 1]?.type === 'ReturnStatement',
    mayFallThrough: body[body.length - 1]?.type !== 'ReturnStatement',
  }
}

export function cloneAndRename(
  v: unknown,
  rename: Map<string, string>,
  lblPrefix: string,
  retMode: RetMode,
  inArrow: boolean,
): unknown {
  if (Array.isArray(v)) {
    return v.map((item) => cloneAndRename(item, rename, lblPrefix, retMode, inArrow))
  }
  if (!isNode(v)) {
    return v
  }
  if (!inArrow && v.type === 'ReturnStatement') {
    const span = v as unknown as Node
    const arg = v.argument
      ? (cloneAndRename(v.argument, rename, lblPrefix, retMode, inArrow) as Expression)
      : null
    if (retMode.kind === 'tail') {
      return nd<Statement>('ReturnStatement', span, { argument: arg })
    }
    const brk = nd<Statement>('BreakStatement', span, { label: mkId(retMode.label, span) })
    if (retMode.resVar && arg) {
      return mkBlock(
        [mkExprStmt(mkAssign(mkId(retMode.resVar, span), '=', arg, span), span), brk],
        span,
      )
    }
    return brk
  }
  if (v.type === 'Identifier' && typeof v.name === 'string') {
    return { ...v, name: rename.get(v.name) ?? v.name }
  }
  const nextArrow = inArrow || v.type === 'ArrowFunctionExpression'
  const out: Rec = { type: v.type }
  for (const k of Object.keys(v)) {
    if (k === 'type') {
      continue
    }
    const val = v[k]
    if (
      (v.type === 'MemberExpression' && k === 'property' && !v.computed) ||
      (v.type === 'Property' && k === 'key' && !v.computed)
    ) {
      out[k] = isNode(val) ? { ...val } : val
    } else if (v.type === 'Property' && k === 'shorthand' && val === true && !v.computed) {
      out[k] = false
    } else if (
      (v.type === 'LabeledStatement' ||
        v.type === 'BreakStatement' ||
        v.type === 'ContinueStatement') &&
      k === 'label' &&
      isId(val)
    ) {
      out[k] = { ...val, name: lblPrefix + val.name }
    } else if (k === 'start' || k === 'end' || k === 'loc' || !val || typeof val !== 'object') {
      out[k] = val
    } else {
      out[k] = cloneAndRename(val, rename, lblPrefix, retMode, nextArrow)
    }
  }
  return out
}
