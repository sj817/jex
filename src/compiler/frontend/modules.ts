import { readFileSync, realpathSync } from 'node:fs'
import { dirname } from 'node:path'
import {
  type Directive,
  type ImportDeclaration,
  type ModuleExportName,
  type Node,
  type Function as OxcFunction,
  parseSync,
  type Statement,
  type StringLiteral,
} from 'oxc-parser'
import type { ResolverFactory } from 'oxc-resolver'
import { collectNoSideEffectsRanges } from '../midend/tree-shake.ts'
import { detectCommonJs, isExplicitCjsExt, transformCommonJs } from './cjs-compat.ts'
import { type CompatOverrideMap, resolveCompatRule } from './compat-config.ts'
import { rewriteCreateRequire } from './create-require.ts'
import {
  computeFeCachePath,
  createRecord,
  declareStmt,
  isBareSpecifier,
  isInsideDir,
  isJsonImportAttr,
  makeCanResolve,
  probeInstalledPackage,
  readFeCache,
  registerDefaultExport,
  registerJsonModule,
  registerNamedExport,
  registerNestedTopVars,
  resolveEffectiveCompat,
  resolveSpec,
  writeFeCache,
} from './modules-decl.ts'
import { scanDynamicImports } from './modules-link.ts'
import { isBuiltinSpecifier, resolveBuiltinModule } from './node-builtins.ts'
import { findEnclosingPackage, formatModuleError, isPackageMainEntry } from './pkg-diag.ts'
import { rewriteReassignedTopFns } from './reassigned-top-fns.ts'
import {
  type BarrelInfo,
  getRequestedExports,
  inspectPureBarrel,
  isFileSideEffectFree,
  materializeBarrel,
} from './side-effects.ts'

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
  locOf: (offset?: number) => [number, number]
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
  cjsResolver: ResolverFactory
  resolveCache?: Map<string, ReturnType<ResolverFactory['sync']>>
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

export type LoadMeta = {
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
  if (!value) {
    unit.fail(site, `${value === null ? 'ambiguous' : 'missing'} export "${name}"`)
  }
  return value
}

