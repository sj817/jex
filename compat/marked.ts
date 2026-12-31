import * as M from './marked-inline.ts'

export type * from './marked-inline.ts'

const RE_ATX = /^ {0,3}(#{1,6})(?:[ \t]+([^\n]*?))?(?:[ \t]+#+)?[ \t]*(?:\n|$)/
const RE_HR = /^ {0,3}(?:([-*_])(?:[ \t]*\1){2,})[ \t]*(?:\n|$)/
const RE_FENCE = /^ {0,3}(`{3,}|~{3,})([^\n]*)(?:\n|$)/
const RE_SETEXT = /^ {0,3}(=+|-+)[ \t]*$/
const RE_LIST = /^( {0,3})([-*+]|\d{1,9}[.)])(?:[ \t]+|$)/
const RE_TASK = /^\[([ xX])\][ \t]+/
const RE_DEF =
  /^ {0,3}\[([^\]]+)\]:[ \t]*\n?[ \t]*<?([^\s>]+)>?(?:[ \t]+\n?[ \t]*(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*(?:\n|$)/
const RE_HTML_BLK =
  /^ {0,3}(?:<!--[\s\S]*?-->|<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|script|search|section|style|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:\s|>|\/|$)[^\n]*)(?:\n|$)/i
const RE_TBL_DELIM = /^ {0,3}\|?(?:[ \t]*:?-{1,}:?[ \t]*\|)+[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/
const RE_TBL_SINGLE = /^ {0,3}\|[ \t]*:?-{1,}:?[ \t]*\|?[ \t]*$/

type Hit<T = M.Token> = { token: T; next: number }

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

const splitTableRow = (line: string): string[] =>
  line
    .trim()
    .replace(/^\|/, '')
    .replace(/(?<!\\)\|$/, '')
    .replace(/\\\|/g, '\0')
    .split('|')
    .map((c) => c.replace(/\0/g, '|').trim())

const parseAlign = (c: string): M.TableAlign => {
  const t = c.trim()
  const [l, r] = [t.startsWith(':'), t.endsWith(':')]
  return l && r ? 'center' : r ? 'right' : l ? 'left' : null
}

const isTableDelim = (s: string) => RE_TBL_DELIM.test(s) || RE_TBL_SINGLE.test(s)

const isBlockStart = (line: string, nextLine: string | undefined, opts: M.MarkedOptions) =>
  !line.trim() ||
  RE_ATX.test(line) ||
  RE_HR.test(line) ||
  RE_FENCE.test(line) ||
  /^ {0,3}>/.test(line) ||
  RE_LIST.test(line) ||
  RE_HTML_BLK.test(line) ||
  Boolean(
    opts.gfm !== false && nextLine !== undefined && line.includes('|') && isTableDelim(nextLine),
  )

function matchFenced(lines: string[], start: number): Hit<M.CodeToken> | null {
  const open = RE_FENCE.exec(lines[start])
  if (!open) return null
  const [fence, info] = [open[1], open[2].trim()]
  if (fence[0] === '`' && info.includes('`')) return null
  const lang = info ? M.unescapeBackslash(info.split(/\s+/)[0]) : ''
  const closeRe = new RegExp(`^ {0,3}${fence[0]}{${fence.length},}[ \\t]*$`)
  let i = start + 1
  while (i < lines.length && !closeRe.test(lines[i])) i++
  const end = i < lines.length ? i + 1 : i
  const raw = lines.slice(start, end).join('\n')
  const text = lines.slice(start + 1, i).join('\n')
  return { token: { type: 'code', raw, lang: lang || undefined, text }, next: end }
}

function matchIndented(lines: string[], start: number): Hit<M.CodeToken> | null {
  if (!/^(?: {4}|\t)/.test(lines[start])) return null
  let i = start
  let last = start
  while (i < lines.length) {
    if (/^(?: {4}|\t)/.test(lines[i])) last = i++
    else if (!lines[i].trim()) i++
    else break
  }
  const sl = lines.slice(start, last + 1)
  const text = sl.map((l) => l.replace(/^(?: {4}|\t)/, '')).join('\n')
  return {
    token: { type: 'code', raw: sl.join('\n'), codeBlockStyle: 'indented', text },
    next: last + 1,
  }
}

function matchBlockquote(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
  links: M.Links,
): Hit<M.BlockquoteToken> | null {
  if (!/^ {0,3}>/.test(lines[start])) return null
  let i = start
  const inner: string[] = []
  while (i < lines.length) {
    if (/^ {0,3}>/.test(lines[i])) inner.push(lines[i++].replace(/^ {0,3}> ?/, ''))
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
  return {
    token: { type: 'blockquote', raw, text, tokens: lexBlockLines(inner, opts, links) },
    next: i,
  }
}

function matchTable(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
): Hit<M.TableToken> | null {
  if (opts.gfm === false || start + 1 >= lines.length) return null
  const [head, delim] = [lines[start], lines[start + 1]]
  if (!head.includes('|') || !isTableDelim(delim)) return null
  const [hRaw, dRaw] = [splitTableRow(head), splitTableRow(delim)]
  if (hRaw.length !== dRaw.length) return null
  const align = dRaw.map(parseAlign)
  const cell = (text: string, c: number, header: boolean): M.TableCell => ({
    text,
    tokens: [],
    header,
    align: align[c],
  })
  const header = hRaw.map((t, idx) => cell(t, idx, true))
  const rows: M.TableCell[][] = []
  let i = start + 2
  while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
    if (RE_ATX.test(lines[i]) || RE_FENCE.test(lines[i]) || RE_HR.test(lines[i])) break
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

function scanListItem(
  lines: string[],
  start: number,
  indent: number,
  bullet: string,
  opts: M.MarkedOptions,
): { raw: string[]; body: string[]; hadBlank: boolean; looseNext: boolean; next: number } {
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
      const nm = RE_LIST.exec(nl)
      if (nl.length - nl.trimStart().length >= indent) {
        for (let k = i; k < peek; k++) {
          raw.push(lines[k])
          body.push('')
        }
        hadBlank = true
        i = peek
        continue
      }
      if (nm && !RE_HR.test(nl) && sameBullet(bullet, nm[2])) {
        looseNext = true
        i = peek
      }
      break
    }
    if (RE_HR.test(lines[i])) break
    const curInd = lines[i].length - lines[i].trimStart().length
    const nm = RE_LIST.exec(lines[i])
    if (curInd < indent && nm && sameBullet(bullet, nm[2])) break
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

function buildListItem(
  rawText: string,
  bodyLines: string[],
  loose: boolean,
  opts: M.MarkedOptions,
  links: M.Links,
): M.ListItemToken {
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

function matchList(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
  links: M.Links,
): Hit<M.ListToken> | null {
  const first = RE_LIST.exec(lines[start])
  if (!first || RE_HR.test(lines[start])) return null
  const bullet = first[2]
  const ordered = bullet.length > 1
  const scanned: { start: number; body: string[] }[] = []
  let i = start
  let loose = false
  while (i < lines.length && !RE_HR.test(lines[i])) {
    const m = RE_LIST.exec(lines[i])
    if (!m || !sameBullet(bullet, m[2])) break
    const res = scanListItem(lines, i, m[0].length, bullet, opts)
    if (res.hadBlank || res.looseNext) loose = true
    scanned.push({ start: i, body: res.body })
    i = res.next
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

function matchParaOrSetext(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
): Hit<M.HeadingToken | M.ParagraphToken> {
  let i = start + 1
  while (i < lines.length) {
    const se = RE_SETEXT.exec(lines[i])
    if (se) {
      const raw = lines.slice(start, i + 1).join('\n')
      const text = lines.slice(start, i).join('\n').trim()
      return {
        token: { type: 'heading', raw, depth: se[1][0] === '=' ? 1 : 2, text, tokens: [] },
        next: i + 1,
      }
    }
    if (isBlockStart(lines[i], lines[i + 1], opts)) break
    i++
  }
  const raw = lines.slice(start, i).join('\n')
  return { token: { type: 'paragraph', raw, text: raw.trim(), tokens: [] }, next: i }
}

function lexNextBlock(lines: string[], i: number, opts: M.MarkedOptions, links: M.Links): Hit {
  const line = lines[i]
  if (!line.trim()) {
    let j = i + 1
    while (j < lines.length && !lines[j].trim()) j++
    return { token: { type: 'space', raw: '\n'.repeat(j - i + 1) }, next: j }
  }
  const hit =
    matchFenced(lines, i) ??
    matchBlockquote(lines, i, opts, links) ??
    matchList(lines, i, opts, links)
  if (hit) return hit
  const atx = RE_ATX.exec(line)
  if (atx) {
    const text = (atx[2] ?? '').trim()
    return {
      token: { type: 'heading', raw: line, depth: atx[1].length, text, tokens: [] },
      next: i + 1,
    }
  }
  if (RE_HR.test(line)) return { token: { type: 'hr', raw: line }, next: i + 1 }
  const def = RE_DEF.exec(line)
  if (def) {
    const tag = def[1].trim().replace(/\s+/g, ' ').toLowerCase()
    const href = M.unescapeBackslash(def[2])
    const title = def[3] ?? def[4] ?? def[5] ?? ''
    if (!links[tag]) links[tag] = { href, title: title || null }
    return { token: { type: 'def', raw: line, tag, href, title }, next: i + 1 }
  }
  const tbl = matchTable(lines, i, opts)
  if (tbl) return tbl
  if (RE_HTML_BLK.test(line)) {
    let j = i + 1
    while (j < lines.length && lines[j].trim()) j++
    const raw = lines.slice(i, j).join('\n')
    return { token: { type: 'html', raw, block: true, pre: false, text: `${raw}\n` }, next: j }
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
    const clean = src.replace(/\r\n|\r/g, '\n')
    const links: M.Links = {}
    const list = (
      clean ? lexBlockLines(clean.split('\n'), this.options, links) : []
    ) as M.TokensList
    populateInline(list, this.options, links)
    list.links = links
    return list
  }
  inlineTokens(src: string): M.Token[] {
    return M.lexInlineTokens(src.replace(/\r\n|\r/g, '\n'), this.options, {})
  }
}

function renderDefaultBlock(t: M.Token, ctx: M.RenderCtx, r: Renderer): string {
  if (t.type === 'space' || t.type === 'def') return ''
  if (t.type === 'hr') return '<hr>\n'
  if (t.type === 'heading')
    return `<h${t.depth}>${ctx.parser.parseInline(t.tokens)}</h${t.depth}>\n`
  if (t.type === 'code') {
    const esc = t.escaped ? t.text : M.escapeHtml(t.text, true)
    const cls = t.lang ? ` class="language-${M.escapeHtml(t.lang, true)}"` : ''
    return `<pre><code${cls}>${esc ? `${esc}\n` : ''}</code></pre>\n`
  }
  if (t.type === 'blockquote') return `<blockquote>\n${ctx.parser.parse(t.tokens)}</blockquote>\n`
  if (t.type === 'html') return t.text
  if (t.type === 'paragraph') return `<p>${ctx.parser.parseInline(t.tokens)}</p>\n`
  if (t.type === 'text')
    return t.tokens ? ctx.parser.parseInline(t.tokens) : M.escapeHtml(t.text, false)
  if (t.type === 'checkbox')
    return `<input ${t.checked ? 'checked="" ' : ''}disabled="" type="checkbox">`
  if (t.type === 'list') {
    const body = t.items.map((item) => r.renderListItem(item, ctx)).join('')
    const tag = t.ordered ? 'ol' : 'ul'
    const start = t.ordered && t.start !== 1 && t.start !== '' ? ` start="${t.start}"` : ''
    return `<${tag}${start}>\n${body}</${tag}>\n`
  }
  if (t.type === 'table') {
    const rowHtml = (cells: M.TableCell[]) =>
      r.renderTableRow(cells.map((c) => r.renderTableCell(c, ctx)).join(''), ctx)
    const body = t.rows.map(rowHtml).join('')
    return `<table>\n<thead>\n${rowHtml(t.header)}</thead>\n${body ? `<tbody>${body}</tbody>` : ''}</table>\n`
  }
  return ''
}

type DynOv = Record<string, ((this: M.RenderCtx, arg: unknown) => string | false) | undefined>

export class Renderer {
  options: M.MarkedOptions
  private overrides: DynOv
  constructor(options?: M.MarkedOptions) {
    this.options = { ...getDefaults(), ...(options ?? {}) }
    this.overrides = options?.renderer ? ({ ...options.renderer } as DynOv) : {}
  }
  private callOv(key: string, ctx: M.RenderCtx, arg: unknown, fb: () => string): string {
    const fn = this.overrides[key]
    const res = fn ? fn.call(ctx, arg) : false
    return res !== false ? res : fb()
  }
  renderBlock(token: M.Token, ctx: M.RenderCtx): string {
    return this.callOv(token.type, ctx, token, () => renderDefaultBlock(token, ctx, this))
  }
  renderListItem(item: M.ListItemToken, ctx: M.RenderCtx): string {
    return this.callOv('listitem', ctx, item, () => {
      const body = item.tokens
        .map((tk) => this.renderBlock(tk, ctx) + (tk.type === 'checkbox' ? ' ' : ''))
        .join('')
      return `<li>${body}</li>\n`
    })
  }
  renderTableRow(text: string, ctx: M.RenderCtx): string {
    return this.callOv('tablerow', ctx, { text }, () => `<tr>\n${text}</tr>\n`)
  }
  renderTableCell(cell: M.TableCell, ctx: M.RenderCtx): string {
    return this.callOv('tablecell', ctx, cell, () => {
      const tag = cell.header ? 'th' : 'td'
      const align = cell.align ? ` align="${cell.align}"` : ''
      return `<${tag}${align}>${ctx.parser.parseInline(cell.tokens)}</${tag}>\n`
    })
  }
  renderInline(token: M.Token, ctx: M.RenderCtx): string {
    const key = token.type === 'escape' ? 'text' : token.type
    return this.callOv(key, ctx, token, () => M.renderDefaultInline(token, ctx))
  }
}

export class Parser implements M.ParserHandle {
  options: M.MarkedOptions
  renderer: Renderer
  constructor(options?: M.MarkedOptions) {
    this.options = { ...getDefaults(), ...(options ?? {}) }
    this.renderer = new Renderer(this.options)
  }
  static parse = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parse(t)
  static parseInline = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parseInline(t)
  parse(tokens: M.Token[]): string {
    const ctx: M.RenderCtx = { options: this.options, parser: this }
    return tokens.map((t) => this.renderer.renderBlock(t, ctx)).join('')
  }
  parseInline(tokens: M.Token[]): string {
    const ctx: M.RenderCtx = { options: this.options, parser: this }
    return tokens.map((t) => this.renderer.renderInline(t, ctx)).join('')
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
    const opts = { ...this.defaults, ...(options ?? {}) }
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

export type MarkedCallable = ((src: string, options?: M.MarkedOptions | null) => string) &
  Pick<Marked, 'parse' | 'parseInline' | 'lexer' | 'parser' | 'defaults'> & {
    use(...args: M.MarkedExtension[]): MarkedCallable
    setOptions(opt: M.MarkedOptions): MarkedCallable
    options(opt: M.MarkedOptions): MarkedCallable
    walkTokens: typeof walkTokens
    getDefaults: typeof getDefaults
    Marked: typeof Marked
    Lexer: typeof Lexer
    Parser: typeof Parser
    Renderer: typeof Renderer
  }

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
