import { existsSync, readFileSync, statSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

export type CompatOverrideRule = {
  readonly target: string
  readonly exact?: boolean
  readonly versions?: string
  readonly platforms?: readonly string[]
  readonly notes?: string
  readonly builtin?: boolean
}

export type CompatConfig = {
  readonly overrides?: Readonly<Record<string, string | CompatOverrideRule>>
}

export type CompatOverrideMap = {
  readonly rootDir: string
  readonly packages: ReadonlyMap<string, CompatOverrideRule>
}

export type CompatResolution = {
  readonly target: string | null
  readonly builtin?: boolean
  readonly skippedReason?: string
}

const isObj = (v: unknown): v is Record<string, unknown> =>
  v !== null && typeof v === 'object' && !Array.isArray(v)

type Semver = readonly [number, number, number]

function parseSemver(raw: string): Semver | null {
  const m = /^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:[-+].*)?$/.exec(raw.trim())
  if (!m) return null
  return [Number(m[1]), Number(m[2] ?? '0'), Number(m[3] ?? '0')]
}

function cmpSemver(a: Semver, b: Semver): number {
  if (a[0] !== b[0]) return a[0] - b[0]
  if (a[1] !== b[1]) return a[1] - b[1]
  return a[2] - b[2]
}

function matchAtom(ver: Semver, atom: string): boolean {
  const s = atom.trim()
  if (!s || s === '*' || s === 'x' || s === 'X') return true
  if (s.startsWith('^')) {
    const base = parseSemver(s.slice(1))
    if (!base) return false
    const upper: Semver =
      base[0] > 0 ? [base[0] + 1, 0, 0] : base[1] > 0 ? [0, base[1] + 1, 0] : [0, 0, base[2] + 1]
    return cmpSemver(ver, base) >= 0 && cmpSemver(ver, upper) < 0
  }
  if (s.startsWith('~')) {
    const base = parseSemver(s.slice(1))
    if (!base) return false
    const upper: Semver = [base[0], base[1] + 1, 0]
    return cmpSemver(ver, base) >= 0 && cmpSemver(ver, upper) < 0
  }
  for (const [op, fn] of [
    ['>=', (c: number) => c >= 0],
    ['<=', (c: number) => c <= 0],
    ['>', (c: number) => c > 0],
    ['<', (c: number) => c < 0],
    ['=', (c: number) => c === 0],
  ] as const) {
    if (s.startsWith(op)) {
      const target = parseSemver(s.slice(op.length))
      return target ? fn(cmpSemver(ver, target)) : false
    }
  }
  const exact = parseSemver(s)
  return exact ? cmpSemver(ver, exact) === 0 : false
}

export function satisfiesVersionRange(version: string, range: string): boolean {
  const parsed = parseSemver(version)
  if (!parsed) return false
  const branches = range.split('||').map((b) => b.trim())
  return branches.some((branch) => {
    const atoms = branch.split(/\s+/).filter(Boolean)
    return atoms.length > 0 && atoms.every((a) => matchAtom(parsed, a))
  })
}

export function findUpwardFile(startDir: string, fileName: string): string | null {
  for (let dir = resolve(startDir); ; dir = dirname(dir)) {
    const p = join(dir, fileName)
    try {
      if (existsSync(p) && statSync(p).isFile()) return p
    } catch {
      /* ignore */
    }
    if (dirname(dir) === dir) return null
  }
}

function resolveTarget(rootDir: string, target: string): string {
  const rel = /^\.\.?(?:$|[/\\])/.test(target)
  return rel || isAbsolute(target) ? resolve(rootDir, target) : target
}

function parseRule(
  rootDir: string,
  spec: string,
  raw: unknown,
  builtin: boolean,
  bad: (m: string) => never,
): CompatOverrideRule {
  const tag = builtin ? { builtin: true as const } : {}
  if (typeof raw === 'string') {
    if (!raw) bad(`override for "${spec}" must be a non-empty string`)
    return { target: resolveTarget(rootDir, raw), ...tag }
  }
  if (!isObj(raw)) bad(`override for "${spec}" must be a non-empty string or object`)
  if (typeof raw.target !== 'string' || !raw.target)
    bad(`override for "${spec}" requires a non-empty "target" string`)
  let exact: boolean | undefined
  if (raw.exact !== undefined) {
    if (typeof raw.exact !== 'boolean') bad(`override for "${spec}" "exact" must be a boolean`)
    exact = raw.exact
  }
  let versions: string | undefined
  if (raw.versions !== undefined) {
    if (typeof raw.versions !== 'string' || !raw.versions.trim())
      bad(`override for "${spec}" "versions" must be a non-empty string`)
    versions = raw.versions.trim()
  }
  let platforms: string[] | undefined
  if (raw.platforms !== undefined) {
    if (
      !Array.isArray(raw.platforms) ||
      !raw.platforms.every((p) => typeof p === 'string' && p.length > 0)
    )
      bad(`override for "${spec}" "platforms" must be an array of non-empty strings`)
    platforms = [...raw.platforms]
  }
  let notes: string | undefined
  if (raw.notes !== undefined) {
    if (typeof raw.notes !== 'string') bad(`override for "${spec}" "notes" must be a string`)
    notes = raw.notes
  }
  return { target: resolveTarget(rootDir, raw.target), exact, versions, platforms, notes, ...tag }
}

