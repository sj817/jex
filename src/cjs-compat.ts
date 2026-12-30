import { readFileSync } from 'node:fs'
import { dirname, extname, resolve, sep } from 'node:path'
import {
  type CallExpression,
  type Expression,
  type Node,
  type Program,
  type VariableDeclaration,
  visitorKeys,
} from 'oxc-parser'
import { findUpwardFile } from './compat-config.ts'

export {
  type CompatConfig,
  type CompatOverrideMap,
  type CompatOverrideRule,
  type CompatResolution,
  loadCompatOverrides,
  resolveCompatOverride,
  resolveCompatRule,
  satisfiesVersionRange,
} from './compat-config.ts'
export type PackageType = 'module' | 'commonjs'
export type CjsTransformResult = { code: string; hasNamedExports: string[] }

type Edit = { start: number; end: number; text: string }
type VisitCb = (
  n: Node,
  scopes: Set<string>[],
  sh?: Node,
  inTry?: boolean,
  inDead?: boolean,
) => boolean | undefined
type TxCtx = ReturnType<typeof makeCtx>

const IDENT_RE = /^[$_A-Za-z][$_A-Za-z0-9]*$/
const RESERVED = new Set(
  'await break case catch class const continue debugger default delete do else enum export extends false finally for function if implements import in instanceof interface let new null package private protected public return static super switch this throw true try typeof var void while with yield'.split(
    ' ',
  ),
)
const TS_EXPR_RE = /^TS(?:As|Satisfies|TypeAssertion|NonNull|Instantiation)/
const ESM_STMT_RE = /^(?:Import|Export(?:Named|Default|All))Declaration$/
const LEAF_RE = /^(?:Identifier|BreakStatement|ContinueStatement|MetaProperty)$/

const isObj = (v: unknown): v is Record<string, unknown> =>
  v !== null && typeof v === 'object' && !Array.isArray(v)
const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'
const isShadowed = (sc: readonly Set<string>[], name: string) => sc.some((s) => s.has(name))
const isReqCall = (n: CallExpression) =>
  !n.optional && n.callee.type === 'Identifier' && n.callee.name === 'require'
const litStr = (n: Node) => (n.type === 'Literal' && typeof n.value === 'string' ? n.value : null)
const propKey = (k: Node, computed: boolean) =>
  computed ? litStr(k) : k.type === 'Identifier' ? k.name : litStr(k)
const keyLit = (k: string) => (IDENT_RE.test(k) ? k : JSON.stringify(k))
const canBind = (k: string, top: ReadonlySet<string>) =>
  IDENT_RE.test(k) && !RESERVED.has(k) && !top.has(k)

export const findNearestPackageJson = (startDir: string) => findUpwardFile(startDir, 'package.json')
export const isExplicitCjsExt = (filePath: string) => /\.(?:cjs|cts)$/i.test(filePath)
export function readNearestPackageType(filePath: string): PackageType | null {
  const pkgPath = findNearestPackageJson(dirname(resolve(filePath)))
  if (!pkgPath) return null
  try {
    const p: unknown = JSON.parse(readFileSync(pkgPath, 'utf8'))
    if (isObj(p) && (p.type === 'module' || p.type === 'commonjs')) return p.type
  } catch {
    /* ignore */
  }
  return null
}
export function readPackageType(filePath: string): PackageType {
  if (/\.(?:mjs|mts)$/i.test(filePath)) return 'module'
  if (isExplicitCjsExt(filePath)) return 'commonjs'
  const nearest = readNearestPackageType(filePath)
  if (nearest) return nearest
  const inNm = resolve(filePath).split(sep).includes('node_modules')
  return extname(filePath).toLowerCase() === '.js' && inNm ? 'commonjs' : 'module'
}

function unwrap(expr: Expression): Expression {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') cur = cur.expression
  return cur
}
const isModExp = (n: Node) =>
  n.type === 'MemberExpression' &&
  !n.optional &&
  n.object.type === 'Identifier' &&
  n.object.name === 'module' &&
  propKey(n.property, n.computed) === 'exports'
