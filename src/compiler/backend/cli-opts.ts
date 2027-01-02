import { existsSync, readFileSync, rmSync, statSync } from 'node:fs'
import { extname } from 'node:path'
import { type EmbedManifest, generateEmbedManifest, parseEmbedFlag } from './embed-vfs-gen.ts'

export type ParsedCliOptions = {
  noArc: boolean
  strictAcyclic: boolean
  stats: boolean
  fast: boolean
  dev: boolean
  noCache: boolean
  fnShards: boolean
  fnShardsFlag: boolean
  fnShardsMode: 'on' | 'off' | 'auto'
  builtinCompat: boolean
  targetSpec: string | undefined
  embedSpecs: string[]
  includeCSources: string[]
  rest: string[]
}

function readFlagValue(
  options: string[],
  idx: number,
  flag: string,
): { value: string; nextIdx: number } {
  const x = options[idx]
  if (x === flag) {
    const val = options[idx + 1]
    if (!val || val.startsWith('-')) {
      throw Error(`missing value for ${flag}`)
    }
    return { value: val, nextIdx: idx + 1 }
  }
  const val = x.slice(flag.length + 1)
  if (!val) {
    throw Error(`missing value for ${flag}`)
  }
  return { value: val, nextIdx: idx }
}

export function parseCliOptions(options: string[]): ParsedCliOptions {
  const noArc = options.includes('--no-arc')
  const strictAcyclic = options.includes('--strict-acyclic')
  const stats = options.includes('--memory-stats')
  const fast = options.includes('--fast')
  const dev = options.includes('--dev')
  const noCache = options.includes('--no-cache')
  const hasFnShardsOn = options.includes('--fn-shards') || process.env.JEX_FN_SHARDS === '1'
  const hasFnShardsOff = options.includes('--no-fn-shards') || process.env.JEX_FN_SHARDS === '0'
  const fnShardsFlag = options.includes('--fn-shards') || options.includes('--no-fn-shards')
  let fnShardsMode: 'on' | 'off' | 'auto' = 'auto'
  if (hasFnShardsOff) {
    fnShardsMode = 'off'
  } else if (hasFnShardsOn) {
    fnShardsMode = 'on'
  }
  const fnShards = fnShardsMode === 'on'
  const builtinCompat = !options.includes('--no-builtin-compat')
  const flags = new Set([
    '--no-arc',
    '--strict-acyclic',
    '--memory-stats',
    '--fast',
    '--dev',
    '--no-cache',
    '--fn-shards',
    '--no-fn-shards',
    '--no-builtin-compat',
  ])

  let targetSpec: string | undefined
  const embedSpecs: string[] = []
  const includeCSources: string[] = []
  const rest: string[] = []

  for (let i = 0; i < options.length; i++) {
    const x = options[i]
    if (flags.has(x)) {
      continue
    }
    if (x === '--target' || x.startsWith('--target=')) {
      const { value, nextIdx } = readFlagValue(options, i, '--target')
      if (targetSpec !== undefined) {
        throw Error('duplicate --target flag')
      }
      targetSpec = value
      i = nextIdx
      continue
    }
    if (x === '--embed' || x.startsWith('--embed=')) {
      const { value, nextIdx } = readFlagValue(options, i, '--embed')
      embedSpecs.push(value)
      i = nextIdx
      continue
    }
    if (x === '--include-c' || x.startsWith('--include-c=')) {
      const { value, nextIdx } = readFlagValue(options, i, '--include-c')
      includeCSources.push(value)
      i = nextIdx
      continue
    }
    rest.push(x)
  }

  return {
    noArc,
    strictAcyclic,
    stats,
    fast,
    dev,
    noCache,
    fnShards,
    fnShardsFlag,
    fnShardsMode,
    builtinCompat,
    targetSpec,
    embedSpecs,
    includeCSources,
    rest,
  }
}

export function buildEmbedManifest(rawSpecs: string[]): EmbedManifest | null {
  if (rawSpecs.length === 0) {
    return null
  }
  return generateEmbedManifest(rawSpecs.map((s) => parseEmbedFlag(s)))
}

const EMBED_ENTRIES_RE = /pub var entries\s*:\s*\[\]const EmbedEntry\s*=\s*&\.\{\s*\};/

export function injectEmbedEntries(zigSrc: string, manifest: EmbedManifest | null): string {
  if (!manifest || manifest.entries.length === 0) {
    return zigSrc
  }
  const start = manifest.zigSource.indexOf('pub const entries =')
  if (start === -1) {
    return zigSrc
  }

  const table = manifest.zigSource
    .slice(start)
    .replace('pub const entries = [_]EmbedEntry{', 'pub const _jex_embed_data = [_]EmbedEntry{')
  const replacement = `${table}\npub var entries: []const EmbedEntry = &_jex_embed_data;`
  return zigSrc.replace(EMBED_ENTRIES_RE, replacement)
}

export function isShebangEntry(p: string): boolean {
  return (
    extname(p) === '' &&
    existsSync(p) &&
    statSync(p).isFile() &&
    readFileSync(p, 'utf8').startsWith('#!')
  )
}

export function cleanupStageFiles(paths: string[]): void {
  for (const p of paths) {
    try {
      if (existsSync(p)) {
        rmSync(p, { force: true })
      }
    } catch {
      /* best-effort cleanup */
    }
  }
}