function loadCompatFile(cfgPath: string, builtin: boolean): CompatOverrideMap {
  function bad(m: string): never {
    throw new Error(`invalid jex.compat.json at ${cfgPath}: ${m}`)
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(readFileSync(cfgPath, 'utf8'))
  } catch (err) {
    throw bad(err instanceof Error ? err.message : String(err))
  }
  if (!isObj(parsed)) throw bad('expected a JSON object')
  const rootDir = dirname(cfgPath)
  const packages = new Map<string, CompatOverrideRule>()
  if (parsed.overrides === undefined) return { rootDir, packages }
  if (!isObj(parsed.overrides)) throw bad('"overrides" must be an object')
  for (const [spec, raw] of Object.entries(parsed.overrides)) {
    if (!spec) throw bad('override key must be a non-empty string')
    packages.set(spec, parseRule(rootDir, spec, raw, builtin, bad))
  }
  return { rootDir, packages }
}

export function getBuiltinCompatDir(): string {
  return resolve(dirname(fileURLToPath(import.meta.url)), '..', 'compat')
}

export function loadBuiltinCompatOverrides(): CompatOverrideMap | null {
  const cfgPath = join(getBuiltinCompatDir(), 'jex.compat.json')
  try {
    if (!existsSync(cfgPath) || !statSync(cfgPath).isFile()) return null
  } catch {
    return null
  }
  return loadCompatFile(cfgPath, true)
}

export function loadCompatOverrides(startDir: string): CompatOverrideMap | null {
  const cfgPath = findUpwardFile(startDir, 'jex.compat.json')
  return cfgPath ? loadCompatFile(cfgPath, false) : null
}

export function loadLayeredCompatOverrides(
  startDir: string,
  useBuiltin: boolean,
): CompatOverrideMap | null {
  const userCfg = loadCompatOverrides(startDir)
  const builtinCfg = useBuiltin ? loadBuiltinCompatOverrides() : null
  if (!userCfg) return builtinCfg
  if (!builtinCfg) return userCfg
  const packages = new Map<string, CompatOverrideRule>(builtinCfg.packages)
  for (const [spec, rule] of userCfg.packages) {
    packages.set(spec, rule)
  }
  return { rootDir: userCfg.rootDir, packages }
}

function lookupRule(cfg: CompatOverrideMap, spec: string): CompatOverrideRule | undefined {
  const direct = cfg.packages.get(spec)
  if (direct !== undefined) return direct
  for (let cut = spec.lastIndexOf('/'); cut > 0; cut = spec.lastIndexOf('/', cut - 1)) {
    const prefix = spec.slice(0, cut)
    if (prefix.startsWith('@') && !prefix.includes('/')) break
    const hit = cfg.packages.get(prefix)
    if (hit !== undefined && !hit.exact) return hit
  }
  return undefined
}

export function resolveCompatRule(
  cfg: CompatOverrideMap | null,
  spec: string,
  installedVersion?: string | null,
  platform: string = process.platform,
): CompatResolution {
  if (!cfg) return { target: null }
  const rule = lookupRule(cfg, spec)
  if (!rule) return { target: null }
  if (rule.platforms && !rule.platforms.includes(platform)) {
    return {
      target: null,
      skippedReason: `override for "${spec}" targets platforms [${rule.platforms.join(', ')}] (current: ${platform})`,
    }
  }
  if (
    rule.versions &&
    installedVersion &&
    !satisfiesVersionRange(installedVersion, rule.versions)
  ) {
    return {
      target: null,
      skippedReason: `override for "${spec}" targets versions "${rule.versions}" (installed: ${installedVersion})`,
    }
  }
  return { target: rule.target, builtin: rule.builtin }
}

export function resolveCompatOverride(
  cfg: CompatOverrideMap | null,
  spec: string,
  installedVersion?: string | null,
): string | null {
  return resolveCompatRule(cfg, spec, installedVersion).target
}
