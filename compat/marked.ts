import { parseFastHtml } from './marked-fast.ts'
import * as M from './marked-inline.ts'
import { Lexer } from './marked-lexer.ts'
import { getDefaults } from './marked-lexer-utils.ts'

export type * from './marked-inline.ts'
export { Lexer } from './marked-lexer.ts'
export { getDefaults } from './marked-lexer-utils.ts'

function renderDefaultBlock(t: M.Token, ctx: M.RenderCtx, _r: Renderer): string {
  const out: string[] = []
  renderBlockInto(t, ctx, out)
  return out.length === 1 ? out[0] : out.join('')
}

function pushInlines(ts: M.Token[], ctx: M.RenderCtx, out: string[]): void {
  for (let i = 0; i < ts.length; i++) {
    M.renderInlineInto(ts[i], ctx, out)
  }
}

function renderBlockInto(t: M.Token, ctx: M.RenderCtx, out: string[]): void {
  const ty = t.type
  if (ty === 'space' || ty === 'def') {
    return
  }

  if (ty === 'hr') {
    out.push('<hr>\n')
    return
  }
  if (ty === 'heading') {
    out.push(`<h${t.depth}>`)
    pushInlines(t.tokens, ctx, out)
    out.push(`</h${t.depth}>
`)
    return
  }
  if (ty === 'code') {
    out.push('<pre><code')
    if (t.lang) {
      out.push(' class="language-')
      M.escapeHtmlInto(t.lang, true, out)
      out.push('"')
    }
    out.push('>')
    if (t.escaped) {
      out.push(t.text)
    } else {
      M.escapeHtmlInto(t.text, true, out)
    }
    out.push(t.text ? '\n</code></pre>\n' : '</code></pre>\n')
    return
  }
  if (ty === 'blockquote') {
    out.push('<blockquote>\n')
    for (let i = 0; i < t.tokens.length; i++) {
      renderBlockInto(t.tokens[i], ctx, out)
    }
    out.push('</blockquote>\n')
    return
  }

  if (ty === 'html') {
    out.push(t.text)
    return
  }
  if (ty === 'paragraph') {
    out.push('<p>')
    pushInlines(t.tokens, ctx, out)
    out.push('</p>\n')
    return
  }
  if (ty === 'text') {
    if (t.tokens) {
      pushInlines(t.tokens, ctx, out)
    } else {
      M.escapeHtmlInto(t.text, false, out)
    }
    return
  }
  if (ty === 'checkbox') {
    out.push(
      t.checked
        ? '<input checked="" disabled="" type="checkbox">'
        : '<input disabled="" type="checkbox">',
    )
    return
  }
  if (ty === 'list') {
    const tag = t.ordered ? 'ol' : 'ul'
    const start = t.ordered && t.start !== 1 && t.start !== '' ? ` start="${t.start}"` : ''
    out.push(`<${tag}${start}>\n`)
    for (let i = 0; i < t.items.length; i++) {
      out.push('<li>')
      const it = t.items[i].tokens
      for (let k = 0; k < it.length; k++) {
        renderBlockInto(it[k], ctx, out)
        if (it[k].type === 'checkbox') {
          out.push(' ')
        }
      }
      out.push('</li>\n')
    }
    out.push(`</${tag}>\n`)
    return
  }

  if (ty === 'table') {
    out.push('<table>\n<thead>\n<tr>\n')
    const hc = t.header
    for (let c = 0; c < hc.length; c++) {
      const al = hc[c].align ? ` align="${hc[c].align}"` : ''
      out.push(`<th${al}>`)
      pushInlines(hc[c].tokens, ctx, out)
      out.push('</th>\n')
    }
    out.push('</tr>\n</thead>\n')
    if (t.rows.length > 0) {
      out.push('<tbody>')
      for (let i = 0; i < t.rows.length; i++) {
        out.push('<tr>\n')
        const row = t.rows[i]
        for (let c = 0; c < row.length; c++) {
          const al = row[c].align ? ` align="${row[c].align}"` : ''
          out.push(`<td${al}>`)
          pushInlines(row[c].tokens, ctx, out)
          out.push('</td>\n')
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
  options: M.MarkedOptions
  private overrides: DynOv
  hasOverrides: boolean
  constructor(options?: M.MarkedOptions) {
    this.options = options ? { ...getDefaults(), ...options } : getDefaults()
    const ov = options?.renderer
    this.overrides = ov ? ({ ...ov } as DynOv) : {}
    this.hasOverrides = Boolean(ov && Object.keys(this.overrides).length > 0)
  }
  private callOv(key: string, ctx: M.RenderCtx, arg: unknown, fb: () => string): string {
    const fn = this.overrides[key]
    const res = fn ? fn.call(ctx, arg) : false
    return res !== false ? res : fb()
  }
  renderBlock(token: M.Token, ctx: M.RenderCtx): string {
    return this.hasOverrides
      ? this.callOv(token.type, ctx, token, () => renderDefaultBlock(token, ctx, this))
      : renderDefaultBlock(token, ctx, this)
  }
  renderListItem(item: M.ListItemToken, ctx: M.RenderCtx): string {
    const def = () => {
      const n = item.tokens.length
      if (n === 1) {
        const tk = item.tokens[0]
        return `<li>${this.hasOverrides ? this.renderBlock(tk, ctx) : renderDefaultBlock(tk, ctx, this)}${tk.type === 'checkbox' ? ' ' : ''}</li>\n`
      }

      const parts: string[] = []
      for (let i = 0; i < n; i++) {
        const tk = item.tokens[i]
        parts.push(
          this.hasOverrides ? this.renderBlock(tk, ctx) : renderDefaultBlock(tk, ctx, this),
        )
        if (tk.type === 'checkbox') {
          parts.push(' ')
        }
      }
      return `<li>${parts.join('')}</li>\n`
    }
    return this.hasOverrides ? this.callOv('listitem', ctx, item, def) : def()
  }
  renderTableRow(text: string, ctx: M.RenderCtx): string {
    return this.hasOverrides
      ? this.callOv('tablerow', ctx, { text }, () => `<tr>\n${text}</tr>\n`)
      : `<tr>\n${text}</tr>\n`
  }
  renderTableCell(cell: M.TableCell, ctx: M.RenderCtx): string {
    const def = () => {
      const tag = cell.header ? 'th' : 'td'
      const align = cell.align ? ` align="${cell.align}"` : ''
      return `<${tag}${align}>${ctx.parser.parseInline(cell.tokens)}</${tag}>\n`
    }
    return this.hasOverrides ? this.callOv('tablecell', ctx, cell, def) : def()
  }
  renderInline(token: M.Token, ctx: M.RenderCtx): string {
    return this.hasOverrides
      ? this.callOv(token.type === 'escape' ? 'text' : token.type, ctx, token, () =>
          M.renderDefaultInline(token, ctx),
        )
      : M.renderDefaultInline(token, ctx)
  }
}

export class Parser implements M.ParserHandle {
  options: M.MarkedOptions
  renderer: Renderer
  constructor(options?: M.MarkedOptions) {
    this.options = options ? { ...getDefaults(), ...options } : getDefaults()
    this.renderer = new Renderer(this.options)
  }
  static parse = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parse(t)
  static parseInline = (t: M.Token[], o?: M.MarkedOptions) => new Parser(o).parseInline(t)
  parse(tokens: M.Token[]): string {
    const n = tokens.length
    if (n === 0) {
      return ''
    }

    const r = this.renderer
    const ctx: M.RenderCtx = { options: this.options, parser: this }
    const parts: string[] = []
    if (!r.hasOverrides) {
      for (let i = 0; i < n; i++) {
        renderBlockInto(tokens[i], ctx, parts)
      }
    } else {
      for (let i = 0; i < n; i++) {
        parts.push(r.renderBlock(tokens[i], ctx))
      }
    }
    return parts.join('')
  }
  parseInline(tokens: M.Token[]): string {
    const n = tokens.length
    if (n === 0) {
      return ''
    }
    const r = this.renderer
    const ctx: M.RenderCtx = { options: this.options, parser: this }
    const parts: string[] = []
    if (!r.hasOverrides) {
      for (let i = 0; i < n; i++) {
        M.renderInlineInto(tokens[i], ctx, parts)
      }
    } else {
      for (let i = 0; i < n; i++) {
        parts.push(r.renderInline(tokens[i], ctx))
      }
    }
    return parts.join('')
  }
}

export class Marked {
  defaults: M.MarkedOptions
  constructor(...args: M.MarkedExtension[]) {
    this.defaults = getDefaults()
    if (args.length > 0) {
      this.use(...args)
    }
  }
  use(...args: M.MarkedExtension[]): this {
    for (const ext of args) {
      if (!ext) {
        continue
      }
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
    if (
      !opts.renderer &&
      !opts.hooks &&
      !opts.walkTokens &&
      !opts.extensions &&
      !opts.tokenizer &&
      !opts.async
    ) {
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
      for (const c of token.header) {
        walkTokens(c.tokens, callback)
      }
      for (const row of token.rows) {
        for (const c of row) {
          walkTokens(c.tokens, callback)
        }
      }
    } else if (token.type === 'list') {
      for (const item of token.items) {
        walkTokens(item.tokens, callback)
      }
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

export { marked, setOptDef as setOptions, setOptDef as options, useDef as use }
export default marked
