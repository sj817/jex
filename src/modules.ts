import { readFileSync, realpathSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve, sep } from 'node:path'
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
import type { ResolverFactory } from 'oxc-resolver'
import { detectCommonJs, isExplicitCjsExt, transformCommonJs } from './cjs-compat.ts'
import {
  type CompatOverrideMap,
  type CompatResolution,
  resolveCompatRule,
} from './compat-config.ts'
import { rewriteCreateRequire } from './create-require.ts'
import { collectVarDeclNames } from './lower-hoist.ts'
import { scanDynamicImports } from './modules-link.ts'
import { isBuiltinSpecifier, resolveBuiltinModule } from './node-builtins.ts'
import {
  findEnclosingPackage,
  findNodeModulesPackage,
  formatModuleError,
  isPackageMainEntry,
} from './pkg-diag.ts'
import {
  type BarrelInfo,
  getRequestedExports,
  inspectPureBarrel,
  isFileSideEffectFree,
  materializeBarrel,
} from './side-effects.ts'
import { collectNoSideEffectsRanges, hasNoSideEffectsAnnotation } from './tree-shake.ts'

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
  dynamicImports: Map<string, Exports>
  noSideEffectsFns?: Set<number>
}
type LocalExport = { site: Site; local: string; external: string }
type ReexportRef = { site: Site; target: Exports; imported: string; exported: string }
type PendingImport = { node: ImportDeclaration; dep: Exports }
export type ModuleRecord = {
  file: string
  originDir?: string
  pkgDir?: string
  unit: Unit
  exports: Exports
  stars: Exports[]
  localExports: LocalExport[]
  reexports: ReexportRef[]
  imports: PendingImport[]
  pureCommentEnds?: number[]
  pureCode?: string
  barrel?: BarrelInfo
}
export type LinkerState = {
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

export function key(name: ModuleExportName) {
  return name.type === 'Literal' ? name.value : name.name
}

export function external(unit: Unit, table: Exports, name: string, site: Site) {
  const value = table.get(name)
  if (!value) unit.fail(site, `${value === null ? 'ambiguous' : 'missing'} export "${name}"`)
  return value
}

export function bindName(unit: Unit, name: string, b: Binding, site: Site, own = true) {
  if (unit.names.has(name)) unit.fail(site, `duplicate binding ${name}`)
  unit.names.set(name, b)
  if (own) unit.own.add(name)
  return b
}

function registerFn(state: LinkerState, rec: ModuleRecord, n: OxcFunction, checkStart?: number) {
  const { unit } = rec
  if (!n.body) unit.fail(n, 'expected function body')
  const b = { kind: 'fn' as const, id: ++state.functions, n }
  unit.functions.push(b)
  const ends = rec.pureCommentEnds
  if (ends && ends.length > 0 && rec.pureCode !== undefined) {
    const isPure =
      hasNoSideEffectsAnnotation(rec.pureCode, ends, n.start) ||
      (checkStart !== undefined && hasNoSideEffectsAnnotation(rec.pureCode, ends, checkStart))
    if (isPure) {
      let set = unit.noSideEffectsFns
      if (!set) {
        set = new Set()
        unit.noSideEffectsFns = set
      }
      set.add(b.id)
    }
  }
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
    dynamicImports: new Map(),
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

const BUILTIN_COMPAT: ReadonlyMap<string, string> = new Map([
  ['dayjs', 'dayjs.ts'],
  ['p-limit', 'p-limit.ts'],
])

function resolveEffectiveCompat(
  state: LinkerState,
  spec: string,
  version: string | null,
): CompatResolution {
  const res = resolveCompatRule(state.compat, spec, version)
  if (res.target || !state.compat || res.skippedReason) return res
  const rel = BUILTIN_COMPAT.get(spec)
  if (!rel) return res
  return { target: join(state.builtinCompatDir, rel), builtin: true }
}

function resolveDependency(
  state: LinkerState,
  rec: ModuleRecord,
  site: StringLiteral,
  needed: ReadonlySet<string> | null = null,
): Exports {
  const spec = site.value
  const installed = state.compat ? probeInstalledPackage(state, rec, spec) : null
  const compatRes = resolveEffectiveCompat(state, spec, installed?.version ?? null)
  const effective = compatRes.target ?? spec
  const builtin = resolveBuiltinModule(effective)
  if (builtin) return builtin
  if (isBuiltinSpecifier(effective))
    rec.unit.fail(site, `unsupported Node.js built-in module "${effective}"`)
  const result = resolveSpec(state, rec, effective)
  if (!result.path || result.builtin) rec.unit.fail(site, `cannot resolve module "${spec}"`)
  let dest = realpathSync.native(result.path)
  let effBuiltin = compatRes.builtin === true
  let effNote = compatRes.skippedReason
  let effPkgDir = installed?.dir
  if (state.compat && !isInsideDir(rec.file, state.builtinCompatDir) && !isBareSpecifier(spec)) {
    const relPkg = findEnclosingPackage(dest)
    if (relPkg && dest !== rec.file && isPackageMainEntry(dest, relPkg)) {
      const pkgCompat = resolveCompatRule(state.compat, relPkg.name, relPkg.version)
      if (pkgCompat.target) {
        const cRes = resolveSpec(state, rec, pkgCompat.target)
        if (cRes.path && !cRes.builtin) {
          dest = realpathSync.native(cRes.path)
          effBuiltin = pkgCompat.builtin === true
          effNote = pkgCompat.skippedReason
          effPkgDir = relPkg.root
        }
      }
    }
  }
  const isJson = dest.toLowerCase().endsWith('.json')
  if ((!isJson && !/\.[cm]?[jt]s$/i.test(dest)) || /\.d\.[cm]?ts$/i.test(dest))
    rec.unit.fail(site, `unsupported dependency "${spec}"`)
  const cached = state.records.get(dest)
  if (cached) {
    if (cached.barrel)
      materializeBarrel(cached, needed, state.path, (st, req) =>
        resolveDependency(state, cached, st, req),
      )
    return cached.exports
  }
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
  const inBuiltin = effBuiltin || isInsideDir(dest, state.builtinCompatDir)
  const originDir = effBuiltin
    ? (rec.originDir ?? dirname(rec.file))
    : inBuiltin
      ? rec.originDir
      : undefined
  const pkgDir = effBuiltin ? (effPkgDir ?? rec.pkgDir) : inBuiltin ? rec.pkgDir : undefined
  return loadModule(state, dest, raw, { compatNote: effNote, originDir, pkgDir }, needed)
}

function isAmbientDecl(n: Node): boolean {
  if (
    n.type === 'TSDeclareFunction' ||
    n.type === 'TSTypeAliasDeclaration' ||
    n.type === 'TSInterfaceDeclaration' ||
    n.type === 'TSCallSignatureDeclaration'
  )
    return true
  if (n.type === 'FunctionDeclaration' && (!n.body || n.declare === true)) return true
  if (
    (n.type === 'TSModuleDeclaration' ||
      n.type === 'VariableDeclaration' ||
      n.type === 'ClassDeclaration' ||
      n.type === 'TSEnumDeclaration') &&
    n.declare === true
  )
    return true
  return false
}

function declareStmt(
  state: LinkerState,
  rec: ModuleRecord,
  n: Stmt,
  publish = false,
  outerStart?: number,
) {
  const { unit, exports } = rec
  if (isAmbientDecl(n)) return
  if (n.type === 'ClassDeclaration') {
    if (!n.id) return unit.fail(n, 'expected named class')
    const b = bindName(unit, n.id.name, { kind: 'value', id: state.globals++, mutable: false }, n)
    if (publish) exports.set(n.id.name, b)
    unit.body.push(n)
    return
  }
  if (n.type === 'FunctionDeclaration') {
    if (!n.id || !n.body) return unit.fail(n, 'expected a named function')
    const b = registerFn(state, rec, n, outerStart)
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
  } else if (n.type === 'TSEnumDeclaration' || n.type === 'TSModuleDeclaration') {
    const id = n.id?.type === 'Identifier' ? n.id : null
    if (id) {
      const existing = unit.names.get(id.name)
      const b =
        existing && unit.own.has(id.name)
          ? existing
          : bindName(unit, id.name, { kind: 'value', id: state.globals++, mutable: true }, n)
      if (publish) exports.set(id.name, b)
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
  if (isAmbientDecl(d)) return
  if (d.type === 'ClassDeclaration' && d.id) {
    declareStmt(state, rec, d)
    const binding = rec.unit.names.get(d.id.name)
    if (!binding) rec.unit.fail(d, 'missing class binding')
    rec.exports.set('default', binding)
  } else if (d.type === 'FunctionDeclaration') {
    const b = registerFn(state, rec, d, n.start)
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
  if (n.declaration && isAmbientDecl(n.declaration)) return
  if (n.declaration) declareStmt(state, rec, n.declaration, true, n.start)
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
    const eff = resolveEffectiveCompat(state, spec, ver).target ?? spec
    if (resolveBuiltinModule(eff)) return true
    if (isBuiltinSpecifier(eff)) return false
    const r = resolveSpec(state, ctx, eff)
    return Boolean(r.path && !r.builtin)
  }
}

export function loadModule(
  state: LinkerState,
  file: string,
  code: string,
  meta: LoadMeta = {},
  needed: ReadonlySet<string> | null = null,
): Exports {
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
  const pureEnds = collectNoSideEffectsRanges(curCode, ast.comments)
  if (pureEnds.length > 0) {
    rec.pureCommentEnds = pureEnds
    rec.pureCode = curCode
  }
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

  const barrel =
    needed !== null && !cjsExports && isFileSideEffectFree(file)
      ? inspectPureBarrel(ast.program.body)
      : null
  if (barrel) {
    rec.barrel = barrel
    state.path.pop()
    materializeBarrel(rec, needed, state.path, (st, req) => resolveDependency(state, rec, st, req))
    state.order.push(rec)
    return rec.exports
  }

  // Pass 1b: walk dependencies in source order and record post-order initialization.
  for (const n of ast.program.body) {
    if (n.type === 'ImportDeclaration') {
      if (n.importKind === 'type') continue
      if (n.phase || (n.attributes.length > 0 && !isJsonImportAttr(n)))
        fail(n, 'import attributes or phase')
      rec.imports.push({
        node: n,
        dep: resolveDependency(state, rec, n.source, getRequestedExports(n)),
      })
    } else if (n.type === 'ExportAllDeclaration') {
      if (n.exportKind === 'type') continue
      if (n.attributes.length) fail(n, 'export attributes')
      const dep = resolveDependency(state, rec, n.source)
      if (n.exported) rec.exports.set(key(n.exported), { kind: 'namespace', exports: dep })
      else rec.stars.push(dep)
    } else if (n.type === 'ExportNamedDeclaration' && n.exportKind !== 'type' && n.source) {
      const req = new Set<string>()
      for (const s of n.specifiers) if (s.exportKind !== 'type') req.add(key(s.local))
      const dep = resolveDependency(state, rec, n.source, req)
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

  scanDynamicImports(ast.program.body, (spec, site) => {
    if (!rec.unit.dynamicImports.has(spec)) {
      rec.unit.dynamicImports.set(spec, resolveDependency(state, rec, site))
    }
  })
  state.path.pop()
  state.order.push(rec)
  return rec.exports
}

export { link } from './modules-link.ts'
