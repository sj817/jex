const COLD_FN_PATTERNS: readonly RegExp[] = [
  /^fn entry\(\) ?V ?\{$/,
  /^fn runCleanup\(\) ?void ?\{$/,
  /^fn jex_init_chunk_\d+\(/,
]

const DEAD_TOP_FLOW_RE =
  /(var flow:Flow=\.\{\}; _=&flow;\nexit(\d+): \{) if\(flow\.kind!=\.normal\) break :exit\2;/g

const SHORT_HEX_ESCAPES: Readonly<Record<number, string>> = {
  9: '\\t',
  10: '\\n',
  13: '\\r',
  34: '\\"',
  92: '\\\\',
}

const BIN_OP_KW = new Set(['and', 'or', 'catch', 'orelse'])
const FN_META_BLOCK_RE = /const fn_meta = \[_\]CallStack\.Meta\{[\s\S]*?\n\};/
const FN_META_FILE_RE = /\.file = ("(?:\\.|[^"\\])*")/g

function isPrintableUnescapedAscii(byte: number): boolean {
  return byte >= 0x20 && byte <= 0x7e && byte !== 0x22 && byte !== 0x5c
}

function isHexDigit(ch: number): boolean {
  return (ch >= 0x30 && ch <= 0x39) || (ch >= 0x41 && ch <= 0x46) || (ch >= 0x61 && ch <= 0x66)
}

function isDigit(ch: number): boolean {
  return ch >= 0x30 && ch <= 0x39
}

function isWordChar(ch: number): boolean {
  return (
    (ch >= 0x30 && ch <= 0x39) ||
    (ch >= 0x41 && ch <= 0x5a) ||
    (ch >= 0x61 && ch <= 0x7a) ||
    ch === 0x5f ||
    ch === 0x40 ||
    ch === 0x24
  )
}

function isHorizSpace(ch: number): boolean {
  return ch === 0x20 || ch === 0x09
}

const OP_PAIRS: Readonly<Record<number, string>> = {
  33: '=',
  37: '=',
  38: '=',
  94: '=',
  124: '=',
  92: '\\',
  42: '%*=|',
  43: '%+=|',
  45: '%-=>|',
  46: '*.?',
  47: '*/=',
  60: '<=|',
  61: '=>',
  62: '>=',
}
function needsTokenSpace(prev: number, next: number): boolean {
  if (prev === 0 || next === 0) {
    return false
  }
  if (isWordChar(prev) && isWordChar(next)) {
    return true
  }
  if (isDigit(prev) && next === 0x2e) {
    return true
  }
  return OP_PAIRS[prev]?.includes(String.fromCharCode(next)) ?? false
}
function peekWord(line: string, start: number): string {
  let i = start
  while (i < line.length && isWordChar(line.charCodeAt(i))) {
    i++
  }
  return line.slice(start, i)
}
function unescapeDoubleQuotedString(src: string, start: number): { text: string; end: number } {
  const out: string[] = ['"']
  let i = start + 1
  while (i < src.length) {
    const c = src.charCodeAt(i)
    if (c === 0x5c && i + 1 < src.length) {
      const next = src.charCodeAt(i + 1)
      if (
        next === 0x78 &&
        i + 3 < src.length &&
        isHexDigit(src.charCodeAt(i + 2)) &&
        isHexDigit(src.charCodeAt(i + 3))
      ) {
        const byte = Number.parseInt(src.slice(i + 2, i + 4), 16)
        const shortEsc = SHORT_HEX_ESCAPES[byte]
        if (shortEsc !== undefined) {
          out.push(shortEsc)
          i += 4
          continue
        }
        if (isPrintableUnescapedAscii(byte)) {
          out.push(String.fromCharCode(byte))
          i += 4
          continue
        }
      }
      out.push(src.slice(i, i + 2))
      i += 2
      continue
    }
    if (c === 0x22) {
      out.push('"')
      return { text: out.join(''), end: i + 1 }
    }
    out.push(src[i] ?? '')
    i++
  }
  return { text: out.join(''), end: i }
}

function skipCharLiteral(src: string, start: number): { text: string; end: number } {
  let i = start + 1
  while (i < src.length) {
    const c = src.charCodeAt(i)
    if (c === 0x5c && i + 1 < src.length) {
      i += 2
      continue
    }
    if (c === 0x27) {
      return { text: src.slice(start, i + 1), end: i + 1 }
    }
    i++
  }
  return { text: src.slice(start, i), end: i }
}

function compactCodeLine(line: string): string {
  const out: string[] = []
  let i = 0
  let lastCode = 0
  let pendingSpace = false
  let mirrorSpace = false

  while (i < line.length) {
    const c = line.charCodeAt(i)
    if (isHorizSpace(c)) {
      pendingSpace = true
      i++
      continue
    }
    if (c === 0x2f && line.charCodeAt(i + 1) === 0x2f) {
      break
    }
    if (c === 0x5c && line.charCodeAt(i + 1) === 0x5c) {
      if (pendingSpace && needsTokenSpace(lastCode, c)) {
        out.push(' ')
      }
      out.push(line.slice(i))
      return out.join('')
    }
    if (pendingSpace) {
      const isBinKw = isWordChar(c) && BIN_OP_KW.has(peekWord(line, i))
      const isConcat = line.charCodeAt(i) === 0x2b && line.charCodeAt(i + 1) === 0x2b
      let tokEnd = i
      while (tokEnd < line.length && !isHorizSpace(line.charCodeAt(tokEnd))) {
        tokEnd++
      }
      const tokAtEol = tokEnd === line.length
      const isEolBinOp = tokAtEol && tokEnd - i <= 2 && '&|^+-*/%=<>!'.includes(line[i] ?? '')
      const keep: boolean =
        isConcat ||
        isEolBinOp ||
        mirrorSpace ||
        needsTokenSpace(lastCode, c) ||
        (isBinKw &&
          lastCode !== 0 &&
          lastCode !== 0x28 &&
          lastCode !== 0x5b &&
          lastCode !== 0x7b &&
          lastCode !== 0x2c &&
          lastCode !== 0x3b)
      if (keep) {
        out.push(' ')
      }
      mirrorSpace = keep && (!isWordChar(c) || isBinKw || isConcat)
      pendingSpace = false
    }
    if (c === 0x27) {
      const chLit = skipCharLiteral(line, i)
      out.push(chLit.text)
      i = chLit.end
      lastCode = 0x27
      continue
    }
    if (c === 0x22) {
      const strLit = unescapeDoubleQuotedString(line, i)
      out.push(strLit.text)
      i = strLit.end
      lastCode = 0x22
      continue
    }
    const start = i
    i++
    while (i < line.length) {
      const nc = line.charCodeAt(i)
      if (
        isHorizSpace(nc) ||
        nc === 0x22 ||
        nc === 0x27 ||
        (nc === 0x2f && line.charCodeAt(i + 1) === 0x2f) ||
        (nc === 0x5c && line.charCodeAt(i + 1) === 0x5c)
      ) {
        break
      }
      i++
    }
    const tok = line.slice(start, i)
    out.push(tok)
    if (BIN_OP_KW.has(tok)) {
      mirrorSpace = true
    }
    lastCode = line.charCodeAt(i - 1)
  }

  return out.join('')
}

function isColdOneShotHeader(trimmed: string): boolean {
  for (const re of COLD_FN_PATTERNS) {
    if (re.test(trimmed)) {
      return true
    }
  }
  return false
}

function hoistFnMetaFiles(zigSrc: string): string {
  const match = FN_META_BLOCK_RE.exec(zigSrc)
  if (!match) {
    return zigSrc
  }
  const block = match[0]
  const counts = new Map<string, number>()
  for (const m of block.matchAll(FN_META_FILE_RE)) {
    const lit = m[1]
    if (lit && lit.length >= 16) {
      counts.set(lit, (counts.get(lit) ?? 0) + 1)
    }
  }
  const aliases = new Map<string, string>()
  const decls: string[] = []
  let idx = 0
  for (const [lit, count] of counts) {
    const alias = `_fm${idx}`
    const savings = (lit.length - alias.length) * count - (alias.length + lit.length + 8)
    if (count >= 2 && savings > 0 && !zigSrc.includes(alias)) {
      aliases.set(lit, alias)
      decls.push(`const ${alias} = ${lit};`)
      idx++
    }
  }
  if (decls.length === 0) {
    return zigSrc
  }
  const newBlock = block.replace(FN_META_FILE_RE, (full: string, lit: string): string => {
    const alias = aliases.get(lit)
    return alias ? `.file = ${alias}` : full
  })
  return (
    zigSrc.slice(0, match.index) +
    decls.join('\n') +
    '\n' +
    newBlock +
    zigSrc.slice(match.index + block.length)
  )
}

const EXIT_REF_RE = /:exit(\d+)(?![0-9])/g

function stripDeadTopFlow(zigSrc: string): string {
  const exitRefCounts = new Map<string, number>()
  for (const m of zigSrc.matchAll(EXIT_REF_RE)) {
    if (m[1] !== undefined) {
      exitRefCounts.set(m[1], (exitRefCounts.get(m[1]) ?? 0) + 1)
    }
  }
  return zigSrc.replace(
    DEAD_TOP_FLOW_RE,
    (match: string, prefix: string, labelNum: string): string =>
      (exitRefCounts.get(labelNum) ?? 0) > 1 ? prefix : match,
  )
}

function compactLinesAndTokens(zigSrc: string): string {
  const rawLines = zigSrc.split('\n')
  const out: string[] = []
  let injectCold = false

  for (let i = 0; i < rawLines.length; i++) {
    const leadTrimmed = (rawLines[i] ?? '').trimStart()
    const isLineLiteral = leadTrimmed.startsWith('\\\\')
    const isDocComment = leadTrimmed.startsWith('///') || leadTrimmed.startsWith('//!')
    const trimmed = isLineLiteral ? leadTrimmed : leadTrimmed.trimEnd()
    if (trimmed.length === 0) {
      continue
    }
    if (trimmed.startsWith('//') && !isDocComment && !trimmed.startsWith('// @jex-fn-sec:')) {
      continue
    }
    if (injectCold) {
      injectCold = false
      if (
        !trimmed.startsWith('@branchHint(') &&
        !trimmed.startsWith('@setCold(') &&
        trimmed !== '}'
      ) {
        out.push('@branchHint(.cold);')
      }
    }
    if (isLineLiteral || isDocComment) {
      out.push(trimmed)
    } else {
      const compactedLine = compactCodeLine(trimmed)
      if (compactedLine.length > 0) {
        out.push(compactedLine)
      }
    }
    if (!isLineLiteral && !isDocComment && isColdOneShotHeader(trimmed)) {
      injectCold = true
    }
  }

  return `${out.join('\n')}\n`
}

export function compactGeneratedZig(zigSrc: string): string {
  if (zigSrc.length === 0) {
    return zigSrc
  }
  const normalized = zigSrc.replace(/\r\n/g, '\n')
  const prepared = stripDeadTopFlow(hoistFnMetaFiles(normalized))
  return compactLinesAndTokens(prepared)
}
