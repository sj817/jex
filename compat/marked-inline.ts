export type TableAlign = 'center' | 'left' | 'right' | null
export type LinkDef = { href: string; title: string | null }
export type Links = Record<string, LinkDef>
type TextTok<K extends string> = { type: K; raw: string; text: string; tokens: Token[] }
export type SpaceToken = { type: 'space'; raw: string }
export type HrToken = { type: 'hr'; raw: string }
export type BrToken = { type: 'br'; raw: string }
export type CheckboxToken = { type: 'checkbox'; raw: string; checked: boolean }
export type CodespanToken = { type: 'codespan'; raw: string; text: string }
export type EscapeToken = { type: 'escape'; raw: string; text: string }
export type BlockquoteToken = TextTok<'blockquote'>
export type ParagraphToken = TextTok<'paragraph'>
export type StrongToken = TextTok<'strong'>
export type EmToken = TextTok<'em'>
export type DelToken = TextTok<'del'>
export type HeadingToken = TextTok<'heading'> & { depth: number }
export type DefToken = { type: 'def'; raw: string; tag: string; href: string; title: string }
export type TableCell = { text: string; tokens: Token[]; header: boolean; align: TableAlign }
export type CodeToken = {
  type: 'code'
  raw: string
  codeBlockStyle?: 'indented'
  lang?: string
  text: string
  escaped?: boolean
}
export type ListItemToken = TextTok<'list_item'> & {
  task: boolean
  checked?: boolean
  loose: boolean
}
export type ListToken = {
  type: 'list'
  raw: string
  ordered: boolean
  start: number | ''
  loose: boolean
  items: ListItemToken[]
}
export type TableToken = {
  type: 'table'
  raw: string
  align: TableAlign[]
  header: TableCell[]
  rows: TableCell[][]
}
export type HtmlToken = {
  type: 'html'
  raw: string
  pre?: boolean
  inLink?: boolean
  inRawBlock?: boolean
  block: boolean
  text: string
}
export type TextToken = {
  type: 'text'
  raw: string
  text: string
  tokens?: Token[]
  escaped?: boolean
}
export type LinkToken = TextTok<'link'> & {
  href: string
  title?: string | null
  autolink?: boolean
}
export type ImageToken = TextTok<'image'> & { href: string; title: string | null }
export type Token =
  | SpaceToken
  | CodeToken
  | HeadingToken
  | HrToken
  | BlockquoteToken
  | CheckboxToken
  | ListItemToken
  | ListToken
  | ParagraphToken
  | TableToken
  | HtmlToken
  | DefToken
  | TextToken
  | StrongToken
  | EmToken
  | DelToken
  | CodespanToken
  | BrToken
  | EscapeToken
  | LinkToken
  | ImageToken
export type TokensList = Token[] & { links: Links }
export type ParserHandle = { parse(tokens: Token[]): string; parseInline(tokens: Token[]): string }
export type RenderCtx = { options: MarkedOptions; parser: ParserHandle }
type RFn<T> = (this: RenderCtx, token: T) => string | false
export type RendererOverrides = Partial<{
  space: RFn<SpaceToken>
  code: RFn<CodeToken>
  blockquote: RFn<BlockquoteToken>
  html: RFn<HtmlToken>
  heading: RFn<HeadingToken>
  hr: RFn<HrToken>
  list: RFn<ListToken>
  listitem: RFn<ListItemToken>
  checkbox: RFn<CheckboxToken>
  paragraph: RFn<ParagraphToken>
  table: RFn<TableToken>
  tablerow: RFn<{ text: string }>
  tablecell: RFn<TableCell>
  strong: RFn<StrongToken>
  em: RFn<EmToken>
  codespan: RFn<CodespanToken>
  br: RFn<BrToken>
  del: RFn<DelToken>
  link: RFn<LinkToken>
  image: RFn<ImageToken>
  text: RFn<TextToken | EscapeToken>
}>
export type MarkedOptions = {
  async?: boolean
  breaks?: boolean
  extensions?: unknown
  gfm?: boolean
  hooks?: unknown
  pedantic?: boolean
  renderer?: RendererOverrides | null
  silent?: boolean
  tokenizer?: unknown
  walkTokens?: ((token: Token) => void) | null
}
export type MarkedExtension = MarkedOptions

