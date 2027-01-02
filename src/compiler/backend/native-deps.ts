import { spawn, spawnSync } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { availableParallelism } from 'node:os'
import { join, resolve } from 'node:path'
import type { RuntimeFeatures } from '../frontend/features.ts'
import { extractArchive, verifyArchiveMagic } from './native-deps-zip.ts'
import type { ResolvedTarget } from './targets.ts'

export type NativeDepId = 'sqlite' | 'brotli' | 'mbedtls' | 'nghttp2'

type DepSpec = {
  id: NativeDepId
  version: string
  archive: string
  url: string
  sha256: string
  cflags: string[]
  includeDirs: string[]
  sources?: string[]
  sourceDirs?: string[]
  shim?: string
  winLibs?: string[]
}

const repoRoot = resolve(import.meta.dirname, '../../..')

const DEPS: Record<NativeDepId, DepSpec> = {
  sqlite: {
    id: 'sqlite',
    version: '3.49.1',
    archive: 'sqlite-amalgamation-3490100.zip',
    url: 'https://www.sqlite.org/2025/sqlite-amalgamation-3490100.zip',
    sha256: '6cebd1d8403fc58c30e93939b246f3e6e58d0765a5cd50546f16c00fd805d2c3',
    cflags: [
      '-O2',
      '-DSQLITE_THREADSAFE=1',
      '-DSQLITE_ENABLE_COLUMN_METADATA=1',
      '-DSQLITE_ENABLE_FTS5=1',
      '-DSQLITE_ENABLE_JSON1=1',
      '-DSQLITE_ENABLE_SESSION=1',
      '-DSQLITE_ENABLE_PREUPDATE_HOOK=1',
      '-DSQLITE_DQS=0',
    ],
    includeDirs: ['.'],
    sources: ['sqlite3.c'],
  },
  brotli: {
    id: 'brotli',
    version: '1.1.0',
    archive: 'brotli-1.1.0.tar.gz',
    url: 'https://github.com/google/brotli/archive/refs/tags/v1.1.0.tar.gz',
    sha256: 'e720a6ca29428b803f4ad165371771f5398faba397edf6778837a18599ea13ff',
    cflags: ['-O2'],
    includeDirs: ['c/include'],
    sourceDirs: ['c/common', 'c/dec', 'c/enc'],
  },
  mbedtls: {
    id: 'mbedtls',
    version: '3.6.3',
    archive: 'mbedtls-3.6.3.tar.bz2',
    url: 'https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.3/mbedtls-3.6.3.tar.bz2',
    sha256: '64cd73842cdc05e101172f7b437c65e7312e476206e1dbfd644433d11bc56327',
    cflags: ['-O2'],
    includeDirs: ['include', 'library'],
    sourceDirs: ['library'],
    shim: 'src/runtime/node/c-shim-mbedtls.c',
    winLibs: ['-lbcrypt', '-lws2_32'],
  },
  nghttp2: {
    id: 'nghttp2',
    version: '1.65.0',
    archive: 'nghttp2-1.65.0.tar.gz',
    url: 'https://github.com/nghttp2/nghttp2/releases/download/v1.65.0/nghttp2-1.65.0.tar.gz',
    sha256: '8ca4f2a77ba7aac20aca3e3517a2c96cfcf7c6b064ab7d4a0809e7e4e9eb9914',
    cflags: ['-O2', '-DBUILDING_NGHTTP2', '-DNGHTTP2_STATICLIB'],
    includeDirs: ['lib/includes', 'lib'],
    sourceDirs: ['lib'],
    shim: 'src/runtime/node/c-shim-nghttp2.c',
  },
}

function sleepMs(ms: number) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)
}

