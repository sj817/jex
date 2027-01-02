import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  linkSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { basename, join } from 'node:path'

export type ZigOptMode = 'ReleaseSmall' | 'ReleaseFast' | 'Debug'

export const DEFAULT_MAX_BIN_CACHE_ENTRIES = 512
export const DEFAULT_MAX_GEN_CACHE_ENTRIES = 8
export const DEFAULT_MAX_STAGE_SLOTS = 24
export const DEFAULT_MAX_FE_CACHE_ENTRIES = 4096
const STALE_SLOT_LOCK_MS = 5 * 60 * 1000

let cachedZigVersion: string | undefined

export function getZigVersion(): string {
  if (cachedZigVersion !== undefined) {
    return cachedZigVersion
  }
  const r = spawnSync('zig', ['version'], { encoding: 'utf8', windowsHide: true })
  cachedZigVersion = r.status === 0 ? r.stdout.trim() : 'unknown'
  return cachedZigVersion
}

const fileHashCache = new Map<string, { size: number; mtimeMs: number; hash: string }>()

export function hashFileContent(filePath: string): string {
  const st = statSync(filePath)
  const cached = fileHashCache.get(filePath)
  if (cached && cached.size === st.size && cached.mtimeMs === st.mtimeMs) {
    return cached.hash
  }
  const hash = createHash('sha256').update(readFileSync(filePath)).digest('hex')
  fileHashCache.set(filePath, { size: st.size, mtimeMs: st.mtimeMs, hash })
  return hash
}

export type BuildCacheKeyInput = {
  target: string
  zigVersion: string
  optMode: ZigOptMode
  strip?: boolean
  selfHosted?: boolean
  mcpu?: string
  memoryStats: boolean
  extraLibs: string[]
  linkFlags: string[]
  abiHash?: string
  kind?: string
  zigSource: string
}

export function computeBinaryCacheKey(input: BuildCacheKeyInput): string {
  const strip = input.strip ?? input.optMode !== 'Debug'
  const h = createHash('sha256')
  h.update(`jex-bin-v2\0target:${input.target}\0host:${process.platform}-${process.arch}\0`)
  h.update(
    `zig:${input.zigVersion}\0opt:${input.optMode}\0strip:${strip ? 1 : 0}\0stats:${input.memoryStats ? 1 : 0}\0`,
  )
  if (input.selfHosted) {
    h.update('backend:selfhosted\0')
  }
  if (input.kind || input.abiHash) {
    h.update(`kind:${input.kind ?? ''}\0abi:${input.abiHash ?? ''}\0`)
  }
  if (input.mcpu) {
    h.update(`mcpu:${input.mcpu}\0`)
  }
  for (const flag of [...input.linkFlags].sort()) {
    h.update(`flag:${flag}\0`)
  }
  for (const lib of [...input.extraLibs].sort()) {
    h.update(`lib:${basename(lib)}:${hashFileContent(lib)}\0`)
  }
  h.update('src:\0')
  h.update(input.zigSource)
  return h.digest('hex')
}

export const getBinaryCachePath = (c: string, k: string, s: string) => join(c, 'bin', `${k}${s}`)

export type ObjectCacheKeyInput = {
  target: string
  zigVersion: string
  optMode: ZigOptMode
  mcpu?: string
  abiHash?: string
  kind?: string
  zigSource: string
}

export function computeObjectCacheKey(input: ObjectCacheKeyInput): string {
  const h = createHash('sha256')
  h.update(`jex-obj-v1\0target:${input.target}\0host:${process.platform}-${process.arch}\0`)
  h.update(`zig:${input.zigVersion}\0opt:${input.optMode}\0`)
  if (input.kind || input.abiHash) {
    h.update(`kind:${input.kind ?? ''}\0abi:${input.abiHash ?? ''}\0`)
  }
  if (input.mcpu) {
    h.update(`mcpu:${input.mcpu}\0`)
  }
  h.update('src:\0')
  h.update(input.zigSource)
  return h.digest('hex')
}

export function getObjectCachePath(
  cacheDir: string,
  key: string,
  ext: string,
  prefix = 're-',
): string {
  const dir = join(cacheDir, 'obj')
  mkdirSync(dir, { recursive: true })
  return join(dir, `${prefix}${key}${ext}`)
}

export const getFnObjectCachePath = (c: string, k: string, e: string) =>
  getObjectCachePath(c, k, e, 'fn-')

export const getRtObjectCachePath = (c: string, k: string, e: string) =>
  getObjectCachePath(c, k, e, 'rt-')

export function getZigLocalCacheDir(cacheDir: string): string {
  const dir = join(cacheDir, 'zig-local')
  mkdirSync(dir, { recursive: true })
  return dir
}

export function getZigGlobalCacheDir(cacheDir: string): string {
  const dir = join(cacheDir, 'zig-global')
  mkdirSync(dir, { recursive: true })
  return dir
}

export type StageSlot = {
  id: string
  dir: string
  release: () => void
}

function isPidAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 0) {
    return false
  }
  try {
    process.kill(pid, 0)
    return true
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === 'EPERM'
  }
}

function tryReclaimStaleLock(lockDir: string): boolean {
  const ownerPath = join(lockDir, 'owner.json')
  try {
    if (existsSync(ownerPath)) {
      const raw = readFileSync(ownerPath, 'utf8')
      const parsed = JSON.parse(raw) as { pid?: number; startedAt?: number }
      const age = Date.now() - (parsed.startedAt ?? 0)
      if (typeof parsed.pid === 'number' && !isPidAlive(parsed.pid)) {
        rmSync(lockDir, { recursive: true, force: true })
        return true
      }
      if (age > STALE_SLOT_LOCK_MS) {
        rmSync(lockDir, { recursive: true, force: true })
        return true
      }
      return false
    }
    const st = statSync(lockDir)
    if (Date.now() - st.mtimeMs > STALE_SLOT_LOCK_MS) {
      rmSync(lockDir, { recursive: true, force: true })
      return true
    }
  } catch {
    return false
  }
  return false
}

export function acquireStageSlot(
  cacheDir: string,
  maxSlots: number = DEFAULT_MAX_STAGE_SLOTS,
): StageSlot {
  const stageRoot = join(cacheDir, 'stage')
  mkdirSync(stageRoot, { recursive: true })
  const ownerPayload = JSON.stringify({ pid: process.pid, startedAt: Date.now() })
  for (let pass = 0; pass < 2; pass++) {
    for (let i = 0; i < maxSlots; i++) {
      const id = `slot-${i}`
      const lockDir = join(stageRoot, `${id}.lock`)
      let locked = false
      try {
        mkdirSync(lockDir)
        locked = true
      } catch (err) {
        if ((err as NodeJS.ErrnoException).code === 'EEXIST' && pass === 1) {
          if (tryReclaimStaleLock(lockDir)) {
            try {
              mkdirSync(lockDir)
              locked = true
            } catch {
              locked = false
            }
          }
        }
      }
      if (!locked) {
        continue
      }
      try {
        writeFileSync(join(lockDir, 'owner.json'), ownerPayload)
      } catch {}
      const dir = join(stageRoot, id)
      mkdirSync(dir, { recursive: true })
      return {
        id,
        dir,
        release: () => {
          try {
            rmSync(lockDir, { recursive: true, force: true })
          } catch {
            // Ignore release cleanup error.
          }
        },
      }
    }
  }
  const fallbackId = `slot-pid-${process.pid}`
  const fallbackDir = join(stageRoot, fallbackId)
  mkdirSync(fallbackDir, { recursive: true })
  return {
    id: fallbackId,
    dir: fallbackDir,
    release: () => {
      // Keep per-pid fallback dir stable for reuse.
    },
  }
}

export function writeFileIfChanged(filePath: string, content: string): boolean {
  try {
    if (existsSync(filePath) && readFileSync(filePath, 'utf8') === content) {
      return false
    }
  } catch {}
  writeFileSync(filePath, content, 'utf8')
  return true
}

export function touchCacheEntry(filePath: string): void {
  const now = new Date()
  try {
    utimesSync(filePath, now, now)
  } catch {}
}

export function materializeBinary(cachedPath: string, dstPath: string): void {
  const tmpPath = `${dstPath}.${process.pid}.tmp`
  try {
    if (existsSync(tmpPath)) {
      unlinkSync(tmpPath)
    }
  } catch {}
  try {
    linkSync(cachedPath, tmpPath)
  } catch {
    copyFileSync(cachedPath, tmpPath)
  }
  try {
    renameSync(tmpPath, dstPath)
  } catch {
    try {
      rmSync(tmpPath, { force: true })
    } catch {}
    copyFileSync(cachedPath, dstPath)
  }
}

export function storeBinaryInCache(stagedExe: string, cachePath: string): void {
  mkdirSync(join(cachePath, '..'), { recursive: true })
  const tempTarget = `${cachePath}.${process.pid}.${Date.now()}.tmp`
  try {
    linkSync(stagedExe, tempTarget)
  } catch {
    copyFileSync(stagedExe, tempTarget)
  }
  try {
    renameSync(tempTarget, cachePath)
  } catch {
    try {
      if (!existsSync(cachePath)) {
        copyFileSync(tempTarget, cachePath)
      }
    } finally {
      try {
        rmSync(tempTarget, { force: true })
      } catch {}
    }
  }
}

