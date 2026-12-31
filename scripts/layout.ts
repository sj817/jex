import { readdirSync, readFileSync } from 'node:fs'
import { extname, join } from 'node:path'
import { parseSync } from 'oxc-parser'

const root = join(import.meta.dirname, '..')
const ignored = new Set(['.git', '.jex', '.zig-cache', 'zig-out', 'dist', 'node_modules'])
const sourceDirs = new Set(['src', 'tests', 'scripts'])
const maxFileLines = 600
const maxFnLines = 120
const failures: string[] = []

function lineNumber(text: string, offset: number): number {
  let line = 1
  for (let i = 0; i < offset && i < text.length; i++) {
    if (text.charCodeAt(i) === 10) line++
  }
  return line
}

function checkTsFunctions(file: string, content: string) {
  const ast = parseSync(file, content)
  function walk(node: unknown) {
    if (!node || typeof node !== 'object') return
    if (Array.isArray(node)) {
      for (const item of node) walk(item)
      return
    }
    const rec = node as Record<string, unknown>
    const type = rec.type
    if (
      (type === 'FunctionDeclaration' ||
        type === 'FunctionExpression' ||
        type === 'ArrowFunctionExpression') &&
      typeof rec.start === 'number' &&
      typeof rec.end === 'number'
    ) {
      const startLine = lineNumber(content, rec.start)
      const endLine = lineNumber(content, rec.end)
      const span = endLine - startLine + 1
      if (span > maxFnLines) {
        const id = rec.id as { name?: string } | null | undefined
        const label = id?.name ?? '<anonymous>'
        failures.push(`${file}:${startLine} function ${label} is ${span} lines (max ${maxFnLines})`)
      }
    }
    for (const value of Object.values(rec)) walk(value)
  }
  walk(ast.program)
}

function checkZigFunctions(file: string, content: string) {
  const lines = content.split('\n')
  let i = 0
  while (i < lines.length) {
    const match = /^(\s*)(?:pub\s+)?fn\s+([A-Za-z0-9_]+)\s*\(/.exec(lines[i])
    if (!match) {
      i++
      continue
    }
    const indent = match[1]
    const name = match[2]
    const start = i
    let openLine = i
    while (openLine < lines.length && !lines[openLine].includes('{')) {
      if (lines[openLine].trimEnd().endsWith(';')) {
        openLine = lines.length
        break
      }
      openLine++
    }
    if (openLine >= lines.length) {
      i++
      continue
    }
    if (lines[openLine].trimEnd().endsWith('}')) {
      i = openLine + 1
      continue
    }
    const closing = `${indent}}`
    let end = openLine + 1
    while (end < lines.length && lines[end] !== closing) end++
    if (end < lines.length) {
      const span = end - start + 1
      if (span > maxFnLines) {
        failures.push(`${file}:${start + 1} fn ${name} is ${span} lines (max ${maxFnLines})`)
      }
      i = end + 1
    } else {
      i = openLine + 1
    }
  }
}

function stripZlsBlock(content: string): string {
  const begin = content.indexOf('// @jex-zls:begin')
  if (begin === -1) return content
  const end = content.indexOf('// @jex-zls:end', begin)
  if (end === -1) return content
  let after = end + '// @jex-zls:end'.length
  if (content[after] === String.fromCharCode(10)) after++
  return content.slice(0, begin) + content.slice(after)
}
function checkSize(file: string, ext: string) {
  const raw = readFileSync(join(root, file), 'utf8').replaceAll(
    String.fromCharCode(13, 10),
    String.fromCharCode(10),
  )
  const content = ext === '.zig' ? stripZlsBlock(raw) : raw
  const lineCount = content.endsWith('\n')
    ? content.split('\n').length - 1
    : content.split('\n').length
  if (lineCount > maxFileLines) {
    failures.push(`${file} is ${lineCount} lines (max ${maxFileLines}); split by responsibility`)
  }
  if (ext === '.ts' || ext === '.cjs') checkTsFunctions(file, content)
  else if (ext === '.zig') checkZigFunctions(file, content)
}

function visit(dir: string) {
  for (const entry of readdirSync(join(root, dir), { withFileTypes: true })) {
    const file = dir ? `${dir}/${entry.name}` : entry.name
    if (entry.isDirectory()) {
      if (entry.name !== 'node_modules' && !ignored.has(file)) visit(file)
      continue
    }
    const ext = extname(entry.name).toLowerCase()
    const area = file.split('/')[0]
    const sample = area === 'examples' || file.startsWith('tests/fixtures/')
    const compat = area === 'compat'
    if (['.exe', '.obj', '.pdb', '.tmp', '.log', '.tsbuildinfo'].includes(ext)) {
      failures.push(`${file} belongs in .jex/tmp or dist`)
    } else if (compat) {
      if (ext === '.ts' || ext === '.cjs') checkSize(file, ext)
      else if (ext !== '.json') failures.push(`${file} in compat/ must be .json, .ts, or .cjs`)
    } else if (
      !(sample && ['.js', '.mjs', '.cjs', '.mts', '.cts', '.tsx', '.jsx'].includes(ext)) &&
      [
        '.js',
        '.mjs',
        '.cjs',
        '.mts',
        '.cts',
        '.tsx',
        '.jsx',
        '.py',
        '.sh',
        '.ps1',
        '.bat',
        '.cmd',
      ].includes(ext)
    ) {
      failures.push(`${file} must be a native Node .ts script`)
    } else if (ext === '.ts' && !sample && file !== 'jex.ts' && !sourceDirs.has(area)) {
      failures.push(`${file} belongs in src, scripts or tests`)
    } else if (
      ext === '.zig' &&
      area !== 'src' &&
      file !== 'build.zig' &&
      file !== 'build.zig.zon'
    ) {
      failures.push(`${file} belongs in src or dist`)
    } else if (
      file.endsWith('/rt-zls-hub.zig') ||
      file.endsWith('/rt-embed.zig') ||
      file === 'build.zig'
    ) {
    } else if (!sample && (ext === '.ts' || ext === '.zig')) {
      checkSize(file, ext)
    }
  }
}

visit('')
if (failures.length) {
  console.error(failures.join('\n'))
  process.exitCode = 1
}
