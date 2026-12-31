import {
  type CallExpression,
  type Expression,
  type Node,
  type Program,
  visitorKeys,
} from 'oxc-parser'

export type Edit = { start: number; end: number; text: string }

export type VisitCb = (
  n: Node,
  scopes: Set<string>[],
  sh?: Node,
  inTry?: boolean,
  inDead?: boolean,
) => boolean | undefined

export const IDENT_RE = /^[$_A-Za-z][$_A-Za-z0-9]*$/

export const RESERVED = new Set(
  'await break case catch class const continue debugger default delete do else enum export extends false finally for function if implements import in instanceof interface let new null package private protected public return static super switch this throw true try typeof var void while with yield'.split(
    ' ',
  ),
)

export const TS_EXPR_RE = /^TS(?:As|Satisfies|TypeAssertion|NonNull|Instantiation)/

export const ESM_STMT_RE = /^(?:Import|Export(?:Named|Default|All))Declaration$/

export const LEAF_RE = /^(?:Identifier|BreakStatement|ContinueStatement|MetaProperty)$/

export const isObj = (v: unknown): v is Record<string, unknown> =>
  v !== null && typeof v === 'object' && !Array.isArray(v)

export const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'

export const isShadowed = (sc: readonly Set<string>[], name: string) => sc.some((s) => s.has(name))

export const isReqCall = (n: CallExpression) =>
  !n.optional && n.callee.type === 'Identifier' && n.callee.name === 'require'

export const litStr = (n: Node) =>
  n.type === 'Literal' && typeof n.value === 'string' ? n.value : null

export const propKey = (k: Node, computed: boolean) =>
  computed ? litStr(k) : k.type === 'Identifier' ? k.name : litStr(k)

export const keyLit = (k: string) => (IDENT_RE.test(k) ? k : JSON.stringify(k))

export const canBind = (k: string, top: ReadonlySet<string>) =>
  IDENT_RE.test(k) && !RESERVED.has(k) && !top.has(k)

export function unwrap(expr: Expression): Expression {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  return cur
}

export const isModExp = (n: Node) =>
  n.type === 'MemberExpression' &&
  !n.optional &&
  n.object.type === 'Identifier' &&
  n.object.name === 'module' &&
  propKey(n.property, n.computed) === 'exports'

export function expProp(n: Node): { base: 'exports' | 'module'; prop: string } | null {
  if (n.type !== 'MemberExpression' || n.optional) {
    return null
  }
  const prop = propKey(n.property, n.computed)
  if (prop === null) {
    return null
  }
  if (n.object.type === 'Identifier' && n.object.name === 'exports') {
    return { base: 'exports', prop }
  }
  return isModExp(n.object) ? { base: 'module', prop } : null
}

export function reqSpec(n: CallExpression): string | null {
  const a = n.arguments.length === 1 ? n.arguments[0] : null
  const tpl =
    a?.type === 'TemplateLiteral' && !a.expressions.length ? a.quasis[0]?.value.cooked : null
  const spec = a ? (litStr(a) ?? tpl) : null
  return typeof spec === 'string' ? spec : null
}

export function reqSpecOrFail(n: CallExpression, file: string, source: string): string {
  const spec = reqSpec(n)
  if (spec !== null) {
    return spec
  }
  const lines = source.slice(0, n.start).split('\n')
  const loc = `${file}:${lines.length}:${lines[lines.length - 1].length + 1}`
  throw new Error(`${loc} dynamic require() is not supported`)
}

