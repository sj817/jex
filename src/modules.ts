import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, isAbsolute, resolve, sep } from 'node:path'
import {
  type Directive,
  type ExportDefaultDeclaration,
  type ExportNamedDeclaration,
  type ImportDeclaration,
  type ModuleExportName,
  type Node,
  type Function as OxcFunction,
  parseSync,
  type Statement,
  type StringLiteral,
} from 'oxc-parser'
import { ResolverFactory } from 'oxc-resolver'
import { detectCommonJs, isExplicitCjsExt, transformCommonJs } from './cjs-compat.ts'
import {
  type CompatOverrideMap,
  getBuiltinCompatDir,
  loadLayeredCompatOverrides,
  resolveCompatRule,
} from './compat-config.ts'
import { rewriteCreateRequire } from './create-require.ts'
import { collectVarDeclNames } from './lower-hoist.ts'
import { isBuiltinSpecifier, resolveBuiltinModule } from './node-builtins.ts'
import { findNodeModulesPackage, formatModuleError } from './pkg-diag.ts'

export type Stmt = Statement | Directive
export type BuiltinFnBinding = {
  kind: 'builtin_fn'
  op: string
  arity: number
  throws?: boolean
  needsArc?: boolean
  arcMsg?: string
}
export type Binding =
  | { kind: 'fn'; id: number; n: OxcFunction }
  | { kind: 'value'; id: number; mutable: boolean }
  | { kind: 'namespace'; exports: Exports; call?: BuiltinFnBinding }
  | BuiltinFnBinding
  | { kind: 'builtin_val'; op: string; prop?: string }
  | { kind: 'builtin_ctor'; name: string; exports?: Exports; call?: BuiltinFnBinding }
export type Exports = Map<string, Binding | null>
type Site = { start?: number; type?: string }
export type Unit = {
  file: string
  fail: (site: Site, msg?: string) => never
  lineOf: (offset?: number) => number
  names: Map<string, Binding>
  own: Set<string>
  functions: Extract<Binding, { kind: 'fn' }>[]
  body: Stmt[]
  cjsExports?: string[]
  varGlobals: number[]
  importChain: string[]
}
type LocalExport = { site: Site; local: string; external: string }
type ReexportRef = { site: Site; target: Exports; imported: string; exported: string }
type PendingImport = { node: ImportDeclaration; dep: Exports }
type ModuleRecord = {
  file: string
  originDir?: string
  pkgDir?: string
  unit: Unit
  exports: Exports
  stars: Exports[]
  localExports: LocalExport[]
  reexports: ReexportRef[]
  imports: PendingImport[]
}
type LinkerState = {
  resolver: ResolverFactory
  compat: CompatOverrideMap | null
  builtinCompatDir: string
  records: Map<string, ModuleRecord>
  path: string[]
  order: ModuleRecord[]
  lazyJson: Array<readonly [number, string]>
  globals: number
  functions: number
}
export type LinkOptions = {
  readonly builtinCompat?: boolean
}
type LoadMeta = {
  compatNote?: string
  originDir?: string
  pkgDir?: string
}

export function bindings(n: Node): Extract<Node, { type: 'Identifier' }>[] {
  switch (n.type) {
    case 'Identifier':
      return [n]
    case 'ArrayPattern':
      return n.elements.flatMap((e) => (e ? bindings(e) : []))
    case 'ObjectPattern':
      return n.properties.flatMap((p) => bindings(p.type === 'RestElement' ? p.argument : p.value))
    case 'RestElement':
      return bindings(n.argument)
    case 'AssignmentPattern':
      return bindings(n.left)
    default:
      return []
  }
}

function key(name: ModuleExportName) {
  return name.type === 'Literal' ? name.value : name.name
}

function external(unit: Unit, table: Exports, name: string, site: Site) {
  const value = table.get(name)
  if (!value) unit.fail(site, `${value === null ? 'ambiguous' : 'missing'} export "${name}"`)
  return value
}

function bindName(unit: Unit, name: string, b: Binding, site: Site, own = true) {
  if (unit.names.has(name)) unit.fail(site, `duplicate binding ${name}`)
  unit.names.set(name, b)
  if (own) unit.own.add(name)
  return b
}

function registerFn(state: LinkerState, unit: Unit, n: OxcFunction) {
  if (!n.body) unit.fail(n, 'expected function body')
  const b = { kind: 'fn' as const, id: ++state.functions, n }
  unit.functions.push(b)
  return b
}

