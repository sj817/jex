import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'
import type { RuntimeFeatures } from './features.ts'

export type NativeDepId = 'sqlite' | 'brotli'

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
}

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
}

function sleepMs(ms: number) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)
}

function acquireLock(lockDir: string) {
  const deadline = Date.now() + 180_000
  while (true) {
    try {
      mkdirSync(lockDir)
      return
    } catch {
      if (Date.now() > deadline) throw Error(`timed out waiting for native dep lock: ${lockDir}`)
      sleepMs(150)
    }
  }
}

function verifySha256(filePath: string, expected: string): boolean {
  const actual = createHash('sha256').update(readFileSync(filePath)).digest('hex')
  return actual === expected
}

async function ensureArchive(archivesDir: string, spec: DepSpec): Promise<string> {
  mkdirSync(archivesDir, { recursive: true })
  const dst = join(archivesDir, spec.archive)
  if (existsSync(dst) && verifySha256(dst, spec.sha256)) return dst

  const offlineDir = process.env.JEX_NATIVE_DEPS_DIR
  if (offlineDir) {
    const src = join(offlineDir, spec.archive)
    if (!existsSync(src)) throw Error(`offline native dep missing: ${src}`)
    if (!verifySha256(src, spec.sha256)) throw Error(`SHA-256 mismatch for ${src}`)
    copyFileSync(src, dst)
    return dst
  }

  const res = await fetch(spec.url)
  if (!res.ok) throw Error(`failed to download ${spec.url}: HTTP ${res.status}`)
  const buf = Buffer.from(await res.arrayBuffer())
  const actual = createHash('sha256').update(buf).digest('hex')
  if (actual !== spec.sha256)
    throw Error(`SHA-256 mismatch for ${spec.archive}: expected ${spec.sha256}, got ${actual}`)
  const staged = `${dst}.${process.pid}.tmp`
  writeFileSync(staged, buf)
  try {
    renameSync(staged, dst)
  } catch {
    if (!existsSync(dst)) copyFileSync(staged, dst)
    rmSync(staged, { force: true })
  }
  return dst
}

function runTool(exe: string, args: string[], cwd?: string) {
  const p = spawnSync(exe, args, { cwd, stdio: 'inherit', windowsHide: true })
  if (p.error) throw p.error
  if (p.status !== 0) throw Error(`${exe} failed (${p.signal || p.status})`)
}

function findExtractedRoot(extractDir: string): string {
  const entries = readdirSync(extractDir, { withFileTypes: true })
  if (entries.length === 1 && entries[0].isDirectory()) return join(extractDir, entries[0].name)
  return extractDir
}

function collectSources(rootDir: string, spec: DepSpec): string[] {
  const out: string[] = []
  for (const rel of spec.sources ?? []) out.push(join(rootDir, rel))
  for (const dirRel of spec.sourceDirs ?? []) {
    const dir = join(rootDir, dirRel)
    for (const item of readdirSync(dir, { withFileTypes: true })) {
      if (item.isFile() && item.name.endsWith('.c')) out.push(join(dir, item.name))
    }
  }
  return out.sort()
}

async function ensureSingleDep(cacheDir: string, tmpDir: string, spec: DepSpec): Promise<string> {
  const depsRoot = join(cacheDir, 'deps')
  const tag = `${spec.id}-${spec.version}-${process.platform}-${process.arch}`
  const outDir = join(depsRoot, tag)
  const libPath = join(outDir, `lib${spec.id}.a`)
  if (existsSync(libPath)) return libPath

  mkdirSync(depsRoot, { recursive: true })
  mkdirSync(tmpDir, { recursive: true })
  const lockDir = join(depsRoot, `${tag}.lock`)
  acquireLock(lockDir)
  try {
    if (existsSync(libPath)) return libPath
    const archivePath = await ensureArchive(join(depsRoot, 'archives'), spec)
    const work = mkdtempSync(join(tmpDir, `dep-${spec.id}-`))
    try {
      const extractDir = join(work, 'src')
      const objDir = join(work, 'obj')
      mkdirSync(extractDir, { recursive: true })
      mkdirSync(objDir, { recursive: true })
      runTool('tar', ['-xf', archivePath, '-C', extractDir])
      const srcRoot = findExtractedRoot(extractDir)
      const includes = spec.includeDirs.map((d) => `-I${join(srcRoot, d)}`)
      const sources = collectSources(srcRoot, spec)
      if (!sources.length) throw Error(`no C sources found for native dep ${spec.id}`)
      const objs: string[] = []
      for (const [idx, cFile] of sources.entries()) {
        const objFile = join(objDir, `o${idx}.o`)
        runTool('zig', ['cc', '-c', ...spec.cflags, ...includes, cFile, '-o', objFile])
        objs.push(objFile)
      }
      mkdirSync(outDir, { recursive: true })
      const stagedLib = join(work, `lib${spec.id}.a`)
      runTool('zig', ['ar', 'rcs', stagedLib, ...objs])
      try {
        renameSync(stagedLib, libPath)
      } catch {
        if (!existsSync(libPath)) copyFileSync(stagedLib, libPath)
      }
      return libPath
    } finally {
      rmSync(work, { recursive: true, force: true })
    }
  } finally {
    rmSync(lockDir, { recursive: true, force: true })
  }
}

export function requiredNativeDeps(f: RuntimeFeatures): NativeDepId[] {
  const list: NativeDepId[] = []
  if (f.sqlite) list.push('sqlite')
  if (f.brotli) list.push('brotli')
  return list
}

export async function ensureNativeDeps(
  cacheDir: string,
  tmpDir: string,
  f: RuntimeFeatures,
): Promise<string[]> {
  const libs: string[] = []
  for (const id of requiredNativeDeps(f)) {
    libs.push(await ensureSingleDep(cacheDir, tmpDir, DEPS[id]))
  }
  return libs
}