export function isDeadBrowserTest(n: Expression, sc: Set<string>[]): boolean {
  const e = unwrap(n)

  if (e.type === 'LogicalExpression' && e.operator === '||') {
    return isDeadBrowserTest(e.left, sc) && isDeadBrowserTest(e.right, sc)
  }

  if (e.type === 'BinaryExpression' && (e.operator === '===' || e.operator === '==')) {
    const isProcTypeof = (x: Expression) =>
      x.type === 'UnaryExpression' &&
      x.operator === 'typeof' &&
      x.argument.type === 'Identifier' &&
      x.argument.name === 'process' &&
      !isShadowed(sc, 'process')
    if (
      (isProcTypeof(e.left) && litStr(e.right) === 'undefined') ||
      (isProcTypeof(e.right) && litStr(e.left) === 'undefined')
    ) {
      return true
    }
    if (
      e.left.type === 'MemberExpression' &&
      !e.left.computed &&
      e.left.object.type === 'Identifier' &&
      e.left.object.name === 'process' &&
      !isShadowed(sc, 'process') &&
      e.left.property.type === 'Identifier'
    ) {
      const p = e.left.property.name
      if (p === 'type' && litStr(e.right) === 'renderer') {
        return true
      }
      if (p === 'browser' && e.right.type === 'Literal' && e.right.value === true) {
        return true
      }
    }
  }

  return (
    e.type === 'MemberExpression' &&
    !e.computed &&
    e.object.type === 'Identifier' &&
    e.object.name === 'process' &&
    !isShadowed(sc, 'process') &&
    e.property.type === 'Identifier' &&
    (e.property.name === 'browser' || e.property.name === '__nwjs')
  )
}

export function collectObjKeys(
  obj: Expression,
  out: string[],
  topObjs?: ReadonlyMap<string, Expression>,
) {
  const u = unwrap(obj)
  const t = u.type === 'Identifier' ? topObjs?.get(u.name) : u
  if (t?.type !== 'ObjectExpression') {
    return
  }
  for (const p of t.properties) {
    const k = p.type === 'Property' ? propKey(p.key, p.computed) : null
    if (k && k !== 'default' && !out.includes(k)) {
      out.push(k)
    }
  }
}

export function applyEdits(source: string, edits: Edit[]): string {
  const sorted = edits.map((e, i) => ({ ...e, i }))
  sorted.sort((a, b) => a.start - b.start || a.end - b.end || a.i - b.i)
  let out = ''
  let pos = 0
  for (const e of sorted) {
    if (e.start < pos) {
      continue
    }
    out += source.slice(pos, e.start) + e.text
    pos = e.end
  }
  return out + source.slice(pos)
}

export function collectNames(n: Node | null | undefined, out: Set<string>): void {
  if (!n) {
    return
  }
  if (n.type === 'Identifier') {
    out.add(n.name)
  } else if (n.type === 'ObjectPattern') {
    for (const p of n.properties) {
      collectNames(p.type === 'RestElement' ? p.argument : p.value, out)
    }
  } else if (n.type === 'ArrayPattern') {
    for (const e of n.elements) {
      if (e) {
        collectNames(e.type === 'RestElement' ? e.argument : e, out)
      }
    }
  } else if (n.type === 'AssignmentPattern') {
    collectNames(n.left, out)
  } else if (n.type === 'RestElement') {
    collectNames(n.argument, out)
  } else if (n.type === 'TSParameterProperty') {
    collectNames(n.parameter, out)
  }
}

export function collectDecls(stmts: readonly Node[], out: Set<string>): void {
  for (const s of stmts) {
    if (s.type === 'VariableDeclaration') {
      for (const d of s.declarations) {
        collectNames(d.id, out)
      }
    } else if ((s.type === 'FunctionDeclaration' || s.type === 'ClassDeclaration') && s.id) {
      out.add(s.id.name)
    }
  }
}

export function scopeOf(n: Node): Set<string> | null {
  const s = new Set<string>()

  if (n.type === 'BlockStatement' || n.type === 'StaticBlock') {
    collectDecls(n.body, s)
  } else if (n.type === 'CatchClause') {
    collectNames(n.param, s)
  } else if (n.type === 'ClassExpression' && n.id) {
    s.add(n.id.name)
  } else if (n.type === 'SwitchStatement') {
    for (const c of n.cases) {
      collectDecls(c.consequent, s)
    }
  } else if (
    n.type === 'FunctionDeclaration' ||
    n.type === 'FunctionExpression' ||
    n.type === 'ArrowFunctionExpression'
  ) {
    if (n.id) {
      s.add(n.id.name)
    }
    for (const p of n.params) {
      collectNames(p, s)
    }
  } else if (n.type === 'ForStatement' && n.init?.type === 'VariableDeclaration') {
    collectDecls([n.init], s)
  } else if (
    (n.type === 'ForInStatement' || n.type === 'ForOfStatement') &&
    n.left.type === 'VariableDeclaration'
  ) {
    collectDecls([n.left], s)
  } else {
    return null
  }

  return s
}

