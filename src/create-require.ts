import { dirname, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  type CallExpression,
  type Expression,
  type Node,
  type Program,
  type VariableDeclaration,
  visitorKeys,
} from 'oxc-parser'

type Edit = { start: number; end: number; text: string }

const IDENT_RE = /^[$_A-Za-z][$_A-Za-z0-9]*$/
const LEAF_RE = /^(?:Identifier|BreakStatement|ContinueStatement|MetaProperty)$/
const ESM_STMT_RE = /^(?:Import|Export(?:Named|Default|All))Declaration$/

const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'

function failAt(file: string, source: string, offset: number, msg: string): never {
  const lines = source.slice(0, offset).split('\n')
  throw new Error(`${file}:${lines.length}:${lines[lines.length - 1].length + 1}  ${msg}`)
}

function unwrap(expr: Expression): Expression {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') cur = cur.expression
  return cur
}

function staticStr(n: Node | null | undefined): string | null {
  if (!n) return null
  if (n.type === 'Literal' && typeof n.value === 'string') return n.value
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1)
    return n.quasis[0].value.cooked ?? null
  return null
}

function resolveBaseArg(arg: Expression, file: string, source: string): string {
  const u = unwrap(arg)
  if (
    u.type === 'MemberExpression' &&
    !u.computed &&
    u.object.type === 'MetaProperty' &&
    u.object.meta.name === 'import' &&
    u.object.property.name === 'meta' &&
    u.property.type === 'Identifier' &&
    (u.property.name === 'url' || u.property.name === 'filename')
  )
    return file
  const s = staticStr(u)
  if (s !== null) {
    if (s.startsWith('file:')) {
      try {
        return fileURLToPath(s)
      } catch (err) {
        failAt(file, source, u.start, err instanceof Error ? err.message : String(err))
      }
    }
    return resolve(dirname(file), s)
  }
  failAt(
    file,
    source,
    u.start,
    'createRequire() requires import.meta.url, import.meta.filename, or a static path/file URL',
  )
}

function resolveReqSpec(spec: string, file: string, baseFile: string): string {
  if (baseFile === file) return spec
  if (spec === '.' || spec === '..' || spec.startsWith('./') || spec.startsWith('../')) {
    const abs = resolve(dirname(baseFile), spec)
    const rel = relative(dirname(file), abs).replace(/\\/g, '/')
    return rel.startsWith('.') ? rel : `./${rel}`
  }
  return spec
}

function collectPatternNames(n: Node | null | undefined, out: Set<string>): void {
  if (!n) return
  if (n.type === 'Identifier') out.add(n.name)
  else if (n.type === 'ObjectPattern')
    for (const p of n.properties)
      collectPatternNames(p.type === 'RestElement' ? p.argument : p.value, out)
  else if (n.type === 'ArrayPattern') {
    for (const e of n.elements)
      if (e) collectPatternNames(e.type === 'RestElement' ? e.argument : e, out)
  } else if (n.type === 'AssignmentPattern') collectPatternNames(n.left, out)
  else if (n.type === 'RestElement') collectPatternNames(n.argument, out)
  else if (n.type === 'TSParameterProperty') collectPatternNames(n.parameter, out)
}

function scopeNames(n: Node): Set<string> | null {
  const s = new Set<string>()
  const addStmts = (stmts: readonly Node[]) => {
    for (const st of stmts) {
      if (st.type === 'VariableDeclaration')
        for (const d of st.declarations) collectPatternNames(d.id, s)
      else if ((st.type === 'FunctionDeclaration' || st.type === 'ClassDeclaration') && st.id)
        s.add(st.id.name)
    }
  }
  if (n.type === 'BlockStatement' || n.type === 'StaticBlock') addStmts(n.body)
  else if (n.type === 'CatchClause') collectPatternNames(n.param, s)
  else if (n.type === 'ClassExpression' && n.id) s.add(n.id.name)
  else if (n.type === 'SwitchStatement') for (const c of n.cases) addStmts(c.consequent)
  else if (
    n.type === 'FunctionDeclaration' ||
    n.type === 'FunctionExpression' ||
    n.type === 'ArrowFunctionExpression'
  ) {
    if (n.id) s.add(n.id.name)
    for (const p of n.params) collectPatternNames(p, s)
  } else if (n.type === 'ForStatement' && n.init?.type === 'VariableDeclaration') addStmts([n.init])
  else if (
    (n.type === 'ForInStatement' || n.type === 'ForOfStatement') &&
    n.left.type === 'VariableDeclaration'
  )
    addStmts([n.left])
  else return null
  return s
}

