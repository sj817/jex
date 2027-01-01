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
  readonly overrides?: Readonly<
    Record<string, string | CompatOverrideRule | readonly (string | CompatOverrideRule)[]>
  >
}

export type CompatOverrideMap = {
  readonly rootDir: string
  readonly packages: ReadonlyMap<string, readonly CompatOverrideRule[]>
}

export type CompatResolution = {
  readonly target: string | null
  readonly builtin?: boolean
  readonly skippedReason?: string
}

const isObj = (v: unknown): v is Record<string, unknown> =>
  v !== null && typeof v === 'object' && !Array.isArray(v)

type Semver = readonly [number, number, number]

type LooseSemver = { readonly ver: Semver; readonly parts: 1 | 2 | 3 }

function parseSemver(raw: string): Semver | null {
  const m = /^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:[-+].*)?$/i.exec(raw.trim())
  if (!m) {
    return null
  }
  return [Number(m[1]), Number(m[2] ?? '0'), Number(m[3] ?? '0')]
}

function isWildcard(raw: string): boolean {
  const s = raw.trim()
  return !s || /^(?:\*|x|X)(?:\.(?:\*|x|X)){0,2}$/.test(s)
}

function parseLooseSemver(raw: string): LooseSemver | null {
  const s = raw.trim()
  const m1 = /^v?(\d+)(?:\.[xX*](?:\.[xX*])?)?$/i.exec(s)
  if (m1) {
    return { ver: [Number(m1[1]), 0, 0], parts: 1 }
  }
  const m2 = /^v?(\d+)\.(\d+)(?:\.[xX*])?$/i.exec(s)
  if (m2) {
    return { ver: [Number(m2[1]), Number(m2[2]), 0], parts: 2 }
  }
  const m3 = /^v?(\d+)\.(\d+)\.(\d+)(?:[-+].*)?$/i.exec(s)
  if (m3) {
    return { ver: [Number(m3[1]), Number(m3[2]), Number(m3[3])], parts: 3 }
  }
  return null
}

function cmpSemver(a: Semver, b: Semver): number {
  if (a[0] !== b[0]) {
    return a[0] - b[0]
  }
  if (a[1] !== b[1]) {
    return a[1] - b[1]
  }
  return a[2] - b[2]
}

function upperExclusive(b: LooseSemver): Semver {
  return b.parts === 1 ? [b.ver[0] + 1, 0, 0] : [b.ver[0], b.ver[1] + 1, 0]
}

function matchBare(ver: Semver, raw: string): boolean {
  if (isWildcard(raw)) {
    return true
  }
  const b = parseLooseSemver(raw)
  if (!b) {
    return false
  }
  if (b.parts === 3) {
    return cmpSemver(ver, b.ver) === 0
  }
  return cmpSemver(ver, b.ver) >= 0 && cmpSemver(ver, upperExclusive(b)) < 0
}

function matchHyphen(ver: Semver, loRaw: string, hiRaw: string): boolean {
  if (!isWildcard(loRaw)) {
    const lo = parseLooseSemver(loRaw)
    if (!lo || cmpSemver(ver, lo.ver) < 0) {
      return false
    }
  }
  if (isWildcard(hiRaw)) {
    return true
  }
  const hi = parseLooseSemver(hiRaw)
  if (!hi) {
    return false
  }
  return hi.parts === 3 ? cmpSemver(ver, hi.ver) <= 0 : cmpSemver(ver, upperExclusive(hi)) < 0
}

