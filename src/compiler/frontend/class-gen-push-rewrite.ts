import type {
  BinaryExpression,
  Expression,
  ForOfStatement,
  Node,
  Statement,
  VariableDeclaration,
  YieldExpression,
} from 'oxc-parser'
import {
  isId,
  isNode,
  mkAssign,
  mkBlock,
  mkExprStmt,
  mkId,
  mkUndef,
  nd,
  type Rec,
  walk,
} from './inline-class-gen-ast.ts'

export const STOP = '__jex_push_stop'
export const EMIT = '__jex_emit'
export const PFX = '__jex_p_'
export const PIPE = '__jex_pipe'

let uid = 1

export const nid = (p: string) => `${p}${uid++}`

export const mkConst = (n: string, init: Expression, s: Node) =>
  nd<Statement>('VariableDeclaration', s, {
    kind: 'const',
    declarations: [
      { type: 'VariableDeclarator', id: mkId(n, s), init, start: s.start, end: s.end },
    ],
  })

export const mkRet = (argument: Expression, s: Node) =>
  nd<Statement>('ReturnStatement', s, { argument })

export const mkIf = (test: Expression, cons: Statement[], alt: Statement[] | null, s: Node) =>
  nd<Statement>('IfStatement', s, {
    test,
    consequent: mkBlock(cons, s),
    alternate: alt ? mkBlock(alt, s) : null,
  })

export const mkCall = (callee: Expression, args: Expression[], s: Node) =>
  nd<Expression>('CallExpression', s, { callee, arguments: args, optional: false })

export const mkMem = (object: Expression, prop: string, s: Node) =>
  nd<Expression>('MemberExpression', s, {
    object,
    property: mkId(prop, s),
    computed: false,
    optional: false,
  })

const mkIfStop = (test: Expression, s: Node) =>
  mkIf(
    nd<Expression>('BinaryExpression', s, { operator: '===', left: test, right: mkId(STOP, s) }),
    [mkRet(mkId(STOP, s), s)],
    null,
    s,
  )

export const mkHasFn = (obj: Expression, prop: string, s: Node) =>
  nd<Expression>('LogicalExpression', s, {
    operator: '&&',
    left: nd<Expression>('BinaryExpression', s, {
      operator: '!=',
      left: obj,
      right: nd<Expression>('Literal', s, { value: null, raw: 'null' }),
    }),
    right: nd<Expression>('BinaryExpression', s, {
      operator: '===',
      left: nd<Expression>('UnaryExpression', s, {
        operator: 'typeof',
        prefix: true,
        argument: mkMem(obj, prop, s),
      }),
      right: nd<Expression>('Literal', s, { value: 'function', raw: '"function"' }),
    }),
  })

export const mkArrow = (params: string[], body: Statement[] | Expression, s: Node) =>
  nd<Expression>('ArrowFunctionExpression', s, {
    expression: !Array.isArray(body),
    async: false,
    params: params.map((p) => mkId(p, s)),
    body: Array.isArray(body) ? mkBlock(body, s) : body,
  })

const mkOne = (stmts: Statement[], s: Node) => (stmts.length === 1 ? stmts[0] : mkBlock(stmts, s))

export const isFn = (t: string) =>
  t === 'FunctionDeclaration' ||
  t === 'FunctionExpression' ||
  t === 'ArrowFunctionExpression' ||
  t === 'ClassDeclaration' ||
  t === 'ClassExpression'

const isLoop = (t: string) =>
  t === 'ForStatement' ||
  t === 'WhileStatement' ||
  t === 'DoWhileStatement' ||
  t === 'ForInStatement' ||
  t === 'ForOfStatement'

export function clone<T>(v: T): T {
  if (Array.isArray(v)) {
    return v.map(clone) as unknown as T
  }
  if (!isNode(v)) {
    return v
  }
  const out: Rec = {}
  for (const k of Object.keys(v)) {
    out[k] = v[k] && typeof v[k] === 'object' ? clone(v[k]) : v[k]
  }
  return out as unknown as T
}

export function unparen(expr: Expression): Expression {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  return cur
}

export function matchCall(expr: Expression, pushNames?: ReadonlySet<string>) {
  const inn = unparen(expr)
  if (
    inn.type !== 'CallExpression' ||
    inn.optional ||
    inn.arguments.some((a) => a.type === 'SpreadElement')
  ) {
    return null
  }
  const c = inn.callee
  if (c.type !== 'MemberExpression' || c.computed || c.optional || !isId(c.property)) {
    return null
  }
  if (!pushNames ? c.object.type !== 'ThisExpression' : !pushNames.has(c.property.name)) {
    return null
  }
  return { recv: c.object, name: c.property.name, args: inn.arguments as Expression[] }
}

