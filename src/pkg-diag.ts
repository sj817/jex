import { existsSync, readFileSync, statSync } from 'node:fs'
import { basename, dirname, join, relative, resolve, sep } from 'node:path'

export type PackageInfo = {
  readonly name: string
  readonly version: string
  readonly root: string
}

const pkgCache = new Map<string, PackageInfo | null>()

function isRecord(v: unknown): v is Record<string, unknown> {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function readPackageInfo(pkgJsonPath: string): PackageInfo | null {
  try {
    if (!existsSync(pkgJsonPath) || !statSync(pkgJsonPath).isFile()) return null
    const parsed: unknown = JSON.parse(readFileSync(pkgJsonPath, 'utf8'))
    if (!isRecord(parsed) || typeof parsed.name !== 'string' || !parsed.name) return null
    const version = typeof parsed.version === 'string' && parsed.version ? parsed.version : '0.0.0'
    return { name: parsed.name, version, root: dirname(pkgJsonPath) }
  } catch {
    return null
  }
}

export function findNodeModulesPackage(filePath: string): PackageInfo | null {
  const abs = resolve(filePath)
  const parts = abs.split(sep)
  const nmIdx = parts.lastIndexOf('node_modules')
  if (nmIdx < 0 || nmIdx + 1 >= parts.length) return null
  const first = parts[nmIdx + 1]
  const pkgEnd = first.startsWith('@') ? nmIdx + 3 : nmIdx + 2
  if (pkgEnd > parts.length) return null
  const pkgRoot = parts.slice(0, pkgEnd).join(sep)
  const cached = pkgCache.get(pkgRoot)
  if (cached !== undefined) return cached
  const info = readPackageInfo(join(pkgRoot, 'package.json'))
  pkgCache.set(pkgRoot, info)
  return info
}

export function formatChainStep(filePath: string, entryDir: string): string {
  const pkg = findNodeModulesPackage(filePath)
  if (pkg) {
    const sub = relative(pkg.root, resolve(filePath)).replaceAll('\\', '/')
    return sub ? `${pkg.name}@${pkg.version}/${sub}` : `${pkg.name}@${pkg.version}`
  }
  const rel = relative(entryDir, resolve(filePath)).replaceAll('\\', '/')
  return rel && !rel.startsWith('..') ? rel : basename(filePath)
}

export function formatModuleError(
  file: string,
  line: number,
  col: number,
  msg: string,
  importChain: readonly string[],
  compatNote?: string,
): string {
  const head = `${file}:${line}:${col}  ${msg}`
  const pkg = findNodeModulesPackage(file)
  if (!pkg) return head
  const entryDir = importChain.length ? dirname(importChain[0]) : dirname(file)
  const steps = (importChain.length ? importChain : [file]).map((p) => formatChainStep(p, entryDir))
  const lines = [
    head,
    `  package: ${pkg.name}@${pkg.version}`,
    `  chain: ${steps.join(' -> ')}`,
    `  hint: add an override for "${pkg.name}" in jex.compat.json to supply a compatible shim`,
  ]
  if (compatNote) lines.push(`  compat: ${compatNote}`)
  return lines.join('\n')
}
