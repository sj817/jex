import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve, sep } from 'node:path'
import type {
  ExportDefaultDeclaration,
  ExportNamedDeclaration,
  ImportDeclaration,
  Node,
  Function as OxcFunction,
} from 'oxc-parser'
import { hasNoSideEffectsAnnotation } from '../midend/tree-shake.ts'
import { type CompatResolution, resolveCompatRule } from './compat-config.ts'
import { collectVarDeclNames } from './lower-hoist.ts'
import {
  bindings,
  bindName,
  type Exports,
  key,
  type LinkerState,
  type LoadMeta,
  type ModuleRecord,
  type Stmt,
  type Unit,
} from './modules.ts'
import { isBuiltinSpecifier, resolveBuiltinModule } from './node-builtins.ts'
import { findNodeModulesPackage, formatModuleError } from './pkg-diag.ts'

export function registerFn(
  state: LinkerState,
  rec: ModuleRecord,
  n: OxcFunction,
  checkStart?: number,
) {
  const { unit } = rec

  if (!n.body) {
    unit.fail(n, 'expected function body')
  }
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

export function isJsonImportAttr(n: ImportDeclaration): boolean {
  return (
    n.attributes.length === 1 &&
    key(n.attributes[0].key) === 'type' &&
    n.attributes[0].value.value === 'json'
  )
}

export function isBareSpecifier(spec: string): boolean {
  return !spec.startsWith('.') && !spec.startsWith('/') && !isAbsolute(spec)
}

export function isInsideDir(filePath: string, dirPath: string): boolean {
  const norm = (p: string) => (process.platform === 'win32' ? resolve(p).toLowerCase() : resolve(p))
  const base = norm(dirPath)
  return norm(filePath).startsWith(base.endsWith(sep) ? base : base + sep)
}

export type ResolveCtx = { file: string; originDir?: string; pkgDir?: string }

function resolveWith(resolver: LinkerState['resolver'], rec: ResolveCtx, spec: string) {
  if (rec.originDir && isBareSpecifier(spec)) {
    const primary = resolver.sync(rec.originDir, spec)
    if (primary.path || primary.builtin || !rec.pkgDir) {
      return primary
    }
    return resolver.sync(rec.pkgDir, spec)
  }
  return resolver.resolveFileSync(rec.file, spec)
}

export function resolveSpec(state: LinkerState, rec: ResolveCtx, spec: string) {
  const originDir = rec.originDir && isBareSpecifier(spec) ? rec.originDir : dirname(rec.file)
  const cacheKey = `${originDir}\0${rec.pkgDir ?? ''}\0${spec}`
  let cache = state.resolveCache
  if (!cache) {
    cache = new Map()
    state.resolveCache = cache
  }
  const hit = cache.get(cacheKey)
  if (hit !== undefined) {
    return hit
  }
  let out = resolveWith(state.resolver, rec, spec)
  if (!out.path && !out.builtin) {
    const cjs = resolveWith(state.cjsResolver, rec, spec)
    if (cjs.path || cjs.builtin) {
      out = cjs
    }
  }
  cache.set(cacheKey, out)
  return out
}

export function probeInstalledPackage(state: LinkerState, rec: ResolveCtx, spec: string) {
  if (!isBareSpecifier(spec) || isBuiltinSpecifier(spec)) {
    return null
  }
  const res = resolveSpec(state, rec, spec)
  return res.path
    ? {
        version: findNodeModulesPackage(res.path)?.version ?? null,
        dir: dirname(res.path),
        resolved: res,
      }
    : null
}

const FE_CACHE_DIR = resolve(import.meta.dirname, '..', '..', '..', '.jex', 'cache', 'fe')
const FE_CACHE_VERSION = 'v6-fe-1'

export type FeTransformCacheEntry = { code: string; cjsExports?: string[]; transformed: boolean }

export function computeFeCachePath(file: string, flags: string): string | null {
  try {
    const st = statSync(file)
    if (!st.isFile()) {
      return null
    }
    const raw = [FE_CACHE_VERSION, file, st.mtimeMs, st.size, flags].join('\0')
    return join(FE_CACHE_DIR, `${createHash('sha256').update(raw).digest('hex')}.json`)
  } catch {
    return null
  }
}

export function readFeCache(cachePath: string | null): FeTransformCacheEntry | null {
  if (!cachePath || !existsSync(cachePath)) {
    return null
  }
  try {
    const p: unknown = JSON.parse(readFileSync(cachePath, 'utf8'))
    if (
      p !== null &&
      typeof p === 'object' &&
      'code' in p &&
      typeof p.code === 'string' &&
      'transformed' in p &&
      typeof p.transformed === 'boolean'
    ) {
      const cjsExports =
        'cjsExports' in p && Array.isArray(p.cjsExports)
          ? p.cjsExports.filter((x): x is string => typeof x === 'string')
          : undefined
      return { code: p.code, cjsExports, transformed: p.transformed }
    }
  } catch {
    // Ignore corrupt cache entries and recompute.
  }
  return null
}

export function writeFeCache(cachePath: string | null, entry: FeTransformCacheEntry): void {
  if (!cachePath) {
    return
  }
  try {
    mkdirSync(FE_CACHE_DIR, { recursive: true })
    const tmp = `${cachePath}.${process.pid}.tmp`
    writeFileSync(tmp, JSON.stringify(entry), 'utf8')
    renameSync(tmp, cachePath)
  } catch {
    // Best-effort cache persistence.
  }
}

export function createRecord(
  file: string,
  importChain: string[],
  fail: Unit['fail'],
  lineOf: Unit['lineOf'],
  meta: LoadMeta = {},
  cjsExports?: string[],
  locOf: Unit['locOf'] = (off) => [lineOf(off), 1],
): ModuleRecord {
  const unit: Unit = {
    file,
    fail,
    lineOf,
    locOf,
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

export function registerJsonModule(state: LinkerState, file: string, compact: string): Exports {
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

const BUILTIN_COMPAT: ReadonlyMap<string, string> = new Map()

export function resolveEffectiveCompat(
  state: LinkerState,
  spec: string,
  version: string | null,
): CompatResolution {
  const res = resolveCompatRule(state.compat, spec, version)
  if (res.target || !state.compat || res.skippedReason) {
    return res
  }
  const rel = BUILTIN_COMPAT.get(spec)
  if (!rel) {
    return res
  }
  return { target: join(state.builtinCompatDir, rel), builtin: true }
}

export function isAmbientDecl(n: Node): boolean {
  if (
    n.type === 'TSDeclareFunction' ||
    n.type === 'TSTypeAliasDeclaration' ||
    n.type === 'TSInterfaceDeclaration' ||
    n.type === 'TSCallSignatureDeclaration'
  ) {
    return true
  }

  if (n.type === 'FunctionDeclaration' && (!n.body || n.declare === true)) {
    return true
  }

  if (
    (n.type === 'TSModuleDeclaration' ||
      n.type === 'VariableDeclaration' ||
      n.type === 'ClassDeclaration' ||
      n.type === 'TSEnumDeclaration') &&
    n.declare === true
  ) {
    return true
  }

  return false
}

export function declareStmt(
  state: LinkerState,
  rec: ModuleRecord,
  n: Stmt,
  publish = false,
  outerStart?: number,
) {
  const { unit, exports } = rec
  if (isAmbientDecl(n)) {
    return
  }

  if (n.type === 'ClassDeclaration') {
    if (!n.id) {
      return unit.fail(n, 'expected named class')
    }
    const b = bindName(unit, n.id.name, { kind: 'value', id: state.globals++, mutable: false }, n)
    if (publish) {
      exports.set(n.id.name, b)
    }
    unit.body.push(n)
    return
  }

  if (n.type === 'FunctionDeclaration') {
    if (!n.id || !n.body) {
      return unit.fail(n, 'expected a named function')
    }
    const b = registerFn(state, rec, n, outerStart)
    bindName(unit, n.id.name, b, n)
    if (publish) {
      exports.set(n.id.name, b)
    }
    return
  }

  if (n.type === 'VariableDeclaration') {
    for (const d of n.declarations) {
      for (const { name } of bindings(d.id)) {
        const existing = unit.names.get(name)
        if (n.kind === 'var' && existing?.kind === 'value' && unit.own.has(name)) {
          if (publish) {
            exports.set(name, existing)
          }
          continue
        }
        const id = state.globals++
        const b = bindName(unit, name, { kind: 'value', id, mutable: n.kind !== 'const' }, d)
        if (n.kind === 'var') {
          unit.varGlobals.push(id)
        }
        if (publish) {
          exports.set(name, b)
        }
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
      if (publish) {
        exports.set(id.name, b)
      }
    }
  } else if (publish) {
    unit.fail(n, 'unsupported exported declaration')
  }

  unit.body.push(n)
}

export function registerNestedTopVars(
  state: LinkerState,
  rec: ModuleRecord,
  nodes: readonly Stmt[],
) {
  for (const name of collectVarDeclNames(nodes)) {
    if (rec.unit.names.has(name)) {
      continue
    }
    const b = { kind: 'value' as const, id: state.globals++, mutable: true }
    rec.unit.names.set(name, b)
    rec.unit.own.add(name)
    rec.unit.varGlobals.push(b.id)
  }
}

export function registerDefaultExport(
  state: LinkerState,
  rec: ModuleRecord,
  n: ExportDefaultDeclaration,
) {
  const d = n.declaration
  if (isAmbientDecl(d)) {
    return
  }

  if (d.type === 'ClassDeclaration' && d.id) {
    declareStmt(state, rec, d)
    const binding = rec.unit.names.get(d.id.name)
    if (!binding) {
      rec.unit.fail(d, 'missing class binding')
    }
    rec.exports.set('default', binding)
  } else if (d.type === 'FunctionDeclaration') {
    const b = registerFn(state, rec, d, n.start)
    if (d.id) {
      bindName(rec.unit, d.id.name, b, d)
    }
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

export function registerNamedExport(
  state: LinkerState,
  rec: ModuleRecord,
  n: ExportNamedDeclaration,
) {
  if (n.exportKind === 'type') {
    return
  }
  if (n.attributes.length) {
    rec.unit.fail(n, 'export attributes')
  }
  if (n.declaration && isAmbientDecl(n.declaration)) {
    return
  }
  if (n.declaration) {
    declareStmt(state, rec, n.declaration, true, n.start)
  }
  if (!n.source) {
    for (const s of n.specifiers) {
      if (s.exportKind === 'type') {
        continue
      }
      rec.localExports.push({ site: s, local: key(s.local), external: key(s.exported) })
    }
  }
}

export function makeCanResolve(
  state: LinkerState,
  file: string,
  originDir?: string,
  pkgDir?: string,
) {
  const ctx: ResolveCtx = { file, originDir, pkgDir }
  return (spec: string) => {
    const installed = state.compat ? probeInstalledPackage(state, ctx, spec) : null
    const eff = resolveEffectiveCompat(state, spec, installed?.version ?? null).target ?? spec
    if (resolveBuiltinModule(eff)) {
      return true
    }
    if (isBuiltinSpecifier(eff)) {
      return false
    }
    const r = installed && eff === spec ? installed.resolved : resolveSpec(state, ctx, eff)
    return Boolean(r.path && !r.builtin)
  }
}
