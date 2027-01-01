import type * as M from './marked-inline.ts'

export const RE_FENCE = /^ {0,3}(`{3,}|~{3,})([^\n]*)(?:\n|$)/

export const RE_TASK = /^\[([ xX])\][ \t]+/

export const RE_DEF =
  /^ {0,3}\[([^\]]+)\]:[ \t]*\n?[ \t]*<?([^\s>]+)>?(?:[ \t]+\n?[ \t]*(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*(?:\n|$)/

export const RE_HTML_BLK =
  /^ {0,3}(?:<!--[\s\S]*?-->|<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|script|search|section|style|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:\s|>|\/|$)[^\n]*)(?:\n|$)/i

export const RE_TBL_DELIM = /^ {0,3}\|?(?:[ \t]*:?-{1,}:?[ \t]*\|)+[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/

export const RE_TBL_SINGLE = /^ {0,3}\|[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/

export const RE_CRLF = /\r\n|\r/g

export const RE_WS_RUN = /\s+/g

export const RE_TBL_LEAD = /^\|/

export const RE_TBL_TRAIL = /(?<!\\)\|$/

export const RE_TBL_ESC = /\\\|/g

export const RE_NUL = /\0/g

export const isWsChar = (c: number): boolean =>
  c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11
export const isBlank = (s: string): boolean => {
  for (let i = 0; i < s.length; i++) {
    if (!isWsChar(s.charCodeAt(i))) {
      return false
    }
  }
  return true
}

export const sliceTrim = (s: string, a: number, b: number): string => {
  while (a < b && isWsChar(s.charCodeAt(a))) {
    a++
  }
  while (b > a && isWsChar(s.charCodeAt(b - 1))) {
    b--
  }
  return s.slice(a, b)
}

export const isFenceClose = (line: string, fc: number, minLen: number): boolean => {
  const len = line.length
  let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  if (k > 3 || k >= len || line.charCodeAt(k) !== fc) {
    return false
  }
  let n = 0
  while (k < len && line.charCodeAt(k) === fc) {
    k++
    n++
  }
  if (n < minLen) {
    return false
  }
  while (k < len && (line.charCodeAt(k) === 32 || line.charCodeAt(k) === 9)) {
    k++
  }
  return k === len
}

export const isIndented = (line: string): boolean =>
  line.length > 0 &&
  (line.charCodeAt(0) === 9 ||
    (line.length >= 4 &&
      line.charCodeAt(0) === 32 &&
      line.charCodeAt(1) === 32 &&
      line.charCodeAt(2) === 32 &&
      line.charCodeAt(3) === 32))

export const stripIndent = (line: string): string =>
  line.charCodeAt(0) === 9 ? line.slice(1) : line.slice(4)

export const isBq = (line: string): boolean => {
  let k = 0
  while (k < line.length && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  return k < 4 && k < line.length && line.charCodeAt(k) === 62
}

export const stripBq = (line: string): string => {
  let k = 0
  while (k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  k++
  if (k < line.length && line.charCodeAt(k) === 32) {
    k++
  }
  return line.slice(k)
}

export const isHrLine = (line: string): boolean => {
  const len = line.length
  let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  if (k > 3 || k >= len) {
    return false
  }
  const fc = line.charCodeAt(k)
  if (fc !== 45 && fc !== 42 && fc !== 95) {
    return false
  }
  let n = 0
  while (k < len) {
    const c = line.charCodeAt(k++)
    if (c === fc) {
      n++
    } else if (c !== 32 && c !== 9) {
      return false
    }
  }
  return n >= 3
}

export const matchListHead = (line: string): { indent: number; bullet: string } | null => {
  const len = line.length
  let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  if (k > 3 || k >= len) {
    return null
  }
  const c = line.charCodeAt(k)
  let bEnd = k
  if (c === 45 || c === 42 || c === 43) {
    bEnd = k + 1
  } else if (c >= 48 && c <= 57) {
    let d = k
    while (d < len && d - k < 9 && line.charCodeAt(d) >= 48 && line.charCodeAt(d) <= 57) {
      d++
    }
    if (d === len) {
      return null
    }
    const e = line.charCodeAt(d)
    if (e !== 46 && e !== 41) {
      return null
    }
    bEnd = d + 1
  } else {
    return null
  }
  let sp = bEnd
  while (sp < len && (line.charCodeAt(sp) === 32 || line.charCodeAt(sp) === 9)) {
    sp++
  }
  if (sp === bEnd && sp < len) {
    return null
  }
  return { indent: sp, bullet: line.slice(k, bEnd) }
}

export const matchSetext = (line: string): number => {
  const len = line.length
  let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  if (k > 3 || k >= len) {
    return 0
  }
  const fc = line.charCodeAt(k)
  if (fc !== 61 && fc !== 45) {
    return 0
  }
  while (k < len && line.charCodeAt(k) === fc) {
    k++
  }
  while (k < len && (line.charCodeAt(k) === 32 || line.charCodeAt(k) === 9)) {
    k++
  }
  if (k !== len) {
    return 0
  }
  return fc === 61 ? 1 : 2
}

export const matchAtx = (line: string): { depth: number; text: string } | null => {
  const len = line.length
  let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) {
    k++
  }
  if (k > 3 || k >= len || line.charCodeAt(k) !== 35) {
    return null
  }
  let h = 0
  while (k < len && line.charCodeAt(k) === 35 && h < 7) {
    k++
    h++
  }
  if (h > 6 || (k < len && line.charCodeAt(k) !== 32 && line.charCodeAt(k) !== 9)) {
    return null
  }
  let a = k
  while (a < len && (line.charCodeAt(a) === 32 || line.charCodeAt(a) === 9)) {
    a++
  }
  let b = len
  while (b > a && (line.charCodeAt(b - 1) === 32 || line.charCodeAt(b - 1) === 9)) {
    b--
  }
  let cEnd = b
  while (cEnd > a && line.charCodeAt(cEnd - 1) === 35) {
    cEnd--
  }
  if (
    cEnd < b &&
    (cEnd === a || line.charCodeAt(cEnd - 1) === 32 || line.charCodeAt(cEnd - 1) === 9)
  ) {
    b = cEnd
    while (b > a && (line.charCodeAt(b - 1) === 32 || line.charCodeAt(b - 1) === 9)) {
      b--
    }
  }
  return { depth: h, text: line.slice(a, b) }
}

export const isTableDelimFast = (line: string): boolean =>
  line.indexOf('-') >= 0 && (RE_TBL_DELIM.test(line) || RE_TBL_SINGLE.test(line))

export type Hit<T = M.Token> = { token: T; next: number }
export const getDefaults = (): M.MarkedOptions => ({
  async: false,
  breaks: false,
  extensions: null,
  gfm: true,
  hooks: null,
  pedantic: false,
  renderer: null,
  silent: false,
  tokenizer: null,
  walkTokens: null,
})

export const splitTableRow = (line: string): string[] => {
  if (line.indexOf('\\|') >= 0) {
    return line
      .trim()
      .replace(RE_TBL_LEAD, '')
      .replace(RE_TBL_TRAIL, '')
      .replace(RE_TBL_ESC, '\0')
      .split('|')
      .map((c) => c.replace(RE_NUL, '|').trim())
  }
  let a = 0
  let b = line.length
  while (a < b && isWsChar(line.charCodeAt(a))) {
    a++
  }
  while (b > a && isWsChar(line.charCodeAt(b - 1))) {
    b--
  }
  if (a < b && line.charCodeAt(a) === 124) {
    a++
  }
  if (b > a && line.charCodeAt(b - 1) === 124) {
    b--
  }
  const out: string[] = []
  let cs = a
  for (let i = a; i < b; i++) {
    if (line.charCodeAt(i) === 124) {
      out.push(sliceTrim(line, cs, i))
      cs = i + 1
    }
  }
  out.push(sliceTrim(line, cs, b))
  return out
}

export const parseAlign = (c: string): M.TableAlign => {
  const t = c.trim()
  const [l, r] = [t.startsWith(':'), t.endsWith(':')]
  if (l && r) {
    return 'center'
  }
  if (r) {
    return 'right'
  }
  return l ? 'left' : null
}

export const isTableDelim = isTableDelimFast
export const isBlockStart = (
  line: string,
  nextLine: string | undefined,
  opts: M.MarkedOptions,
): boolean => {
  const len = line.length
  if (len === 0) {
    return true
  }
  let ind = 0
  while (ind < len && line.charCodeAt(ind) === 32) {
    ind++
  }
  if (ind === len) {
    return true
  }
  const ch = line.charCodeAt(ind)
  if (isWsChar(ch)) {
    return isBlank(line)
  }
  if (ind > 3) {
    return false
  }
  if (ch === 35) {
    return matchAtx(line) !== null
  }
  if (ch === 96 || ch === 126) {
    return RE_FENCE.test(line)
  }
  if (ch === 62) {
    return true
  }
  if (ch === 45 || ch === 42 || ch === 95) {
    return isHrLine(line) || matchListHead(line) !== null
  }
  if (ch === 43 || (ch >= 48 && ch <= 57)) {
    return matchListHead(line) !== null
  }
  if (ch === 60) {
    return RE_HTML_BLK.test(line)
  }
  return Boolean(
    opts.gfm !== false &&
      nextLine !== undefined &&
      line.indexOf('|') >= 0 &&
      isTableDelim(nextLine),
  )
}
