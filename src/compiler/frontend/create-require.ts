import { dirname, isAbsolute, relative, resolve } from 'node:path'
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
type ReqCandidate = {
  baseFile: string
  stmt: VariableDeclaration
  staticCalls: CallExpression[]
  pureStatic: boolean
}

const IDENT_RE = /^[$_A-Za-z][$_A-Za-z0-9]*$/
const LEAF_RE = /^(?:Identifier|BreakStatement|ContinueStatement|MetaProperty)$/
const ESM_STMT_RE = /^(?:Import|Export(?:Named|Default|All))Declaration$/
const URL_SCHEME_RE = /^[A-Za-z][A-Za-z0-9+.-]*:/
const WIN_DRIVE_RE = /^[A-Za-z]:[\\/]/
const STATIC_EXT_RE = /^\.(?:[cm]?[jt]s|tsx|json)$/i

const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'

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

function tryResolveBaseArg(arg: Expression, file: string): string | null {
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
  if (s === null) return null
  if (s.startsWith('file:')) {
    try {
      return fileURLToPath(s)
    } catch {
      return null
    }
  }
  return isAbsolute(s) ? resolve(s) : null
}

function isStaticBundleableSpec(spec: string): boolean {
  if (!spec) return false
  if (spec.startsWith('node:')) return true
  if (URL_SCHEME_RE.test(spec) && !WIN_DRIVE_RE.test(spec)) return false
  const slash = Math.max(spec.lastIndexOf('/'), spec.lastIndexOf('\\'))
  const lastSeg = spec.slice(slash + 1)
  if (lastSeg.toLowerCase().endsWith('.node')) return false
  const isPath =
    spec === '.' ||
    spec === '..' ||
    spec.startsWith('./') ||
    spec.startsWith('../') ||
    spec.startsWith('/') ||
    WIN_DRIVE_RE.test(spec)
  if (!isPath) return true
  const dot = lastSeg.lastIndexOf('.')
  if (dot <= 0) return true
  if (/\.d\.[cm]?ts$/i.test(lastSeg)) return false
  return STATIC_EXT_RE.test(lastSeg.slice(dot))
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

function usesRuntimeModuleFeatures(ast: Program): boolean {
  let found = false
  const visit = (n: Node | null | undefined): void => {
    if (!n || found) return
    if (n.type === 'ImportDeclaration' && n.importKind !== 'type') {
      if (n.source.value === 'node:module' || n.source.value === 'module') {
        for (const s of n.specifiers) {
          if (s.type !== 'ImportSpecifier' || s.importKind === 'type') continue
          const imp = s.imported.type === 'Literal' ? s.imported.value : s.imported.name
          if (imp === 'registerHooks' || imp === '_extensions' || imp === '_cache') {
            found = true
            return
          }
        }
      }
      return
    }
    if (n.type === 'MemberExpression') {
      const k =
        !n.computed && n.property.type === 'Identifier'
          ? n.property.name
          : n.computed
            ? staticStr(n.property)
            : null
      if (k === '_extensions' || k === '_cache' || k === 'registerHooks') {
        found = true
        return
      }
    }
    if (n.type.startsWith('TS')) return
    const rec = n as unknown as Record<string, unknown>
    for (const key of visitorKeys[n.type] ?? []) {
      const c = rec[key]
      for (const x of Array.isArray(c) ? c : [c]) if (isNode(x)) visit(x)
    }
  }
  for (const stmt of ast.body) visit(stmt)
  return found
}

function walkChildren(
  n: Node,
  scopes: Set<string>[],
  pat: boolean,
  cb: (child: Node, scopes: Set<string>[], childPat: boolean) => void,
): void {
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
    for (const x of Array.isArray(c) ? c : [c]) if (isNode(x)) cb(x, scopes, cPat)
  }
  if (added) scopes.pop()
}