function isJsonImportAttr(n: ImportDeclaration): boolean {
  return (
    n.attributes.length === 1 &&
    key(n.attributes[0].key) === 'type' &&
    n.attributes[0].value.value === 'json'
  )
}

function isBareSpecifier(spec: string): boolean {
  return !spec.startsWith('.') && !spec.startsWith('/') && !isAbsolute(spec)
}

function isInsideDir(filePath: string, dirPath: string): boolean {
  const norm = (p: string) => (process.platform === 'win32' ? resolve(p).toLowerCase() : resolve(p))
  const base = norm(dirPath)
  return norm(filePath).startsWith(base.endsWith(sep) ? base : base + sep)
}

type ResolveCtx = { file: string; originDir?: string; pkgDir?: string }

function resolveSpec(state: LinkerState, rec: ResolveCtx, spec: string) {
  if (rec.originDir && isBareSpecifier(spec)) {
    const primary = state.resolver.sync(rec.originDir, spec)
    if (primary.path || primary.builtin || !rec.pkgDir) return primary
    return state.resolver.sync(rec.pkgDir, spec)
  }
  return state.resolver.resolveFileSync(rec.file, spec)
}

function probeInstalledPackage(state: LinkerState, rec: ResolveCtx, spec: string) {
  if (!isBareSpecifier(spec) || isBuiltinSpecifier(spec)) return null
  const res = resolveSpec(state, rec, spec)
  return res.path
    ? { version: findNodeModulesPackage(res.path)?.version ?? null, dir: dirname(res.path) }
    : null
}

function createRecord(
  file: string,
  importChain: string[],
  fail: Unit['fail'],
  lineOf: Unit['lineOf'],
  meta: LoadMeta = {},
  cjsExports?: string[],
): ModuleRecord {
  const unit: Unit = {
    file,
    fail,
    lineOf,
    names: new Map(),
    own: new Set(),
    functions: [],
    body: [],
    cjsExports,
    varGlobals: [],
    importChain,
  }
  return {
    file,
    originDir: meta.originDir,
    pkgDir: meta.pkgDir,
    unit,
    exports: new Map(),
    stars: [],
    localExports: [],
    reexports: [],
    imports: [],
  }
}

function registerJsonModule(state: LinkerState, file: string, compact: string): Exports {
  const id = state.globals++
  const chain = [...state.path, file]
  const fail: Unit['fail'] = (_site, msg = 'invalid JSON module') => {
    throw Error(formatModuleError(file, 1, 1, msg, chain))
  }
  const jsonRec = createRecord(file, chain, fail, () => 1)
  jsonRec.exports.set('default', { kind: 'value', id, mutable: false })
  state.records.set(file, jsonRec)
  state.order.push(jsonRec)
  state.lazyJson.push([id, compact])
  return jsonRec.exports
}

function resolveDependency(state: LinkerState, rec: ModuleRecord, site: StringLiteral): Exports {
  const spec = site.value
  const installed = state.compat ? probeInstalledPackage(state, rec, spec) : null
  const compatRes = resolveCompatRule(state.compat, spec, installed?.version ?? null)
  const effective = compatRes.target ?? spec
  const builtin = resolveBuiltinModule(effective)
  if (builtin) return builtin
  if (isBuiltinSpecifier(effective))
    rec.unit.fail(site, `unsupported Node.js built-in module "${effective}"`)
  const result = resolveSpec(state, rec, effective)
  if (!result.path || result.builtin) rec.unit.fail(site, `cannot resolve module "${spec}"`)
  const dest = realpathSync.native(result.path)
  const isJson = dest.toLowerCase().endsWith('.json')
  if ((!isJson && !/\.[cm]?[jt]s$/i.test(dest)) || /\.d\.[cm]?ts$/i.test(dest))
    rec.unit.fail(site, `unsupported dependency "${spec}"`)
  const cached = state.records.get(dest)
  if (cached) return cached.exports
  const raw = readFileSync(dest, 'utf8')
  if (isJson) {
    let compact: string
    try {
      compact = JSON.stringify(JSON.parse(raw))
    } catch (err) {
      rec.unit.fail(
        site,
        `invalid JSON module "${spec}": ${err instanceof Error ? err.message : String(err)}`,
      )
    }
    return registerJsonModule(state, dest, compact)
  }
  const inBuiltin = compatRes.builtin === true || isInsideDir(dest, state.builtinCompatDir)
  const originDir = compatRes.builtin
    ? (rec.originDir ?? dirname(rec.file))
    : inBuiltin
      ? rec.originDir
      : undefined
  const pkgDir = compatRes.builtin
    ? (installed?.dir ?? rec.pkgDir)
    : inBuiltin
      ? rec.pkgDir
      : undefined
  return loadModule(state, dest, raw, { compatNote: compatRes.skippedReason, originDir, pkgDir })
}