const STALE_LOCK_MS = 10 * 60 * 1000
const FETCH_TIMEOUT_MS = 30_000
const FETCH_RETRY_DELAYS_MS = [500, 1000, 2000, 4000]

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
      const parsed = JSON.parse(readFileSync(ownerPath, 'utf8')) as {
        pid?: number
        startedAt?: number
      }
      const age = Date.now() - (parsed.startedAt ?? 0)
      if (typeof parsed.pid === 'number' && !isPidAlive(parsed.pid)) {
        rmSync(lockDir, { recursive: true, force: true })
        return true
      }
      if (age > STALE_LOCK_MS) {
        rmSync(lockDir, { recursive: true, force: true })
        return true
      }
      return false
    }
    const st = statSync(lockDir)
    if (Date.now() - st.mtimeMs > STALE_LOCK_MS) {
      rmSync(lockDir, { recursive: true, force: true })
      return true
    }
  } catch {
    return false
  }
  return false
}

function acquireLock(lockDir: string) {
  const deadline = Date.now() + 180_000
  const ownerPayload = JSON.stringify({ pid: process.pid, startedAt: Date.now() })
  while (true) {
    try {
      mkdirSync(lockDir)
      try {
        writeFileSync(join(lockDir, 'owner.json'), ownerPayload)
      } catch {
        // Best-effort owner metadata.
      }
      return
    } catch {
      if (tryReclaimStaleLock(lockDir)) {
        continue
      }
      if (Date.now() > deadline) {
        throw Error(`timed out waiting for native dep lock: ${lockDir}`)
      }
      sleepMs(150)
    }
  }
}

function isRetryableHttpStatus(status: number): boolean {
  return status === 408 || status === 429 || (status >= 500 && status <= 599)
}

async function fetchArchiveBuffer(spec: DepSpec): Promise<Buffer> {
  const maxAttempts = FETCH_RETRY_DELAYS_MS.length + 1
  let lastError: unknown = null
  for (let attempt = 0; attempt < maxAttempts; attempt++) {
    let statusError: { err: Error; retryable: boolean } | null = null
    try {
      const res = await fetch(spec.url, { signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) })
      if (!res.ok) {
        statusError = {
          err: Error(`failed to download ${spec.url}: HTTP ${res.status}`),
          retryable: isRetryableHttpStatus(res.status),
        }
      } else {
        return Buffer.from(await res.arrayBuffer())
      }
    } catch (err) {
      lastError = err
      if (attempt >= FETCH_RETRY_DELAYS_MS.length) {
        throw err
      }
      sleepMs(FETCH_RETRY_DELAYS_MS[attempt])
      continue
    }
    if (!statusError.retryable || attempt >= FETCH_RETRY_DELAYS_MS.length) {
      throw statusError.err
    }
    lastError = statusError.err
    sleepMs(FETCH_RETRY_DELAYS_MS[attempt])
  }
  throw lastError instanceof Error ? lastError : Error(`failed to download ${spec.url}`)
}

function verifyArchiveBuffer(
  archiveName: string,
  buf: Buffer,
  expectedSha256: string,
): string | null {
  if (!verifyArchiveMagic(archiveName, buf)) {
    return `invalid archive magic header for ${archiveName}`
  }
  const actual = createHash('sha256').update(buf).digest('hex')
  if (actual !== expectedSha256) {
    return `SHA-256 mismatch for ${archiveName}: expected ${expectedSha256}, got ${actual}`
  }
  return null
}

function verifyArchiveFile(filePath: string, archiveName: string, expectedSha256: string): boolean {
  return verifyArchiveBuffer(archiveName, readFileSync(filePath), expectedSha256) === null
}

