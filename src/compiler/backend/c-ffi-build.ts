import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, statSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { getZigVersion } from './build-cache.ts'
import type { ResolvedTarget } from './targets.ts'

export type CFfiCompileOptions = {
  cacheDir: string
  target: ResolvedTarget
  sources: string[]
  includeDirs?: string[]
  cflags?: string[]
}

export type CFfiCompileResult = {
  objects: string[]
  contentHash: string
  symbols: string[]
}

const C_RESERVED = new Set(['if', 'for', 'while', 'switch', 'return', 'sizeof', 'else', 'do'])

function hashFile(filePath: string): string {
  return createHash('sha256').update(readFileSync(filePath)).digest('hex')
}

function stripCComments(src: string): string {
  return src.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/\/\/[^\n]*/g, '')
}

export function extractExportedCSymbols(sourceText: string): string[] {
  const clean = stripCComments(sourceText)
  const out: string[] = []
  const seen = new Set<string>()
  const fnRe = /^([^\S\r\n]*(?:[A-Za-z_][\w\s*(),]*?))([A-Za-z_][A-Za-z0-9_]*)\s*\([^;{}]*\)\s*\{/gm
  const storageRe = /\b(?:static|typedef)\b/
  for (let m = fnRe.exec(clean); m !== null; m = fnRe.exec(clean)) {
    const prefix = m[1]
    const name = m[2]
    if (C_RESERVED.has(name) || seen.has(name)) {
      continue
    }
    if (storageRe.test(prefix) || prefix.trim().length === 0) {
      continue
    }
    seen.add(name)
    out.push(name)
  }
  return out
}

export function renderStaticCSymTable(symbols: string[]): string {
  if (symbols.length === 0) {
    return ''
  }
  const entries = symbols.map(
    (n) =>
      `    .{ .name = "${n}", .addr = @ptrCast(@extern(*const fn () callconv(.c) void, .{ .name = "${n}" })) },`,
  )
  return [
    '',
    'pub const JexStaticCSym = struct { name: []const u8, addr: *const anyopaque };',
    'pub const jex_static_c_syms = [_]JexStaticCSym{',
    ...entries,
    '};',
    '',
  ].join('\n')
}

function computeObjectKey(
  sourcePath: string,
  target: ResolvedTarget,
  zigVersion: string,
  includeDirs: string[],
  cflags: string[],
): string {
  const h = createHash('sha256')
  h.update(`jex-cffi-obj-v1\0target:${target.triple}\0zig:${zigVersion}\0`)
  for (const dir of [...includeDirs].sort()) {
    h.update(`inc:${dir}\0`)
  }
  for (const flag of [...cflags].sort()) {
    h.update(`flag:${flag}\0`)
  }
  h.update(`src:${hashFile(sourcePath)}\0`)
  return h.digest('hex')
}

function compileSingleObject(
  sourcePath: string,
  outObj: string,
  target: ResolvedTarget,
  includeDirs: string[],
  cflags: string[],
): void {
  mkdirSync(dirname(outObj), { recursive: true })
  const staged = `${outObj}.${process.pid}.${Date.now()}.tmp`
  const args = [
    'cc',
    '-c',
    ...(target.isNative ? [] : ['-target', target.triple]),
    '-O2',
    ...cflags,
    ...includeDirs.map((dir) => `-I${dir}`),
    sourcePath,
    '-o',
    staged,
  ]
  try {
    const res = spawnSync('zig', args, { encoding: 'utf8', windowsHide: true })
    if (res.error) {
      throw Error(`zig cc failed for ${sourcePath}: ${res.error.message}`)
    }
    if (res.status !== 0) {
      const detail = (res.stderr || res.stdout || '').trim()
      throw Error(`zig cc failed (${res.signal || res.status}) for ${sourcePath}: ${detail}`)
    }
    renameSync(staged, outObj)
  } finally {
    if (existsSync(staged)) {
      rmSync(staged, { force: true })
    }
  }
}

export function compileCIncludeObjects(opts: CFfiCompileOptions): CFfiCompileResult {
  if (opts.sources.length === 0) {
    return { objects: [], contentHash: 'empty', symbols: [] }
  }
  const objDir = join(opts.cacheDir, 'obj')
  mkdirSync(objDir, { recursive: true })
  const zigVersion = getZigVersion()
  const ext = opts.target.os === 'windows' ? '.obj' : '.o'
  const includeDirs = (opts.includeDirs ?? []).map((dir) => resolve(dir))
  const cflags = opts.cflags ?? []
  const objects: string[] = []
  const symbols: string[] = []
  const seenSyms = new Set<string>()
  const combined = createHash('sha256')
  combined.update('jex-cffi-set-v1\0')
  for (const rawSource of opts.sources) {
    const sourcePath = resolve(rawSource)
    if (!existsSync(sourcePath) || !statSync(sourcePath).isFile()) {
      throw Error(`--include-c file not found: ${sourcePath}`)
    }
    for (const sym of extractExportedCSymbols(readFileSync(sourcePath, 'utf8'))) {
      if (!seenSyms.has(sym)) {
        seenSyms.add(sym)
        symbols.push(sym)
      }
    }
    const key = computeObjectKey(sourcePath, opts.target, zigVersion, includeDirs, cflags)
    const objPath = join(objDir, `c-${key.slice(0, 16)}${ext}`)
    if (!existsSync(objPath)) {
      compileSingleObject(sourcePath, objPath, opts.target, includeDirs, cflags)
    }
    objects.push(objPath)
    combined.update(`${key}\0`)
  }
  return { objects, contentHash: combined.digest('hex'), symbols }
}