function declareStmt(state: LinkerState, rec: ModuleRecord, n: Stmt, publish = false) {
  const { unit, exports } = rec
  if (n.type === 'ClassDeclaration') {
    if (!n.id) return unit.fail(n, 'expected named class')
    const b = bindName(unit, n.id.name, { kind: 'value', id: state.globals++, mutable: false }, n)
    if (publish) exports.set(n.id.name, b)
    unit.body.push(n)
    return
  }
  if (n.type === 'TSTypeAliasDeclaration' || n.type === 'TSInterfaceDeclaration') return
  if (n.type === 'FunctionDeclaration') {
    if (!n.id || !n.body) return unit.fail(n, 'expected a named function')
    const b = registerFn(state, unit, n)
    bindName(unit, n.id.name, b, n)
    if (publish) exports.set(n.id.name, b)
    return
  }
  if (n.type === 'VariableDeclaration') {
    for (const d of n.declarations) {
      for (const { name } of bindings(d.id)) {
        const existing = unit.names.get(name)
        if (n.kind === 'var' && existing?.kind === 'value' && unit.own.has(name)) {
          if (publish) exports.set(name, existing)
          continue
        }
        const id = state.globals++
        const b = bindName(unit, name, { kind: 'value', id, mutable: n.kind !== 'const' }, d)
        if (n.kind === 'var') unit.varGlobals.push(id)
        if (publish) exports.set(name, b)
      }
    }
  } else if (publish) unit.fail(n, 'unsupported exported declaration')
  unit.body.push(n)
}

function registerNestedTopVars(state: LinkerState, rec: ModuleRecord, nodes: readonly Stmt[]) {
  for (const name of collectVarDeclNames(nodes)) {
    if (rec.unit.names.has(name)) continue
    const b = { kind: 'value' as const, id: state.globals++, mutable: true }
    rec.unit.names.set(name, b)
    rec.unit.own.add(name)
    rec.unit.varGlobals.push(b.id)
  }
}

function registerDefaultExport(state: LinkerState, rec: ModuleRecord, n: ExportDefaultDeclaration) {
  const d = n.declaration
  if (d.type === 'TSInterfaceDeclaration') return
  if (d.type === 'ClassDeclaration' && d.id) {
    declareStmt(state, rec, d)
    const binding = rec.unit.names.get(d.id.name)
    if (!binding) rec.unit.fail(d, 'missing class binding')
    rec.exports.set('default', binding)
  } else if (d.type === 'FunctionDeclaration') {
    const b = registerFn(state, rec.unit, d)
    if (d.id) bindName(rec.unit, d.id.name, b, d)
    rec.exports.set('default', b)
  } else {
    const b = bindName(
      rec.unit,
      '#default',
      { kind: 'value', id: state.globals++, mutable: false },
      n,
    )
    rec.exports.set('default', b)
    rec.unit.body.push(n)
  }
}

function registerNamedExport(state: LinkerState, rec: ModuleRecord, n: ExportNamedDeclaration) {
  if (n.exportKind === 'type') return
  if (n.attributes.length) rec.unit.fail(n, 'export attributes')
  if (n.declaration) declareStmt(state, rec, n.declaration, true)
  if (!n.source) {
    for (const s of n.specifiers) {
      if (s.exportKind === 'type') continue
      rec.localExports.push({ site: s, local: key(s.local), external: key(s.exported) })
    }
  }
}

function makeCanResolve(state: LinkerState, file: string, originDir?: string, pkgDir?: string) {
  const ctx: ResolveCtx = { file, originDir, pkgDir }
  return (spec: string) => {
    const ver = state.compat ? (probeInstalledPackage(state, ctx, spec)?.version ?? null) : null
    const eff = resolveCompatRule(state.compat, spec, ver).target ?? spec
    if (resolveBuiltinModule(eff)) return true
    if (isBuiltinSpecifier(eff)) return false
    const r = resolveSpec(state, ctx, eff)
    return Boolean(r.path && !r.builtin)
  }
}