async function ensureArchive(archivesDir: string, spec: DepSpec): Promise<string> {
  mkdirSync(archivesDir, { recursive: true })
  const dst = join(archivesDir, spec.archive)
  if (existsSync(dst) && verifyArchiveFile(dst, spec.archive, spec.sha256)) {
    return dst
  }

  const offlineDir = process.env.JEX_NATIVE_DEPS_DIR
  if (offlineDir) {
    const src = join(offlineDir, spec.archive)
    if (!existsSync(src)) {
      throw Error(`offline native dep missing: ${src}`)
    }
    const err = verifyArchiveBuffer(spec.archive, readFileSync(src), spec.sha256)
    if (err !== null) {
      throw Error(`offline ${err} (${src})`)
    }
    copyFileSync(src, dst)
    return dst
  }

  const buf = await fetchArchiveBuffer(spec)
  const checkErr = verifyArchiveBuffer(spec.archive, buf, spec.sha256)
  if (checkErr !== null) {
    throw Error(checkErr)
  }
  const staged = `${dst}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`
  try {
    writeFileSync(staged, buf)
    try {
      renameSync(staged, dst)
    } catch {
      if (!existsSync(dst)) {
        copyFileSync(staged, dst)
      }
    }
  } finally {
    rmSync(staged, { force: true })
  }
  return dst
}

function runTool(exe: string, args: string[], cwd?: string) {
  const p = spawnSync(exe, args, { cwd, stdio: 'inherit', windowsHide: true })
  if (p.error) {
    throw p.error
  }
  if (p.status !== 0) {
    throw Error(`${exe} failed (${p.signal || p.status})`)
  }
}

function findExtractedRoot(extractDir: string): string {
  const entries = readdirSync(extractDir, { withFileTypes: true })
  if (entries.length === 1 && entries[0].isDirectory()) {
    return join(extractDir, entries[0].name)
  }
  return extractDir
}

function collectSources(rootDir: string, spec: DepSpec): string[] {
  const out: string[] = []
  for (const rel of spec.sources ?? []) {
    out.push(join(rootDir, rel))
  }
  for (const dirRel of spec.sourceDirs ?? []) {
    const dir = join(rootDir, dirRel)
    for (const item of readdirSync(dir, { withFileTypes: true })) {
      if (item.isFile() && item.name.endsWith('.c')) {
        out.push(join(dir, item.name))
      }
    }
  }
  return out.sort()
}

function runToolAsync(exe: string, args: string[]): Promise<void> {
  return new Promise((res, rej) => {
    const child = spawn(exe, args, { stdio: 'inherit', windowsHide: true })
    child.on('error', rej)
    child.on('close', (code, sig) => {
      if (code === 0) {
        res()
      } else {
        rej(Error(`${exe} failed (${sig || code})`))
      }
    })
  })
}

async function compileObjectsParallel(
  sources: string[],
  objDir: string,
  cflags: string[],
  includes: string[],
  target: ResolvedTarget,
): Promise<string[]> {
  const objs = sources.map((_, idx) => join(objDir, `o${idx}.o`))
  const workers = Math.max(2, Math.min(8, availableParallelism()))
  const targetArgs = target.isNative ? [] : ['-target', target.triple]
  let cursor = 0

  async function worker() {
    while (cursor < sources.length) {
      const idx = cursor++
      await runToolAsync('zig', [
        'cc',
        '-c',
        ...targetArgs,
        ...cflags,
        ...includes,
        sources[idx],
        '-o',
        objs[idx],
      ])
    }
  }
  await Promise.all(Array.from({ length: Math.min(workers, sources.length) }, worker))
  return objs
}

function depTag(spec: DepSpec, target: ResolvedTarget): string {
  const h = createHash('sha256')
  if (spec.shim) {
    h.update(readFileSync(join(repoRoot, spec.shim)))
    if (spec.shim.includes('mbedtls')) {
      const nodeDir = join(repoRoot, 'src/runtime/node')
      const hdrs = readdirSync(nodeDir)
        .filter((n) => n.startsWith('c-shim-mbedtls-') && n.endsWith('.h'))
        .sort()
      for (const hdr of hdrs) {
        h.update(hdr)
        h.update(readFileSync(join(nodeDir, hdr)))
      }
    }
  }
  if (spec.id === 'sqlite') {
    h.update(spec.cflags.join('\0'))
  }
  const suffix = spec.shim || spec.id === 'sqlite' ? `-${h.digest('hex').slice(0, 8)}` : ''
  return `${spec.id}-${spec.version}${suffix}-${target.triple}`
}

