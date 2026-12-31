import type { Class, Expression, MethodDefinition, Node, Statement } from 'oxc-parser'
import {
  analyzeCallee,
  type CalleeInfo,
  cloneAndRename,
  getUnitSafety,
  isId,
  isNode,
  MAX_INLINE_DEPTH,
  MAX_STMT_BUDGET,
  matchThisYieldStar,
  mkAssign,
  mkBlock,
  mkExprStmt,
  mkId,
  mkLet,
  mkUndef,
  nd,
  type RewriteCtx,
  walk,
} from './inline-class-gen-ast.ts'
import type { ScopeEnv } from './scope.ts'

let nextUid = 1

function expandCallee(
  info: CalleeInfo,
  args: Expression[],
  span: Node,
  mode: { kind: 'stmt' } | { kind: 'tail' } | { kind: 'value'; resVar: string },
): Statement[] {
  const uid = nextUid++

  const rename = new Map<string, string>()

  const lblPrefix = `__jex_gl_${uid}_`

  const paramStmts: Statement[] = []
  for (let i = 0; i < info.params.length; i++) {
    const p = info.params[i]
    if (!p) {
      continue
    }

    const pn = `__jex_gi_${uid}_${p.name}`
    rename.set(p.name, pn)
    const arg = args[i] ?? null
    if (p.init) {
      const initExpr = cloneAndRename(
        p.init,
        rename,
        lblPrefix,
        { kind: 'tail' },
        true,
      ) as Expression
      if (!arg) {
        paramStmts.push(mkLet(pn, initExpr, span))
      } else {
        const tn = `__jex_gt_${uid}_${i}`
        paramStmts.push(mkLet(tn, arg, span))
        paramStmts.push(
          mkLet(
            pn,
            nd<Expression>('ConditionalExpression', span, {
              test: nd('BinaryExpression', span, {
                operator: '===',
                left: mkId(tn, span),
                right: mkUndef(span),
              }),
              consequent: initExpr,
              alternate: mkId(tn, span),
            }),
            span,
          ),
        )
      }
    } else {
      paramStmts.push(mkLet(pn, arg ?? mkUndef(span), span))
    }
  }

  for (let i = info.params.length; i < args.length; i++) {
    const extra = args[i]
    if (extra) {
      paramStmts.push(mkExprStmt(extra, span))
    }
  }
  for (const loc of info.locals) {
    rename.set(loc, `__jex_gi_${uid}_${loc}`)
  }

  if (mode.kind === 'tail') {
    const body = cloneAndRename(
      info.body,
      rename,
      lblPrefix,
      { kind: 'tail' },
      false,
    ) as Statement[]
    return info.mayFallThrough
      ? [
          ...paramStmts,
          ...body,
          nd<Statement>('ReturnStatement', span, { argument: mkUndef(span) }),
        ]
      : [...paramStmts, ...body]
  }
  if (mode.kind === 'stmt' && !info.hasReturn) {
    return [
      ...paramStmts,
      ...(cloneAndRename(info.body, rename, lblPrefix, { kind: 'tail' }, false) as Statement[]),
    ]
  }
  if (mode.kind === 'value' && info.isSingleTailReturn) {
    const body = cloneAndRename(
      info.body.slice(0, -1),
      rename,
      lblPrefix,
      { kind: 'tail' },
      false,
    ) as Statement[]
    const last = info.body[info.body.length - 1]
    const retArg =
      last && last.type === 'ReturnStatement' && last.argument
        ? (cloneAndRename(last.argument, rename, lblPrefix, { kind: 'tail' }, false) as Expression)
        : mkUndef(span)
    return [
      ...paramStmts,
      ...body,
      mkExprStmt(mkAssign(mkId(mode.resVar, span), '=', retArg, span), span),
    ]
  }
  return []
}

function tryExpandStmt(s: Statement, ctx: RewriteCtx, inTry: boolean): Statement[] | null {
  if (s.type === 'ExpressionStatement') {
    const m = matchThisYieldStar(s.expression, ctx.callees)
    if (m && !m.info.hasReturn) {
      return expandCallee(m.info, m.args, m.span, { kind: 'stmt' })
    }

    if (s.expression.type === 'AssignmentExpression' && s.expression.left.type === 'Identifier') {
      const am = matchThisYieldStar(s.expression.right, ctx.callees)
      if (am?.info.isSingleTailReturn) {
        const resVar = `__jex_gr_${nextUid++}`
        return [
          mkLet(resVar, mkUndef(am.span), am.span),
          ...expandCallee(am.info, am.args, am.span, { kind: 'value', resVar }),
          mkExprStmt(
            mkAssign(
              s.expression.left as Expression,
              s.expression.operator,
              mkId(resVar, am.span),
              s,
            ),
            s,
          ),
        ]
      }
    }
  } else if (s.type === 'ReturnStatement' && !inTry && s.argument) {
    const m = matchThisYieldStar(s.argument, ctx.callees)
    if (m) {
      return expandCallee(m.info, m.args, m.span, { kind: 'tail' })
    }
  } else if (s.type === 'VariableDeclaration' && s.declarations.length === 1) {
    const d = s.declarations[0]
    if (d && d.id.type === 'Identifier' && d.init) {
      const m = matchThisYieldStar(d.init, ctx.callees)
      if (m?.info.isSingleTailReturn) {
        const resVar = `__jex_gr_${nextUid++}`
        return [
          mkLet(resVar, mkUndef(m.span), m.span),
          ...expandCallee(m.info, m.args, m.span, { kind: 'value', resVar }),
          { ...s, declarations: [{ ...d, init: mkId(resVar, m.span) }] } as unknown as Statement,
        ]
      }
    }
  }
  return null
}

