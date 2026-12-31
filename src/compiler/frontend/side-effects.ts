import { existsSync, readFileSync, statSync } from 'node:fs'
import { basename, dirname, join, relative, resolve } from 'node:path'
import type {
  ExportAllDeclaration,
  ImportDeclaration,
  ModuleExportName,
  Node,
  StringLiteral,
} from 'oxc-parser'
import type { Exports, ModuleRecord, Stmt } from './modules.ts'

type Site = { start?: number; type?: string }

type SideEffectsPolicy =
  | { readonly kind: 'all' }
  | { readonly kind: 'none' }
  | { readonly kind: 'patterns'; readonly patterns: readonly RegExp[] }

type CachedPkg = {
  readonly root: string
  readonly policy: SideEffectsPolicy
}

export type DeferredNamed = {
  readonly site: StringLiteral
  readonly specSite: Site
  readonly imported: string
  readonly exported: string
  loaded: boolean
}

export type DeferredStar = {
  readonly site: StringLiteral
  readonly node: ExportAllDeclaration
  readonly exportedNs?: string
  allLoaded: boolean
  readonly requested: Set<string>
  dep?: Exports
}

export type BarrelInfo = {
  readonly named: DeferredNamed[]
  readonly stars: DeferredStar[]
  readonly explicitNames: ReadonlySet<string>
  fullyLoaded: boolean
}

export type BarrelNamedBatch = {
  readonly site: StringLiteral
  readonly requested: Set<string>
  readonly entries: DeferredNamed[]
}

export type BarrelStarBatch = {
  readonly star: DeferredStar
  readonly requested: Set<string> | null
}

const pkgPolicyCache = new Map<string, CachedPkg | null>()