function isCreateRequireCall(
  expr: Expression,
  crFns: ReadonlySet<string>,
  modObjs: ReadonlySet<string>,
): CallExpression | null {
  const u = unwrap(expr)
  if (u.type !== 'CallExpression' || u.optional) return null
  if (u.callee.type === 'Identifier' && crFns.has(u.callee.name)) return u
  if (
    u.callee.type === 'MemberExpression' &&
    !u.callee.computed &&
    !u.callee.optional &&
    u.callee.object.type === 'Identifier' &&
    modObjs.has(u.callee.object.name) &&
    u.callee.property.type === 'Identifier' &&
    u.callee.property.name === 'createRequire'
  )
    return u
  return null
}

function tryTopReqImport(
  stmt: VariableDeclaration,
  reqVars: ReadonlyMap<string, string>,
  file: string,
  source: string,
): string | null {
  const lines: string[] = []
  for (const d of stmt.declarations) {
    const init = d.init ? unwrap(d.init) : null
    if (init?.type !== 'CallExpression' || init.optional || init.callee.type !== 'Identifier')
      return null
    const baseFile = reqVars.get(init.callee.name)
    if (!baseFile) return null
    const rawSpec = init.arguments.length === 1 ? staticStr(init.arguments[0]) : null
    if (rawSpec === null)
      failAt(file, source, init.start, 'dynamic createRequire() call is not supported')
    const q = JSON.stringify(resolveReqSpec(rawSpec, file, baseFile))
    if (d.id.type === 'Identifier') lines.push(`import ${d.id.name} from ${q};`)
    else if (d.id.type === 'ObjectPattern') {
      const specs: string[] = []
      for (const p of d.id.properties) {
        if (p.type !== 'Property' || p.computed || p.value.type !== 'Identifier') return null
        const k = p.key.type === 'Identifier' ? p.key.name : staticStr(p.key)
        if (k === null) return null
        const exp = IDENT_RE.test(k) ? k : JSON.stringify(k)
        specs.push(exp === p.value.name ? exp : `${exp} as ${p.value.name}`)
      }
      lines.push(specs.length ? `import { ${specs.join(', ')} } from ${q};` : `import ${q};`)
    } else return null
  }
  return lines.length ? lines.join('\n') : null
}

function applyEdits(source: string, edits: Edit[]): string {
  const sorted = edits.map((e, i) => ({ ...e, i }))
  sorted.sort((a, b) => a.start - b.start || a.end - b.end || a.i - b.i)
  let out = ''
  let pos = 0
  for (const e of sorted) {
    if (e.start < pos) continue
    out += source.slice(pos, e.start) + e.text
    pos = e.end
  }
  return out + source.slice(pos)
}