export function hasYield(n: unknown): boolean {
  let found = false
  walk(n, (x) => {
    if (x.type === 'YieldExpression') {
      found = true
      return false
    }
    return isFn(x.type) ? false : undefined
  })
  return found
}

function hoistYield(expr: Expression, pre: Statement[], s: Node): Expression {
  const u = unparen(expr)
  if (u.type === 'YieldExpression') {
    const c = matchCall(u.argument as Expression)
    if (!c) {
      return u
    }
    const tmp = nid('__jex_pr_')
    const inv = mkCall(
      mkMem(nd<Expression>('ThisExpression', s, {}), PFX + c.name, s),
      [mkId(EMIT, s), ...c.args],
      s,
    )
    pre.push(mkConst(tmp, inv, s), mkIfStop(mkId(tmp, s), s))
    return mkId(tmp, s)
  }

  if (u.type === 'BinaryExpression') {
    const b = u as BinaryExpression
    return nd<Expression>('BinaryExpression', s, {
      operator: b.operator,
      left: hoistYield(b.left as Expression, pre, s),
      right: hoistYield(b.right as Expression, pre, s),
    })
  }
  return u
}

function canCallback(v: unknown): boolean {
  if (Array.isArray(v)) {
    return v.every(canCallback)
  }
  if (!isNode(v) || isFn(v.type)) {
    return true
  }
  if (
    v.type === 'ReturnStatement' ||
    v.type === 'AwaitExpression' ||
    ((v.type === 'BreakStatement' || v.type === 'ContinueStatement') && v.label)
  ) {
    return false
  }
  return Object.keys(v).every(
    (k) =>
      k === 'start' ||
      k === 'end' ||
      k === 'loc' ||
      k === 'type' ||
      !v[k] ||
      typeof v[k] !== 'object' ||
      canCallback(v[k]),
  )
}

function mapStmtChildren(
  s: Statement,
  fn: (st: Statement, dl: number, ds: number) => Statement[],
  loops: number,
  sw: number,
): Statement {
  if (s.type === 'BlockStatement') {
    return { ...s, body: s.body.flatMap((x) => fn(x, loops, sw)) } as unknown as Statement
  }

  if (s.type === 'IfStatement') {
    return {
      ...s,
      consequent: mkOne(fn(s.consequent, loops, sw), s.consequent),
      alternate: s.alternate ? mkOne(fn(s.alternate, loops, sw), s.alternate) : null,
    } as unknown as Statement
  }

  if (s.type === 'SwitchStatement') {
    return {
      ...s,
      cases: s.cases.map((c) => ({
        ...c,
        consequent: c.consequent.flatMap((x) => fn(x, loops, sw + 1)),
      })),
    } as unknown as Statement
  }
  if (isLoop(s.type)) {
    const ls = s as unknown as { body: Statement }
    return { ...s, body: mkOne(fn(ls.body, loops + 1, sw), ls.body) } as unknown as Statement
  }
  return s.type === 'LabeledStatement'
    ? ({ ...s, body: mkOne(fn(s.body, loops, sw), s.body) } as unknown as Statement)
    : s
}

const patchJumps = (s: Statement, loops: number, sw: number): Statement[] => {
  if (s.type === 'BreakStatement' && !s.label && loops === 0 && sw === 0) {
    return [mkRet(mkId(STOP, s), s)]
  }
  if (s.type === 'ContinueStatement' && !s.label && loops === 0) {
    return [mkRet(mkUndef(s), s)]
  }
  return [mapStmtChildren(s, patchJumps, loops, sw)]
}

export function rewriteForOf(
  s: ForOfStatement,
  push: ReadonlySet<string>,
  onStop: () => void,
  consumer: boolean,
): Statement | null {
  if (s.await || s.left.type !== 'VariableDeclaration') {
    return null
  }
  const d = s.left as VariableDeclaration
  if (d.declarations.length !== 1 || !isId(d.declarations[0]?.id) || !canCallback(s.body)) {
    return null
  }

  const m = matchCall(s.right, push)
  if (consumer && (!m || hasYield(s.body))) {
    return null
  }
  onStop()
  const item = d.declarations[0].id.name
  const cbStmts = (consumer ? [clone(s.body)] : rewriteStmt(s.body, push, onStop)).flatMap((x) =>
    patchJumps(x, 0, 0),
  )

  const v = nid(m ? '__jex_r_' : '__jex_it_')
  const prop = m ? PFX + m.name : PIPE
  let args: typeof m extends null ? never[] : NonNullable<typeof m>['args'] = []
  if (m) {
    args = consumer ? m.args.map((a) => wrapPipe(a, push)) : m.args
  }
  const call = mkCall(mkMem(mkId(v, s), prop, s), [mkArrow([item], cbStmts, s), ...args], s)
  const fbR = m ? mkCall(mkMem(mkId(v, s), m.name, s), clone(m.args), s) : mkId(v, s)
  const fb = nd<Statement>('ForOfStatement', s, {
    await: false,
    left: clone(s.left),
    right: fbR,
    body: consumer ? s.body : mkBlock(rewriteStmt(s.body, push, onStop), s),
  })
  return mkBlock(
    [
      mkConst(v, m ? m.recv : s.right, s),
      mkIf(
        mkHasFn(mkId(v, s), prop, s),
        consumer ? [mkExprStmt(call, s)] : [mkIfStop(call, s)],
        [fb],
        s,
      ),
    ],
    s,
  )
}