function expProp(n: Node): { base: 'exports' | 'module'; prop: string } | null {
  if (n.type !== 'MemberExpression' || n.optional) return null
  const prop = propKey(n.property, n.computed)
  if (prop === null) return null
  if (n.object.type === 'Identifier' && n.object.name === 'exports')
    return { base: 'exports', prop }
  return isModExp(n.object) ? { base: 'module', prop } : null
}
function reqSpec(n: CallExpression): string | null {
  const a = n.arguments.length === 1 ? n.arguments[0] : null
  const tpl =
    a?.type === 'TemplateLiteral' && !a.expressions.length ? a.quasis[0]?.value.cooked : null
  const spec = a ? (litStr(a) ?? tpl) : null
  return typeof spec === 'string' ? spec : null
}
function reqSpecOrFail(n: CallExpression, file: string, source: string): string {
  const spec = reqSpec(n)
  if (spec !== null) return spec
  const lines = source.slice(0, n.start).split('\n')
  const loc = `${file}:${lines.length}:${lines[lines.length - 1].length + 1}`
  throw new Error(`${loc} dynamic require() is not supported`)
}
function isDeadBrowserTest(n: Expression, sc: Set<string>[]): boolean {
  const e = unwrap(n)
  if (e.type === 'LogicalExpression' && e.operator === '||')
    return isDeadBrowserTest(e.left, sc) && isDeadBrowserTest(e.right, sc)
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
    )
      return true
    if (
      e.left.type === 'MemberExpression' &&
      !e.left.computed &&
      e.left.object.type === 'Identifier' &&
      e.left.object.name === 'process' &&
      !isShadowed(sc, 'process') &&
      e.left.property.type === 'Identifier'
    ) {
      const p = e.left.property.name
      if (p === 'type' && litStr(e.right) === 'renderer') return true
      if (p === 'browser' && e.right.type === 'Literal' && e.right.value === true) return true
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
function collectObjKeys(obj: Expression, out: string[], topObjs?: ReadonlyMap<string, Expression>) {
  const u = unwrap(obj)
  const t = u.type === 'Identifier' ? topObjs?.get(u.name) : u
  if (t?.type !== 'ObjectExpression') return
  for (const p of t.properties) {
    const k = p.type === 'Property' ? propKey(p.key, p.computed) : null
    if (k && k !== 'default' && !out.includes(k)) out.push(k)
  }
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

function collectNames(n: Node | null | undefined, out: Set<string>): void {
  if (!n) return
  if (n.type === 'Identifier') out.add(n.name)
  else if (n.type === 'ObjectPattern')
    for (const p of n.properties) collectNames(p.type === 'RestElement' ? p.argument : p.value, out)
  else if (n.type === 'ArrayPattern') {
    for (const e of n.elements) if (e) collectNames(e.type === 'RestElement' ? e.argument : e, out)
  } else if (n.type === 'AssignmentPattern') collectNames(n.left, out)
  else if (n.type === 'RestElement') collectNames(n.argument, out)
  else if (n.type === 'TSParameterProperty') collectNames(n.parameter, out)
}
function collectDecls(stmts: readonly Node[], out: Set<string>): void {
  for (const s of stmts) {
    if (s.type === 'VariableDeclaration') for (const d of s.declarations) collectNames(d.id, out)
    else if ((s.type === 'FunctionDeclaration' || s.type === 'ClassDeclaration') && s.id)
      out.add(s.id.name)
  }
}
function scopeOf(n: Node): Set<string> | null {
  const s = new Set<string>()
  if (n.type === 'BlockStatement' || n.type === 'StaticBlock') collectDecls(n.body, s)
  else if (n.type === 'CatchClause') collectNames(n.param, s)
  else if (n.type === 'ClassExpression' && n.id) s.add(n.id.name)
  else if (n.type === 'SwitchStatement') for (const c of n.cases) collectDecls(c.consequent, s)
  else if (
    n.type === 'FunctionDeclaration' ||
    n.type === 'FunctionExpression' ||
    n.type === 'ArrowFunctionExpression'
  ) {
    if (n.id) s.add(n.id.name)
    for (const p of n.params) collectNames(p, s)
  } else if (n.type === 'ForStatement' && n.init?.type === 'VariableDeclaration')
    collectDecls([n.init], s)
  else if (
    (n.type === 'ForInStatement' || n.type === 'ForOfStatement') &&
    n.left.type === 'VariableDeclaration'
  )
    collectDecls([n.left], s)
  else return null
  return s
}

function walk(
  n: Node | null | undefined,
  sc: Set<string>[],
  cb: VisitCb,
  pat = false,
  sh?: Node,
  inTry = false,
  inDead = false,
) {
  if (!n || (!pat && cb(n, sc, sh, inTry, inDead))) return
  if (n.type.startsWith('TS')) {
    if (n.type === 'TSParameterProperty') walk(n.parameter, sc, cb, true, undefined, inTry, inDead)
    else if (TS_EXPR_RE.test(n.type) && 'expression' in n && isNode(n.expression))
      walk(n.expression, sc, cb, pat, undefined, inTry, inDead)
    return
  }
  if (LEAF_RE.test(n.type) || ESM_STMT_RE.test(n.type)) return
  const inP = pat || n.type === 'ObjectPattern' || n.type === 'ArrayPattern'
  const add = scopeOf(n)
  if (add) sc.push(add)
  const deadCons = n.type === 'IfStatement' && isDeadBrowserTest(n.test, sc)
  const rec = n as unknown as Record<string, unknown>
  const uncomp = 'computed' in n && !n.computed
  for (const k of visitorKeys[n.type] ?? []) {
    if (k === 'label' || ((k === 'property' || k === 'key') && uncomp)) continue
    if (k === 'id' && n.type !== 'VariableDeclarator') continue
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
    for (const x of Array.isArray(c) ? c : [c])
      if (isNode(x)) walk(x, sc, cb, cPat, cSh, cTry, cDead)
  }
  if (add) sc.pop()
}

export function detectCommonJs(ast: Program): boolean {
  if (ast.body.some((s) => ESM_STMT_RE.test(s.type))) return false
  const top = new Set<string>()
  collectDecls(ast.body, top)
  let found = false
  for (const s of ast.body)
    walk(s, [top], (n, sc) => {
      if (found) return true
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
      )
        found = true
      return found
    })
  return found
}

function collectMutatedTopVars(ast: Program): Set<string> {
  const out = new Set<string>()
  for (const s of ast.body) {
    walk(s, [new Set()], (n, sc) => {
      if (
        n.type === 'AssignmentExpression' &&
        n.left.type === 'Identifier' &&
        !isShadowed(sc, n.left.name)
      )
        out.add(n.left.name)
      else if (
        n.type === 'UpdateExpression' &&
        n.argument.type === 'Identifier' &&
        !isShadowed(sc, n.argument.name)
      )
        out.add(n.argument.name)
      return false
    })
  }
  return out
}

function tryReqImport(stmt: VariableDeclaration, st: TxCtx, mutated: Set<string>): string | null {
  const lines: string[] = []
  for (const d of stmt.declarations) {
    const init = d.init ? unwrap(d.init) : null
    if (init?.type !== 'CallExpression' || !isReqCall(init)) return null
    const q = JSON.stringify(reqSpecOrFail(init, st.file, st.source))
    if (d.id.type === 'Identifier') {
      if (mutated.has(d.id.name)) return null
      lines.push(`import ${d.id.name} from ${q};`)
    } else if (d.id.type === 'ObjectPattern') {
      const specs: string[] = []
      for (const p of d.id.properties) {
        if (p.type !== 'Property' || p.computed || p.value.type !== 'Identifier') return null
        if (mutated.has(p.value.name)) return null
        const k = propKey(p.key, false)
        if (k === null) return null
        const exp = keyLit(k)
        specs.push(exp === p.value.name ? exp : `${exp} as ${p.value.name}`)
      }
      lines.push(specs.length ? `import { ${specs.join(', ')} } from ${q};` : `import ${q};`)
    } else return null
  }
  return lines.length ? lines.join('\n') : null
}

function makeCtx(
  file: string,
  source: string,
  ast: Program,
  canResolve?: (spec: string) => boolean,
) {
  const topNames = new Set<string>()
  collectDecls(ast.body, topNames)
  const topObjs = new Map<string, Expression>()
  for (const s of ast.body)
    if (s.type === 'VariableDeclaration')
      for (const d of s.declarations)
        if (d.id.type === 'Identifier' && d.init && unwrap(d.init).type === 'ObjectExpression')
          topObjs.set(d.id.name, unwrap(d.init))
  const used = new Set(topNames)
  const hdr: string[] = []
  const reqMap = new Map<string, string>()
  let seq = 0
  const fresh = (base: string) => {
    let name = base
    while (used.has(name) || source.includes(name)) name = `${base}_${seq++}`
    used.add(name)
    return name
  }
  const hoistReq = (spec: string) => {
    let id = reqMap.get(spec)
    if (!id) {
      id = fresh('__jex_req')
      reqMap.set(spec, id)
      hdr.push(`import ${id} from ${JSON.stringify(spec)};`)
    }
    return id
  }
  return {
    file,
    source,
    topNames,
    topObjs,
    canResolve,
    hdr,
    hoistReq,
    fresh,
    skip: new Set<Node>(),
    edits: [] as Edit[],
    post: [] as string[],
  }
}

function classifyTop(ast: Program, st: TxCtx) {
  const modExps: { stmt: Node; rhs: Expression }[] = []
  const propExps: { stmt: Node; prop: string; rhs: Expression }[] = []
  const noReq = !st.topNames.has('require')
  const mutated = collectMutatedTopVars(ast)
  for (const stmt of ast.body) {
    if (stmt.type === 'VariableDeclaration' && noReq) {
      const text = tryReqImport(stmt, st, mutated)
      if (text) {
        st.edits.push({ start: stmt.start, end: stmt.end, text })
        st.skip.add(stmt)
      }
      continue
    }
    if (stmt.type !== 'ExpressionStatement') continue
    const e = unwrap(stmt.expression)
    if (noReq && e.type === 'CallExpression' && isReqCall(e)) {
      const q = JSON.stringify(reqSpecOrFail(e, st.file, st.source))
      st.edits.push({ start: stmt.start, end: stmt.end, text: `import ${q};` })
      st.skip.add(stmt)
    } else if (e.type === 'AssignmentExpression' && e.operator === '=') {
      const isMod = !st.topNames.has('module') && isModExp(e.left)
      const hit = isMod ? null : expProp(e.left)
      if (isMod) {
        modExps.push({ stmt, rhs: e.right })
        st.skip.add(e.left)
      } else if (hit && !st.topNames.has(hit.base)) {
        propExps.push({ stmt, prop: hit.prop, rhs: e.right })
        st.skip.add(e.left)
      }
    }
  }
  return { modExps, propExps }
}

function emitReexport(obj: string, key: string, st: TxCtx): string {
  const acc = IDENT_RE.test(key) ? `${obj}.${key}` : `${obj}[${JSON.stringify(key)}]`
  if (canBind(key, st.topNames)) {
    st.topNames.add(key)
    return `export const ${key} = ${acc};`
  }
  const tmp = st.fresh('__jex_exp')
  return `const ${tmp} = ${acc};\nexport { ${tmp} as ${keyLit(key)} };`
}

function emitExports(
  st: TxCtx,
  { modExps, propExps }: ReturnType<typeof classifyTop>,
  body: ReturnType<typeof rewriteBody>,
): string[] {
  const wrap = (stmt: Node, rhs: Node, a: string, b: string) =>
    st.edits.push(
      { start: stmt.start, end: rhs.start, text: a },
      { start: rhs.end, end: stmt.end, text: b },
    )
  if (!modExps.length && !propExps.length && !body.otherRefs) return []
  if (modExps.length === 1 && !propExps.length && !body.otherRefs) {
    const { stmt, rhs } = modExps[0]
    const u = unwrap(rhs)
    if (u.type === 'FunctionExpression' && u.id && !st.topNames.has(u.id.name)) {
      wrap(stmt, u, 'export default ', '')
      return []
    }
    const v = st.fresh('__jex_cjs_exports')
    const keys: string[] = []
    collectObjKeys(u, keys, st.topObjs)
    const tail = [`export default ${v};`, ...keys.map((k) => emitReexport(v, k, st))].join('\n')
    wrap(stmt, rhs, `const ${v} = `, `;\n${tail}`)
    return keys
  }
  const uniq = new Set(propExps.map((e) => e.prop)).size === propExps.length
  if (!modExps.length && propExps.length && !body.otherRefs && uniq) {
    const defs: string[] = []
    const named: string[] = []
    for (const { stmt, prop, rhs } of propExps) {
      const isDef = prop === 'default'
      if (!isDef) named.push(prop)
      if (!isDef && canBind(prop, st.topNames)) {
        st.topNames.add(prop)
        const u = unwrap(rhs)
        if (u.type === 'FunctionExpression' && u.id?.name === prop) wrap(stmt, u, 'export ', '')
        else wrap(stmt, rhs, `export const ${prop} = `, ';')
        defs.push(prop)
      } else {
        const tmp = st.fresh('__jex_exp')
        const exp = keyLit(prop)
        wrap(stmt, rhs, `const ${tmp} = `, isDef ? ';' : `;\nexport { ${tmp} as ${exp} };`)
        defs.push(`${exp}: ${tmp}`)
      }
    }
    const dv = st.fresh('__jex_cjs_default')
    st.post.push(`const ${dv} = { ${defs.join(', ')} };`, `export default ${dv};`)
    return named
  }
  if (!body.usedModule && !modExps.length) {
    st.hdr.push('let exports = {};')
    st.topNames.add('exports')
    st.post.push(
      'export default exports;',
      ...body.staticKeys.map((k) => emitReexport('exports', k, st)),
    )
    return body.staticKeys
  }
  st.hdr.push('let exports = {};', 'const module = { exports };')
  st.topNames.add('exports')
  st.topNames.add('module')
  st.post.push(
    'export default module.exports;',
    ...body.staticKeys.map((k) => emitReexport('module.exports', k, st)),
  )
  return body.staticKeys
}

function rewriteBody(ast: Program, st: TxCtx) {
  const staticKeys: string[] = []
  let otherRefs = false
  let usedModule = false
  const inNodeModules = /[\\/]node_modules[\\/]/.test(st.file)
  for (const stmt of ast.body)
    walk(stmt, [st.topNames], (n, sc, sh, inTry, inDead) => {
      if (st.skip.has(n)) return true
      if (n.type === 'ThisExpression' && sc.length === 1 && !isShadowed(sc, 'exports')) {
        otherRefs = true
        st.edits.push({ start: n.start, end: n.end, text: 'exports' })
        return true
      }
      if (n.type === 'CallExpression' && isReqCall(n) && !isShadowed(sc, 'require')) {
        if (inDead) {
          st.edits.push({ start: n.start, end: n.end, text: 'undefined' })
          return true
        }
        const maybeSpec = reqSpec(n)
        if (maybeSpec === null && inNodeModules && sc.length > 1) {
          st.edits.push({
            start: n.start,
            end: n.end,
            text: '(() => { throw new Error("Dynamic require() is not supported in Jex AOT"); })()',
          })
          return true
        }
        const spec = maybeSpec ?? reqSpecOrFail(n, st.file, st.source)
        if (inTry && st.canResolve && !st.canResolve(spec)) {
          const msg = JSON.stringify(`Cannot find module '${spec}'`)
          st.edits.push({
            start: n.start,
            end: n.end,
            text: `(() => { const __e = new Error(${msg}); __e.code = "MODULE_NOT_FOUND"; throw __e; })()`,
          })
          return true
        }
        const id = st.hoistReq(spec)
        st.edits.push({ start: n.start, end: n.end, text: id })
        return true
      }
      if (n.type === 'Identifier' && !isShadowed(sc, n.name)) {
        if (n.name === 'module') {
          otherRefs = true
          usedModule = true
        } else if (n.name === 'exports') {
          otherRefs = true
        } else if (n.name === '__dirname' || n.name === '__filename') {
          const m = `import.meta.${n.name.slice(2)}`
          const t = sh ?? n
          st.edits.push({ start: t.start, end: t.end, text: sh ? `${n.name}: ${m}` : m })
        }
      } else if (n.type === 'AssignmentExpression' && n.operator === '=') {
        const hit = expProp(n.left)
        if (hit && !isShadowed(sc, hit.base)) {
          if (hit.base === 'module') usedModule = true
          if (hit.prop !== 'default' && !staticKeys.includes(hit.prop)) staticKeys.push(hit.prop)
        } else if (isModExp(n.left) && !isShadowed(sc, 'module')) {
          usedModule = true
          let rhs = unwrap(n.right)
          while (rhs.type === 'AssignmentExpression' && rhs.operator === '=')
            rhs = unwrap(rhs.right)
          collectObjKeys(
            rhs,
            staticKeys,
            rhs.type === 'Identifier' && isShadowed(sc.slice(1), rhs.name) ? undefined : st.topObjs,
          )
        }
      }
      return false
    })
  return { otherRefs, usedModule, staticKeys }
}

export function transformCommonJs(
  file: string,
  source: string,
  ast: Program,
  canResolve?: (spec: string) => boolean,
): CjsTransformResult {
  const st = makeCtx(file, source, ast, canResolve)
  const top = classifyTop(ast, st)
  const body = rewriteBody(ast, st)
  const hasNamedExports = emitExports(st, top, body)
  let pos = ast.hashbang?.end ?? 0
  if (pos && source[pos] === '\r') pos++
  if (pos && source[pos] === '\n') pos++
  const all: Edit[] = []
  const add = (at: number, ls: string[], nl: boolean) => {
    if (ls.length) all.push({ start: at, end: at, text: `${nl ? '\n' : ''}${ls.join('\n')}\n` })
  }
  add(pos, st.hdr, pos > 0 && source[pos - 1] !== '\n')
  all.push(...st.edits)
  add(source.length, st.post, source.length > 0 && !source.endsWith('\n'))
  return { code: applyEdits(source, all), hasNamedExports }
}
