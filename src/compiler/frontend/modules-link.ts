import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { type Node, type StringLiteral, visitorKeys } from 'oxc-parser'
import { ResolverFactory } from 'oxc-resolver'
import { devirtCjsConsumers } from './cjs-devirt.ts'
import {
  type CompatOverrideMap,
  type CompatOverrideRule,
  getBuiltinCompatDir,
  loadCompatOverrides,
  loadLayeredCompatOverrides,
} from './compat-config.ts'
import {
  type Binding,
  bindName,
  external,
  key,
  type LinkerState,
  type LinkOptions,
  loadModule,
  type ModuleRecord,
} from './modules.ts'

const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'

function staticImportSource(n: Node): string | null {
  if (n.type === 'Literal' && typeof n.value === 'string') {
    return n.value
  }
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1) {
    return n.quasis[0].value.cooked ?? null
  }
  return null
}

function isSupportedImportOptions(n: Node | null | undefined): boolean {
  if (!n) {
    return true
  }
  if (n.type !== 'ObjectExpression') {
    return false
  }
  if (n.properties.length === 0) {
    return true
  }
  if (n.properties.length !== 1) {
    return false
  }

  const p = n.properties[0]

  if (p.type !== 'Property' || p.computed || p.kind !== 'init') {
    return false
  }

  let k: unknown = null
  if (p.key.type === 'Identifier') {
    k = p.key.name
  } else if (p.key.type === 'Literal') {
    k = p.key.value
  }

  if (k !== 'with' && k !== 'assert') {
    return false
  }

  if (p.value.type !== 'ObjectExpression' || p.value.properties.length !== 1) {
    return false
  }

  const inner = p.value.properties[0]

  if (inner.type !== 'Property' || inner.computed || inner.kind !== 'init') {
    return false
  }

  let ik: unknown = null
  if (inner.key.type === 'Identifier') {
    ik = inner.key.name
  } else if (inner.key.type === 'Literal') {
    ik = inner.key.value
  }

  return ik === 'type' && inner.value.type === 'Literal' && inner.value.value === 'json'
}

export function scanDynamicImports(
  body: readonly Node[],
  onImport: (spec: string, site: StringLiteral) => void,
): void {
  const visit = (n: Node): void => {
    if (
      n.type.startsWith('TS') ||
      n.type === 'ImportDeclaration' ||
      n.type === 'ExportAllDeclaration'
    ) {
      return
    }

    if (n.type === 'ImportExpression') {
      const spec = staticImportSource(n.source)
      if (spec !== null && isSupportedImportOptions(n.options)) {
        const site = {
          type: 'Literal',
          value: spec,
          raw: JSON.stringify(spec),
          start: n.source.start,
          end: n.source.end,
        } as StringLiteral
        onImport(spec, site)
      }
      if (n.source) {
        visit(n.source)
      }
      if (n.options) {
        visit(n.options)
      }
      return
    }

    const rec = n as unknown as Record<string, unknown>

    for (const k of visitorKeys[n.type] ?? []) {
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x)
        }
      }
    }
  }
  for (const stmt of body) {
    visit(stmt)
  }
}

