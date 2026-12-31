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

const ESC: Record<string, string> = {
  '&': '&amp;',
  '<': '&lt;',
  '>': '&gt;',
  '"': '&quot;',
  "'": '&#39;',
}
const RE_ESC_ALL = /[&<>"']/g
const RE_ESC_TEXT = /[<>"']|&(?!(#\d{1,7}|#[Xx][a-fA-F0-9]{1,6}|\w+);)/g
const RE_BS_ESC = /^\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/
const RE_AUTOLINK = /^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*|[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+)>/
const RE_INLINE_HTML =
  /^<!--[\s\S]*?-->|^<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[a-zA-Z_:][a-zA-Z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/
const RE_GFM_URL = /^(https?:\/\/[^\s<]+|www\.[^\s<]+)/
const RE_UNESC = /\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/g

export const escapeHtml = (html: string, encode = false): string =>
  html.replace(encode ? RE_ESC_ALL : RE_ESC_TEXT, (c) => ESC[c] || c)

export const unescapeBackslash = (text: string): string => text.replace(RE_UNESC, '$1')

export function cleanUrl(href: string): string | null {
  try {
    return encodeURI(href).replace(/%25/g, '%')
  } catch {
    return null
  }
}

export function renderPlainText(tokens: Token[]): string {
  return tokens
    .map((t) =>
      t.type === 'text' || t.type === 'codespan' || t.type === 'escape' || t.type === 'html'
        ? t.text
        : 'tokens' in t && t.tokens
          ? renderPlainText(t.tokens)
          : t.type === 'br'
            ? ' '
            : '',
    )
    .join('')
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

const isWord = (ch: string) => /[a-zA-Z0-9_]/.test(ch)

function findMatchingBracket(src: string, start: number): number {
  let depth = 0
  for (let i = start; i < src.length; i++) {
    const ch = src[i]
    if (ch === '\\') {
      i++
      continue
    }
    if (ch === '`') {
      let ticks = 1
      while (i + ticks < src.length && src[i + ticks] === '`') ticks++
      const close = src.indexOf('`'.repeat(ticks), i + ticks)
      if (close !== -1) {
        i = close + ticks - 1
        continue
      }
    }
    if (ch === '[') depth++
    else if (ch === ']') {
      if (--depth === 0) return i
    }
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
  const def = links[refKey.trim().replace(/\s+/g, ' ').toLowerCase()]
  if (!def) return null
  return {
    token: makeLinkToken(isImg, src.slice(0, endPos), def.href, def.title, label, opts, links),
    consumed: endPos,
  }
}

function matchCodespan(src: string): { token: CodespanToken; consumed: number } | null {
  let ticks = 0
  while (ticks < src.length && src[ticks] === '`') ticks++
  if (ticks === 0) return null
  const fence = '`'.repeat(ticks)
  for (let pos = ticks; pos < src.length; ) {
    const idx = src.indexOf(fence, pos)
    if (idx === -1) return null
    if (
      (idx === ticks || src[idx - 1] !== '`') &&
      (idx + ticks >= src.length || src[idx + ticks] !== '`')
    ) {
      let inner = src.slice(ticks, idx).replace(/\n/g, ' ')
      if (
        inner.length >= 2 &&
        inner[0] === ' ' &&
        inner[inner.length - 1] === ' ' &&
        /[^ ]/.test(inner)
      ) {
        inner = inner.slice(1, -1)
      }
      const raw = src.slice(0, idx + ticks)
      return { token: { type: 'codespan', raw, text: inner }, consumed: raw.length }
    }
    pos = idx + 1
  }
  return null
}

function findCloseDelim(src: string, delim: string, start: number, checkWord: boolean): number {
  const len = delim.length
  for (let i = start; i <= src.length - len; i++) {
    if (src[i] === '\\') {
      i++
      continue
    }
    if (src[i] === '`') {
      const cs = matchCodespan(src.slice(i))
      if (cs) {
        i += cs.consumed - 1
        continue
      }
    }
    if (src.slice(i, i + len) === delim) {
      const prev = src[i - 1] || ''
      const next = src[i + len] || ''
      if (
        !/\s/.test(prev) &&
        (!checkWord || !isWord(next)) &&
        (len !== 1 || (prev !== delim && next !== delim))
      ) {
        return i
      }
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
  if (!src.startsWith(delim) || !src[n] || /\s/.test(src[n])) return null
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
  if (checkWord && isWord(prevChar)) return null
  if (src[1] === ch && src[2] === ch && src[3] && !/\s/.test(src[3])) {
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

function matchSpecialInline(
  rest: string,
  prevChar: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: Token; consumed: number } | null {
  const ch = rest[0]
  if (ch === '\\') {
    if (rest[1] === '\n' && rest.length > 2)
      return { token: { type: 'br', raw: '\\\n' }, consumed: 2 }
    const e = RE_BS_ESC.exec(rest)
    return e ? { token: { type: 'escape', raw: e[0], text: e[1] }, consumed: e[0].length } : null
  }
  if (ch === ' ') {
    const m = /^ {2,}\n(?!\s*$)/.exec(rest)
    return m ? { token: { type: 'br', raw: m[0] }, consumed: m[0].length } : null
  }
  if (ch === '\n') {
    return opts.gfm !== false && opts.breaks && rest.length > 1
      ? { token: { type: 'br', raw: '\n' }, consumed: 1 }
      : null
  }
  if (ch === '`') return matchCodespan(rest)
  if (ch === '<') {
    const a = RE_AUTOLINK.exec(rest)
    if (a) {
      const t = a[1]
      return makeAutoLink(a[0], !t.includes(':') && t.includes('@') ? `mailto:${t}` : t, t)
    }
    const h = RE_INLINE_HTML.exec(rest)
    return h
      ? {
          token: { type: 'html', raw: h[0], inLink, inRawBlock: false, block: false, text: h[0] },
          consumed: h[0].length,
        }
      : null
  }
  if (ch === '[' || ch === '!') return matchLinkOrImage(rest, opts, links, inLink)
  if (ch === '*' || ch === '_' || ch === '~')
    return matchEmphasis(rest, prevChar, opts, links, inLink)
  if (opts.gfm !== false && !inLink && (ch === 'h' || ch === 'w') && !isWord(prevChar)) {
    const m = RE_GFM_URL.exec(rest)
    if (m) {
      const rawUrl = m[0].replace(/[?!.,:*_~]+$/, '')
      return makeAutoLink(rawUrl, rawUrl.startsWith('www.') ? `http://${rawUrl}` : rawUrl, rawUrl)
    }
  }
  return null
}

export function lexInlineTokens(
  src: string,
  opts: MarkedOptions,
  links: Links,
  inLink = false,
): Token[] {
  const tokens: Token[] = []
  let i = 0
  while (i < src.length) {
    const hit = matchSpecialInline(src.slice(i), i > 0 ? src[i - 1] : '', opts, links, inLink)
    if (hit) {
      tokens.push(hit.token)
      i += hit.consumed
      continue
    }
    let next = i + 1
    while (next < src.length && !'\\`<[!*_~\n '.includes(src[next])) {
      if (
        opts.gfm !== false &&
        !inLink &&
        (src[next] === 'h' || src[next] === 'w') &&
        !isWord(src[next - 1]) &&
        (src.startsWith('http://', next) ||
          src.startsWith('https://', next) ||
          src.startsWith('www.', next))
      ) {
        break
      }
      next++
    }
    const chunk = src.slice(i, next)
    const last = tokens[tokens.length - 1]
    if (last && last.type === 'text' && !last.tokens) {
      last.raw += chunk
      last.text += chunk
    } else tokens.push({ type: 'text', raw: chunk, text: chunk, escaped: false })
    i = next
  }
  return tokens
}
