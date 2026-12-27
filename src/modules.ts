import { readFileSync, realpathSync } from 'node:fs'
import { resolve, sep } from 'node:path'
import {
  type Directive,
  type ModuleExportName,
  type Node,
  type Function as OxcFunction,
  parseSync,
  type Statement,
  type StringLiteral,
} from 'oxc-parser'
import { ResolverFactory } from 'oxc-resolver'

export type Stmt = Statement | Directive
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
export type Binding =
  | { kind: 'fn'; id: number; n: OxcFunction }
  | { kind: 'value'; id: number; mutable: boolean }
  | { kind: 'namespace'; exports: Exports }
type Exports = Map<string, Binding | null>
type Site = { start?: number; type?: string }
export type Unit = {
  fail: (site: Site, msg?: string) => never
  names: Map<string, Binding>
  own: Set<string>
  functions: Extract<Binding, { kind: 'fn' }>[]
  body: Stmt[]
}
function key(name: ModuleExportName) {
  return name.type === 'Literal' ? name.value : name.name
}
export function link(entry: string, source?: string) {
  const resolver = new ResolverFactory({
    tsconfig: 'auto',
    extensions: ['.ts', '.js', '.mts', '.mjs'],
    extensionAlias: { '.js': ['.js', '.ts'], '.mjs': ['.mjs', '.mts'] },
    modules: [],
    conditionNames: ['import', 'node', 'default'],
  })
  const visited = new Map<string, Exports>()
  const path: string[] = []
  const units: Unit[] = []
  let globals = 0
  let functions = 0
  function visit(file: string, code: string): Exports {
    function fail(n: Site, msg = n.type): never {
      const lines = code.slice(0, n.start ?? 0).split('\n')
      throw Error(`${file}:${lines.length}:${lines[lines.length - 1].length + 1}  ${msg}`)
    }
    const ast = parseSync(file, code, { showSemanticErrors: true })
    const err = ast.errors[0]
    if (err) fail({ start: err.labels?.[0]?.start }, err.message)
    path.push(file)
    const unit: Unit = { fail, names: new Map(), own: new Set(), functions: [], body: [] }
    const exports: Exports = new Map()
    const stars: Exports[] = []
    const localExports: { site: Site; local: string; external: string }[] = []
    function dependency(site: StringLiteral) {
      const spec = site.value
      const result = resolver.resolveFileSync(file, spec)
      if (!result.path || result.builtin) fail(site, `cannot resolve local module "${spec}"`)
      const dest = realpathSync.native(result.path)
      if (
        !/\.[cm]?[jt]s$/i.test(dest) ||
        /\.d\.[cm]?ts$/i.test(dest) ||
        dest.split(sep).includes('node_modules')
      )
        fail(site, `unsupported dependency "${spec}"`)
      if (path.includes(dest)) fail(site, `circular import: ${[...path, dest].join(' -> ')}`)
      return visited.get(dest) ?? visit(dest, readFileSync(dest, 'utf8'))
    }
    function external(table: Exports, name: string, site: Site) {
      const value = table.get(name)
      if (!value) fail(site, `${value === null ? 'ambiguous' : 'missing'} export "${name}"`)
      return value
    }
    function bind(name: string, b: Binding, site: Site, own = true) {
      if (unit.names.has(name)) fail(site, `duplicate binding ${name}`)
      unit.names.set(name, b)
      if (own) unit.own.add(name)
      return b
    }
    function declare(n: Stmt, publish = false) {
      if (n.type === 'ClassDeclaration') {
        if (!n.id) fail(n, 'expected named class')
        const b = bind(n.id.name, { kind: 'value', id: globals++, mutable: false }, n)
        if (publish) exports.set(n.id.name, b)
        unit.body.push(n)
        return
      }
      if (n.type === 'TSTypeAliasDeclaration' || n.type === 'TSInterfaceDeclaration') return
      if (n.type === 'FunctionDeclaration') {
        if (!n.id || !n.body || n.async || n.generator)
          fail(n, 'expected a named synchronous function')
        const b = register(n)
        bind(n.id.name, b, n)
        if (publish) exports.set(n.id.name, b)
        return
      }
      if (n.type === 'VariableDeclaration') {
        for (const d of n.declarations) {
          for (const { name } of bindings(d.id)) {
            const b = bind(name, { kind: 'value', id: globals++, mutable: n.kind === 'let' }, d)
            if (publish) exports.set(name, b)
          }
        }
      } else if (publish) fail(n, 'unsupported exported declaration')
      unit.body.push(n)
    }
    function register(n: OxcFunction) {
      if (!n.body || n.async || n.generator) fail(n, 'expected synchronous function')
      const b = { kind: 'fn' as const, id: ++functions, n }
      unit.functions.push(b)
      return b
    }
    for (const n of ast.program.body) {
      if (n.type === 'ImportDeclaration') {
        if (n.importKind === 'type') continue
        if (n.phase || n.attributes.length) fail(n, 'import attributes or phase')
        const dep = dependency(n.source)
        for (const s of n.specifiers) {
          if (s.type === 'ImportSpecifier' && s.importKind === 'type') continue
          const b: Binding =
            s.type === 'ImportNamespaceSpecifier'
              ? { kind: 'namespace', exports: dep }
              : external(dep, s.type === 'ImportSpecifier' ? key(s.imported) : 'default', s)
          bind(s.local.name, b, s, false)
        }
      } else if (n.type === 'ExportAllDeclaration') {
        if (n.exportKind === 'type') continue
        if (n.attributes.length) fail(n, 'export attributes')
        const dep = dependency(n.source)
        if (n.exported) exports.set(key(n.exported), { kind: 'namespace', exports: dep })
        else stars.push(dep)
      } else if (n.type === 'ExportNamedDeclaration') {
        if (n.exportKind === 'type') continue
        if (n.attributes.length) fail(n, 'export attributes')
        if (n.declaration) declare(n.declaration, true)
        const dep = n.source ? dependency(n.source) : null
        for (const s of n.specifiers) {
          if (s.exportKind === 'type') continue
          const name = key(s.exported)
          if (dep) exports.set(name, external(dep, key(s.local), s))
          else localExports.push({ site: s, local: key(s.local), external: name })
        }
      } else if (n.type === 'ExportDefaultDeclaration') {
        const d = n.declaration
        if (d.type === 'TSInterfaceDeclaration') continue
        if (d.type === 'ClassDeclaration' && d.id) {
          declare(d)
          const binding = unit.names.get(d.id.name)
          if (!binding) fail(d, 'missing class binding')
          exports.set('default', binding)
        } else if (d.type === 'FunctionDeclaration') {
          const b = register(d)
          if (d.id) bind(d.id.name, b, d)
          exports.set('default', b)
        } else {
          const b = bind('#default', { kind: 'value', id: globals++, mutable: false }, n)
          exports.set('default', b)
          unit.body.push(n)
        }
      } else declare(n)
    }
    // Exporting a function by identifier is a direct alias in this subset.
    for (const n of unit.body)
      if (n.type === 'ExportDefaultDeclaration' && n.declaration.type === 'Identifier') {
        const fn = unit.names.get(n.declaration.name)
        if (fn?.kind === 'fn') exports.set('default', fn)
      }
    for (const e of localExports) {
      const b = unit.names.get(e.local)
      if (!b) fail(e.site, `unknown export ${e.local}`)
      exports.set(e.external, b)
    }
    const explicit = new Set(exports.keys())
    for (const star of stars)
      for (const [name, b] of star) {
        if (name === 'default' || explicit.has(name)) continue
        exports.set(name, exports.has(name) && exports.get(name) !== b ? null : b)
      }
    path.pop()
    visited.set(file, exports)
    units.push(unit)
    return exports
  }
  const root = source === undefined ? realpathSync.native(entry) : resolve(entry)
  visit(root, source ?? readFileSync(root, 'utf8'))
  return { units, globals, functions }
}
