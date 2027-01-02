import { readdirSync, readFileSync } from 'node:fs'
import { extname, join, resolve } from 'node:path'
import { parseSync } from 'oxc-parser'
import {
  CR,
  checkSingleLineBlocksAndIfs,
  FORBIDDEN_PATTERNS,
  NL,
  stripZlsBlock,
} from './layout-scan.ts'

const argDir = process.argv[2]
const scanOnly = Boolean(argDir)
const root = argDir ? resolve(argDir) : join(import.meta.dirname, '..')
const ignored = new Set(['.git', '.jex', '.zig-cache', 'zig-out', 'dist', 'node_modules'])
const sourceDirs = new Set(['src', 'tests', 'scripts'])

// Hard repository module cap.
const MAX_FILE_LINES = Number(process.env.JEX_MAX_LINES || 500)
const MAX_FN_LINES = Number(process.env.JEX_MAX_FN_LINES || 160)
const MIN_BLANK_LINE_RATIO = 0.06
const MIN_LINES_FOR_BLANK_CHECK = 80

const failures: string[] = []
const warnings: string[] = []

function lineNumber(text: string, offset: number): number {
  let line = 1
  for (let i = 0; i < offset && i < text.length; i++) {
    if (text.charCodeAt(i) === 10) {
      line++
    }
  }
  return line
}

function unwrapParens(node: unknown): Record<string, unknown> | null {
  let cur = node as Record<string, unknown> | null | undefined
  while (cur && typeof cur === 'object' && cur.type === 'ParenthesizedExpression') {
    cur = cur.expression as Record<string, unknown> | null | undefined
  }
  return cur && typeof cur === 'object' ? cur : null
}

