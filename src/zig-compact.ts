const COLD_FN_PATTERNS: readonly RegExp[] = [/^fn entry\(\) V \{$/, /^fn runCleanup\(\) void \{$/]

const DEAD_TOP_FLOW_RE =
  /(var flow:Flow=\.\{\}; _=&flow;\nexit(\d+): \{) if\(flow\.kind!=\.normal\) break :exit\2;/g

function isPrintableUnescapedAscii(byte: number): boolean {
  return byte >= 0x20 && byte <= 0x7e && byte !== 0x22 && byte !== 0x5c
}

function isHexDigit(ch: number): boolean {
  return (ch >= 0x30 && ch <= 0x39) || (ch >= 0x41 && ch <= 0x46) || (ch >= 0x61 && ch <= 0x66)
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

function compactLineStrings(line: string): string {
  if (!line.includes('\\x')) return line
  const out: string[] = []
  let i = 0
  let segStart = 0
  while (i < line.length) {
    const c = line.charCodeAt(i)
    if (c === 0x2f && line.charCodeAt(i + 1) === 0x2f) break
    if (c === 0x5c && line.charCodeAt(i + 1) === 0x5c) break
    if (c === 0x27) {
      if (i > segStart) out.push(line.slice(segStart, i))
      const chLit = skipCharLiteral(line, i)
      out.push(chLit.text)
      i = chLit.end
      segStart = i
      continue
    }
    if (c === 0x22) {
      if (i > segStart) out.push(line.slice(segStart, i))
      const strLit = unescapeDoubleQuotedString(line, i)
      out.push(strLit.text)
      i = strLit.end
      segStart = i
      continue
    }
    i++
  }
  if (segStart === 0) return line
  if (segStart < line.length) out.push(line.slice(segStart))
  return out.join('')
}

function isColdOneShotHeader(trimmed: string): boolean {
  for (const re of COLD_FN_PATTERNS) {
    if (re.test(trimmed)) return true
  }
  return false
}

function compactLinesAndHints(zigSrc: string): string {
  const rawLines = zigSrc.split('\n')
  const out: string[] = []
  let injectCold = false

  for (let i = 0; i < rawLines.length; i++) {
    const leadTrimmed = (rawLines[i] ?? '').trimStart()
    const trimmed = leadTrimmed.startsWith('\\\\') ? leadTrimmed : leadTrimmed.trimEnd()
    if (trimmed.length === 0) continue
    if (trimmed.startsWith('//') && !trimmed.startsWith('///') && !trimmed.startsWith('//!')) {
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
    out.push(trimmed.includes('\\x') ? compactLineStrings(trimmed) : trimmed)
    if (isColdOneShotHeader(trimmed)) {
      injectCold = true
    }
  }

  return `${out.join('\n')}\n`
}

export function compactGeneratedZig(zigSrc: string): string {
  if (zigSrc.length === 0) return zigSrc
  const normalized = zigSrc.replace(/\r\n/g, '\n')
  const compacted = compactLinesAndHints(normalized)
  return compacted.replace(
    DEAD_TOP_FLOW_RE,
    (match: string, prefix: string, labelNum: string, offset: number, full: string): string => {
      const rest = full.slice(offset + match.length)
      return new RegExp(`:exit${labelNum}(?![0-9])`).test(rest) ? prefix : match
    },
  )
}
