import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { isAbsolute, join, relative, resolve } from 'node:path'

export type EmbedSpec = {
  sourceDir: string
  mountPrefix: string
}

export type EmbedFileEntry = {
  vfsPath: string
  absPath: string
  size: number
  sha256: string
}

export type EmbedManifest = {
  entries: EmbedFileEntry[]
  contentHash: string
  totalBytes: number
  zigSource: string
}

export function normalizeVfsPath(raw: string): string {
  const slashes = raw.replaceAll('\\', '/').replace(/\/{2,}/g, '/')
  const parts: string[] = []
  for (const part of slashes.split('/')) {
    if (!part || part === '.') {
      continue
    }
    if (part === '..') {
      throw Error(`invalid embed path containing parent traversal: ${raw}`)
    }
    parts.push(part)
  }
  return `/${parts.join('/')}`
}

export function parseEmbedFlag(raw: string): EmbedSpec {
  const trimmed = raw.trim()
  if (!trimmed) {
    throw Error('empty --embed value')
  }
  let dirPart = trimmed
  let mountPart = '/$embed'
  const sepIdx = trimmed.lastIndexOf(':')
  if (sepIdx > 1) {
    dirPart = trimmed.slice(0, sepIdx)
    const candidate = trimmed.slice(sepIdx + 1)
    if (candidate) {
      mountPart = normalizeVfsPath(candidate)
    }
  }
  const sourceDir = resolve(dirPart)
  if (!existsSync(sourceDir) || !statSync(sourceDir).isDirectory()) {
    throw Error(`--embed path is not a directory: ${sourceDir}`)
  }
  return { sourceDir, mountPrefix: mountPart }
}

function collectFiles(rootDir: string, currentDir: string, out: string[]): void {
  const items = readdirSync(currentDir, { withFileTypes: true }).sort((a, b) =>
    a.name.localeCompare(b.name),
  )
  for (const item of items) {
    const full = join(currentDir, item.name)
    if (item.isDirectory()) {
      collectFiles(rootDir, full, out)
      continue
    }
    if (!item.isFile()) {
      continue
    }
    const rel = relative(rootDir, full)
    if (rel.startsWith('..') || isAbsolute(rel)) {
      throw Error(`embed entry escapes root directory: ${full}`)
    }
    out.push(full)
  }
}

function escapeZigString(value: string): string {
  return value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')
}

function bytesToZigLiteral(data: Buffer): string {
  let out = '"'
  for (let i = 0; i < data.length; i++) {
    const b = data[i]
    if (b >= 0x20 && b <= 0x7e && b !== 0x22 && b !== 0x5c) {
      out += String.fromCharCode(b)
    } else if (b === 0x0a) {
      out += '\\n'
    } else if (b === 0x0d) {
      out += '\\r'
    } else if (b === 0x09) {
      out += '\\t'
    } else if (b === 0x22) {
      out += '\\"'
    } else if (b === 0x5c) {
      out += '\\\\'
    } else {
      out += `\\x${b.toString(16).padStart(2, '0')}`
    }
  }
  return `${out}"`
}

export function buildEmptyEmbedZig(): string {
  return [
    'pub const EmbedEntry = struct {',
    '    path: []const u8,',
    '    bytes: []const u8,',
    '};',
    '',
    'pub const entries = [_]EmbedEntry{};',
    '',
  ].join('\n')
}

export function generateEmbedManifest(specs: EmbedSpec[]): EmbedManifest {
  if (specs.length === 0) {
    return {
      entries: [],
      contentHash: 'empty',
      totalBytes: 0,
      zigSource: buildEmptyEmbedZig(),
    }
  }

  const seen = new Set<string>()
  const entries: EmbedFileEntry[] = []
  let totalBytes = 0
  const hasher = createHash('sha256')
  hasher.update('jex-embed-v1\0')

  for (const spec of specs) {
    const files: string[] = []
    collectFiles(spec.sourceDir, spec.sourceDir, files)
    for (const absPath of files) {
      const rel = relative(spec.sourceDir, absPath).replaceAll('\\', '/')
      const vfsPath = normalizeVfsPath(`${spec.mountPrefix}/${rel}`)
      if (seen.has(vfsPath)) {
        throw Error(`duplicate embedded path: ${vfsPath}`)
      }
      seen.add(vfsPath)
      const data = readFileSync(absPath)
      const sha256 = createHash('sha256').update(data).digest('hex')
      totalBytes += data.length
      entries.push({ vfsPath, absPath, size: data.length, sha256 })
    }
  }

  entries.sort((a, b) => a.vfsPath.localeCompare(b.vfsPath))
  for (const entry of entries) {
    hasher.update(`${entry.vfsPath}:${entry.size}:${entry.sha256}\0`)
  }

  const lines = [
    'pub const EmbedEntry = struct {',
    '    path: []const u8,',
    '    bytes: []const u8,',
    '};',
    '',
    'pub const entries = [_]EmbedEntry{',
  ]
  for (const entry of entries) {
    const p = escapeZigString(entry.vfsPath)
    const lit = bytesToZigLiteral(readFileSync(entry.absPath))
    lines.push(`    .{ .path = "${p}", .bytes = ${lit} },`)
  }
  lines.push('};', '')

  return {
    entries,
    contentHash: hasher.digest('hex'),
    totalBytes,
    zigSource: lines.join('\n'),
  }
}

export function writeEmbedTableFile(outPath: string, specs: EmbedSpec[]): EmbedManifest {
  const manifest = generateEmbedManifest(specs)
  writeFileSync(outPath, manifest.zigSource, 'utf8')
  return manifest
}
