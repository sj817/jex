import { readFileSync, realpathSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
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
import {
  type CompatOverrideMap,
  detectCommonJs,
  isExplicitCjsExt,
  loadCompatOverrides,
  resolveCompatOverride,
  transformCommonJs,
} from './cjs-compat.ts'
import { rewriteCreateRequire } from './create-require.ts'
import { isBuiltinSpecifier, resolveBuiltinModule } from './node-builtins.ts'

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
}
type LocalExport = { site: Site; local: string; external: string }
type LinkerState = {
  resolver: ResolverFactory
  compat: CompatOverrideMap | null
  visited: Map<string, Exports>
  path: string[]
  units: Unit[]
  globals: number
  functions: number
}
type UnitBuild = {
  file: string
  unit: Unit
  exports: Exports
  stars: Exports[]
  localExports: LocalExport[]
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

function resolveDependency(state: LinkerState, ctx: UnitBuild, site: StringLiteral): Exports {
  const spec = site.value
  const effective = resolveCompatOverride(state.compat, spec) ?? spec
  const builtin = resolveBuiltinModule(effective)
  if (builtin) return builtin
  if (isBuiltinSpecifier(effective))
    ctx.unit.fail(site, `unsupported Node.js built-in module "${effective}"`)
  const result = state.resolver.resolveFileSync(ctx.file, effective)
  if (!result.path || result.builtin) ctx.unit.fail(site, `cannot resolve module "${spec}"`)
  const dest = realpathSync.native(result.path)
  const isJson = dest.toLowerCase().endsWith('.json')
  if ((!isJson && !/\.[cm]?[jt]s$/i.test(dest)) || /\.d\.[cm]?ts$/i.test(dest))
    ctx.unit.fail(site, `unsupported dependency "${spec}"`)
  if (state.path.includes(dest))
    ctx.unit.fail(site, `circular import: ${[...state.path, dest].join(' -> ')}`)
  const cached = state.visited.get(dest)
  if (cached) return cached
  const raw = readFileSync(dest, 'utf8')
  if (isJson) {
    try {
      JSON.parse(raw)
    } catch (err) {
      ctx.unit.fail(
        site,
        `invalid JSON module "${spec}": ${err instanceof Error ? err.message : String(err)}`,
      )
    }
    return visitModule(state, dest, `export default (${raw.trim()})\n`, true)
  }
  return visitModule(state, dest, raw)
}

function declareStmt(state: LinkerState, ctx: UnitBuild, n: Stmt, publish = false) {
  const { unit, exports } = ctx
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
        const b = bindName(
          unit,
          name,
          { kind: 'value', id: state.globals++, mutable: n.kind === 'let' },
          d,
        )
        if (publish) exports.set(name, b)
      }
    }
  } else if (publish) unit.fail(n, 'unsupported exported declaration')
  unit.body.push(n)
}

function isJsonImportAttr(n: ImportDeclaration): boolean {
  return (
    n.attributes.length === 1 &&
    key(n.attributes[0].key) === 'type' &&
    n.attributes[0].value.value === 'json'
  )
}

function handleImport(state: LinkerState, ctx: UnitBuild, n: ImportDeclaration) {
  if (n.importKind === 'type') return
  if (n.phase || (n.attributes.length > 0 && !isJsonImportAttr(n)))
    ctx.unit.fail(n, 'import attributes or phase')
  const dep = resolveDependency(state, ctx, n.source)
  for (const s of n.specifiers) {
    if (s.type === 'ImportSpecifier' && s.importKind === 'type') continue
    let b: Binding
    if (s.type === 'ImportNamespaceSpecifier') b = { kind: 'namespace', exports: dep }
    else if (
      s.type === 'ImportDefaultSpecifier' &&
      !dep.has('default') &&
      (s.local.name.startsWith('__jex_req') || s.local.name.startsWith('__jex_cr_'))
    )
      b = { kind: 'namespace', exports: dep }
    else b = external(ctx.unit, dep, s.type === 'ImportSpecifier' ? key(s.imported) : 'default', s)
    bindName(ctx.unit, s.local.name, b, s, false)
  }
}

function handleExportNamed(state: LinkerState, ctx: UnitBuild, n: ExportNamedDeclaration) {
  if (n.exportKind === 'type') return
  if (n.attributes.length) ctx.unit.fail(n, 'export attributes')
  if (n.declaration) declareStmt(state, ctx, n.declaration, true)
  const dep = n.source ? resolveDependency(state, ctx, n.source) : null
  for (const s of n.specifiers) {
    if (s.exportKind === 'type') continue
    const name = key(s.exported)
    if (dep) ctx.exports.set(name, external(ctx.unit, dep, key(s.local), s))
    else ctx.localExports.push({ site: s, local: key(s.local), external: name })
  }
}

