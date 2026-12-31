import { matchCodespan, matchLinkOrImage } from './marked-inline-links.ts'
import {
  isPunctCode,
  isWordCode,
  isWsCode,
  matchGfmUrl,
  matchHardBr,
  RE_AUTOLINK,
  RE_INLINE_HTML,
  SPECIAL_INLINE,
} from './marked-render-inline.ts'
import type {
  DelToken,
  EmToken,
  Links,
  LinkToken,
  MarkedOptions,
  StrongToken,
  TextTok,
  Token,
} from './marked-types.ts'

export {
  cleanUrl,
  escapeHtml,
  escapeHtmlInto,
  renderDefaultInline,
  renderInlineInto,
  renderPlainText,
  unescapeBackslash,
} from './marked-render-inline.ts'

export type * from './marked-types.ts'

function findCloseDelim(src: string, delim: string, start: number, checkWord: boolean): number {
  const dLen = delim.length

  const len = src.length

  const d0 = delim.charCodeAt(0)
  for (let i = start; i <= len - dLen; i++) {
    const c = src.charCodeAt(i)
    if (c === 92) {
      i++
      continue
    }

    if (c === 96) {
      const cs = matchCodespan(src.slice(i))
      if (cs) {
        i += cs.consumed - 1
        continue
      }
    }
    if (c === d0 && (dLen === 1 || src.startsWith(delim, i))) {
      const prev = i > 0 ? src.charCodeAt(i - 1) : 0
      const next = i + dLen < len ? src.charCodeAt(i + dLen) : 0
      if (
        (prev === 0 || !isWsCode(prev)) &&
        (!checkWord || next === 0 || !isWordCode(next)) &&
        (dLen !== 1 || (prev !== d0 && next !== d0))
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
  if (src.length <= n || !src.startsWith(delim) || isWsCode(src.charCodeAt(n))) {
    return null
  }

  if (n === 1 && src[1] === delim) {
    return null
  }

  const close = findCloseDelim(src, delim, n, checkWord)
  if (close <= n) {
    return null
  }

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
  if (ch === '~') {
    return opts.gfm !== false ? matchDelim(src, '~~', 'del', false, opts, links, inLink) : null
  }
  if (ch !== '*' && ch !== '_') {
    return null
  }

  const checkWord = ch === '_'
  if (checkWord && prevChar !== '' && isWordCode(prevChar.charCodeAt(0))) {
    return null
  }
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

function matchSpecialInline(
  rest: string,
  prevChar: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: Token; consumed: number } | null {
  const c0 = rest.charCodeAt(0)
  if (c0 === 92) {
    if (rest.length > 1) {
      const c1 = rest.charCodeAt(1)
      if (c1 === 10 && rest.length > 2) {
        return { token: { type: 'br', raw: '\\\n' }, consumed: 2 }
      }
      if (isPunctCode(c1)) {
        return {
          token: { type: 'escape', raw: rest.slice(0, 2), text: rest.slice(1, 2) },
          consumed: 2,
        }
      }
    }

    return null
  }
  if (c0 === 32) {
    const n = matchHardBr(rest)
    return n > 0 ? { token: { type: 'br', raw: rest.slice(0, n) }, consumed: n } : null
  }
  if (c0 === 10) {
    return opts.gfm !== false && opts.breaks && rest.length > 1
      ? { token: { type: 'br', raw: '\n' }, consumed: 1 }
      : null
  }

  if (c0 === 96) {
    return matchCodespan(rest)
  }
  if (c0 === 60) {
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
  if (c0 === 91 || c0 === 33) {
    return matchLinkOrImage(lexInlineTokens, rest, opts, links, inLink)
  }
  if (c0 === 42 || c0 === 95 || c0 === 126) {
    return matchEmphasis(rest, prevChar, opts, links, inLink)
  }
  if (
    opts.gfm !== false &&
    !inLink &&
    (c0 === 104 || c0 === 119) &&
    (prevChar === '' || !isWordCode(prevChar.charCodeAt(0)))
  ) {
    const rawUrl = matchGfmUrl(rest)
    if (rawUrl) {
      return makeAutoLink(rawUrl, rawUrl.startsWith('www.') ? `http://${rawUrl}` : rawUrl, rawUrl)
    }
  }
  return null
}

const isGfmUrlAt = (src: string, idx: number, c: number): boolean =>
  (c === 104 || c === 119) &&
  (idx === 0 || !isWordCode(src.charCodeAt(idx - 1))) &&
  (src.startsWith('http://', idx) || src.startsWith('https://', idx) || src.startsWith('www.', idx))

export function lexInlineTokens(
  src: string,
  opts: MarkedOptions,
  links: Links,
  inLink = false,
): Token[] {
  const tokens: Token[] = []
  const len = src.length
  const gfm = opts.gfm !== false && !inLink
  const breaks = opts.gfm !== false && Boolean(opts.breaks)
  let i = 0
  let textStart = -1
  while (i < len) {
    const c = src.charCodeAt(i)
    const isCand =
      (c < 128 &&
        SPECIAL_INLINE[c] === 1 &&
        (c !== 32 || (i + 1 < len && src.charCodeAt(i + 1) === 32)) &&
        (c !== 10 || (breaks && i + 1 < len))) ||
      (gfm && isGfmUrlAt(src, i, c))
    if (isCand) {
      const hit = matchSpecialInline(src.slice(i), i > 0 ? src[i - 1] : '', opts, links, inLink)
      if (hit) {
        if (textStart >= 0) {
          const t = src.slice(textStart, i)
          tokens.push({ type: 'text', raw: t, text: t, escaped: false })
          textStart = -1
        }
        tokens.push(hit.token)
        i += hit.consumed
        continue
      }
    }
    if (textStart < 0) {
      textStart = i
    }
    let next = i + 1
    while (next < len) {
      const nc = src.charCodeAt(next)
      if (nc < 128 && SPECIAL_INLINE[nc] === 1) {
        if (nc === 32) {
          if (next + 1 < len && src.charCodeAt(next + 1) === 32) {
            break
          }
        } else if (nc === 10) {
          if (breaks && next + 1 < len) {
            break
          }
        } else {
          break
        }
      } else if (gfm && isGfmUrlAt(src, next, nc)) {
        break
      }
      next++
    }
    i = next
  }
  if (textStart >= 0) {
    const t = src.slice(textStart, len)
    tokens.push({ type: 'text', raw: t, text: t, escaped: false })
  }
  return tokens
}