function rewriteStmtList(
  stmts: Statement[],
  ctx: RewriteCtx,
  depth: number,
  inTry: boolean,
  wrapInBlock = false,
): Statement[] {
  const out: Statement[] = []
  for (const s of stmts) {
    if (depth < MAX_INLINE_DEPTH && ctx.budget > 0) {
      const expanded = tryExpandStmt(s, ctx, inTry)
      if (expanded) {
        ctx.changed = true
        ctx.budget -= expanded.length
        const next = rewriteStmtList(expanded, ctx, depth + 1, inTry, false)
        out.push(...(wrapInBlock ? [mkBlock(next, s)] : next))
        continue
      }
    }
    out.push(rewriteNestedStmt(s, ctx, depth, inTry))
  }

  return out
}

function wrapSingle(s: Statement, ctx: RewriteCtx, depth: number, inTry: boolean): Statement {
  if (s.type === 'BlockStatement') {
    return { ...s, body: rewriteStmtList(s.body, ctx, depth, inTry) } as unknown as Statement
  }

  if (depth < MAX_INLINE_DEPTH && ctx.budget > 0) {
    const expanded = tryExpandStmt(s, ctx, inTry)
    if (expanded) {
      ctx.changed = true
      ctx.budget -= expanded.length
      return mkBlock(rewriteStmtList(expanded, ctx, depth + 1, inTry), s)
    }
  }
  return rewriteNestedStmt(s, ctx, depth, inTry)
}

function rewriteNestedStmt(
  s: Statement,
  ctx: RewriteCtx,
  depth: number,
  inTry: boolean,
): Statement {
  switch (s.type) {
    case 'BlockStatement':
      return { ...s, body: rewriteStmtList(s.body, ctx, depth, inTry) } as unknown as Statement
    case 'IfStatement':
      return {
        ...s,
        consequent: wrapSingle(s.consequent, ctx, depth, inTry),
        alternate: s.alternate ? wrapSingle(s.alternate, ctx, depth, inTry) : null,
      } as unknown as Statement
    case 'WhileStatement':
    case 'DoWhileStatement':
    case 'ForStatement':
    case 'ForInStatement':
    case 'ForOfStatement':
    case 'LabeledStatement':
      return { ...s, body: wrapSingle(s.body, ctx, depth, inTry) } as unknown as Statement
    case 'SwitchStatement':
      return {
        ...s,
        cases: s.cases.map((c) => ({
          ...c,
          consequent: rewriteStmtList(c.consequent, ctx, depth, inTry, true),
        })),
      } as unknown as Statement
    case 'TryStatement':
      return {
        ...s,
        block: { ...s.block, body: rewriteStmtList(s.block.body, ctx, depth, true) },
        handler: s.handler
          ? {
              ...s.handler,
              body: {
                ...s.handler.body,
                body: rewriteStmtList(s.handler.body.body, ctx, depth, inTry),
              },
            }
          : null,
        finalizer: s.finalizer
          ? { ...s.finalizer, body: rewriteStmtList(s.finalizer.body, ctx, depth, inTry) }
          : null,
      } as unknown as Statement
    default:
      return s
  }
}

export function inlineClassGenMethods(env: ScopeEnv, cls: Class): Map<string, Statement[]> | null {
  if (cls.superClass || cls.decorators?.length || !cls.id?.name) {
    return null
  }

  const safety = getUnitSafety(env.unit)
  if (safety.subclassed.has(cls.id.name) || safety.mutatedProps.has('*')) {
    return null
  }

  const selfMutated = new Set<string>()
  walk(cls.body.body, (n) => {
    if (
      n.type === 'AssignmentExpression' &&
      isNode(n.left) &&
      n.left.type === 'MemberExpression' &&
      !n.left.computed &&
      isNode(n.left.object) &&
      n.left.object.type === 'ThisExpression' &&
      isId(n.left.property)
    ) {
      selfMutated.add(n.left.property.name)
    }

    return undefined
  })

  const callees = new Map<string, CalleeInfo>()

  const callers: { name: string; body: Statement[] }[] = []
  for (const m of cls.body.body) {
    if (m.type !== 'MethodDefinition') {
      continue
    }
    const md = m as MethodDefinition
    if (md.kind !== 'method' || md.static || md.computed || md.key.type !== 'Identifier') {
      continue
    }
    const fn = md.value
    if (!fn.generator || fn.async || !fn.body) {
      continue
    }

    const name = md.key.name
    callers.push({ name, body: fn.body.body })
    if (safety.mutatedProps.has(name) || selfMutated.has(name)) {
      continue
    }
    const info = analyzeCallee(name, fn)
    if (info) {
      callees.set(name, info)
    }
  }
  if (callees.size === 0) {
    return null
  }

  const result = new Map<string, Statement[]>()
  for (const caller of callers) {
    const ctx: RewriteCtx = { callees, budget: MAX_STMT_BUDGET, changed: false }
    const next = rewriteStmtList(caller.body, ctx, 0, false)
    if (ctx.changed) {
      result.set(caller.name, next)
    }
  }
  return result.size > 0 ? result : null
}
