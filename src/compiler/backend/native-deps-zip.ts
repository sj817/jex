import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path'
import { crc32, inflateRawSync } from 'node:zlib'

const EOCD_SIG = 0x06054b50
const CD_SIG = 0x02014b50
const LFH_SIG = 0x04034b50
const MAX_EOCD_SEARCH = 65557

function findEndOfCentralDirectory(buf: Buffer): number {
  if (buf.length < 22) {
    throw Error('invalid zip archive: buffer smaller than EOCD header')
  }
  const minOffset = Math.max(0, buf.length - MAX_EOCD_SEARCH)
  for (let i = buf.length - 22; i >= minOffset; i--) {
    if (buf.readUInt32LE(i) === EOCD_SIG) {
      return i
    }
  }
  throw Error('invalid zip archive: end of central directory signature not found')
}

function resolveSafeEntryPath(destRoot: string, rawName: string): string {
  if (rawName.includes('\0')) {
    throw Error(`unsafe zip entry path contains NUL byte: ${rawName}`)
  }
  const normalized = rawName.replaceAll('\\', '/')
  if (normalized.startsWith('/') || /^[a-zA-Z]:/.test(normalized) || isAbsolute(normalized)) {
    throw Error(`unsafe absolute zip entry path: ${rawName}`)
  }
  const parts = normalized.split('/')
  if (parts.some((p) => p === '..')) {
    throw Error(`unsafe zip entry path escapes target directory: ${rawName}`)
  }
  const target = resolve(destRoot, normalized)
  const rel = relative(destRoot, target)
  if (rel.startsWith('..') || rel.startsWith(sep) || isAbsolute(rel)) {
    throw Error(`unsafe zip entry path escapes target directory: ${rawName}`)
  }
  return target
}

function decodeEntryData(
  buf: Buffer,
  entryOffset: number,
): {
  name: string
  data: Buffer | null
  isDir: boolean
} {
  if (entryOffset + 46 > buf.length) {
    throw Error('invalid zip archive: truncated central directory entry')
  }
  if (buf.readUInt32LE(entryOffset) !== CD_SIG) {
    throw Error('invalid zip archive: bad central directory signature')
  }
  const method = buf.readUInt16LE(entryOffset + 10)
  const expectedCrc = buf.readUInt32LE(entryOffset + 16)
  const compressedSize = buf.readUInt32LE(entryOffset + 20)
  const uncompressedSize = buf.readUInt32LE(entryOffset + 24)
  const nameLen = buf.readUInt16LE(entryOffset + 28)
  const extraLen = buf.readUInt16LE(entryOffset + 30)
  const commentLen = buf.readUInt16LE(entryOffset + 32)
  const localHeaderOffset = buf.readUInt32LE(entryOffset + 42)
  const nameStart = entryOffset + 46
  const nameEnd = nameStart + nameLen
  if (nameEnd + extraLen + commentLen > buf.length) {
    throw Error('invalid zip archive: central directory entry exceeds buffer length')
  }
  const name = buf.subarray(nameStart, nameEnd).toString('utf8')
  const isDir = name.endsWith('/') || name.endsWith('\\')
  if (isDir) {
    return { name, data: null, isDir: true }
  }

  if (localHeaderOffset + 30 > buf.length) {
    throw Error(`invalid zip archive: truncated local header for ${name}`)
  }
  if (buf.readUInt32LE(localHeaderOffset) !== LFH_SIG) {
    throw Error(`invalid zip archive: bad local file header signature for ${name}`)
  }
  const localNameLen = buf.readUInt16LE(localHeaderOffset + 26)
  const localExtraLen = buf.readUInt16LE(localHeaderOffset + 28)
  const dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
  const dataEnd = dataStart + compressedSize
  if (dataEnd > buf.length) {
    throw Error(`invalid zip archive: compressed data truncated for ${name}`)
  }
  const compressed = buf.subarray(dataStart, dataEnd)

  let data: Buffer
  if (method === 0) {
    data = Buffer.from(compressed)
  } else if (method === 8) {
    data = inflateRawSync(compressed)
  } else {
    throw Error(`unsupported zip compression method ${method} for ${name}`)
  }
  if (data.length !== uncompressedSize) {
    throw Error(
      `invalid zip archive: size mismatch for ${name} (expected ${uncompressedSize}, got ${data.length})`,
    )
  }
  const actualCrc = crc32(data) >>> 0
  if (actualCrc !== expectedCrc) {
    throw Error(
      `invalid zip archive: CRC-32 mismatch for ${name} (expected ${expectedCrc.toString(16)}, got ${actualCrc.toString(16)})`,
    )
  }
  return { name, data, isDir: false }
}

export function extractZipBuffer(buf: Buffer, destDir: string): number {
  const eocdOffset = findEndOfCentralDirectory(buf)
  const totalEntries = buf.readUInt16LE(eocdOffset + 10)
  const cdSize = buf.readUInt32LE(eocdOffset + 12)
  const cdOffset = buf.readUInt32LE(eocdOffset + 16)
  if (cdOffset + cdSize > buf.length) {
    throw Error('invalid zip archive: central directory exceeds buffer length')
  }

  const destRoot = resolve(destDir)
  mkdirSync(destRoot, { recursive: true })

  let cursor = cdOffset
  let extracted = 0
  for (let i = 0; i < totalEntries; i++) {
    const entry = decodeEntryData(buf, cursor)
    const nameLen = buf.readUInt16LE(cursor + 28)
    const extraLen = buf.readUInt16LE(cursor + 30)
    const commentLen = buf.readUInt16LE(cursor + 32)
    cursor += 46 + nameLen + extraLen + commentLen

    const targetPath = resolveSafeEntryPath(destRoot, entry.name)
    if (entry.isDir) {
      mkdirSync(targetPath, { recursive: true })
      continue
    }
    if (entry.data !== null) {
      mkdirSync(dirname(targetPath), { recursive: true })
      writeFileSync(targetPath, entry.data)
      extracted++
    }
  }
  return extracted
}

export function extractZipArchive(archivePath: string, destDir: string): number {
  const buf = readFileSync(archivePath)
  return extractZipBuffer(buf, destDir)
}

export function verifyArchiveMagic(archiveName: string, buf: Buffer): boolean {
  const lower = archiveName.toLowerCase()
  if (lower.endsWith('.zip')) {
    return (
      buf.length >= 4 && buf[0] === 0x50 && buf[1] === 0x4b && buf[2] === 0x03 && buf[3] === 0x04
    )
  }
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
    return buf.length >= 2 && buf[0] === 0x1f && buf[1] === 0x8b
  }
  if (lower.endsWith('.tar.bz2')) {
    return buf.length >= 3 && buf[0] === 0x42 && buf[1] === 0x5a && buf[2] === 0x68
  }
  return true
}

export function extractArchive(archivePath: string, extractDir: string): void {
  if (archivePath.toLowerCase().endsWith('.zip')) {
    extractZipArchive(archivePath, extractDir)
    return
  }
  const winTar = join(process.env.SystemRoot ?? 'C:/Windows', 'System32', 'tar.exe')
  const tarBin = process.platform === 'win32' && existsSync(winTar) ? winTar : 'tar'
  const p = spawnSync(tarBin, ['-xf', archivePath, '-C', extractDir], {
    stdio: 'inherit',
    windowsHide: true,
  })
  if (p.error) {
    throw Error(`failed to extract ${archivePath} with ${tarBin}: ${p.error.message}`)
  }
  if (p.status !== 0) {
    throw Error(`tar failed (${p.signal || p.status}) while extracting ${archivePath}`)
  }
}
