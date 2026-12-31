import { parseFastHtml } from './marked-fast.ts'
import * as M from './marked-inline.ts'
export type * from './marked-inline.ts'
const RE_FENCE = /^ {0,3}(`{3,}|~{3,})([^\n]*)(?:\n|$)/
const RE_TASK = /^\[([ xX])\][ \t]+/
const RE_DEF =
  /^ {0,3}\[([^\]]+)\]:[ \t]*\n?[ \t]*<?([^\s>]+)>?(?:[ \t]+\n?[ \t]*(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*(?:\n|$)/
const RE_HTML_BLK =
  /^ {0,3}(?:<!--[\s\S]*?-->|<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|script|search|section|style|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:\s|>|\/|$)[^\n]*)(?:\n|$)/i
const RE_TBL_DELIM = /^ {0,3}\|?(?:[ \t]*:?-{1,}:?[ \t]*\|)+[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/
const RE_TBL_SINGLE = /^ {0,3}\|[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/
const RE_CRLF = /\r\n|\r/g
const RE_WS_RUN = /\s+/g
const RE_TBL_LEAD = /^\|/
const RE_TBL_TRAIL = /(?<!\\)\|$/
const RE_TBL_ESC = /\\\|/g
const RE_NUL = /\0/g
const isWsChar = (c: number): boolean => c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11
const isBlank = (s: string): boolean => { for (let i = 0; i < s.length; i++) if (!isWsChar(s.charCodeAt(i))) return false; return true }
const sliceTrim = (s: string, a: number, b: number): string => {
  while (a < b && isWsChar(s.charCodeAt(a))) a++
  while (b > a && isWsChar(s.charCodeAt(b - 1))) b--
  return s.slice(a, b)
}
const isFenceClose = (line: string, fc: number, minLen: number): boolean => {
  const len = line.length; let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) k++
  if (k > 3 || k >= len || line.charCodeAt(k) !== fc) return false
  let n = 0; while (k < len && line.charCodeAt(k) === fc) { k++; n++ }
  if (n < minLen) return false
  while (k < len && (line.charCodeAt(k) === 32 || line.charCodeAt(k) === 9)) k++
  return k === len
}
const isIndented = (line: string): boolean => line.length > 0 && (line.charCodeAt(0) === 9 || (line.length >= 4 && line.charCodeAt(0) === 32 && line.charCodeAt(1) === 32 && line.charCodeAt(2) === 32 && line.charCodeAt(3) === 32))
const stripIndent = (line: string): string => line.charCodeAt(0) === 9 ? line.slice(1) : line.slice(4)
const isBq = (line: string): boolean => { let k = 0; while (k < line.length && k < 4 && line.charCodeAt(k) === 32) k++; return k < 4 && k < line.length && line.charCodeAt(k) === 62 }
const stripBq = (line: string): string => { let k = 0; while (k < 4 && line.charCodeAt(k) === 32) k++; k++; if (k < line.length && line.charCodeAt(k) === 32) k++; return line.slice(k) }
const isHrLine = (line: string): boolean => {
  const len = line.length; let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) k++
  if (k > 3 || k >= len) return false
  const fc = line.charCodeAt(k); if (fc !== 45 && fc !== 42 && fc !== 95) return false
  let n = 0; while (k < len) { const c = line.charCodeAt(k++); if (c === fc) n++; else if (c !== 32 && c !== 9) return false }
  return n >= 3
}
const matchListHead = (line: string): { indent: number; bullet: string } | null => {
  const len = line.length; let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) k++
  if (k > 3 || k >= len) return null
  const c = line.charCodeAt(k); let bEnd = k
  if (c === 45 || c === 42 || c === 43) bEnd = k + 1
  else if (c >= 48 && c <= 57) {
    let d = k; while (d < len && d - k < 9 && line.charCodeAt(d) >= 48 && line.charCodeAt(d) <= 57) d++
    if (d === len) return null
    const e = line.charCodeAt(d); if (e !== 46 && e !== 41) return null
    bEnd = d + 1
  } else return null
  let sp = bEnd; while (sp < len && (line.charCodeAt(sp) === 32 || line.charCodeAt(sp) === 9)) sp++
  if (sp === bEnd && sp < len) return null
  return { indent: sp, bullet: line.slice(k, bEnd) }
}
const matchSetext = (line: string): number => {
  const len = line.length; let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) k++
  if (k > 3 || k >= len) return 0
  const fc = line.charCodeAt(k); if (fc !== 61 && fc !== 45) return 0
  while (k < len && line.charCodeAt(k) === fc) k++
  while (k < len && (line.charCodeAt(k) === 32 || line.charCodeAt(k) === 9)) k++
  return k === len ? (fc === 61 ? 1 : 2) : 0
}
const matchAtx = (line: string): { depth: number; text: string } | null => {
  const len = line.length; let k = 0
  while (k < len && k < 4 && line.charCodeAt(k) === 32) k++
  if (k > 3 || k >= len || line.charCodeAt(k) !== 35) return null
  let h = 0; while (k < len && line.charCodeAt(k) === 35 && h < 7) { k++; h++ }
  if (h > 6 || (k < len && line.charCodeAt(k) !== 32 && line.charCodeAt(k) !== 9)) return null
  let a = k; while (a < len && (line.charCodeAt(a) === 32 || line.charCodeAt(a) === 9)) a++
  let b = len; while (b > a && (line.charCodeAt(b - 1) === 32 || line.charCodeAt(b - 1) === 9)) b--
  let cEnd = b; while (cEnd > a && line.charCodeAt(cEnd - 1) === 35) cEnd--
  if (cEnd < b && (cEnd === a || line.charCodeAt(cEnd - 1) === 32 || line.charCodeAt(cEnd - 1) === 9)) {
    b = cEnd; while (b > a && (line.charCodeAt(b - 1) === 32 || line.charCodeAt(b - 1) === 9)) b--
  }
  return { depth: h, text: line.slice(a, b) }
}
const isTableDelimFast = (line: string): boolean => line.indexOf("-") >= 0 && (RE_TBL_DELIM.test(line) || RE_TBL_SINGLE.test(line))
type Hit<T = M.Token> = { token: T; next: number }
export const getDefaults = (): M.MarkedOptions => ({ async: false, breaks: false, extensions: null, gfm: true, hooks: null, pedantic: false, renderer: null, silent: false, tokenizer: null, walkTokens: null })
const splitTableRow = (line: string): string[] => {
  if (line.indexOf("\\|") >= 0) {
    return line.trim().replace(RE_TBL_LEAD, '').replace(RE_TBL_TRAIL, '').replace(RE_TBL_ESC, '\0').split('|').map((c) => c.replace(RE_NUL, '|').trim())
  }
  let a = 0; let b = line.length
  while (a < b && isWsChar(line.charCodeAt(a))) a++
  while (b > a && isWsChar(line.charCodeAt(b - 1))) b--
  if (a < b && line.charCodeAt(a) === 124) a++
  if (b > a && line.charCodeAt(b - 1) === 124) b--
  const out: string[] = []
  let cs = a
  for (let i = a; i < b; i++) if (line.charCodeAt(i) === 124) { out.push(sliceTrim(line, cs, i)); cs = i + 1 }
  out.push(sliceTrim(line, cs, b))
  return out
}
const parseAlign = (c: string): M.TableAlign => {
  const t = c.trim()
  const [l, r] = [t.startsWith(':'), t.endsWith(':')]
  return l && r ? 'center' : r ? 'right' : l ? 'left' : null
}
const isTableDelim = isTableDelimFast
const isBlockStart = (line: string, nextLine: string | undefined, opts: M.MarkedOptions): boolean => {
  const len = line.length
  if (len === 0) return true
  let ind = 0
  while (ind < len && line.charCodeAt(ind) === 32) ind++
  if (ind === len) return true
  const ch = line.charCodeAt(ind)
  if (isWsChar(ch)) return isBlank(line)
  if (ind > 3) return false
  if (ch === 35) return matchAtx(line) !== null
  if (ch === 96 || ch === 126) return RE_FENCE.test(line)
  if (ch === 62) return true
  if (ch === 45 || ch === 42 || ch === 95) return isHrLine(line) || matchListHead(line) !== null
  if (ch === 43 || (ch >= 48 && ch <= 57)) return matchListHead(line) !== null
  if (ch === 60) return RE_HTML_BLK.test(line)
  return Boolean(opts.gfm !== false && nextLine !== undefined && line.indexOf('|') >= 0 && isTableDelim(nextLine))
}
function matchFenced(lines: string[], start: number): Hit<M.CodeToken> | null {
  const open = RE_FENCE.exec(lines[start])
  if (!open) return null
  const [fence, info] = [open[1], open[2].trim()]
  if (fence[0] === '`' && info.includes('`')) return null
  const lang = info ? M.unescapeBackslash(info.split(RE_WS_RUN)[0]) : ''
  const fc = fence.charCodeAt(0); const minLen = fence.length
  let i = start + 1
  while (i < lines.length && !isFenceClose(lines[i], fc, minLen)) i++
  const end = i < lines.length ? i + 1 : i
  const raw = lines.slice(start, end).join('\n')
  const text = lines.slice(start + 1, i).join('\n')
  return { token: { type: 'code', raw, lang: lang || undefined, text }, next: end }
}
function matchIndented(lines: string[], start: number): Hit<M.CodeToken> | null {
  if (!isIndented(lines[start])) return null
  let i = start; let last = start
  while (i < lines.length) { if (isIndented(lines[i])) last = i++; else if (isBlank(lines[i])) i++; else break }
  const sl = lines.slice(start, last + 1)
  const parts: string[] = []
  for (let k = 0; k < sl.length; k++) parts.push(isIndented(sl[k]) ? stripIndent(sl[k]) : sl[k])
  return { token: { type: 'code', raw: sl.join('\n'), codeBlockStyle: 'indented', text: parts.join('\n') }, next: last + 1 }
}
function matchBlockquote(lines: string[], start: number, opts: M.MarkedOptions, links: M.Links): Hit<M.BlockquoteToken> | null {
  if (!isBq(lines[start])) return null
  let i = start
  const inner: string[] = []
  while (i < lines.length) {
    if (isBq(lines[i])) inner.push(stripBq(lines[i++]))
    else if (
      lines[i].trim() &&
      inner.length > 0 &&
      inner[inner.length - 1].trim() &&
      !isBlockStart(lines[i], lines[i + 1], opts)
    )
      inner.push(lines[i++])
    else break
  }
  const [raw, text] = [lines.slice(start, i).join('\n'), inner.join('\n')]
  return { token: { type: 'blockquote', raw, text, tokens: lexBlockLines(inner, opts, links) }, next: i }
}
function matchTable(lines: string[], start: number, opts: M.MarkedOptions): Hit<M.TableToken> | null {
  if (opts.gfm === false || start + 1 >= lines.length) return null
  const [head, delim] = [lines[start], lines[start + 1]]
  if (!head.includes('|') || !isTableDelimFast(delim)) return null
  const [hRaw, dRaw] = [splitTableRow(head), splitTableRow(delim)]
  if (hRaw.length !== dRaw.length) return null
  const align = dRaw.map(parseAlign)
  const cell = (text: string, c: number, header: boolean): M.TableCell => ({ text, tokens: [], header, align: align[c] })
  const header = hRaw.map((t, idx) => cell(t, idx, true))
  const rows: M.TableCell[][] = []
  let i = start + 2
  while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
    if (matchAtx(lines[i]) || RE_FENCE.test(lines[i]) || isHrLine(lines[i])) break
    const cs = splitTableRow(lines[i++])
    rows.push(header.map((_, c) => cell(cs[c] ?? '', c, false)))
  }
  return {
    token: { type: 'table', raw: lines.slice(start, i).join('\n'), align, header, rows },
    next: i,
  }
}
const sameBullet = (a: string, b: string) =>
  a.length > 1 === b.length > 1 && (a.length > 1 ? a[a.length - 1] === b[b.length - 1] : a === b)
function scanListItem(lines: string[], start: number, indent: number, bullet: string, opts: M.MarkedOptions): { raw: string[]; body: string[]; hadBlank: boolean; looseNext: boolean; next: number } {
  const raw = [lines[start]]
  const body = [lines[start].slice(indent)]
  let hadBlank = false
  let looseNext = false
  let i = start + 1
  while (i < lines.length) {
    if (!lines[i].trim()) {
      let peek = i + 1
      while (peek < lines.length && !lines[peek].trim()) peek++
      if (peek >= lines.length) break
      const nl = lines[peek]
      const nm = matchListHead(nl)
      if (nl.length - nl.trimStart().length >= indent) {
        for (let k = i; k < peek; k++) {
          raw.push(lines[k])
          body.push('')
        }
        hadBlank = true
        i = peek
        continue
      }
      if (nm && !isHrLine(nl) && sameBullet(bullet, nm.bullet)) {
        looseNext = true
        i = peek
      }
      break
    }
    if (isHrLine(lines[i])) break
    const curInd = lines[i].length - lines[i].trimStart().length
    const nm = matchListHead(lines[i])
    if (curInd < indent && nm && sameBullet(bullet, nm.bullet)) break
    if (curInd >= indent) {
      raw.push(lines[i])
      body.push(lines[i++].slice(indent))
    } else if (!isBlockStart(lines[i], lines[i + 1], opts)) {
      raw.push(lines[i])
      body.push(lines[i++].trimStart())
    } else break
  }
  return { raw, body, hadBlank, looseNext, next: i }
}
function buildListItem(rawText: string, bodyLines: string[], loose: boolean, opts: M.MarkedOptions, links: M.Links): M.ListItemToken {
  const work = [...bodyLines]
  const tm = opts.gfm !== false ? RE_TASK.exec(work[0] ?? '') : null
  const checked = tm ? tm[1].toLowerCase() === 'x' : undefined
  if (tm) work[0] = (work[0] ?? '').slice(tm[0].length)
  const tokens: M.Token[] = tm ? [{ type: 'checkbox', raw: tm[0], checked: Boolean(checked) }] : []
  for (const b of lexBlockLines(work, opts, links)) {
    if (!loose && b.type === 'paragraph') {
      tokens.push({ type: 'text', raw: b.raw, text: b.text, tokens: [] })
    } else if (b.type !== 'space') tokens.push(b)
  }
  const item: M.ListItemToken = {
    type: 'list_item',
    raw: rawText,
    task: Boolean(tm),
    loose,
    text: work.join('\n'),
    tokens,
  }
  if (tm) item.checked = checked
  return item
}
function matchList(lines: string[], start: number, opts: M.MarkedOptions, links: M.Links): Hit<M.ListToken> | null {
  const first = matchListHead(lines[start])
  if (!first || isHrLine(lines[start])) return null
  const bullet = first.bullet; const ordered = bullet.length > 1
  const scanned: { start: number; body: string[] }[] = []; let i = start; let loose = false
  while (i < lines.length && !isHrLine(lines[i])) {
    const m = matchListHead(lines[i]); if (!m || !sameBullet(bullet, m.bullet)) break
    const res = scanListItem(lines, i, m.indent, bullet, opts)
    if (res.hadBlank || res.looseNext) loose = true
    scanned.push({ start: i, body: res.body }); i = res.next
  }
  const items = scanned.map((it, idx) => {
    const hasNext = idx + 1 < scanned.length
    const endLine = hasNext ? scanned[idx + 1].start : i
    const itemRaw = lines.slice(it.start, endLine).join('\n') + (hasNext ? '\n' : '')
    return buildListItem(itemRaw, it.body, loose, opts, links)
  })
  const startNum: number | '' = ordered ? Number.parseInt(bullet.slice(0, -1), 10) : ''
  return {
    token: {
      type: 'list',
      raw: lines.slice(start, i).join('\n'),
      ordered,
      start: startNum,
      loose,
      items,
    },
    next: i,
  }
}
function matchParaOrSetext(lines: string[], start: number, opts: M.MarkedOptions): Hit<M.HeadingToken | M.ParagraphToken> {
  let i = start + 1
  while (i < lines.length) {
    const se = matchSetext(lines[i])
    if (se) {
      const raw = lines.slice(start, i + 1).join('\n'); const text = lines.slice(start, i).join('\n').trim()
      return { token: { type: 'heading', raw, depth: se, text, tokens: [] }, next: i + 1 }
    }
    if (isBlockStart(lines[i], lines[i + 1], opts)) break
    i++
  }
  const raw = lines.slice(start, i).join('\n')
  return { token: { type: 'paragraph', raw, text: raw.trim(), tokens: [] }, next: i }
}
function lexNextBlock(lines: string[], i: number, opts: M.MarkedOptions, links: M.Links): Hit {
  const line = lines[i]
  const len = line.length
  let ind = 0
  while (ind < len && line.charCodeAt(ind) === 32) ind++
  if (ind === len || (isWsChar(line.charCodeAt(ind)) && isBlank(line))) {
    let j = i + 1
    while (j < lines.length && isBlank(lines[j])) j++
    return { token: { type: 'space', raw: '\n'.repeat(j - i + 1) }, next: j }
  }
  const ch = line.charCodeAt(ind)
  if (ind < 4 && line.charCodeAt(0) !== 9) {
    if (ch === 96 || ch === 126) { const h = matchFenced(lines, i); if (h) return h }
    else if (ch === 62) { const h = matchBlockquote(lines, i, opts, links); if (h) return h }
    else if (ch === 45 || ch === 42 || ch === 95) {
      const h = matchList(lines, i, opts, links); if (h) return h
      if (isHrLine(line)) return { token: { type: 'hr', raw: line }, next: i + 1 }
    } else if (ch === 43 || (ch >= 48 && ch <= 57)) {
      const h = matchList(lines, i, opts, links); if (h) return h
    } else if (ch === 35) {
      const atx = matchAtx(line)
      if (atx) return { token: { type: 'heading', raw: line, depth: atx.depth, text: atx.text, tokens: [] }, next: i + 1 }
    } else if (ch === 91) {
      const def = RE_DEF.exec(line)
      if (def) {
        const tag = def[1].trim().replace(RE_WS_RUN, ' ').toLowerCase()
        const href = M.unescapeBackslash(def[2])
        const title = def[3] ?? def[4] ?? def[5] ?? ''
        if (!links[tag]) links[tag] = { href, title: title || null }
        return { token: { type: 'def', raw: line, tag, href, title }, next: i + 1 }
      }
    }
    if (opts.gfm !== false && i + 1 < lines.length && line.indexOf('|') >= 0) {
      const tbl = matchTable(lines, i, opts); if (tbl) return tbl
    }
    if (ch === 60 && RE_HTML_BLK.test(line)) {
      let j = i + 1; while (j < lines.length && !isBlank(lines[j])) j++
      const raw = lines.slice(i, j).join('\n')
      return { token: { type: 'html', raw, block: true, pre: false, text: raw + '\n' }, next: j }
    }
  }
  return matchIndented(lines, i) ?? matchParaOrSetext(lines, i, opts)
}
function lexBlockLines(lines: string[], opts: M.MarkedOptions, links: M.Links): M.Token[] {
  const tokens: M.Token[] = []
  for (let i = 0; i < lines.length; ) {
    const hit = lexNextBlock(lines, i, opts, links)
    tokens.push(hit.token)
    i = hit.next
  }
  return tokens
}
function populateInline(tokens: M.Token[], opts: M.MarkedOptions, links: M.Links): void {
  const fill = (s: string) => M.lexInlineTokens(s, opts, links)
  for (const t of tokens) {
    if (t.type === 'heading' || t.type === 'paragraph' || (t.type === 'text' && t.tokens))
      t.tokens = fill(t.text)
    else if (t.type === 'blockquote') populateInline(t.tokens, opts, links)
    else if (t.type === 'list') for (const it of t.items) populateInline(it.tokens, opts, links)
    else if (t.type === 'table') {
      for (const c of t.header) c.tokens = fill(c.text)
      for (const row of t.rows) for (const c of row) c.tokens = fill(c.text)
    }
  }
}
export class Lexer {
  options: M.MarkedOptions
  constructor(options?: M.MarkedOptions) {
    this.options = { ...getDefaults(), ...(options ?? {}) }
  }
  static lex = (s: string, o?: M.MarkedOptions) => new Lexer(o).lex(s)
  static lexInline = (s: string, o?: M.MarkedOptions) => new Lexer(o).inlineTokens(s)
  lex(src: string): M.TokensList {
    const clean = src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src
    const links: M.Links = {}
    const list = (
      clean ? lexBlockLines(clean.split('\n'), this.options, links) : []
    ) as M.TokensList
    populateInline(list, this.options, links)
    list.links = links
    return list
  }
  inlineTokens(src: string): M.Token[] {
    return M.lexInlineTokens(src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src, this.options, {})
  }
}
function renderDefaultBlock(t: M.Token, ctx: M.RenderCtx, _r: Renderer): string {
  const out: string[] = []; renderBlockInto(t, ctx, out); return out.length === 1 ? out[0] : out.join('')
}
function pushInlines(ts: M.Token[], ctx: M.RenderCtx, out: string[]): void {
  for (let i = 0; i < ts.length; i++) M.renderInlineInto(ts[i], ctx, out)
}
function renderBlockInto(t: M.Token, ctx: M.RenderCtx, out: string[]): void {
  const ty = t.type; if (ty === 'space' || ty === 'def') return
  if (ty === 'hr') { out.push('<hr>\n'); return }
  if (ty === 'heading') {
    out.push(`<h${t.depth}>`); pushInlines(t.tokens, ctx, out); out.push(`</h${t.depth}>
`); return
  }
  if (ty === 'code') {
    out.push('<pre><code')
    if (t.lang) { out.push(' class="language-'); M.escapeHtmlInto(t.lang, true, out); out.push('"') }
    out.push('>')
    if (t.escaped) out.push(t.text); else M.escapeHtmlInto(t.text, true, out)
    out.push(t.text ? '\n</code></pre>\n' : '</code></pre>\n'); return
  }
  if (ty === 'blockquote') { out.push('<blockquote>\n'); for (let i = 0; i < t.tokens.length; i++) renderBlockInto(t.tokens[i], ctx, out); out.push('</blockquote>\n'); return }
  if (ty === 'html') { out.push(t.text); return }
  if (ty === 'paragraph') { out.push('<p>'); pushInlines(t.tokens, ctx, out); out.push('</p>\n'); return }
  if (ty === 'text') { if (t.tokens) pushInlines(t.tokens, ctx, out); else M.escapeHtmlInto(t.text, false, out); return }
  if (ty === 'checkbox') { out.push(t.checked ? '<input checked="" disabled="" type="checkbox">' : '<input disabled="" type="checkbox">'); return }
  if (ty === 'list') {
    const tag = t.ordered ? 'ol' : 'ul'
    const start = t.ordered && t.start !== 1 && t.start !== "" ? ` start="${t.start}"` : ""
    out.push(`<${tag}${start}>\n`)
    for (let i = 0; i < t.items.length; i++) {
      out.push('<li>')
      const it = t.items[i].tokens
      for (let k = 0; k < it.length; k++) { renderBlockInto(it[k], ctx, out); if (it[k].type === 'checkbox') out.push(' ') }
      out.push('</li>\n')
    }
    out.push(`</${tag}>\n`); return
  }
  if (ty === 'table') {
    out.push('<table>\n<thead>\n<tr>\n')
    const hc = t.header
    for (let c = 0; c < hc.length; c++) {
      const al = hc[c].align ? ` align="${hc[c].align}"` : ""
      out.push(`<th${al}>`); pushInlines(hc[c].tokens, ctx, out); out.push('</th>\n')
    }
    out.push('</tr>\n</thead>\n')
    if (t.rows.length > 0) {
      out.push('<tbody>')
      for (let i = 0; i < t.rows.length; i++) {
        out.push('<tr>\n'); const row = t.rows[i]
        for (let c = 0; c < row.length; c++) {
          const al = row[c].align ? ` align="${row[c].align}"` : ""
          out.push(`<td${al}>`); pushInlines(row[c].tokens, ctx, out); out.push('</td>\n')
        }
        out.push('</tr>\n')
      }
      out.push('</tbody>')
    }
    out.push('</table>\n')
  }
}
type DynOv = Record<string, ((this: M.RenderCtx, arg: unknown) => string | false) | undefined>
export class Renderer {
  options: M.MarkedOptions; private overrides: DynOv; hasOverrides: boolean
  constructor(options?: M.MarkedOptions) {
    this.options = options ? { ...getDefaults(), ...options } : getDefaults()
    const ov = options?.renderer; this.overrides = ov ? ({ ...ov } as DynOv) : {}
    this.hasOverrides = Boolean(ov && Object.keys(this.overrides).length > 0)
  }
  private callOv(key: string, ctx: M.RenderCtx, arg: unknown, fb: () => string): string {
    const fn = this.overrides[key]; const res = fn ? fn.call(ctx, arg) : false
    return res !== false ? res : fb()
  }
  renderBlock(token: M.Token, ctx: M.RenderCtx): string {
    return this.hasOverrides ? this.callOv(token.type, ctx, token, () => renderDefaultBlock(token, ctx, this)) : renderDefaultBlock(token, ctx, this)
  }
  renderListItem(item: M.ListItemToken, ctx: M.RenderCtx): string {
    const def = () => {
      const n = item.tokens.length
      if (n === 1) { const tk = item.tokens[0]; return `<li>${this.hasOverrides ? this.renderBlock(tk, ctx) : renderDefaultBlock(tk, ctx, this)}${tk.type === 'checkbox' ? ' ' : ''}</li>\n` }
      const parts: string[] = []
      for (let i = 0; i < n; i++) { const tk = item.tokens[i]; parts.push(this.hasOverrides ? this.renderBlock(tk, ctx) : renderDefaultBlock(tk, ctx, this)); if (tk.type === 'checkbox') parts.push(' ') }
      return `<li>${parts.join('')}</li>\n`
    }
    return this.hasOverrides ? this.callOv('listitem', ctx, item, def) : def()
  }
  renderTableRow(text: string, ctx: M.RenderCtx): string {
    return this.hasOverrides ? this.callOv('tablerow', ctx, { text }, () => `<tr>\n${text}</tr>\n`) : `<tr>\n${text}</tr>\n`
  }
  renderTableCell(cell: M.TableCell, ctx: M.RenderCtx): string {
    const def = () => { const tag = cell.header ? 'th' : 'td'; const align = cell.align ? ` align="${cell.align}"` : ''; return `<${tag}${align}>${ctx.parser.parseInline(cell.tokens)}</${tag}>\n` }
    return this.hasOverrides ? this.callOv('tablecell', ctx, cell, def) : def()
  }
  renderInline(token: M.Token, ctx: M.RenderCtx): string {
    return this.hasOverrides ? this.callOv(token.type === 'escape' ? 'text' : token.type, ctx, token, () => M.renderDefaultInline(token, ctx)) : M.renderDefaultInline(token, ctx)
  }
}
export class Parser implements M.ParserHandle {
  options: M.MarkedOptions; renderer: Renderer
  constructor(options?: M.MarkedOptions) {
    this.options = options ? { ...getDefaults(), ...options } : getDefaults()
    this.renderer = new Renderer(this.options)
  }
  static parse = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parse(t)
  static parseInline = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parseInline(t)
  parse(tokens: M.Token[]): string {
    const n = tokens.length; if (n === 0) return ''
    const r = this.renderer; const ctx: M.RenderCtx = { options: this.options, parser: this }
    const parts: string[] = []
    if (!r.hasOverrides) { for (let i = 0; i < n; i++) renderBlockInto(tokens[i], ctx, parts) }
    else { for (let i = 0; i < n; i++) parts.push(r.renderBlock(tokens[i], ctx)) }
    return parts.join('')
  }
  parseInline(tokens: M.Token[]): string {
    const n = tokens.length; if (n === 0) return ''
    const r = this.renderer; const ctx: M.RenderCtx = { options: this.options, parser: this }
    const parts: string[] = []
    if (!r.hasOverrides) { for (let i = 0; i < n; i++) M.renderInlineInto(tokens[i], ctx, parts) }
    else { for (let i = 0; i < n; i++) parts.push(r.renderInline(tokens[i], ctx)) }
    return parts.join('')
  }
}
export class Marked {
  defaults: M.MarkedOptions
  constructor(...args: M.MarkedExtension[]) {
    this.defaults = getDefaults()
    if (args.length > 0) this.use(...args)
  }
  use(...args: M.MarkedExtension[]): this {
    for (const ext of args) {
      if (!ext) continue
      const renderer = ext.renderer
        ? { ...(this.defaults.renderer ?? {}), ...ext.renderer }
        : this.defaults.renderer
      Object.assign(this.defaults, ext, { renderer })
    }
    return this
  }
  setOptions(opt: M.MarkedOptions): this {
    Object.assign(this.defaults, opt)
    return this
  }
  walkTokens(tokens: M.Token[], callback: (token: M.Token) => void): void {
    walkTokens(tokens, callback)
  }
  lexer(src: string, options?: M.MarkedOptions): M.TokensList {
    return Lexer.lex(src, { ...this.defaults, ...(options ?? {}) })
  }
  parser(tokens: M.Token[], options?: M.MarkedOptions): string {
    return Parser.parse(tokens, { ...this.defaults, ...(options ?? {}) })
  }
  parse(src: string, options?: M.MarkedOptions | null): string {
    const opts = options ? { ...this.defaults, ...options } : this.defaults
    if (!opts.renderer && !opts.hooks && !opts.walkTokens && !opts.extensions && !opts.tokenizer && !opts.async) {
      return parseFastHtml(src, opts)
    }
    return Parser.parse(Lexer.lex(src, opts), opts)
  }
  parseInline(src: string, options?: M.MarkedOptions | null): string {
    const opts = { ...this.defaults, ...(options ?? {}) }
    return Parser.parseInline(Lexer.lexInline(src, opts), opts)
  }
}
export function walkTokens(tokens: M.Token[], callback: (token: M.Token) => void): void {
  for (const token of tokens) {
    callback(token)
    if (token.type === 'table') {
      for (const c of token.header) walkTokens(c.tokens, callback)
      for (const row of token.rows) for (const c of row) walkTokens(c.tokens, callback)
    } else if (token.type === 'list') {
      for (const item of token.items) walkTokens(item.tokens, callback)
    } else if ('tokens' in token && token.tokens) {
      walkTokens(token.tokens, callback)
    }
  }
}
export type MarkedCallable = ((src: string, options?: M.MarkedOptions | null) => string) & Pick<Marked, 'parse' | 'parseInline' | 'lexer' | 'parser' | 'defaults'> & { use(...args: M.MarkedExtension[]): MarkedCallable; setOptions(opt: M.MarkedOptions): MarkedCallable; options(opt: M.MarkedOptions): MarkedCallable; walkTokens: typeof walkTokens; getDefaults: typeof getDefaults; Marked: typeof Marked; Lexer: typeof Lexer; Parser: typeof Parser; Renderer: typeof Renderer }
const defaultMarked = new Marked()
export const defaults = defaultMarked.defaults
export const parse = (s: string, o?: M.MarkedOptions | null) => defaultMarked.parse(s, o)
export const parseInline = (s: string, o?: M.MarkedOptions | null) =>
  defaultMarked.parseInline(s, o)
export const lexer = (s: string, o?: M.MarkedOptions) => defaultMarked.lexer(s, o)
export const parser = (t: M.Token[], o?: M.MarkedOptions) => defaultMarked.parser(t, o)
function useDef(this: MarkedCallable | undefined, ...args: M.MarkedExtension[]): MarkedCallable {
  defaultMarked.use(...args)
  return (this ?? marked) as MarkedCallable
}
function setOptDef(this: MarkedCallable | undefined, opt: M.MarkedOptions): MarkedCallable {
  defaultMarked.setOptions(opt)
  return (this ?? marked) as MarkedCallable
}
const marked = Object.assign((s: string, o?: M.MarkedOptions | null) => defaultMarked.parse(s, o), {
  parse,
  parseInline,
  lexer,
  parser,
  use: useDef,
  setOptions: setOptDef,
  options: setOptDef,
  walkTokens,
  getDefaults,
  defaults,
  Marked,
  Lexer,
  Parser,
  Renderer,
}) as unknown as MarkedCallable
export { marked, useDef as use, setOptDef as setOptions, setOptDef as options }
export default marked