function loadModule(state: LinkerState, file: string, code: string, meta: LoadMeta = {}): Exports {
  const { compatNote, originDir, pkgDir } = meta
  let curCode = code
  let cjsExports: string[] | undefined
  const importChain = [...state.path, file]
  function fail(n: Site, msg = n.type): never {
    const lines = curCode.slice(0, n.start ?? 0).split('\n')
    const line = lines.length
    const col = lines[lines.length - 1].length + 1
    throw Error(formatModuleError(file, line, col, msg ?? 'syntax error', importChain, compatNote))
  }
  function lineOf(offset = 0): number {
    return curCode.slice(0, offset).split('\n').length
  }
  const parseEsm = (src: string) => {
    const esmName = file.replace(/\.cjs$/i, '.mjs').replace(/\.cts$/i, '.mts')
    const parsed = parseSync(esmName, src, { sourceType: 'module', showSemanticErrors: true })
    if (parsed.errors[0])
      fail({ start: parsed.errors[0].labels?.[0]?.start }, parsed.errors[0].message)
    return parsed
  }
  let ast = parseSync(file, curCode, { showSemanticErrors: true })
  if (ast.errors[0]) fail({ start: ast.errors[0].labels?.[0]?.start }, ast.errors[0].message)
  const crCode = rewriteCreateRequire(file, curCode, ast.program)
  if (crCode !== null) {
    curCode = crCode
    ast = parseEsm(curCode)
  }
  const hasEsm = ast.program.body.some(
    (s) => s.type.startsWith('Import') || s.type.startsWith('Export'),
  )
  if (detectCommonJs(ast.program) || (isExplicitCjsExt(file) && !hasEsm)) {
    const canRes = makeCanResolve(state, file, originDir, pkgDir)
    const res = transformCommonJs(file, curCode, ast.program, canRes)
    curCode = res.code
    cjsExports = res.hasNamedExports
    ast = parseEsm(curCode)
    if (!ast.program.body.some((s) => s.type === 'ExportDefaultDeclaration')) {
      curCode += '\nexport default {};\n'
      ast = parseEsm(curCode)
    }
  }
  const rec = createRecord(file, importChain, fail, lineOf, meta, cjsExports)
  state.records.set(file, rec)
  state.path.push(file)

  // Pass 1a: register local declarations so circular importers immediately see export slots.
  for (const n of ast.program.body) {
    if (n.type === 'ImportDeclaration' || n.type === 'ExportAllDeclaration') continue
    if (n.type === 'ExportNamedDeclaration') registerNamedExport(state, rec, n)
    else if (n.type === 'ExportDefaultDeclaration') registerDefaultExport(state, rec, n)
    else declareStmt(state, rec, n)
  }
  registerNestedTopVars(state, rec, rec.unit.body)

  // Pass 1b: walk dependencies in source order and record post-order initialization.
  for (const n of ast.program.body) {
    if (n.type === 'ImportDeclaration') {
      if (n.importKind === 'type') continue
      if (n.phase || (n.attributes.length > 0 && !isJsonImportAttr(n)))
        fail(n, 'import attributes or phase')
      rec.imports.push({ node: n, dep: resolveDependency(state, rec, n.source) })
    } else if (n.type === 'ExportAllDeclaration') {
      if (n.exportKind === 'type') continue
      if (n.attributes.length) fail(n, 'export attributes')
      const dep = resolveDependency(state, rec, n.source)
      if (n.exported) rec.exports.set(key(n.exported), { kind: 'namespace', exports: dep })
      else rec.stars.push(dep)
    } else if (n.type === 'ExportNamedDeclaration' && n.exportKind !== 'type' && n.source) {
      const dep = resolveDependency(state, rec, n.source)
      for (const s of n.specifiers) {
        if (s.exportKind === 'type') continue
        rec.reexports.push({
          site: s,
          target: dep,
          imported: key(s.local),
          exported: key(s.exported),
        })
      }
    }
  }

  state.path.pop()
  state.order.push(rec)
  return rec.exports
}

function propagateStars(
  order: ModuleRecord[],
  explicitKeys: Map<ModuleRecord, Set<string>>,
): boolean {
  let changed = false
  for (const rec of order) {
    const explicit = explicitKeys.get(rec) ?? new Set<string>()
    for (const star of rec.stars) {
      for (const [name, b] of star) {
        if (name === 'default' || explicit.has(name)) continue
        const prev = rec.exports.get(name)
        const next = rec.exports.has(name) && prev !== b ? null : b
        if (!rec.exports.has(name) || prev !== next) {
          rec.exports.set(name, next)
          changed = true
        }
      }
    }
  }
  return changed
}