export function pruneBinaryCache(
  cacheDir: string,
  suffix: string,
  maxEntries: number = DEFAULT_MAX_BIN_CACHE_ENTRIES,
): number {
  const binDir = join(cacheDir, 'bin')
  if (!existsSync(binDir)) {
    return 0
  }
  const entries: { full: string; mtimeMs: number }[] = []
  for (const item of readdirSync(binDir, { withFileTypes: true })) {
    if (!item.isFile()) {
      continue
    }
    if (suffix && !item.name.endsWith(suffix)) {
      continue
    }
    if (!/^[0-9a-f]{64}(?:\.exe)?$/.test(item.name)) {
      continue
    }
    const full = join(binDir, item.name)
    try {
      entries.push({ full, mtimeMs: statSync(full).mtimeMs })
    } catch {}
  }

  if (entries.length <= maxEntries) {
    return 0
  }
  entries.sort((a, b) => a.mtimeMs - b.mtimeMs)
  const excess = entries.length - maxEntries
  let removed = 0
  for (let i = 0; i < excess; i++) {
    try {
      unlinkSync(entries[i].full)
      removed++
      const crtPath = suffix
        ? `${entries[i].full.slice(0, -suffix.length)}.compiler_rt.dll`
        : `${entries[i].full}.compiler_rt.dll`
      if (crtPath !== entries[i].full && existsSync(crtPath)) {
        unlinkSync(crtPath)
        removed++
      }
    } catch {}
  }
  return removed
}

export const writeCompactZig = (zigPath: string, compacted: string) =>
  writeFileIfChanged(zigPath, compacted)
export function pruneGeneratorCache(
  cacheDir: string,
  keep: number = DEFAULT_MAX_GEN_CACHE_ENTRIES,
): number {
  if (!existsSync(cacheDir)) {
    return 0
  }
  const re = /^gen-([0-9a-f]{16})(?:\.exe|\.pdb)?$/
  const groups = new Map<string, { files: string[]; mtimeMs: number }>()
  for (const item of readdirSync(cacheDir, { withFileTypes: true })) {
    if (!item.isFile()) {
      continue
    }
    const m = re.exec(item.name)
    if (!m) {
      continue
    }
    const full = join(cacheDir, item.name)
    try {
      const mt = statSync(full).mtimeMs
      const g = groups.get(m[1])
      if (g) {
        g.files.push(full)
        if (mt > g.mtimeMs) {
          g.mtimeMs = mt
        }
      } else {
        groups.set(m[1], { files: [full], mtimeMs: mt })
      }
    } catch {}
  }

  if (groups.size <= keep) {
    return 0
  }
  const sorted = [...groups.values()].sort((a, b) => a.mtimeMs - b.mtimeMs)
  const excess = sorted.length - keep
  let removed = 0
  for (let i = 0; i < excess; i++) {
    for (const f of sorted[i].files) {
      try {
        unlinkSync(f)
        removed++
      } catch {}
    }
  }
  return removed
}

const FE_PRUNE_INTERVAL = 128
let feWriteCount = 0

export function getFeCachePath(cacheDir: string, key: string): string {
  const dir = join(cacheDir, 'fe')
  mkdirSync(dir, { recursive: true })
  const safe = /^[0-9a-f]{64}$/.test(key) ? key : createHash('sha256').update(key).digest('hex')
  return join(dir, `${safe}.json`)
}

function defaultFeCacheDir(): string {
  return join(process.cwd(), '.jex', 'cache')
}

export function readFeTransformCache(
  key: string,
  cacheDir: string = defaultFeCacheDir(),
): string | null {
  const filePath = getFeCachePath(cacheDir, key)
  if (!existsSync(filePath)) {
    return null
  }
  try {
    const data = readFileSync(filePath, 'utf8')
    touchCacheEntry(filePath)
    return data
  } catch {
    return null
  }
}

export function writeFeTransformCache(
  key: string,
  json: string,
  cacheDir: string = defaultFeCacheDir(),
): void {
  const filePath = getFeCachePath(cacheDir, key)
  const tmpPath = `${filePath}.${process.pid}.${Date.now()}.tmp`
  try {
    writeFileSync(tmpPath, json, 'utf8')
    renameSync(tmpPath, filePath)
  } catch {
    try {
      rmSync(tmpPath, { force: true })
    } catch {}
    writeFileSync(filePath, json, 'utf8')
  }
  feWriteCount++
  if (feWriteCount % FE_PRUNE_INTERVAL === 0) {
    pruneFeTransformCache(cacheDir)
  }
}

export function pruneFeTransformCache(
  cacheDir: string,
  maxEntries: number = DEFAULT_MAX_FE_CACHE_ENTRIES,
): number {
  const feDir = join(cacheDir, 'fe')
  if (!existsSync(feDir)) {
    return 0
  }
  const entries: { full: string; mtimeMs: number }[] = []
  for (const item of readdirSync(feDir, { withFileTypes: true })) {
    if (!item.isFile() || !/^[0-9a-f]{64}.json$/.test(item.name)) {
      continue
    }
    const full = join(feDir, item.name)
    try {
      entries.push({ full, mtimeMs: statSync(full).mtimeMs })
    } catch {}
  }
  if (entries.length <= maxEntries) {
    return 0
  }
  entries.sort((a, b) => a.mtimeMs - b.mtimeMs)
  const excess = entries.length - maxEntries
  let removed = 0
  for (let i = 0; i < excess; i++) {
    try {
      unlinkSync(entries[i].full)
      removed++
    } catch {}
  }
  return removed
}