function checkTsAst(file: string, content: string) {
  const ast = parseSync(file, content)

  function walk(node: unknown) {
    if (!node || typeof node !== 'object') {
      return
    }
    if (Array.isArray(node)) {
      for (const item of node) {
        walk(item)
      }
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
      if (span > MAX_FN_LINES) {
        const id = rec.id as { name?: string } | null | undefined
        const label = id?.name ?? '<anonymous>'
        warnings.push(
          `${file}:${startLine} function ${label} is ${span} lines (max ${MAX_FN_LINES})`,
        )
      }
    }

    if (
      type === 'ConditionalExpression' &&
      typeof rec.start === 'number' &&
      typeof rec.end === 'number'
    ) {
      const startLine = lineNumber(content, rec.start)
      const endLine = lineNumber(content, rec.end)
      const cons = unwrapParens(rec.consequent)
      const alt = unwrapParens(rec.alternate)
      const nested = [cons, alt].find((b) => b && b.type === 'ConditionalExpression')
      if (nested && typeof nested.start === 'number') {
        const nestedStartLine = lineNumber(content, nested.start)
        if (startLine === nestedStartLine || startLine === endLine) {
          failures.push(
            `${file}:${startLine} [rule5-nested-ternary] single-line chained/nested ternary`,
          )
        }
      }
    }

    for (const value of Object.values(rec)) {
      walk(value)
    }
  }

  walk(ast.program)
}
function checkZigOrCFunctions(file: string, content: string, ext: string) {
  const lines = content.split(NL)
  const zigFnRe = /^(\s*)(?:pub\s+)?(?:inline\s+|export\s+)?fn\s+([A-Za-z0-9_]+)\s*\(/
  const cFnRe = /^([A-Za-z_][A-Za-z0-9_\s*]*?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\([^;]*$/
  let i = 0

  while (i < lines.length) {
    const match = ext === '.zig' ? zigFnRe.exec(lines[i]) : cFnRe.exec(lines[i])
    if (!match) {
      i++
      continue
    }

    const indent = ext === '.zig' ? match[1] : ''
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
    while (end < lines.length && lines[end] !== closing) {
      end++
    }

    if (end < lines.length) {
      const span = end - start + 1
      if (span > MAX_FN_LINES) {
        warnings.push(`${file}:${start + 1} fn ${name} is ${span} lines (max ${MAX_FN_LINES})`)
      }
      if (ext === '.zig' && end + 1 < lines.length) {
        const nextMatch = zigFnRe.exec(lines[end + 1])
        if (nextMatch && nextMatch[1] === indent) {
          failures.push(
            `${file}:${end + 2} [rule6-fn-gap] missing blank line before fn ${nextMatch[2]}`,
          )
        }
      }
      i = end + 1
    } else {
      i = openLine + 1
    }
  }
}

function checkBlankLineRatio(file: string, content: string) {
  const lines = content.endsWith(NL) ? content.split(NL).slice(0, -1) : content.split(NL)
  if (lines.length <= MIN_LINES_FOR_BLANK_CHECK) {
    return
  }

  let blank = 0
  for (const line of lines) {
    if (line.trim().length === 0) {
      blank++
    }
  }

  const ratio = blank / lines.length
  if (ratio < MIN_BLANK_LINE_RATIO) {
    const pct = (ratio * 100).toFixed(1)
    failures.push(`${file} blank line ratio ${pct}% is below ${MIN_BLANK_LINE_RATIO * 100}%`)
  }
}

function checkForbiddenTerms(file: string, content: string) {
  const lines = content.split(NL)
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    for (const rule of FORBIDDEN_PATTERNS) {
      rule.re.lastIndex = 0
      if (rule.re.test(line)) {
        failures.push(`${file}:${i + 1} forbidden term (${rule.label})`)
      }
    }
  }
}

function checkSourceFile(file: string, ext: string) {
  const raw = readFileSync(join(root, file), 'utf8')
  if (raw.includes(CR)) {
    failures.push(`${file} contains CR line endings (expected pure LF)`)
  }

  const normalized = raw.replaceAll(CR + NL, NL)
  const content = ext === '.zig' ? stripZlsBlock(normalized) : normalized
  const lineCount = content.endsWith(NL) ? content.split(NL).length - 1 : content.split(NL).length
  if (lineCount > MAX_FILE_LINES) {
    failures.push(`${file} is ${lineCount} lines (max ${MAX_FILE_LINES}); split by responsibility`)
  }

  checkBlankLineRatio(file, content)
  checkForbiddenTerms(file, content)

  if (ext === '.ts' || ext === '.cjs') {
    checkTsAst(file, content)
  } else if (ext === '.zig' || ext === '.c' || ext === '.h') {
    checkZigOrCFunctions(file, content, ext)
  }

  if (ext === '.ts' || ext === '.cjs' || ext === '.zig' || ext === '.c' || ext === '.h') {
    checkSingleLineBlocksAndIfs(file, content, ext, failures)
  }
}
function visit(dir: string) {
  for (const entry of readdirSync(join(root, dir), { withFileTypes: true })) {
    const file = dir ? `${dir}/${entry.name}` : entry.name
    if (entry.isDirectory()) {
      if (entry.name !== 'node_modules' && !ignored.has(file)) {
        visit(file)
      }
      continue
    }

    const ext = extname(entry.name).toLowerCase()
    if (scanOnly) {
      if (
        !file.endsWith('/rt-zls-hub.zig') &&
        !file.endsWith('/rt-embed.zig') &&
        (ext === '.ts' || ext === '.zig' || ext === '.c' || ext === '.h')
      ) {
        checkSourceFile(file, ext)
      }
      continue
    }

    const area = file.split('/')[0]
    const sample = area === 'examples' || file.startsWith('tests/fixtures/')
    const compat = area === 'compat'

    if (['.exe', '.obj', '.pdb', '.tmp', '.log', '.tsbuildinfo'].includes(ext)) {
      failures.push(`${file} belongs in .jex/tmp or dist`)
    } else if (compat) {
      if (ext === '.ts' || ext === '.cjs') {
        checkSourceFile(file, ext)
      } else if (ext !== '.json') {
        failures.push(`${file} in compat/ must be .json, .ts, or .cjs`)
      }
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
      if (file !== 'scripts/install.sh' && file !== 'scripts/install.ps1') {
        failures.push(`${file} must be a native Node .ts script`)
      }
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
      // Skip generated or build-manifest files for size/style checks.
    } else if (!sample && (ext === '.ts' || ext === '.zig' || ext === '.c' || ext === '.h')) {
      checkSourceFile(file, ext)
    }
  }
}

visit('')

if (warnings.length) {
  console.warn(`function length warnings (${warnings.length}):${NL}${warnings.join(NL)}`)
}

if (failures.length) {
  console.error(failures.join(NL))
  process.exitCode = 1
}
