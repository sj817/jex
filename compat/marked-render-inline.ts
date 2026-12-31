import type { RenderCtx, Token } from './marked-types.ts'

export const RE_ENTITY_AT = /^(?:#\d{1,7}|#[Xx][a-fA-F0-9]{1,6}|\w+);/

export const RE_HARD_BR = /^ {2,}\n(?!\s*$)/

export const RE_TRAIL_PUNCT = /[?!.,:*_~]+$/

export const RE_WS_RUN = /\s+/g

export const RE_WS_CHAR = /\s/

export const RE_PCT25 = /%25/g
export const RE_LF = /\n/g

export const SPECIAL_INLINE = new Uint8Array(128)
for (const ch of '\\`<[!*_~\n ') {
  SPECIAL_INLINE[ch.charCodeAt(0)] = 1
}

export const isWordCode = (c: number): boolean =>
  (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95

export const isSpaceCode = (c: number): boolean =>
  c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11

export const isWsCode = (c: number): boolean =>
  isSpaceCode(c) || (c > 127 && RE_WS_CHAR.test(String.fromCharCode(c)))

export const hasNonSpace = (s: string): boolean => {
  for (let i = 0; i < s.length; i++) {
    if (s.charCodeAt(i) !== 32) {
      return true
    }
  }
  return false
}

export const RE_BS_ESC = /^\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/
export const RE_AUTOLINK =
  /^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*|[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+)>/
export const RE_INLINE_HTML =
  /^<!--[\s\S]*?-->|^<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[a-zA-Z_:][a-zA-Z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/

export const RE_GFM_URL = /^(https?:\/\/[^\s<]+|www\.[^\s<]+)/
export const RE_UNESC = /\\([!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/g

export const isPunctCode = (c: number): boolean =>
  (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
export const isTrailPunct = (c: number): boolean =>
  c === 63 || c === 33 || c === 46 || c === 44 || c === 58 || c === 42 || c === 95 || c === 126
export const matchHardBr = (s: string): number => {
  let k = 0
  const len = s.length
  while (k < len && s.charCodeAt(k) === 32) {
    k++
  }
  if (k < 2 || k >= len || s.charCodeAt(k) !== 10) {
    return 0
  }
  let p = k + 1
  while (p < len && isSpaceCode(s.charCodeAt(p))) {
    p++
  }
  return p < len ? k + 1 : 0
}

export const matchGfmUrl = (s: string): string | null => {
  let p = 0
  if (s.startsWith('http://')) {
    p = 7
  } else if (s.startsWith('https://')) {
    p = 8
  } else if (s.startsWith('www.')) {
    p = 4
  } else {
    return null
  }
  const len = s.length
  let e = p
  while (e < len && !isWsCode(s.charCodeAt(e)) && s.charCodeAt(e) !== 60) {
    e++
  }
  if (e === p) {
    return null
  }
  while (e > p && isTrailPunct(s.charCodeAt(e - 1))) {
    e--
  }
  return e > 0 ? s.slice(0, e) : null
}

export function escapeHtml(html: string, encode = false): string {
  const len = html.length
  let parts: string[] | null = null
  let last = 0
  for (let i = 0; i < len; i++) {
    const c = html.charCodeAt(i)
    if (c > 62) {
      continue
    }
    let rep = ''
    if (c === 38) {
      if (encode || !RE_ENTITY_AT.test(html.slice(i + 1, i + 34))) {
        rep = '&amp;'
      }
    } else if (c === 60) {
      rep = '&lt;'
    } else if (c === 62) {
      rep = '&gt;'
    } else if (c === 34) {
      rep = '&quot;'
    } else if (c === 39) {
      rep = '&#39;'
    }
    if (rep) {
      if (!parts) {
        parts = []
      }
      if (i > last) {
        parts.push(html.slice(last, i))
      }
      parts.push(rep)
      last = i + 1
    }
  }
  if (!parts) {
    return html
  }
  if (last < len) {
    parts.push(html.slice(last))
  }
  return parts.join('')
}

export function escapeHtmlInto(html: string, encode: boolean, out: string[]): void {
  const len = html.length
  let last = 0
  for (let i = 0; i < len; i++) {
    const c = html.charCodeAt(i)
    if (c > 62) {
      continue
    }
    let rep = ''
    if (c === 38) {
      if (encode || !RE_ENTITY_AT.test(html.slice(i + 1, i + 34))) {
        rep = '&amp;'
      }
    } else if (c === 60) {
      rep = '&lt;'
    } else if (c === 62) {
      rep = '&gt;'
    } else if (c === 34) {
      rep = '&quot;'
    } else if (c === 39) {
      rep = '&#39;'
    }
    if (rep) {
      if (i > last) {
        out.push(html.slice(last, i))
      }
      out.push(rep)
      last = i + 1
    }
  }
  if (last === 0) {
    out.push(html)
  } else if (last < len) {
    out.push(html.slice(last))
  }
}

export const unescapeBackslash = (text: string): string =>
  text.indexOf('\\') < 0 ? text : text.replace(RE_UNESC, '$1')
export function cleanUrl(href: string): string | null {
  try {
    const enc = encodeURI(href)
    return enc.indexOf('%25') < 0 ? enc : enc.replace(RE_PCT25, '%')
  } catch {
    return null
  }
}

export function renderPlainText(tokens: Token[]): string {
  const n = tokens.length
  if (n === 0) {
    return ''
  }
  const parts: string[] = []
  for (let i = 0; i < n; i++) {
    const t = tokens[i]
    if (t.type === 'text' || t.type === 'codespan' || t.type === 'escape' || t.type === 'html') {
      parts.push(t.text)
    } else if ('tokens' in t && t.tokens) {
      parts.push(renderPlainText(t.tokens))
    } else if (t.type === 'br') {
      parts.push(' ')
    }
  }
  return parts.length === 1 ? parts[0] : parts.join('')
}

export function renderDefaultInline(t: Token, ctx: RenderCtx): string {
  if (t.type === 'escape') {
    return escapeHtml(t.text, true)
  }
  if (t.type === 'html') {
    return t.text
  }
  if (t.type === 'br') {
    return '<br>'
  }
  if (t.type === 'codespan') {
    return `<code>${escapeHtml(t.text, true)}</code>`
  }
  if (t.type === 'strong' || t.type === 'em' || t.type === 'del') {
    return `<${t.type}>${ctx.parser.parseInline(t.tokens)}</${t.type}>`
  }
  if (t.type === 'link' || t.type === 'image') {
    const href = cleanUrl(t.href)
    const label =
      t.type === 'link'
        ? ctx.parser.parseInline(t.tokens)
        : escapeHtml(renderPlainText(t.tokens), true)
    if (href === null) {
      return label
    }
    const title = t.title ? ` title="${escapeHtml(t.title, true)}"` : ''
    const url = escapeHtml(href, true)
    return t.type === 'link'
      ? `<a href="${url}"${title}>${label}</a>`
      : `<img src="${url}" alt="${label}"${title}>`
  }
  return t.type === 'text' ? escapeHtml(t.text, false) : ''
}

export function renderInlineInto(t: Token, ctx: RenderCtx, out: string[]): void {
  if (t.type === 'text') {
    escapeHtmlInto(t.text, false, out)
    return
  }
  if (t.type === 'escape') {
    escapeHtmlInto(t.text, true, out)
    return
  }
  if (t.type === 'html') {
    out.push(t.text)
    return
  }
  if (t.type === 'br') {
    out.push('<br>')
    return
  }
  if (t.type === 'codespan') {
    out.push('<code>')
    escapeHtmlInto(t.text, true, out)
    out.push('</code>')
    return
  }
  if (t.type === 'strong' || t.type === 'em' || t.type === 'del') {
    out.push(`<${t.type}>`)
    const ts = t.tokens
    for (let k = 0; k < ts.length; k++) {
      renderInlineInto(ts[k], ctx, out)
    }
    out.push(`</${t.type}>`)
    return
  }
  if (t.type === 'link' || t.type === 'image') {
    const href = cleanUrl(t.href)
    if (href === null) {
      if (t.type === 'link') {
        const ts = t.tokens
        for (let k = 0; k < ts.length; k++) {
          renderInlineInto(ts[k], ctx, out)
        }
      } else {
        escapeHtmlInto(renderPlainText(t.tokens), true, out)
      }
      return
    }
    if (t.type === 'link') {
      out.push('<a href="')
      escapeHtmlInto(href, true, out)
      out.push('"')
      if (t.title) {
        out.push(' title="')
        escapeHtmlInto(t.title, true, out)
        out.push('"')
      }
      out.push('>')
      const ts = t.tokens
      for (let k = 0; k < ts.length; k++) {
        renderInlineInto(ts[k], ctx, out)
      }
      out.push('</a>')
    } else {
      out.push('<img src="')
      escapeHtmlInto(href, true, out)
      out.push('" alt="')
      escapeHtmlInto(renderPlainText(t.tokens), true, out)
      out.push('"')
      if (t.title) {
        out.push(' title="')
        escapeHtmlInto(t.title, true, out)
        out.push('"')
      }
      out.push('>')
    }
  }
}