export function rewriteCreateRequire(file: string, source: string, ast: Program): string | null {
  const crFns = new Set<string>()
  const modObjs = new Set<string>()
  for (const stmt of ast.body) {
    if (stmt.type !== 'ImportDeclaration' || stmt.importKind === 'type') continue
    if (stmt.source.value !== 'node:module' && stmt.source.value !== 'module') continue
    for (const s of stmt.specifiers) {
      if (s.type === 'ImportSpecifier' && s.importKind === 'type') continue
      if (s.type === 'ImportDefaultSpecifier' || s.type === 'ImportNamespaceSpecifier')
        modObjs.add(s.local.name)
      else {
        const imp = s.imported.type === 'Literal' ? s.imported.value : s.imported.name
        if (imp === 'createRequire') crFns.add(s.local.name)
        else if (imp === 'Module') modObjs.add(s.local.name)
      }
    }
  }
  if (!crFns.size && !modObjs.size) return null

  const reqVars = new Map<string, string>()
  const skip = new Set<Node>()
  const edits: Edit[] = []
  for (const stmt of ast.body) {
    if (stmt.type !== 'VariableDeclaration' || stmt.declarations.length !== 1) continue
    const d = stmt.declarations[0]
    if (d.id.type !== 'Identifier' || !d.init) continue
    const call = isCreateRequireCall(d.init, crFns, modObjs)
    if (!call) continue
    if (call.arguments.length !== 1)
      failAt(file, source, call.start, 'createRequire() requires exactly 1 argument')
    const baseFile = resolveBaseArg(call.arguments[0] as Expression, file, source)
    reqVars.set(d.id.name, baseFile)
    skip.add(stmt)
    edits.push({ start: stmt.start, end: stmt.end, text: '' })
  }
  if (!reqVars.size) return null

  const hdr: string[] = []
  const reqMap = new Map<string, string>()
  let seq = 0
  const hoist = (spec: string) => {
    let id = reqMap.get(spec)
    if (!id) {
      id = `__jex_cr_${seq++}`
      while (source.includes(id)) id = `__jex_cr_${seq++}`
      reqMap.set(spec, id)
      hdr.push(`import ${id} from ${JSON.stringify(spec)};`)
    }
    return id
  }

  for (const stmt of ast.body) {
    if (skip.has(stmt) || stmt.type !== 'VariableDeclaration') continue
    const text = tryTopReqImport(stmt, reqVars, file, source)
    if (text) {
      edits.push({ start: stmt.start, end: stmt.end, text })
      skip.add(stmt)
    }
  }

  const walk = (n: Node | null | undefined, scopes: Set<string>[], pat = false): void => {
    if (!n || skip.has(n)) return
    if (!pat && n.type === 'CallExpression' && !n.optional && n.callee.type === 'Identifier') {
      const name = n.callee.name
      if (reqVars.has(name) && !scopes.some((s) => s.has(name))) {
        const rawSpec = n.arguments.length === 1 ? staticStr(n.arguments[0]) : null
        if (rawSpec === null)
          failAt(file, source, n.start, 'dynamic createRequire() call is not supported')
        const resolved = resolveReqSpec(rawSpec, file, reqVars.get(name) as string)
        edits.push({ start: n.start, end: n.end, text: hoist(resolved) })
        return
      }
    }
    if (!pat && n.type === 'Identifier' && reqVars.has(n.name)) {
      if (!scopes.some((s) => s.has(n.name)))
        failAt(file, source, n.start, 'createRequire() function must be called directly')
    }
    if (n.type.startsWith('TS') || LEAF_RE.test(n.type) || ESM_STMT_RE.test(n.type)) return
    const inP = pat || n.type === 'ObjectPattern' || n.type === 'ArrayPattern'
    const added = scopeNames(n)
    if (added) scopes.push(added)
    const rec = n as unknown as Record<string, unknown>
    const uncomp = 'computed' in n && !n.computed
    for (const k of visitorKeys[n.type] ?? []) {
      if (k === 'label' || ((k === 'property' || k === 'key') && uncomp)) continue
      if (k === 'id' && n.type !== 'VariableDeclarator') continue
      const cPat =
        /^(?:params|param|id)$/.test(k) ||
        (k === 'left' && n.type === 'AssignmentPattern') ||
        (inP && k !== 'key' && k !== 'right' && n.type !== 'MemberExpression')
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) if (isNode(x)) walk(x, scopes, cPat)
    }
    if (added) scopes.pop()
  }

  for (const stmt of ast.body) walk(stmt, [])
  if (hdr.length) {
    let pos = ast.hashbang?.end ?? 0
    if (pos && source[pos] === '\r') pos++
    if (pos && source[pos] === '\n') pos++
    edits.push({ start: pos, end: pos, text: `${hdr.join('\n')}\n` })
  }
  return applyEdits(source, edits)
}