function linkGraph(order: ModuleRecord[]) {
  const explicitKeys = new Map<ModuleRecord, Set<string>>()
  const boundSpecs = new Set<object>()
  for (const rec of order) {
    const keys = new Set(rec.exports.keys())
    for (const e of rec.localExports) keys.add(e.external)
    for (const r of rec.reexports) keys.add(r.exported)
    explicitKeys.set(rec, keys)
  }

  let changed = true
  for (let pass = 0; changed && pass <= order.length * 3 + 4; pass++) {
    changed = false
    for (const rec of order) {
      for (const n of rec.unit.body) {
        if (n.type === 'ExportDefaultDeclaration' && n.declaration.type === 'Identifier') {
          const fn = rec.unit.names.get(n.declaration.name)
          if (fn?.kind === 'fn' && rec.exports.get('default') !== fn) {
            rec.exports.set('default', fn)
            changed = true
          }
        }
      }
      for (const e of rec.localExports) {
        if (rec.exports.has(e.external)) continue
        const b = rec.unit.names.get(e.local)
        if (b) {
          rec.exports.set(e.external, b)
          changed = true
        }
      }
      for (const r of rec.reexports) {
        if (rec.exports.has(r.exported)) continue
        const found = r.target.get(r.imported)
        if (found) {
          rec.exports.set(r.exported, found)
          changed = true
        }
      }
    }
    if (propagateStars(order, explicitKeys)) changed = true
    for (const rec of order) {
      for (const { node, dep } of rec.imports) {
        for (const s of node.specifiers) {
          if (boundSpecs.has(s) || (s.type === 'ImportSpecifier' && s.importKind === 'type'))
            continue
          let b: Binding | null | undefined
          if (s.type === 'ImportNamespaceSpecifier') b = { kind: 'namespace', exports: dep }
          else if (
            s.type === 'ImportDefaultSpecifier' &&
            !dep.has('default') &&
            (s.local.name.startsWith('__jex_req') || s.local.name.startsWith('__jex_cr_'))
          )
            b = { kind: 'namespace', exports: dep }
          else b = dep.get(s.type === 'ImportSpecifier' ? key(s.imported) : 'default')
          if (b) {
            bindName(rec.unit, s.local.name, b, s, false)
            boundSpecs.add(s)
            changed = true
          }
        }
      }
    }
  }

  // Final validation: report missing, ambiguous, or unknown exports accurately.
  for (const rec of order) {
    for (const { node, dep } of rec.imports) {
      for (const s of node.specifiers) {
        if (boundSpecs.has(s) || (s.type === 'ImportSpecifier' && s.importKind === 'type')) continue
        external(rec.unit, dep, s.type === 'ImportSpecifier' ? key(s.imported) : 'default', s)
      }
    }
    for (const e of rec.localExports) {
      if (!rec.exports.has(e.external)) rec.unit.fail(e.site, `unknown export ${e.local}`)
    }
    for (const r of rec.reexports) {
      if (!rec.exports.has(r.exported)) external(rec.unit, r.target, r.imported, r.site)
    }
  }
}

export function link(entry: string, source?: string, { builtinCompat = true }: LinkOptions = {}) {
  const root = source === undefined ? realpathSync.native(entry) : resolve(entry)
  const rawCompatDir = getBuiltinCompatDir()
  const builtinCompatDir = existsSync(rawCompatDir)
    ? realpathSync.native(rawCompatDir)
    : rawCompatDir
  const state: LinkerState = {
    resolver: new ResolverFactory({
      tsconfig: 'auto',
      extensions: ['.ts', '.tsx', '.mts', '.cts', '.js', '.mjs', '.cjs', '.json'],
      extensionAlias: {
        '.js': ['.js', '.ts'],
        '.mjs': ['.mjs', '.mts'],
        '.cjs': ['.cjs', '.cts'],
      },
      conditionNames: ['node', 'import', 'require', 'default'],
      mainFields: ['module', 'main'],
    }),
    compat: loadLayeredCompatOverrides(dirname(root), builtinCompat),
    builtinCompatDir,
    records: new Map(),
    path: [],
    order: [],
    lazyJson: [],
    globals: 0,
    functions: 0,
  }
  loadModule(state, root, source ?? readFileSync(root, 'utf8'))
  linkGraph(state.order)
  return {
    units: state.order.map((r) => r.unit),
    lazyJson: state.lazyJson,
    globals: state.globals,
    functions: state.functions,
  }
}
