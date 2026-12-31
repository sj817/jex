export const NL = String.fromCharCode(10)
export const CR = String.fromCharCode(13)
export const BS = String.fromCharCode(92)

const LOOKS_LIKE_STMT =
  /^(?:return|throw|break|continue|if|for|while|switch|try|catch|finally|const|let|var|await|yield|delete)\b/
const LOOKS_LIKE_TYPE_PROP = /^(?:readonly\s+)?(?:[A-Za-z_$][A-Za-z0-9_$]*\??|\[[^\]]+\])\s*:/
const TS_TYPE_BEFORE =
  /(?:^|\b)(?:type\s+\w+(?:<[^>]*>)?\s*=|interface\s+\w+|extends|implements|as)$/
const CHAINED_IF_RE = /\bif\s*\([^)]*\)\s*(?:\{\s*)?if\s*\(/

// Construct restricted term patterns dynamically to keep this script clean.
export const FORBIDDEN_PATTERNS: Array<{
  label: string
  re: RegExp
  allow?: (ctx: string) => boolean
}> = [
  { label: 'engine-tag-1', re: new RegExp(`\b${'V'}${'8'}\b`, 'g') },
  { label: 'runtime-tag-1', re: new RegExp(`\b${'B'}${'un'}\b`, 'g') },
  {
    label: 'runtime-tag-2',
    re: new RegExp(`\b${'b'}${'un'}(?!dle[A-Za-z0-9_]*)\b`, 'g'),
  },
  { label: 'tool-tag-1', re: new RegExp(`${'script'}${'c'}`, 'gi') },
  { label: 'tool-tag-2', re: new RegExp(`${'Porf'}${'for'}`, 'gi') },
  { label: 'engine-tag-2', re: new RegExp(`${'Irreg'}${'exp'}`, 'gi') },
  { label: 'engine-tag-3', re: new RegExp(`${'Turbo'}${'Fan'}`, 'gi') },
  { label: 'zh-tag-1', re: new RegExp(`${'对'}${'比'}`, 'g') },
  { label: 'zh-tag-2', re: new RegExp(`${'参'}${'考'}`, 'g') },
  { label: 'zh-tag-3', re: new RegExp(`${'社区'}${'做法'}`, 'g') },
]

export function stripZlsBlock(content: string): string {
  const begin = content.indexOf('// @jex-zls:begin')
  if (begin === -1) {
    return content
  }

  const end = content.indexOf('// @jex-zls:end', begin)
  if (end === -1) {
    return content
  }

  let after = end + '// @jex-zls:end'.length
  if (content[after] === NL) {
    after++
  }

  return content.slice(0, begin) + content.slice(after)
}

export interface ScanState {
  inBlockComment: boolean
  templateStack: number[]
}

export function stripCommentsAndStrings(line: string, ext: string, state: ScanState): string {
  let out = ''
  let i = 0
  const len = line.length

  while (i < len) {
    if (state.inBlockComment) {
      const end = line.indexOf('*/', i)
      if (end === -1) {
        return out
      }
      i = end + 2
      state.inBlockComment = false
      out += ' '
      continue
    }

    const inTemplateText =
      state.templateStack.length > 0 && state.templateStack[state.templateStack.length - 1] === 0
    if (inTemplateText) {
      if (line[i] === BS) {
        i += 2
        continue
      }
      if (line[i] === '$' && line[i + 1] === '{') {
        state.templateStack[state.templateStack.length - 1] = 1
        i += 2
        out += ' '
        continue
      }
      if (line[i] === '`') {
        state.templateStack.pop()
        out += '""'
      }
      i++
      continue
    }

    const ch = line[i]
    const next = line[i + 1]
    if (ch === '/' && next === '/') {
      break
    }
    if (ext === '.zig' && ch === BS && next === BS) {
      break
    }

    if (ch === '/' && next === '*') {
      const end = line.indexOf('*/', i + 2)
      if (end === -1) {
        state.inBlockComment = true
        break
      }
      i = end + 2
      out += ' '
      continue
    }

    if (state.templateStack.length > 0) {
      const top = state.templateStack.length - 1
      if (ch === '{') {
        state.templateStack[top]++
        out += ch
        i++
        continue
      }
      if (ch === '}') {
        state.templateStack[top]--
        out += ch
        i++
        continue
      }
    }

    if (ch === '`' && (ext === '.ts' || ext === '.cjs')) {
      state.templateStack.push(0)
      i++
      continue
    }

    if (ch === '"' || ch === "'") {
      const quote = ch
      i++
      while (i < len) {
        if (line[i] === BS) {
          i += 2
          continue
        }
        if (line[i] === quote) {
          i++
          break
        }
        i++
      }
      out += '""'
      continue
    }

    out += ch
    i++
  }

  return out
}

function isTsTypeBlock(before: string, inner: string): boolean {
  const b = before.trimEnd()
  if (TS_TYPE_BEFORE.test(b)) {
    return true
  }
  if (/[|&<:,]$/.test(b)) {
    return true
  }
  if (/\)\s*:\s*$/.test(b)) {
    return true
  }

  const parts = inner
    .split(';')
    .map((s) => s.trim())
    .filter(Boolean)
  if (!parts.length) {
    return true
  }

  return parts.every(
    (p) => LOOKS_LIKE_TYPE_PROP.test(p) && !LOOKS_LIKE_STMT.test(p) && !p.includes('='),
  )
}

function hasMultiStmtBrace(inner: string): boolean {
  let parens = 0
  let brackets = 0
  let braces = 0
  let semis = 0
  let lastSemi = -1

  for (let i = 0; i < inner.length; i++) {
    const ch = inner[i]
    if (ch === '(') {
      parens++
    } else if (ch === ')') {
      parens = Math.max(0, parens - 1)
    } else if (ch === '[') {
      brackets++
    } else if (ch === ']') {
      brackets = Math.max(0, brackets - 1)
    } else if (ch === '{') {
      braces++
    } else if (ch === '}') {
      braces = Math.max(0, braces - 1)
    } else if (ch === ';' && parens === 0 && brackets === 0 && braces === 0) {
      semis++
      lastSemi = i
    }
  }

  if (semis >= 2) {
    return true
  }

  return semis === 1 && inner.slice(lastSemi + 1).trim().length > 0
}

export function checkSingleLineBlocksAndIfs(
  file: string,
  content: string,
  ext: string,
  failures: string[],
) {
  const lines = content.split(NL)
  const state: ScanState = { inBlockComment: false, templateStack: [] }

  for (let idx = 0; idx < lines.length; idx++) {
    const clean = stripCommentsAndStrings(lines[idx], ext, state)
    if ((ext === '.zig' || ext === '.c' || ext === '.h') && CHAINED_IF_RE.test(clean)) {
      const withoutElseIf = clean.replace(/\belse\s+if\s*\(/g, 'else_if(')
      if (CHAINED_IF_RE.test(withoutElseIf)) {
        failures.push(`${file}:${idx + 1} avoid chained single-line if (...) if (...)`)
      }
    }

    if (!clean.includes('{') || !clean.includes('}') || !clean.includes(';')) {
      continue
    }

    const stack: number[] = []
    for (let i = 0; i < clean.length; i++) {
      const ch = clean[i]
      if (ch === '{') {
        stack.push(i)
        continue
      }
      if (ch !== '}') {
        continue
      }
      const start = stack.pop()
      if (start === undefined) {
        continue
      }
      const before = clean.slice(0, start)
      const inner = clean.slice(start + 1, i)
      if (!inner.includes(';')) {
        continue
      }
      if (ext === '.zig' && before.trimEnd().endsWith('.')) {
        continue
      }
      if ((ext === '.ts' || ext === '.cjs') && isTsTypeBlock(before, inner)) {
        continue
      }
      if (hasMultiStmtBrace(inner)) {
        failures.push(
          `${file}:${idx + 1} avoid packing multiple statements into one line { ...; ... }`,
        )
        break
      }
    }
  }
}