function matchAtom(ver: Semver, atom: string): boolean {
  const s = atom.trim()
  if (isWildcard(s)) {
    return true
  }

  if (s.startsWith('^')) {
    const b = parseLooseSemver(s.slice(1))
    if (!b) {
      return false
    }
    const base = b.ver
    let upper: Semver = [0, 0, base[2] + 1]
    if (base[0] > 0 || b.parts === 1) {
      upper = [base[0] + 1, 0, 0]
    } else if (base[1] > 0 || b.parts === 2) {
      upper = [0, base[1] + 1, 0]
    }
    return cmpSemver(ver, base) >= 0 && cmpSemver(ver, upper) < 0
  }

  if (s.startsWith('~')) {
    const b = parseLooseSemver(s.slice(1))
    if (!b) {
      return false
    }
    const upper: Semver = b.parts === 1 ? [b.ver[0] + 1, 0, 0] : [b.ver[0], b.ver[1] + 1, 0]
    return cmpSemver(ver, b.ver) >= 0 && cmpSemver(ver, upper) < 0
  }

  if (s.startsWith('>=')) {
    const b = parseLooseSemver(s.slice(2))
    return b ? cmpSemver(ver, b.ver) >= 0 : false
  }

  if (s.startsWith('<=')) {
    return matchHyphen(ver, '*', s.slice(2))
  }

  if (s.startsWith('>')) {
    const b = parseLooseSemver(s.slice(1))
    if (!b) {
      return false
    }
    return b.parts === 3 ? cmpSemver(ver, b.ver) > 0 : cmpSemver(ver, upperExclusive(b)) >= 0
  }

  if (s.startsWith('<')) {
    const b = parseLooseSemver(s.slice(1))
    return b ? cmpSemver(ver, b.ver) < 0 : false
  }

  if (s.startsWith('=')) {
    return matchBare(ver, s.slice(1))
  }

  return matchBare(ver, s)
}

function matchBranch(ver: Semver, branch: string): boolean {
  const tokens = branch.split(/\s+/).filter(Boolean)
  if (tokens.length === 0) {
    return false
  }

  for (let i = 0; i < tokens.length; i++) {
    if (tokens[i + 1] === '-') {
      if (i + 2 >= tokens.length || !matchHyphen(ver, tokens[i], tokens[i + 2])) {
        return false
      }
      i += 2
      continue
    }
    let atom = tokens[i]
    if (/^(?:>=|<=|>|<|=|\^|~)$/.test(atom) && i + 1 < tokens.length) {
      atom += tokens[++i]
    }
    if (!matchAtom(ver, atom)) {
      return false
    }
  }

  return true
}

export function satisfiesVersionRange(version: string, range: string): boolean {
  const parsed = parseSemver(version)
  if (!parsed) {
    return false
  }
  return range.split('||').some((branch) => matchBranch(parsed, branch.trim()))
}

export function findUpwardFile(startDir: string, fileName: string): string | null {
  for (let dir = resolve(startDir); ; dir = dirname(dir)) {
    const p = join(dir, fileName)
    try {
      if (existsSync(p) && statSync(p).isFile()) {
        return p
      }
    } catch {
      /* ignore */
    }
    if (dirname(dir) === dir) {
      return null
    }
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
    if (!raw) {
      bad(`override for "${spec}" must be a non-empty string`)
    }
    return { target: resolveTarget(rootDir, raw), ...tag }
  }

  if (!isObj(raw)) {
    bad(`override for "${spec}" must be a non-empty string, object, or array`)
  }

  if (typeof raw.target !== 'string' || !raw.target) {
    bad(`override for "${spec}" requires a non-empty "target" string`)
  }

  let exact: boolean | undefined

  if (raw.exact !== undefined) {
    if (typeof raw.exact !== 'boolean') {
      bad(`override for "${spec}" "exact" must be a boolean`)
    }
    exact = raw.exact
  }

  let versions: string | undefined

  if (raw.versions !== undefined) {
    if (typeof raw.versions !== 'string' || !raw.versions.trim()) {
      bad(`override for "${spec}" "versions" must be a non-empty string`)
    }
    versions = raw.versions.trim()
  }

  let platforms: string[] | undefined

  if (raw.platforms !== undefined) {
    if (
      !Array.isArray(raw.platforms) ||
      !raw.platforms.every((p) => typeof p === 'string' && p.length > 0)
    ) {
      bad(`override for "${spec}" "platforms" must be an array of non-empty strings`)
    }
    platforms = [...raw.platforms]
  }

  let notes: string | undefined

  if (raw.notes !== undefined) {
    if (typeof raw.notes !== 'string') {
      bad(`override for "${spec}" "notes" must be a string`)
    }
    notes = raw.notes
  }

  return { target: resolveTarget(rootDir, raw.target), exact, versions, platforms, notes, ...tag }
}