function filterStaticCandidates(
  ast: Program,
  cands: Map<string, ReqCandidate>,
  declStmts: ReadonlySet<Node>,
): Map<string, ReqCandidate> {
  const scan = (n: Node, scopes: Set<string>[], pat: boolean): void => {
    if (declStmts.has(n)) return
    if (!pat && n.type === 'CallExpression' && n.callee.type === 'Identifier') {
      const calleeName = n.callee.name
      const cand = cands.get(calleeName)
      if (cand && !scopes.some((s) => s.has(calleeName))) {
        const rawSpec = !n.optional && n.arguments.length === 1 ? staticStr(n.arguments[0]) : null
        if (rawSpec !== null && isStaticBundleableSpec(rawSpec)) {
          cand.staticCalls.push(n)
          return
        }
        cand.pureStatic = false
        for (const a of n.arguments) if (isNode(a)) scan(a, scopes, false)
        return
      }
    }
    if (!pat && n.type === 'Identifier') {
      const cand = cands.get(n.name)
      if (cand && !scopes.some((s) => s.has(n.name))) {
        cand.pureStatic = false
        return
      }
    }
    walkChildren(n, scopes, pat, scan)
  }
  for (const stmt of ast.body) scan(stmt, [], false)
  const out = new Map<string, ReqCandidate>()
  for (const [name, cand] of cands) {
    if (cand.staticCalls.length > 0) out.set(name, cand)
  }
  return out
}

function tryTopReqImport(
  stmt: VariableDeclaration,
  reqVars: ReadonlyMap<string, string>,
  file: string,
): string | null {
  const lines: string[] = []
  for (const d of stmt.declarations) {
    const init = d.init ? unwrap(d.init) : null
    if (init?.type !== 'CallExpression' || init.optional || init.callee.type !== 'Identifier')
      return null
    const baseFile = reqVars.get(init.callee.name)
    if (!baseFile) return null
    const rawSpec = init.arguments.length === 1 ? staticStr(init.arguments[0]) : null
    if (rawSpec === null) return null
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

function collectModuleImports(ast: Program): { crFns: Set<string>; modObjs: Set<string> } {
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
  return { crFns, modObjs }
}

export function rewriteCreateRequire(file: string, source: string, ast: Program): string | null {
  const { crFns, modObjs } = collectModuleImports(ast)
  if ((!crFns.size && !modObjs.size) || usesRuntimeModuleFeatures(ast)) return null

  const cands = new Map<string, ReqCandidate>()
  const declStmts = new Set<Node>()
  for (const stmt of ast.body) {
    if (stmt.type !== 'VariableDeclaration' || stmt.declarations.length !== 1) continue
    const d = stmt.declarations[0]
    if (d.id.type !== 'Identifier' || !d.init) continue
    const call = isCreateRequireCall(d.init, crFns, modObjs)
    if (call?.arguments.length !== 1) continue
    const arg0 = call.arguments[0]
    if (arg0.type === 'SpreadElement') continue
    const baseFile = tryResolveBaseArg(arg0, file)
    if (!baseFile) continue
    cands.set(d.id.name, { baseFile, stmt, staticCalls: [], pureStatic: true })
    declStmts.add(stmt)
  }
  if (!cands.size) return null

  const eligible = filterStaticCandidates(ast, cands, declStmts)
  if (!eligible.size) return null

  const reqVars = new Map<string, string>()
  const pureReqVars = new Map<string, string>()
  const skip = new Set<Node>()
  const edits: Edit[] = []
  for (const [name, cand] of eligible) {
    reqVars.set(name, cand.baseFile)
    if (cand.pureStatic) {
      pureReqVars.set(name, cand.baseFile)
      skip.add(cand.stmt)
      edits.push({ start: cand.stmt.start, end: cand.stmt.end, text: '' })
    }
  }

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
    const text = tryTopReqImport(stmt, pureReqVars, file)
    if (text) {
      edits.push({ start: stmt.start, end: stmt.end, text })
      skip.add(stmt)
    }
  }

  const rewrite = (n: Node, scopes: Set<string>[], pat: boolean): void => {
    if (skip.has(n)) return
    if (!pat && n.type === 'CallExpression' && !n.optional && n.callee.type === 'Identifier') {
      const name = n.callee.name
      if (reqVars.has(name) && !scopes.some((s) => s.has(name))) {
        const rawSpec = n.arguments.length === 1 ? staticStr(n.arguments[0]) : null
        if (rawSpec !== null && isStaticBundleableSpec(rawSpec)) {
          const resolved = resolveReqSpec(rawSpec, file, reqVars.get(name) as string)
          edits.push({ start: n.start, end: n.end, text: hoist(resolved) })
          return
        }
      }
    }
    walkChildren(n, scopes, pat, rewrite)
  }

  for (const stmt of ast.body) rewrite(stmt, [], false)
  if (hdr.length) {
    let pos = ast.hashbang?.end ?? 0
    if (pos && source[pos] === '\r') pos++
    if (pos && source[pos] === '\n') pos++
    edits.push({ start: pos, end: pos, text: `${hdr.join('\n')}\n` })
  }
  return applyEdits(source, edits)
}
