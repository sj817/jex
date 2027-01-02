import { existsSync, readFileSync, statSync } from 'node:fs'
import { resolve } from 'node:path'

const pkgJsonCache = new Map<string, Record<string, unknown> | null>()

function isPlainRecord(v: unknown): v is Record<string, unknown> {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

export function readPackageJson(pkgJsonPath: string): Record<string, unknown> | null {
  const abs = resolve(pkgJsonPath)
  const key = process.platform === 'win32' ? abs.toLowerCase() : abs
  const cached = pkgJsonCache.get(key)
  if (cached !== undefined) {
    return cached
  }
  let parsed: Record<string, unknown> | null = null
  try {
    if (existsSync(abs) && statSync(abs).isFile()) {
      const raw: unknown = JSON.parse(readFileSync(abs, 'utf8'))
      if (isPlainRecord(raw)) {
        parsed = raw
      }
    }
  } catch {
    parsed = null
  }
  pkgJsonCache.set(key, parsed)
  return parsed
}