async function ensureSingleDep(
  cacheDir: string,
  tmpDir: string,
  spec: DepSpec,
  target: ResolvedTarget,
): Promise<string> {
  const depsRoot = join(cacheDir, 'deps')
  const tag = depTag(spec, target)
  const outDir = join(depsRoot, tag)
  const libPath = join(outDir, `lib${spec.id}.a`)
  if (existsSync(libPath)) {
    return libPath
  }

  mkdirSync(depsRoot, { recursive: true })
  mkdirSync(tmpDir, { recursive: true })
  const lockDir = join(depsRoot, `${tag}.lock`)
  acquireLock(lockDir)
  try {
    if (existsSync(libPath)) {
      return libPath
    }
    const archivePath = await ensureArchive(join(depsRoot, 'archives'), spec)
    const work = mkdtempSync(join(tmpDir, `dep-${spec.id}-`))
    try {
      const extractDir = join(work, 'src')
      const objDir = join(work, 'obj')
      mkdirSync(extractDir, { recursive: true })
      mkdirSync(objDir, { recursive: true })
      extractArchive(archivePath, extractDir)
      const srcRoot = findExtractedRoot(extractDir)
      const includes = spec.includeDirs.map((d) => `-I${join(srcRoot, d)}`)
      const sources = collectSources(srcRoot, spec)
      if (spec.shim) {
        sources.push(join(repoRoot, spec.shim))
      }
      if (!sources.length) {
        throw Error(`no C sources found for native dep ${spec.id}`)
      }

      const extraFlags: string[] = []
      if (spec.id === 'sqlite' || spec.id === 'mbedtls' || spec.id === 'nghttp2') {
        if (target.os === 'linux') {
          extraFlags.push('-D_GNU_SOURCE')
        } else if (target.os === 'darwin') {
          extraFlags.push('-D_DEFAULT_SOURCE')
        }
      }
      const objs = await compileObjectsParallel(
        sources,
        objDir,
        [...spec.cflags, ...extraFlags],
        includes,
        target,
      )
      mkdirSync(outDir, { recursive: true })
      const stagedLib = join(work, `lib${spec.id}.a`)
      runTool('zig', ['ar', 'rcs', stagedLib, ...objs])
      try {
        renameSync(stagedLib, libPath)
      } catch {
        if (!existsSync(libPath)) {
          copyFileSync(stagedLib, libPath)
        }
      }
      return libPath
    } finally {
      rmSync(work, { recursive: true, force: true })
    }
  } finally {
    rmSync(lockDir, { recursive: true, force: true })
  }
}

export type NativeDepLink = {
  libs: string[]
  linkFlags: string[]
}

export function requiredNativeDeps(f: RuntimeFeatures): NativeDepId[] {
  const list: NativeDepId[] = []
  if (f.sqlite) {
    list.push('sqlite')
  }
  if (f.brotli) {
    list.push('brotli')
  }
  if (f.mbedtls) {
    list.push('mbedtls')
  }
  if (f.http2) {
    list.push('nghttp2')
  }
  return list
}

export async function ensureNativeDeps(
  cacheDir: string,
  tmpDir: string,
  f: RuntimeFeatures,
  target: ResolvedTarget,
): Promise<NativeDepLink> {
  const libs: string[] = []
  const flags = new Set<string>()
  for (const id of requiredNativeDeps(f)) {
    const spec = DEPS[id]
    libs.push(await ensureSingleDep(cacheDir, tmpDir, spec, target))
    if (target.os === 'windows') {
      for (const fl of spec.winLibs ?? []) {
        flags.add(fl)
      }
    }
  }

  if (target.os !== 'windows') {
    flags.add('-lc')
  }
  if (f.napi) {
    flags.add('-rdynamic')
  }
  return { libs, linkFlags: [...flags] }
}