export function bindName(unit: Unit, name: string, b: Binding, site: Site, own = true) {
  if (unit.names.has(name)) {
    unit.fail(site, `duplicate binding ${name}`)
  }
  unit.names.set(name, b)
  if (own) {
    unit.own.add(name)
  }
  return b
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
  if (builtin) {
    return builtin
  }

  if (isBuiltinSpecifier(effective)) {
    rec.unit.fail(site, `unsupported Node.js built-in module "${effective}"`)
  }

  const result =
    installed && effective === spec ? installed.resolved : resolveSpec(state, rec, effective)

  if (!result.path || result.builtin) {
    rec.unit.fail(site, `cannot resolve module "${spec}"`)
  }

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

  if ((!isJson && !/\.[cm]?[jt]s$/i.test(dest)) || /\.d\.[cm]?ts$/i.test(dest)) {
    rec.unit.fail(site, `unsupported dependency "${spec}"`)
  }

  const cached = state.records.get(dest)

  if (cached) {
    if (cached.barrel) {
      materializeBarrel(cached, needed, state.path, (st, req) =>
        resolveDependency(state, cached, st, req),
      )
    }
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
  let originDir: string | undefined
  let pkgDir: string | undefined
  if (effBuiltin) {
    originDir = rec.originDir ?? dirname(rec.file)
    pkgDir = effPkgDir ?? rec.pkgDir
  } else if (inBuiltin) {
    originDir = rec.originDir
    pkgDir = rec.pkgDir
  }

  return loadModule(state, dest, raw, { compatNote: effNote, originDir, pkgDir }, needed)
}

function parseAndTransformModule(
  state: LinkerState,
  file: string,
  code: string,
  originDir: string | undefined,
  pkgDir: string | undefined,
  fail: (n: Site, msg?: string) => never,
): { code: string; cjsExports: string[] | undefined; ast: ReturnType<typeof parseSync> } {
  let curCode = code
  let cjsExports: string[] | undefined
  const inNodeModules = /[/]node_modules[/]/.test(file)
  const checkSemantic = !inNodeModules
  const parseEsm = (src: string) => {
    const esmName = file.replace(/.cjs$/i, '.mjs').replace(/.cts$/i, '.mts')
    const parsed = parseSync(esmName, src, {
      sourceType: 'module',
      showSemanticErrors: checkSemantic,
    })
    if (parsed.errors[0]) {
      fail({ start: parsed.errors[0].labels?.[0]?.start }, parsed.errors[0].message)
    }
    return parsed
  }
  const feFlags = [originDir ?? '', pkgDir ?? '', state.compat ? 'c1' : 'c0'].join('\0')
  const feCachePath = inNodeModules ? computeFeCachePath(file, feFlags) : null
  const feCached = readFeCache(feCachePath)
  let ast: ReturnType<typeof parseSync>
  if (feCached) {
    curCode = feCached.code
    cjsExports = feCached.cjsExports
    ast = feCached.transformed
      ? parseEsm(curCode)
      : parseSync(file, curCode, { showSemanticErrors: false })
    if (ast.errors[0]) {
      fail({ start: ast.errors[0].labels?.[0]?.start }, ast.errors[0].message)
    }
  } else {
    ast = parseSync(file, curCode, { showSemanticErrors: checkSemantic })
    if (ast.errors[0]) {
      fail({ start: ast.errors[0].labels?.[0]?.start }, ast.errors[0].message)
    }
    let transformed = false
    const crCode = rewriteCreateRequire(file, curCode, ast.program)
    if (crCode !== null) {
      curCode = crCode
      transformed = true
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
      transformed = true
      if (!/\bexport\s+default\b/.test(curCode)) {
        curCode += '\nexport default {};\n'
      }
      ast = parseEsm(curCode)
      if (!ast.program.body.some((s) => s.type === 'ExportDefaultDeclaration')) {
        curCode += '\nexport default {};\n'
        ast = parseEsm(curCode)
      }
    }
    writeFeCache(feCachePath, { code: curCode, cjsExports, transformed })
  }

  return { code: curCode, cjsExports, ast }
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
  const importChain = [...state.path, file]
  function fail(n: Site, msg = n.type): never {
    const lines = curCode.slice(0, n.start ?? 0).split('\n')
    const line = lines.length
    const col = lines[lines.length - 1].length + 1
    throw Error(formatModuleError(file, line, col, msg ?? 'syntax error', importChain, compatNote))
  }
  function locOf(offset = 0): [number, number] {
    const lines = curCode.slice(0, offset).split('\n')
    return [lines.length, lines[lines.length - 1].length + 1]
  }
  function lineOf(offset = 0): number {
    return locOf(offset)[0]
  }
  const parsed = parseAndTransformModule(state, file, curCode, originDir, pkgDir, fail)
  curCode = parsed.code
  const { cjsExports, ast } = parsed

  const rec = createRecord(file, importChain, fail, lineOf, meta, cjsExports, locOf)
  const pureEnds = collectNoSideEffectsRanges(curCode, ast.comments)

  if (pureEnds.length > 0) {
    rec.pureCommentEnds = pureEnds
    rec.pureCode = curCode
  }

  state.records.set(file, rec)
  state.path.push(file)

  rewriteReassignedTopFns(ast.program.body)

  // Pass 1a: register local declarations so circular importers immediately see export slots.
  for (const n of ast.program.body) {
    if (n.type === 'ImportDeclaration' || n.type === 'ExportAllDeclaration') {
      continue
    }
    if (n.type === 'ExportNamedDeclaration') {
      registerNamedExport(state, rec, n)
    } else if (n.type === 'ExportDefaultDeclaration') {
      registerDefaultExport(state, rec, n)
    } else {
      declareStmt(state, rec, n)
    }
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
      if (n.importKind === 'type') {
        continue
      }
      if (n.phase || (n.attributes.length > 0 && !isJsonImportAttr(n))) {
        fail(n, 'import attributes or phase')
      }
      rec.imports.push({
        node: n,
        dep: resolveDependency(state, rec, n.source, getRequestedExports(n)),
      })
    } else if (n.type === 'ExportAllDeclaration') {
      if (n.exportKind === 'type') {
        continue
      }
      if (n.attributes.length) {
        fail(n, 'export attributes')
      }
      const dep = resolveDependency(state, rec, n.source)
      if (n.exported) {
        rec.exports.set(key(n.exported), { kind: 'namespace', exports: dep })
      } else {
        rec.stars.push(dep)
      }
    } else if (n.type === 'ExportNamedDeclaration' && n.exportKind !== 'type' && n.source) {
      const req = new Set<string>()
      for (const s of n.specifiers) {
        if (s.exportKind !== 'type') {
          req.add(key(s.local))
        }
      }
      const dep = resolveDependency(state, rec, n.source, req)
      for (const s of n.specifiers) {
        if (s.exportKind === 'type') {
          continue
        }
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