const RE_ENTITY_AT = /^(?:#\d{1,7}|#[Xx][a-fA-F0-9]{1,6}|\w+);/
const RE_HARD_BR = /^ {2,}\n(?!\s*$)/
const RE_TRAIL_PUNCT = /[?!.,:*_~]+$/
const RE_WS_RUN = /\s+/g
const RE_WS_CHAR = /\s/
const RE_PCT25 = /%25/g
const RE_LF = /\n/g
const SPECIAL_INLINE = new Uint8Array(128)
for (const ch of "\\`<[!*_~\n ") SPECIAL_INLINE[ch.charCodeAt(0)] = 1
const isWordCode = (c: number): boolean => (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95
const isSpaceCode = (c: number): boolean => c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11
const isWsCode = (c: number): boolean => isSpaceCode(c) || (c > 127 && RE_WS_CHAR.test(String.fromCharCode(c)))
const hasNonSpace = (s: string): boolean => { for (let i = 0; i < s.length; i++) if (s.charCodeAt(i) !== 32) return true; return false }
const RE_BS_ESC = /^\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/
const RE_AUTOLINK = /^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*|[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+)>/
const RE_INLINE_HTML =
  /^<!--[\s\S]*?-->|^<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[a-zA-Z_:][a-zA-Z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/
const RE_GFM_URL = /^(https?:\/\/[^\s<]+|www\.[^\s<]+)/
const RE_UNESC = /\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/g

const isPunctCode = (c: number): boolean => (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
const isTrailPunct = (c: number): boolean => c === 63 || c === 33 || c === 46 || c === 44 || c === 58 || c === 42 || c === 95 || c === 126
const matchHardBr = (s: string): number => {
  let k = 0; const len = s.length
  while (k < len && s.charCodeAt(k) === 32) k++
  if (k < 2 || k >= len || s.charCodeAt(k) !== 10) return 0
  let p = k + 1; while (p < len && isSpaceCode(s.charCodeAt(p))) p++
  return p < len ? k + 1 : 0
}
const matchGfmUrl = (s: string): string | null => {
  let p = 0
  if (s.startsWith('http://')) p = 7
  else if (s.startsWith('https://')) p = 8
  else if (s.startsWith('www.')) p = 4
  else return null
  const len = s.length; let e = p
  while (e < len && !isWsCode(s.charCodeAt(e)) && s.charCodeAt(e) !== 60) e++
  if (e === p) return null
  while (e > p && isTrailPunct(s.charCodeAt(e - 1))) e--
  return e > 0 ? s.slice(0, e) : null
}
export function escapeHtml(html: string, encode = false): string {
  const len = html.length; let parts: string[] | null = null; let last = 0
  for (let i = 0; i < len; i++) {
    const c = html.charCodeAt(i); if (c > 62) continue
    let rep = ''
    if (c === 38) { if (encode || !RE_ENTITY_AT.test(html.slice(i + 1, i + 34))) rep = '&amp;' }
    else if (c === 60) rep = '&lt;'
    else if (c === 62) rep = '&gt;'
    else if (c === 34) rep = '&quot;'
    else if (c === 39) rep = '&#39;'
    if (rep) {
      if (!parts) parts = []
      if (i > last) parts.push(html.slice(last, i))
      parts.push(rep)
      last = i + 1
    }
  }
  if (!parts) return html
  if (last < len) parts.push(html.slice(last))
  return parts.join('')
}
export function escapeHtmlInto(html: string, encode: boolean, out: string[]): void {
  const len = html.length; let last = 0
  for (let i = 0; i < len; i++) {
    const c = html.charCodeAt(i); if (c > 62) continue
    let rep = ''
    if (c === 38) { if (encode || !RE_ENTITY_AT.test(html.slice(i + 1, i + 34))) rep = '&amp;' }
    else if (c === 60) rep = '&lt;'
    else if (c === 62) rep = '&gt;'
    else if (c === 34) rep = '&quot;'
    else if (c === 39) rep = '&#39;'
    if (rep) { if (i > last) out.push(html.slice(last, i)); out.push(rep); last = i + 1 }
  }
  if (last === 0) out.push(html)
  else if (last < len) out.push(html.slice(last))
}
export const unescapeBackslash = (text: string): string => text.indexOf("\\") < 0 ? text : text.replace(RE_UNESC, '$1')
export function cleanUrl(href: string): string | null {
  try { const enc = encodeURI(href); return enc.indexOf('%25') < 0 ? enc : enc.replace(RE_PCT25, '%') } catch { return null }
}
export function renderPlainText(tokens: Token[]): string {
  const n = tokens.length
  if (n === 0) return ''
  const parts: string[] = []
  for (let i = 0; i < n; i++) {
    const t = tokens[i]
    if (t.type === 'text' || t.type === 'codespan' || t.type === 'escape' || t.type === 'html') parts.push(t.text)
    else if ('tokens' in t && t.tokens) parts.push(renderPlainText(t.tokens))
    else if (t.type === 'br') parts.push(' ')
  }
  return parts.length === 1 ? parts[0] : parts.join('')
}
export function renderDefaultInline(t: Token, ctx: RenderCtx): string {
  if (t.type === 'escape') return escapeHtml(t.text, true)
  if (t.type === 'html') return t.text
  if (t.type === 'br') return '<br>'
  if (t.type === 'codespan') return `<code>${escapeHtml(t.text, true)}</code>`
  if (t.type === 'strong' || t.type === 'em' || t.type === 'del') {
    return `<${t.type}>${ctx.parser.parseInline(t.tokens)}</${t.type}>`
  }
  if (t.type === 'link' || t.type === 'image') {
    const href = cleanUrl(t.href)
    const label =
      t.type === 'link'
        ? ctx.parser.parseInline(t.tokens)
        : escapeHtml(renderPlainText(t.tokens), true)
    if (href === null) return label
    const title = t.title ? ` title="${escapeHtml(t.title, true)}"` : ''
    const url = escapeHtml(href, true)
    return t.type === 'link'
      ? `<a href="${url}"${title}>${label}</a>`
      : `<img src="${url}" alt="${label}"${title}>`
  }
  return t.type === 'text' ? escapeHtml(t.text, false) : ''
}

export function renderInlineInto(t: Token, ctx: RenderCtx, out: string[]): void {
  if (t.type === 'text') { escapeHtmlInto(t.text, false, out); return }
  if (t.type === 'escape') { escapeHtmlInto(t.text, true, out); return }
  if (t.type === 'html') { out.push(t.text); return }
  if (t.type === 'br') { out.push('<br>'); return }
  if (t.type === 'codespan') { out.push('<code>'); escapeHtmlInto(t.text, true, out); out.push('</code>'); return }
  if (t.type === 'strong' || t.type === 'em' || t.type === 'del') {
    out.push(`<${t.type}>`)
    const ts = t.tokens; for (let k = 0; k < ts.length; k++) renderInlineInto(ts[k], ctx, out)
    out.push(`</${t.type}>`); return
  }
  if (t.type === 'link' || t.type === 'image') {
    const href = cleanUrl(t.href)
    if (href === null) {
      if (t.type === 'link') { const ts = t.tokens; for (let k = 0; k < ts.length; k++) renderInlineInto(ts[k], ctx, out) }
      else escapeHtmlInto(renderPlainText(t.tokens), true, out)
      return
    }
    if (t.type === 'link') {
      out.push('<a href="'); escapeHtmlInto(href, true, out); out.push('"')
      if (t.title) { out.push(' title="'); escapeHtmlInto(t.title, true, out); out.push('"') }
      out.push('>')
      const ts = t.tokens; for (let k = 0; k < ts.length; k++) renderInlineInto(ts[k], ctx, out)
      out.push('</a>')
    } else {
      out.push('<img src="'); escapeHtmlInto(href, true, out); out.push('" alt="')
      escapeHtmlInto(renderPlainText(t.tokens), true, out); out.push('"')
      if (t.title) { out.push(' title="'); escapeHtmlInto(t.title, true, out); out.push('"') }
      out.push('>')
    }
  }
}
function findMatchingBracket(src: string, start: number): number {
  let depth = 0; const len = src.length
  for (let i = start; i < len; i++) {
    const c = src.charCodeAt(i)
    if (c === 92) { i++; continue }
    if (c === 96) {
      let ticks = 1; while (i + ticks < len && src.charCodeAt(i + ticks) === 96) ticks++
      const close = src.indexOf(ticks === 1 ? '`' : '`'.repeat(ticks), i + ticks)
      if (close !== -1) { i = close + ticks - 1; continue }
    }
    if (c === 91) depth++
    else if (c === 93 && --depth === 0) return i
  }
  return -1
}

function parseLinkDest(
  src: string,
  pos: number,
): { href: string; title: string | null; end: number } | null {
  let i = pos + 1
  const skipWs = () => {
    while (i < src.length && (src[i] === ' ' || src[i] === '\t' || src[i] === '\n')) i++
  }
  skipWs()
  let href = ''
  if (src[i] === '<') {
    const close = src.indexOf('>', i + 1)
    if (close === -1) return null
    href = src.slice(i + 1, close)
    i = close + 1
  } else {
    let parens = 0
    const hStart = i
    while (i < src.length) {
      if (src[i] === '\\' && i + 1 < src.length) {
        i += 2
        continue
      }
      if (src[i] === '(') parens++
      else if (src[i] === ')') {
        if (parens === 0) break
        parens--
      } else if (src[i] === ' ' || src[i] === '\t' || src[i] === '\n') break
      i++
    }
    href = src.slice(hStart, i)
  }
  skipWs()
  let title: string | null = null
  if (i < src.length && (src[i] === '"' || src[i] === "'" || src[i] === '(')) {
    const closeCh = src[i] === '(' ? ')' : src[i]
    const tStart = ++i
    while (i < src.length && src[i] !== closeCh) i += src[i] === '\\' && i + 1 < src.length ? 2 : 1
    if (i >= src.length) return null
    title = unescapeBackslash(src.slice(tStart, i++))
    skipWs()
  }
  return src[i] === ')' ? { href: unescapeBackslash(href), title, end: i + 1 } : null
}

function makeLinkToken(
  isImg: boolean,
  raw: string,
  href: string,
  title: string | null,
  label: string,
  opts: MarkedOptions,
  links: Links,
): LinkToken | ImageToken {
  const tokens = lexInlineTokens(label, opts, links, !isImg)
  return isImg
    ? { type: 'image', raw, href, title, text: label, tokens }
    : { type: 'link', raw, href, title, text: label, tokens }
}

function matchLinkOrImage(
  src: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: LinkToken | ImageToken; consumed: number } | null {
  const isImg = src[0] === '!'
  if ((isImg && src[1] !== '[') || (!isImg && inLink)) return null
  const openIdx = isImg ? 1 : 0
  const closeBr = findMatchingBracket(src, openIdx)
  if (closeBr === -1) return null
  const label = src.slice(openIdx + 1, closeBr)
  const after = closeBr + 1
  if (src[after] === '(') {
    const d = parseLinkDest(src, after)
    if (!d) return null
    return {
      token: makeLinkToken(isImg, src.slice(0, d.end), d.href, d.title, label, opts, links),
      consumed: d.end,
    }
  }
  let refKey = label
  let endPos = after
  if (src[after] === '[') {
    const closeRef = findMatchingBracket(src, after)
    if (closeRef !== -1) {
      const explicit = src.slice(after + 1, closeRef)
      if (explicit) refKey = explicit
      endPos = closeRef + 1
    }
  }
  const def = links[refKey.trim().replace(RE_WS_RUN, ' ').toLowerCase()]
  if (!def) return null
  return {
    token: makeLinkToken(isImg, src.slice(0, endPos), def.href, def.title, label, opts, links),
    consumed: endPos,
  }
}

function matchCodespan(src: string): { token: CodespanToken; consumed: number } | null {
  const len = src.length; let ticks = 0
  while (ticks < len && src.charCodeAt(ticks) === 96) ticks++
  if (ticks === 0) return null
  const fence = ticks === 1 ? '`' : '`'.repeat(ticks)
  for (let pos = ticks; pos < len; ) {
    const idx = src.indexOf(fence, pos)
    if (idx === -1) return null
    if ((idx === ticks || src.charCodeAt(idx - 1) !== 96) && (idx + ticks >= len || src.charCodeAt(idx + ticks) !== 96)) {
      let inner = src.slice(ticks, idx)
      if (inner.indexOf('\n') >= 0) inner = inner.replace(RE_LF, ' ')
      if (inner.length >= 2 && inner.charCodeAt(0) === 32 && inner.charCodeAt(inner.length - 1) === 32 && hasNonSpace(inner)) inner = inner.slice(1, -1)
      const end = idx + ticks
      return { token: { type: 'codespan', raw: src.slice(0, end), text: inner }, consumed: end }
    }
    pos = idx + 1
  }
  return null
}

function findCloseDelim(src: string, delim: string, start: number, checkWord: boolean): number {
  const dLen = delim.length; const len = src.length; const d0 = delim.charCodeAt(0)
  for (let i = start; i <= len - dLen; i++) {
    const c = src.charCodeAt(i)
    if (c === 92) { i++; continue }
    if (c === 96) { const cs = matchCodespan(src.slice(i)); if (cs) { i += cs.consumed - 1; continue } }
    if (c === d0 && (dLen === 1 || src.startsWith(delim, i))) {
      const prev = i > 0 ? src.charCodeAt(i - 1) : 0
      const next = i + dLen < len ? src.charCodeAt(i + dLen) : 0
      if ((prev === 0 || !isWsCode(prev)) && (!checkWord || next === 0 || !isWordCode(next)) && (dLen !== 1 || (prev !== d0 && next !== d0))) return i
    }
  }
  return -1
}

function matchDelim<K extends 'strong' | 'em' | 'del'>(
  src: string,
  delim: string,
  type: K,
  checkWord: boolean,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: TextTok<K>; consumed: number } | null {
  const n = delim.length
  if (src.length <= n || !src.startsWith(delim) || isWsCode(src.charCodeAt(n))) return null
  if (n === 1 && src[1] === delim) return null
  const close = findCloseDelim(src, delim, n, checkWord)
  if (close <= n) return null
  const inner = src.slice(n, close)
  return {
    token: {
      type,
      raw: src.slice(0, close + n),
      text: inner,
      tokens: lexInlineTokens(inner, opts, links, inLink),
    },
    consumed: close + n,
  }
}

function matchEmphasis(
  src: string,
  prevChar: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: StrongToken | EmToken | DelToken; consumed: number } | null {
  const ch = src[0]
  if (ch === '~')
    return opts.gfm !== false ? matchDelim(src, '~~', 'del', false, opts, links, inLink) : null
  if (ch !== '*' && ch !== '_') return null
  const checkWord = ch === '_'
  if (checkWord && prevChar !== '' && isWordCode(prevChar.charCodeAt(0))) return null
  if (src.length > 3 && src[1] === ch && src[2] === ch && !isWsCode(src.charCodeAt(3))) {
    const close = findCloseDelim(src, ch + ch + ch, 3, checkWord)
    if (close > 3) {
      const inner = src.slice(3, close)
      const sRaw = ch + ch + inner + ch + ch
      const strong: StrongToken = {
        type: 'strong',
        raw: sRaw,
        text: inner,
        tokens: lexInlineTokens(inner, opts, links, inLink),
      }
      return {
        token: { type: 'em', raw: src.slice(0, close + 3), text: sRaw, tokens: [strong] },
        consumed: close + 3,
      }
    }
  }
  return (
    matchDelim(src, ch + ch, 'strong', checkWord, opts, links, inLink) ??
    matchDelim(src, ch, 'em', checkWord, opts, links, inLink)
  )
}

function makeAutoLink(
  raw: string,
  href: string,
  text: string,
): { token: LinkToken; consumed: number } {
  return {
    token: {
      type: 'link',
      raw,
      href,
      title: null,
      text,
      autolink: true,
      tokens: [{ type: 'text', raw: text, text, escaped: false }],
    },
    consumed: raw.length,
  }
}

function matchSpecialInline(rest: string, prevChar: string, opts: MarkedOptions, links: Links, inLink: boolean): { token: Token; consumed: number } | null {
  const c0 = rest.charCodeAt(0)
  if (c0 === 92) {
    if (rest.length > 1) {
      const c1 = rest.charCodeAt(1)
      if (c1 === 10 && rest.length > 2) return { token: { type: 'br', raw: '\\\n' }, consumed: 2 }
      if (isPunctCode(c1)) return { token: { type: 'escape', raw: rest.slice(0, 2), text: rest.slice(1, 2) }, consumed: 2 }
    }
    return null
  }
  if (c0 === 32) { const n = matchHardBr(rest); return n > 0 ? { token: { type: 'br', raw: rest.slice(0, n) }, consumed: n } : null }
  if (c0 === 10) return opts.gfm !== false && opts.breaks && rest.length > 1 ? { token: { type: 'br', raw: '\n' }, consumed: 1 } : null
  if (c0 === 96) return matchCodespan(rest)
  if (c0 === 60) {
    const a = RE_AUTOLINK.exec(rest)
    if (a) { const t = a[1]; return makeAutoLink(a[0], !t.includes(':') && t.includes('@') ? `mailto:${t}` : t, t) }
    const h = RE_INLINE_HTML.exec(rest)
    return h ? { token: { type: 'html', raw: h[0], inLink, inRawBlock: false, block: false, text: h[0] }, consumed: h[0].length } : null
  }
  if (c0 === 91 || c0 === 33) return matchLinkOrImage(rest, opts, links, inLink)
  if (c0 === 42 || c0 === 95 || c0 === 126) return matchEmphasis(rest, prevChar, opts, links, inLink)
  if (opts.gfm !== false && !inLink && (c0 === 104 || c0 === 119) && (prevChar === '' || !isWordCode(prevChar.charCodeAt(0)))) {
    const rawUrl = matchGfmUrl(rest)
    if (rawUrl) return makeAutoLink(rawUrl, rawUrl.startsWith('www.') ? `http://${rawUrl}` : rawUrl, rawUrl)
  }
  return null
}

const isGfmUrlAt = (src: string, idx: number, c: number): boolean =>
  (c === 104 || c === 119) && (idx === 0 || !isWordCode(src.charCodeAt(idx - 1))) &&
  (src.startsWith('http://', idx) || src.startsWith('https://', idx) || src.startsWith('www.', idx))

export function lexInlineTokens(src: string, opts: MarkedOptions, links: Links, inLink = false): Token[] {
  const tokens: Token[] = []
  const len = src.length
  const gfm = opts.gfm !== false && !inLink
  const breaks = opts.gfm !== false && Boolean(opts.breaks)
  let i = 0; let textStart = -1
  while (i < len) {
    const c = src.charCodeAt(i)
    const isCand = (c < 128 && SPECIAL_INLINE[c] === 1 && (c !== 32 || (i + 1 < len && src.charCodeAt(i + 1) === 32)) && (c !== 10 || (breaks && i + 1 < len))) || (gfm && isGfmUrlAt(src, i, c))
    if (isCand) {
      const hit = matchSpecialInline(src.slice(i), i > 0 ? src[i - 1] : '', opts, links, inLink)
      if (hit) {
        if (textStart >= 0) { const t = src.slice(textStart, i); tokens.push({ type: 'text', raw: t, text: t, escaped: false }); textStart = -1 }
        tokens.push(hit.token); i += hit.consumed; continue
      }
    }
    if (textStart < 0) textStart = i
    let next = i + 1
    while (next < len) {
      const nc = src.charCodeAt(next)
      if (nc < 128 && SPECIAL_INLINE[nc] === 1) {
        if (nc === 32) { if (next + 1 < len && src.charCodeAt(next + 1) === 32) break }
        else if (nc === 10) { if (breaks && next + 1 < len) break }
        else break
      } else if (gfm && isGfmUrlAt(src, next, nc)) break
      next++
    }
    i = next
  }
  if (textStart >= 0) { const t = src.slice(textStart, len); tokens.push({ type: 'text', raw: t, text: t, escaped: false }) }
  return tokens
}