export function walk(
  n: Node | null | undefined,
  sc: Set<string>[],
  cb: VisitCb,
  pat = false,
  sh?: Node,
  inTry = false,
  inDead = false,
) {
  if (!n || (!pat && cb(n, sc, sh, inTry, inDead))) {
    return
  }

  if (n.type.startsWith('TS')) {
    if (n.type === 'TSParameterProperty') {
      walk(n.parameter, sc, cb, true, undefined, inTry, inDead)
    } else if (TS_EXPR_RE.test(n.type) && 'expression' in n && isNode(n.expression)) {
      walk(n.expression, sc, cb, pat, undefined, inTry, inDead)
    }
    return
  }

  if (LEAF_RE.test(n.type) || ESM_STMT_RE.test(n.type)) {
    return
  }

  const inP = pat || n.type === 'ObjectPattern' || n.type === 'ArrayPattern'
  const add = scopeOf(n)

  if (add) {
    sc.push(add)
  }
  const deadCons = n.type === 'IfStatement' && isDeadBrowserTest(n.test, sc)
  const rec = n as unknown as Record<string, unknown>
  const uncomp = 'computed' in n && !n.computed

  for (const k of visitorKeys[n.type] ?? []) {
    if (k === 'label' || ((k === 'property' || k === 'key') && uncomp)) {
      continue
    }
    if (k === 'id' && n.type !== 'VariableDeclarator') {
      continue
    }
    const cPat =
      /^(?:params|param|id)$/.test(k) ||
      (k === 'left' && n.type === 'AssignmentPattern') ||
      (inP && k !== 'key' && k !== 'right' && n.type !== 'MemberExpression')
    const cSh = !inP && k === 'value' && n.type === 'Property' && n.shorthand ? n : undefined
    const cTry =
      n.type === 'TryStatement'
        ? k === 'block'
          ? true
          : inTry
        : n.type === 'FunctionDeclaration' ||
            n.type === 'FunctionExpression' ||
            n.type === 'ArrowFunctionExpression'
          ? false
          : inTry
    const cDead = inDead || (deadCons && k === 'consequent')
    const c = rec[k]
    for (const x of Array.isArray(c) ? c : [c]) {
      if (isNode(x)) {
        walk(x, sc, cb, cPat, cSh, cTry, cDead)
      }
    }
  }

  if (add) {
    sc.pop()
  }
}

export function collectMutatedTopVars(ast: Program): Set<string> {
  const out = new Set<string>()

  for (const s of ast.body) {
    walk(s, [new Set()], (n, sc) => {
      if (
        n.type === 'AssignmentExpression' &&
        n.left.type === 'Identifier' &&
        !isShadowed(sc, n.left.name)
      ) {
        out.add(n.left.name)
      } else if (
        n.type === 'UpdateExpression' &&
        n.argument.type === 'Identifier' &&
        !isShadowed(sc, n.argument.name)
      ) {
        out.add(n.argument.name)
      }
      return false
    })
  }

  return out
}

export function detectCommonJs(ast: Program): boolean {
  if (ast.body.some((s) => ESM_STMT_RE.test(s.type))) {
    return false
  }

  const top = new Set<string>()
  collectDecls(ast.body, top)
  let found = false

  for (const s of ast.body) {
    walk(s, [top], (n, sc) => {
      if (found) {
        return true
      }

      const isDir = n.type === 'Identifier' && /^__(?:dir|file)name$/.test(n.name)
      const isExp =
        n.type === 'MemberExpression' &&
        !n.optional &&
        n.object.type === 'Identifier' &&
        n.object.name === 'exports'

      if (
        (isDir && !isShadowed(sc, n.name)) ||
        (n.type === 'CallExpression' && isReqCall(n) && !isShadowed(sc, 'require')) ||
        (isModExp(n) && !isShadowed(sc, 'module')) ||
        (isExp && !isShadowed(sc, 'exports'))
      ) {
        found = true
      }

      return found
    })
  }

  return found
}