function handleExportDefault(state: LinkerState, ctx: UnitBuild, n: ExportDefaultDeclaration) {
  const d = n.declaration
  if (d.type === 'TSInterfaceDeclaration') return
  if (d.type === 'ClassDeclaration' && d.id) {
    declareStmt(state, ctx, d)
    const binding = ctx.unit.names.get(d.id.name)
    if (!binding) ctx.unit.fail(d, 'missing class binding')
    ctx.exports.set('default', binding)
  } else if (d.type === 'FunctionDeclaration') {
    const b = registerFn(state, ctx.unit, d)
    if (d.id) bindName(ctx.unit, d.id.name, b, d)
    ctx.exports.set('default', b)
  } else {
    const b = bindName(
      ctx.unit,
      '#default',
      { kind: 'value', id: state.globals++, mutable: false },
      n,
    )
    ctx.exports.set('default', b)
    ctx.unit.body.push(n)
  }
}

function finalizeExports(ctx: UnitBuild) {
  // Exporting a function by identifier is a direct alias in this subset.
  for (const n of ctx.unit.body)
    if (n.type === 'ExportDefaultDeclaration' && n.declaration.type === 'Identifier') {
      const fn = ctx.unit.names.get(n.declaration.name)
      if (fn?.kind === 'fn') ctx.exports.set('default', fn)
    }
  for (const e of ctx.localExports) {
    const b = ctx.unit.names.get(e.local)
    if (!b) ctx.unit.fail(e.site, `unknown export ${e.local}`)
    ctx.exports.set(e.external, b)
  }
  const explicit = new Set(ctx.exports.keys())
  for (const star of ctx.stars)
    for (const [name, b] of star) {
      if (name === 'default' || explicit.has(name)) continue
      ctx.exports.set(name, ctx.exports.has(name) && ctx.exports.get(name) !== b ? null : b)
    }
}

function esmParseName(file: string): string {
  return file.replace(/\.cjs$/i, '.mjs').replace(/\.cts$/i, '.mts')
}

function visitModule(state: LinkerState, file: string, code: string, isJsonSynth = false): Exports {
  let curCode = code
  let cjsExports: string[] | undefined
  function fail(n: Site, msg = n.type): never {
    const lines = curCode.slice(0, n.start ?? 0).split('\n')
    throw Error(`${file}:${lines.length}:${lines[lines.length - 1].length + 1}  ${msg}`)
  }
  function lineOf(offset = 0): number {
    return curCode.slice(0, offset).split('\n').length
  }
  const parseEsm = (src: string) => {
    const parsed = parseSync(isJsonSynth ? `${file}.mjs` : esmParseName(file), src, {
      sourceType: 'module',
      showSemanticErrors: true,
    })
    if (parsed.errors[0])
      fail({ start: parsed.errors[0].labels?.[0]?.start }, parsed.errors[0].message)
    return parsed
  }
  let ast = isJsonSynth ? parseEsm(curCode) : parseSync(file, curCode, { showSemanticErrors: true })
  if (ast.errors[0]) fail({ start: ast.errors[0].labels?.[0]?.start }, ast.errors[0].message)
  if (!isJsonSynth) {
    const crCode = rewriteCreateRequire(file, curCode, ast.program)
    if (crCode !== null) {
      curCode = crCode
      ast = parseEsm(curCode)
    }
    const hasEsm = ast.program.body.some(
      (s) => s.type.startsWith('Import') || s.type.startsWith('Export'),
    )
    if (detectCommonJs(ast.program) || (isExplicitCjsExt(file) && !hasEsm)) {
      const res = transformCommonJs(file, curCode, ast.program)
      curCode = res.code
      cjsExports = res.hasNamedExports
      ast = parseEsm(curCode)
      if (!ast.program.body.some((s) => s.type === 'ExportDefaultDeclaration')) {
        curCode += '\nexport default {};\n'
        ast = parseEsm(curCode)
      }
    }
  }
  state.path.push(file)
  const ctx: UnitBuild = {
    file,
    unit: {
      file,
      fail,
      lineOf,
      names: new Map(),
      own: new Set(),
      functions: [],
      body: [],
      cjsExports,
    },
    exports: new Map(),
    stars: [],
    localExports: [],
  }
  for (const n of ast.program.body) {
    if (n.type === 'ImportDeclaration') handleImport(state, ctx, n)
    else if (n.type === 'ExportAllDeclaration') {
      if (n.exportKind === 'type') continue
      if (n.attributes.length) fail(n, 'export attributes')
      const dep = resolveDependency(state, ctx, n.source)
      if (n.exported) ctx.exports.set(key(n.exported), { kind: 'namespace', exports: dep })
      else ctx.stars.push(dep)
    } else if (n.type === 'ExportNamedDeclaration') handleExportNamed(state, ctx, n)
    else if (n.type === 'ExportDefaultDeclaration') handleExportDefault(state, ctx, n)
    else declareStmt(state, ctx, n)
  }
  finalizeExports(ctx)
  state.path.pop()
  state.visited.set(file, ctx.exports)
  state.units.push(ctx.unit)
  return ctx.exports
}

export function link(entry: string, source?: string) {
  const root = source === undefined ? realpathSync.native(entry) : resolve(entry)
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
    compat: loadCompatOverrides(dirname(root)),
    visited: new Map(),
    path: [],
    units: [],
    globals: 0,
    functions: 0,
  }
  visitModule(state, root, source ?? readFileSync(root, 'utf8'))
  return { units: state.units, globals: state.globals, functions: state.functions }
}