export function propagateStars(
  order: ModuleRecord[],
  explicitKeys: Map<ModuleRecord, Set<string>>,
): boolean {
  let changed = false

  for (const rec of order) {
    const explicit = explicitKeys.get(rec) ?? new Set<string>()
    for (const star of rec.stars) {
      for (const [name, b] of star) {
        if (name === 'default' || explicit.has(name)) {
          continue
        }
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

export function linkGraph(order: ModuleRecord[]): void {
  const explicitKeys = new Map<ModuleRecord, Set<string>>()
  const boundSpecs = new Set<object>()

  for (const rec of order) {
    const keys = new Set(rec.exports.keys())
    for (const e of rec.localExports) {
      keys.add(e.external)
    }
    for (const r of rec.reexports) {
      keys.add(r.exported)
    }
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
        if (rec.exports.has(e.external)) {
          continue
        }
        const b = rec.unit.names.get(e.local)
        if (b) {
          rec.exports.set(e.external, b)
          changed = true
        }
      }
      for (const r of rec.reexports) {
        if (rec.exports.has(r.exported)) {
          continue
        }
        const found = r.target.get(r.imported)
        if (found) {
          rec.exports.set(r.exported, found)
          changed = true
        }
      }
    }
    if (propagateStars(order, explicitKeys)) {
      changed = true
    }
    for (const rec of order) {
      for (const { node, dep } of rec.imports) {
        for (const s of node.specifiers) {
          if (boundSpecs.has(s) || (s.type === 'ImportSpecifier' && s.importKind === 'type')) {
            continue
          }
          let b: Binding | null | undefined
          if (s.type === 'ImportNamespaceSpecifier') {
            b = { kind: 'namespace', exports: dep }
          } else if (
            s.type === 'ImportDefaultSpecifier' &&
            !dep.has('default') &&
            (s.local.name.startsWith('__jex_req') ||
              s.local.name.startsWith('__jex_cr_') ||
              rec.unit.cjsExports !== undefined)
          ) {
            b = { kind: 'namespace', exports: dep }
          } else {
            b = dep.get(s.type === 'ImportSpecifier' ? key(s.imported) : 'default')
          }
          if (b) {
            bindName(rec.unit, s.local.name, b, s, false)
            boundSpecs.add(s)
            changed = true
          }
        }
      }
    }
  }

  for (const rec of order) {
    for (const { node, dep } of rec.imports) {
      for (const s of node.specifiers) {
        if (boundSpecs.has(s) || (s.type === 'ImportSpecifier' && s.importKind === 'type')) {
          continue
        }
        external(rec.unit, dep, s.type === 'ImportSpecifier' ? key(s.imported) : 'default', s)
      }
    }
    for (const e of rec.localExports) {
      if (!rec.exports.has(e.external)) {
        rec.unit.fail(e.site, `unknown export ${e.local}`)
      }
    }
    for (const r of rec.reexports) {
      if (!rec.exports.has(r.exported)) {
        external(rec.unit, r.target, r.imported, r.site)
      }
    }
  }

  devirtCjsConsumers(order)
}

function resolveBuiltinCompatDir(): string {
  const fromCfg = getBuiltinCompatDir()
  if (existsSync(join(fromCfg, 'jex.compat.json'))) {
    return fromCfg
  }
  const repoCompat = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'compat')
  return existsSync(join(repoCompat, 'jex.compat.json')) ? repoCompat : fromCfg
}

function loadCompatWithBuiltinFallback(
  startDir: string,
  builtinDir: string,
  useBuiltin: boolean,
): CompatOverrideMap | null {
  if (!useBuiltin || builtinDir === getBuiltinCompatDir()) {
    return loadLayeredCompatOverrides(startDir, useBuiltin)
  }

  const rawBuiltin = loadCompatOverrides(builtinDir)
  const userCfg = loadCompatOverrides(startDir)
  if (!rawBuiltin) {
    return userCfg
  }

  const packages = new Map<string, readonly CompatOverrideRule[]>()

  for (const [spec, rules] of rawBuiltin.packages) {
    packages.set(
      spec,
      rules.map((r) => ({ ...r, builtin: true as const })),
    )
  }

  if (!userCfg) {
    return { rootDir: rawBuiltin.rootDir, packages }
  }

  for (const [spec, rules] of userCfg.packages) {
    packages.set(spec, rules)
  }

  return { rootDir: userCfg.rootDir, packages }
}

export function link(entry: string, source?: string, { builtinCompat = true }: LinkOptions = {}) {
  const root = source === undefined ? realpathSync.native(entry) : resolve(entry)
  const rawCompatDir = resolveBuiltinCompatDir()
  const builtinCompatDir = existsSync(rawCompatDir)
    ? realpathSync.native(rawCompatDir)
    : rawCompatDir
  const state: LinkerState = {
    resolver: new ResolverFactory({
      tsconfig: 'auto',
      extensions: ['.ts', '.tsx', '.mts', '.cts', '.js', '.mjs', '.cjs', '.json'],
      extensionAlias: { '.js': ['.js', '.ts'], '.mjs': ['.mjs', '.mts'], '.cjs': ['.cjs', '.cts'] },
      conditionNames: ['node', 'import', 'default'],
      mainFields: ['module', 'main'],
    }),
    cjsResolver: new ResolverFactory({
      tsconfig: 'auto',
      extensions: ['.ts', '.tsx', '.mts', '.cts', '.js', '.mjs', '.cjs', '.json'],
      extensionAlias: { '.js': ['.js', '.ts'], '.mjs': ['.mjs', '.mts'], '.cjs': ['.cjs', '.cts'] },
      conditionNames: ['node', 'require', 'default'],
      mainFields: ['main', 'module'],
    }),
    compat: loadCompatWithBuiltinFallback(dirname(root), rawCompatDir, builtinCompat),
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