function parseRuleList(
  rootDir: string,
  spec: string,
  raw: unknown,
  builtin: boolean,
  bad: (m: string) => never,
): readonly CompatOverrideRule[] {
  if (Array.isArray(raw)) {
    if (raw.length === 0) {
      bad(`override array for "${spec}" must not be empty`)
    }
    return raw.map((item) => parseRule(rootDir, spec, item, builtin, bad))
  }
  return [parseRule(rootDir, spec, raw, builtin, bad)]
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

  if (!isObj(parsed)) {
    throw bad('expected a JSON object')
  }

  const rootDir = dirname(cfgPath)
  const packages = new Map<string, readonly CompatOverrideRule[]>()
  if (parsed.overrides === undefined) {
    return { rootDir, packages }
  }
  if (!isObj(parsed.overrides)) {
    throw bad('"overrides" must be an object')
  }

  for (const [spec, raw] of Object.entries(parsed.overrides)) {
    if (!spec) {
      throw bad('override key must be a non-empty string')
    }
    packages.set(spec, parseRuleList(rootDir, spec, raw, builtin, bad))
  }

  return { rootDir, packages }
}

export function getBuiltinCompatDir(): string {
  const here = dirname(fileURLToPath(import.meta.url))
  const primary = resolve(here, '..', '..', '..', 'compat')
  if (existsSync(primary)) {
    return primary
  }
  return resolve(here, '..', 'compat')
}

export function loadBuiltinCompatOverrides(): CompatOverrideMap | null {
  const cfgPath = join(getBuiltinCompatDir(), 'jex.compat.json')
  try {
    if (!existsSync(cfgPath) || !statSync(cfgPath).isFile()) {
      return null
    }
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
  if (!userCfg) {
    return builtinCfg
  }
  if (!builtinCfg) {
    return userCfg
  }
  const packages = new Map<string, readonly CompatOverrideRule[]>(builtinCfg.packages)
  for (const [spec, rules] of userCfg.packages) {
    packages.set(spec, rules)
  }
  return { rootDir: userCfg.rootDir, packages }
}

function lookupRule(
  cfg: CompatOverrideMap,
  spec: string,
): readonly CompatOverrideRule[] | undefined {
  const direct = cfg.packages.get(spec)
  if (direct !== undefined) {
    return direct
  }
  for (let cut = spec.lastIndexOf('/'); cut > 0; cut = spec.lastIndexOf('/', cut - 1)) {
    const prefix = spec.slice(0, cut)
    if (prefix.startsWith('@') && !prefix.includes('/')) {
      break
    }
    const hit = cfg.packages.get(prefix)
    if (hit !== undefined) {
      const subRules = hit.filter((r) => !r.exact)
      if (subRules.length > 0) {
        return subRules
      }
    }
  }
  return undefined
}

export function resolveCompatRule(
  cfg: CompatOverrideMap | null,
  spec: string,
  installedVersion?: string | null,
  platform: string = process.platform,
): CompatResolution {
  if (!cfg) {
    return { target: null }
  }

  const rules = lookupRule(cfg, spec)

  if (!rules || rules.length === 0) {
    return { target: null }
  }

  const reasons: string[] = []

  for (const rule of rules) {
    if (rule.platforms && !rule.platforms.includes(platform)) {
      reasons.push(
        `override for "${spec}" targets platforms [${rule.platforms.join(', ')}] (current: ${platform})`,
      )
      continue
    }
    if (
      rule.versions &&
      installedVersion &&
      !satisfiesVersionRange(installedVersion, rule.versions)
    ) {
      reasons.push(
        `override for "${spec}" targets versions "${rule.versions}" (installed: ${installedVersion})`,
      )
      continue
    }
    return { target: rule.target, builtin: rule.builtin }
  }

  return { target: null, skippedReason: reasons.join('; ') }
}

export function resolveCompatOverride(
  cfg: CompatOverrideMap | null,
  spec: string,
  installedVersion?: string | null,
): string | null {
  return resolveCompatRule(cfg, spec, installedVersion).target
}