function exportKey(name: ModuleExportName): string {
  return name.type === 'Literal' ? name.value : name.name
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function globToRegExp(raw: string): RegExp {
  const normalized = raw.replaceAll('\\', '/').replace(/^\.\//, '')
  const caseFlag = process.platform === 'win32' ? 'i' : ''
  let re = '^'

  for (let i = 0; i < normalized.length; i++) {
    const ch = normalized[i]
    if (ch === '*') {
      if (normalized[i + 1] === '*') {
        if (normalized[i + 2] === '/') {
          re += '(?:.*/)?'
          i += 2
        } else {
          re += '.*'
          i += 1
        }
      } else {
        re += '[^/]*'
      }
    } else if (ch === '?') {
      re += '[^/]'
    } else if (ch === '{') {
      const end = normalized.indexOf('}', i + 1)
      if (end > i) {
        const parts = normalized
          .slice(i + 1, end)
          .split(',')
          .map((p) => p.replace(/[.+^$()|[\]\\]/g, '\\$&'))
        re += `(?:${parts.join('|')})`
        i = end
      } else {
        re += '\\{'
      }
    } else if (ch === '[') {
      const end = normalized.indexOf(']', i + 1)
      if (end > i) {
        re += normalized.slice(i, end + 1)
        i = end
      } else {
        re += '\\['
      }
    } else if ('.+^$()|\\'.includes(ch)) {
      re += `\\${ch}`
    } else {
      re += ch
    }
  }

  re += '$'

  return new RegExp(re, caseFlag)
}

function parseSideEffectsField(value: unknown): SideEffectsPolicy {
  if (value === false) {
    return { kind: 'none' }
  }
  if (Array.isArray(value)) {
    const patterns: RegExp[] = []
    for (const item of value) {
      if (typeof item === 'string' && item.length > 0) {
        patterns.push(globToRegExp(item))
      }
    }
    return patterns.length === 0 ? { kind: 'none' } : { kind: 'patterns', patterns }
  }
  return { kind: 'all' }
}

function readPkgPolicy(dir: string): CachedPkg | null {
  const pkgJsonPath = join(dir, 'package.json')
  try {
    if (!existsSync(pkgJsonPath) || !statSync(pkgJsonPath).isFile()) {
      return null
    }
    const parsed: unknown = JSON.parse(readFileSync(pkgJsonPath, 'utf8'))
    if (!isRecord(parsed)) {
      return null
    }
    return { root: dir, policy: parseSideEffectsField(parsed.sideEffects) }
  } catch {
    return null
  }
}

function findCachedPkgPolicy(filePath: string): CachedPkg | null {
  const startDir = dirname(resolve(filePath))
  const visited: string[] = []
  let dir = startDir
  let found: CachedPkg | null = null

  while (true) {
    const cached = pkgPolicyCache.get(dir)
    if (cached !== undefined) {
      found = cached
      break
    }
    const pkg = readPkgPolicy(dir)
    if (pkg !== null) {
      pkgPolicyCache.set(dir, pkg)
      found = pkg
      break
    }
    visited.push(dir)
    if (basename(dir) === 'node_modules') {
      break
    }
    const parent = dirname(dir)
    if (parent === dir) {
      break
    }
    dir = parent
  }

  for (const d of visited) {
    pkgPolicyCache.set(d, found)
  }

  return found
}

export function isFileSideEffectFree(filePath: string): boolean {
  const pkg = findCachedPkgPolicy(filePath)
  if (!pkg) {
    return false
  }
  if (pkg.policy.kind === 'all') {
    return false
  }
  if (pkg.policy.kind === 'none') {
    return true
  }
  const rel = relative(pkg.root, resolve(filePath)).replaceAll('\\', '/')
  const base = basename(rel)
  for (const re of pkg.policy.patterns) {
    if (re.test(rel) || re.test(base)) {
      return false
    }
  }
  return true
}

export function getRequestedExports(n: ImportDeclaration): Set<string> | null {
  if (n.specifiers.length === 0) {
    return null
  }
  const needed = new Set<string>()
  for (const s of n.specifiers) {
    if (s.type === 'ImportNamespaceSpecifier') {
      return null
    }
    if (s.type === 'ImportDefaultSpecifier') {
      needed.add('default')
    } else if (s.type === 'ImportSpecifier' && s.importKind !== 'type') {
      needed.add(exportKey(s.imported))
    }
  }
  return needed
}

function isAmbientOrTypeStmt(n: Node): boolean {
  if (n.type === 'EmptyStatement') {
    return true
  }
  if (n.type === 'ExpressionStatement' && 'directive' in n && typeof n.directive === 'string') {
    return true
  }

  if (
    n.type === 'TSDeclareFunction' ||
    n.type === 'TSTypeAliasDeclaration' ||
    n.type === 'TSInterfaceDeclaration' ||
    n.type === 'TSCallSignatureDeclaration'
  ) {
    return true
  }

  if (n.type === 'ImportDeclaration' && n.importKind === 'type') {
    return true
  }

  if (n.type === 'ExportNamedDeclaration') {
    if (n.exportKind === 'type') {
      return true
    }
    if (!n.source && n.declaration) {
      const d = n.declaration
      if (
        d.type === 'TSDeclareFunction' ||
        d.type === 'TSTypeAliasDeclaration' ||
        d.type === 'TSInterfaceDeclaration'
      ) {
        return true
      }
      if (d.type === 'FunctionDeclaration' && (!d.body || d.declare === true)) {
        return true
      }
      if (
        (d.type === 'TSModuleDeclaration' ||
          d.type === 'VariableDeclaration' ||
          d.type === 'ClassDeclaration' ||
          d.type === 'TSEnumDeclaration') &&
        d.declare === true
      ) {
        return true
      }
    }
  }

  return n.type === 'ExportAllDeclaration' && n.exportKind === 'type'
}

export function inspectPureBarrel(body: readonly Stmt[]): BarrelInfo | null {
  const named: DeferredNamed[] = []
  const stars: DeferredStar[] = []
  const explicitNames = new Set<string>()

  for (const n of body) {
    if (isAmbientOrTypeStmt(n)) {
      continue
    }
    if (n.type === 'ExportAllDeclaration') {
      if (n.attributes.length > 0) {
        return null
      }
      const exportedNs = n.exported ? exportKey(n.exported) : undefined
      if (exportedNs !== undefined) {
        explicitNames.add(exportedNs)
      }
      stars.push({
        site: n.source,
        node: n,
        exportedNs,
        allLoaded: false,
        requested: new Set(),
      })
      continue
    }
    if (n.type === 'ExportNamedDeclaration' && n.source && n.exportKind !== 'type') {
      if (n.attributes.length > 0) {
        return null
      }
      for (const s of n.specifiers) {
        if (s.exportKind === 'type') {
          continue
        }
        const exported = exportKey(s.exported)
        explicitNames.add(exported)
        named.push({
          site: n.source,
          specSite: s,
          imported: exportKey(s.local),
          exported,
          loaded: false,
        })
      }
      continue
    }
    return null
  }

  if (named.length === 0 && stars.length === 0) {
    return null
  }

  return { named, stars, explicitNames, fullyLoaded: false }
}

export function selectBarrelBatches(
  info: BarrelInfo,
  needed: ReadonlySet<string> | null,
): { namedBatches: BarrelNamedBatch[]; starBatches: BarrelStarBatch[] } {
  const namedBySpec = new Map<string, BarrelNamedBatch>()
  const starBatches: BarrelStarBatch[] = []
  if (info.fullyLoaded) {
    return { namedBatches: [], starBatches }
  }

  for (const entry of info.named) {
    if (entry.loaded) {
      continue
    }
    if (needed !== null && !needed.has(entry.exported)) {
      continue
    }
    entry.loaded = true
    let batch = namedBySpec.get(entry.site.value)
    if (!batch) {
      batch = { site: entry.site, requested: new Set(), entries: [] }
      namedBySpec.set(entry.site.value, batch)
    }
    batch.requested.add(entry.imported)
    batch.entries.push(entry)
  }

  for (const star of info.stars) {
    if (star.allLoaded) {
      continue
    }
    if (star.exportedNs !== undefined) {
      if (needed === null || needed.has(star.exportedNs)) {
        star.allLoaded = true
        starBatches.push({ star, requested: null })
      }
      continue
    }
    if (needed === null) {
      star.allLoaded = true
      starBatches.push({ star, requested: null })
      continue
    }
    const delta = new Set<string>()
    for (const sym of needed) {
      if (sym === 'default' || info.explicitNames.has(sym) || star.requested.has(sym)) {
        continue
      }
      star.requested.add(sym)
      delta.add(sym)
    }
    if (delta.size > 0) {
      starBatches.push({ star, requested: delta })
    }
  }

  if (needed === null) {
    info.fullyLoaded = true
  }

  return { namedBatches: [...namedBySpec.values()], starBatches }
}

export function materializeBarrel(
  rec: ModuleRecord,
  needed: ReadonlySet<string> | null,
  pathStack: string[],
  resolveDep: (site: StringLiteral, req: ReadonlySet<string> | null) => Exports,
): void {
  const info = rec.barrel

  if (!info || info.fullyLoaded) {
    return
  }

  const { namedBatches, starBatches } = selectBarrelBatches(info, needed)

  if (namedBatches.length === 0 && starBatches.length === 0) {
    return
  }

  pathStack.push(rec.file)

  try {
    for (const batch of namedBatches) {
      const dep = resolveDep(batch.site, batch.requested)
      for (const e of batch.entries) {
        rec.reexports.push({
          site: e.specSite,
          target: dep,
          imported: e.imported,
          exported: e.exported,
        })
      }
    }
    for (const { star, requested } of starBatches) {
      const dep = star.dep ?? resolveDep(star.site, requested)
      if (!star.dep) {
        star.dep = dep
        if (star.exportedNs !== undefined) {
          rec.exports.set(star.exportedNs, { kind: 'namespace', exports: dep })
        } else {
          rec.stars.push(dep)
        }
      } else if (requested !== null) {
        resolveDep(star.site, requested)
      }
    }
  } finally {
    pathStack.pop()
  }
}