export function rewriteStmt(
  s: Statement,
  push: ReadonlySet<string>,
  onStop: () => void,
): Statement[] {
  if (s.type === 'ExpressionStatement') {
    const e = unparen(s.expression)
    if (e.type === 'YieldExpression') {
      const ye = e as YieldExpression
      onStop()
      if (ye.delegate) {
        const c = matchCall(ye.argument as Expression)
        return c
          ? [
              mkIfStop(
                mkCall(
                  mkMem(nd<Expression>('ThisExpression', s, {}), PFX + c.name, s),
                  [mkId(EMIT, s), ...c.args],
                  s,
                ),
                s,
              ),
            ]
          : [s]
      }
      return [mkIfStop(mkCall(mkId(EMIT, s), [ye.argument ?? mkUndef(s)], s), s)]
    }
    if (e.type === 'AssignmentExpression' && hasYield(e.right)) {
      onStop()
      const pre: Statement[] = []
      const rhs = hoistYield(e.right, pre, s)
      pre.push(mkExprStmt(mkAssign(e.left as Expression, e.operator, rhs, s), s))
      return pre
    }
  }

  if (s.type === 'ReturnStatement' && s.argument) {
    const a = unparen(s.argument)
    if (a.type === 'YieldExpression' && a.delegate) {
      const c = matchCall(a.argument as Expression)
      if (c) {
        return [
          mkRet(
            mkCall(
              mkMem(nd<Expression>('ThisExpression', s, {}), PFX + c.name, s),
              [mkId(EMIT, s), ...c.args],
              s,
            ),
            s,
          ),
        ]
      }
    }
  }

  if (s.type === 'VariableDeclaration' && s.declarations.some((x) => x.init && hasYield(x.init))) {
    onStop()
    const out: Statement[] = []
    for (const x of s.declarations) {
      const init = x.init && hasYield(x.init) ? hoistYield(x.init, out, s) : x.init
      out.push(
        nd<Statement>('VariableDeclaration', s, { kind: s.kind, declarations: [{ ...x, init }] }),
      )
    }
    return out
  }
  if (s.type === 'ForOfStatement') {
    const f = rewriteForOf(s, push, onStop, false)
    if (f) {
      return [f]
    }
  }
  return [mapStmtChildren(s, (st) => rewriteStmt(st, push, onStop), 0, 0)]
}

export function wrapPipe(expr: Expression, push: ReadonlySet<string>): Expression {
  const m = matchCall(expr, push)
  if (!m) {
    return expr
  }
  const rp = nid('__jex_pr_')
  const aps = m.args.map((_, i) => nid(`__jex_pa_${i}_`))
  const aids = aps.map((p) => mkId(p, expr))
  const pn = PFX + m.name

  const prop = (key: Expression, value: Expression, computed: boolean) => ({
    type: 'Property',
    key,
    value,
    kind: 'init',
    computed,
    shorthand: false,
    method: false,
    start: expr.start,
    end: expr.end,
  })
  const obj = nd<Expression>('ObjectExpression', expr, {
    properties: [
      prop(
        mkId(PIPE, expr),
        mkArrow(
          ['__jex_cb'],
          mkCall(mkMem(mkId(rp, expr), pn, expr), [mkId('__jex_cb', expr), ...aids], expr),
          expr,
        ),
        false,
      ),
      prop(
        mkMem(mkId('Symbol', expr), 'iterator', expr),
        mkArrow([], mkCall(mkMem(mkId(rp, expr), m.name, expr), aids, expr), expr),
        true,
      ),
    ],
  })

  const cond = nd<Expression>('ConditionalExpression', expr, {
    test: mkHasFn(mkId(rp, expr), pn, expr),
    consequent: obj,
    alternate: mkCall(mkMem(mkId(rp, expr), m.name, expr), aids, expr),
  })
  return mkCall(
    mkArrow([rp, ...aps], cond, expr),
    [m.recv, ...m.args.map((a) => wrapPipe(a, push))],
    expr,
  )
}
