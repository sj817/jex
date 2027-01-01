export const NL = String.fromCharCode(10)
export const CR = String.fromCharCode(13)
export const BS = String.fromCharCode(92)

export const MAX_ZIG_LINE_WIDTH = Number(process.env.JEX_MAX_ZIG_WIDTH || 110)
export const MAX_RETURN_IF_ELSE_WIDTH = 80
export const MAX_INLINE_IF_ELSE_WIDTH = 85

const LOOKS_LIKE_STMT =
  /^(?:return|throw|break|continue|if|for|while|switch|try|catch|finally|const|let|var|await|yield|delete)\b/
const LOOKS_LIKE_TYPE_PROP = /^(?:readonly\s+)?(?:[A-Za-z_$][A-Za-z0-9_$]*\??|\[[^\]]+\])\s*:/
const TS_TYPE_BEFORE =
  /(?:^|\b)(?:type\s+\w+(?:<[^>]*>)?\s*=|interface\s+\w+|extends|implements|as)$/
const CONTROL_FLOW_RE = /\b(?:if|else|switch|for|while|return)\b/
const ELSE_IF_RE = /\bif\b[\s\S]*\belse\s+if\b/
const ALL_IF_RE = /\bif\b/g
const RETURN_IF_RE = /\breturn\s+if\s*\(/
const IF_ELSE_RE = /\bif\s*\([\s\S]*\belse\b/
const URL_RE = /https?:\/\/\S+/g
const BYTE_ROW_RE = /^[sA-Za-z0-9_.,{}&*;:+'-[]()=<>|!]+$/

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

    if (ch === '"' || ch === '\x27') {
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
  if (TS_TYPE_BEFORE.test(b) || /[|&<:,]$/.test(b) || /\)\s*:\s*$/.test(b)) {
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

  return semis >= 2 || (semis === 1 && inner.slice(lastSemi + 1).trim().length > 0)
}

function extractLongestStringSpan(line: string): { start: number; end: number } | null {
  let best: { start: number; end: number } | null = null
  let i = 0

  while (i < line.length) {
    if (line[i] !== '"') {
      i++
      continue
    }
    const start = i
    i++
    while (i < line.length) {
      if (line[i] === BS) {
        i += 2
        continue
      }
      if (line[i] === '"') {
        i++
        break
      }
      i++
    }
    if (!best || i - start > best.end - best.start) {
      best = { start, end: i }
    }
  }

  return best
}

function isStaticByteTableRow(clean: string): boolean {
  const trimmed = clean.trim()
  if (!trimmed.includes(',') || trimmed.includes(';')) {
    return false
  }
  if (!BYTE_ROW_RE.test(trimmed)) {
    return false
  }
  const hits = trimmed.match(/(?:0x[0-9a-fA-F]+|\b\d+\b)/g)
  return Boolean(hits && hits.length >= 6)
}

function isExemptLongLine(rawLine: string, cleanLine: string): boolean {
  if (CONTROL_FLOW_RE.test(cleanLine)) {
    return false
  }

  const trimmed = rawLine.trim()
  if (trimmed.startsWith('//') && URL_RE.test(trimmed)) {
    if (rawLine.replace(URL_RE, '').length <= MAX_ZIG_LINE_WIDTH) {
      return true
    }
  }

  const strSpan = extractLongestStringSpan(rawLine)
  if (strSpan) {
    const inner = rawLine.slice(strSpan.start + 1, strSpan.end - 1)
    if (!inner.includes(' ') && rawLine.length - inner.length <= MAX_ZIG_LINE_WIDTH) {
      return true
    }
    if (URL_RE.test(inner) && rawLine.replace(URL_RE, '').length <= MAX_ZIG_LINE_WIDTH) {
      return true
    }
  }

  if (trimmed.startsWith(BS + BS)) {
    const payload = trimmed.slice(2).trim()
    if (!payload.includes(' ')) {
      return true
    }
    if (URL_RE.test(payload) && rawLine.replace(URL_RE, '').length <= MAX_ZIG_LINE_WIDTH) {
      return true
    }
  }

  return isStaticByteTableRow(cleanLine)
}
function hasNestedCallOrLogic(clean: string): boolean {
  const idx = clean.indexOf('return')
  if (idx === -1) {
    return false
  }
  const expr = clean.slice(idx)
  if (/\b(?:and|or)\b/.test(expr) || expr.includes('&&') || expr.includes('||')) {
    return true
  }

  let depth = 0
  let maxDepth = 0
  for (let i = 0; i < expr.length; i++) {
    if (expr[i] === '(') {
      depth++
      if (depth > maxDepth) {
        maxDepth = depth
      }
    } else if (expr[i] === ')') {
      depth = Math.max(0, depth - 1)
    }
  }
  if (maxDepth >= 2) {
    return true
  }

  const elseIdx = expr.indexOf('else')
  if (elseIdx !== -1 && expr.slice(elseIdx + 4).includes('(')) {
    return true
  }

  const ifEnd = expr.indexOf(')')
  return ifEnd !== -1 && elseIdx > ifEnd && expr.slice(ifEnd + 1, elseIdx).includes('(')
}

function checkRawZigStringLine(file: string, lineNo: number, rawLine: string, failures: string[]) {
  const trimmed = rawLine.trimStart()
  if (!trimmed.startsWith(BS + BS)) {
    return
  }

  const cleanPayload = stripCommentsAndStrings(trimmed.slice(2), '.zig', {
    inBlockComment: false,
    templateStack: [],
  })

  if (ELSE_IF_RE.test(cleanPayload)) {
    failures.push(`${file}:${lineNo} [rule4-raw-zig] single-line if ... else if in raw string`)
    return
  }

  let semis = 0
  for (let i = 0; i < cleanPayload.length; i++) {
    if (cleanPayload[i] === ';') {
      semis++
    }
  }
  if (cleanPayload.includes('{') && cleanPayload.includes('}') && semis >= 2) {
    failures.push(
      `${file}:${lineNo} [rule4-raw-zig] multi-statement brace (>=2 semicolons) in raw string`,
    )
  }
}

function checkZigLineRules(
  file: string,
  lineNo: number,
  raw: string,
  clean: string,
  failures: string[],
) {
  if (raw.length > MAX_ZIG_LINE_WIDTH && !isExemptLongLine(raw, clean)) {
    failures.push(
      `${file}:${lineNo} [rule1-width] line is ${raw.length} cols (max ${MAX_ZIG_LINE_WIDTH})`,
    )
  }

  const hasElseIf = ELSE_IF_RE.test(clean)
  const ifMatches = clean.match(ALL_IF_RE)
  const ifCount = ifMatches ? ifMatches.length : 0

  if (hasElseIf) {
    failures.push(`${file}:${lineNo} [rule2-else-if] single-line if ... else if`)
  } else if (ifCount >= 2) {
    failures.push(`${file}:${lineNo} [rule2-dual-if] ${ifCount} if keywords on one line`)
  } else if (RETURN_IF_RE.test(clean) && IF_ELSE_RE.test(clean)) {
    if (raw.length > MAX_RETURN_IF_ELSE_WIDTH || hasNestedCallOrLogic(clean)) {
      failures.push(
        `${file}:${lineNo} [rule3-return-if] crammed return if ... else (${raw.length} cols)`,
      )
    }
  } else if (IF_ELSE_RE.test(clean) && raw.length > MAX_INLINE_IF_ELSE_WIDTH) {
    failures.push(
      `${file}:${lineNo} [rule3-if-else] single-line if ... else is ${raw.length} cols (max ${MAX_INLINE_IF_ELSE_WIDTH})`,
    )
  }
}
export function checkSingleLineBlocksAndIfs(
  file: string,
  content: string,
  ext: string,
  failures: string[],
) {
  const lines = content.split(NL)
  const state: ScanState = { inBlockComment: false, templateStack: [] }
  const isZigOrC = ext === '.zig' || ext === '.c' || ext === '.h'
  const isCompilerZig = ext === '.zig' && file.includes('compiler/')

  for (let idx = 0; idx < lines.length; idx++) {
    const raw = lines[idx]
    const lineNo = idx + 1
    const clean = stripCommentsAndStrings(raw, ext, state)

    if (isCompilerZig) {
      checkRawZigStringLine(file, lineNo, raw, failures)
    }
    if (isZigOrC) {
      checkZigLineRules(file, lineNo, raw, clean, failures)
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
          `${file}:${lineNo} avoid packing multiple statements into one line { ...; ... }`,
        )
        break
      }
    }
  }
}
