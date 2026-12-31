import { hasNonSpace, RE_LF, RE_WS_RUN, unescapeBackslash } from './marked-render-inline.ts'
import type {
  CodespanToken,
  ImageToken,
  Links,
  LinkToken,
  MarkedOptions,
  Token,
} from './marked-types.ts'

function findMatchingBracket(src: string, start: number): number {
  let depth = 0

  const len = src.length
  for (let i = start; i < len; i++) {
    const c = src.charCodeAt(i)
    if (c === 92) {
      i++
      continue
    }
    if (c === 96) {
      let ticks = 1
      while (i + ticks < len && src.charCodeAt(i + ticks) === 96) {
        ticks++
      }
      const close = src.indexOf(ticks === 1 ? '`' : '`'.repeat(ticks), i + ticks)
      if (close !== -1) {
        i = close + ticks - 1
        continue
      }
    }
    if (c === 91) {
      depth++
    } else if (c === 93 && --depth === 0) {
      return i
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
    while (i < src.length && (src[i] === ' ' || src[i] === '\t' || src[i] === '\n')) {
      i++
    }
  }
  skipWs()

  let href = ''
  if (src[i] === '<') {
    const close = src.indexOf('>', i + 1)
    if (close === -1) {
      return null
    }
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
      if (src[i] === '(') {
        parens++
      } else if (src[i] === ')') {
        if (parens === 0) {
          break
        }
        parens--
      } else if (src[i] === ' ' || src[i] === '\t' || src[i] === '\n') {
        break
      }
      i++
    }
    href = src.slice(hStart, i)
  }
  skipWs()

  let title: string | null = null
  if (i < src.length && (src[i] === '"' || src[i] === "'" || src[i] === '(')) {
    const closeCh = src[i] === '(' ? ')' : src[i]
    const tStart = ++i
    while (i < src.length && src[i] !== closeCh) {
      i += src[i] === '\\' && i + 1 < src.length ? 2 : 1
    }
    if (i >= src.length) {
      return null
    }
    title = unescapeBackslash(src.slice(tStart, i++))
    skipWs()
  }
  return src[i] === ')' ? { href: unescapeBackslash(href), title, end: i + 1 } : null
}

export type LexInlineFn = (
  src: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
) => Token[]

function makeLinkToken(
  lexInlineFn: LexInlineFn,
  isImg: boolean,
  raw: string,
  href: string,
  title: string | null,
  label: string,
  opts: MarkedOptions,
  links: Links,
): LinkToken | ImageToken {
  const tokens = lexInlineFn(label, opts, links, !isImg)
  return isImg
    ? { type: 'image', raw, href, title, text: label, tokens }
    : { type: 'link', raw, href, title, text: label, tokens }
}

export function matchLinkOrImage(
  lexInlineFn: LexInlineFn,
  src: string,
  opts: MarkedOptions,
  links: Links,
  inLink: boolean,
): { token: LinkToken | ImageToken; consumed: number } | null {
  const isImg = src[0] === '!'
  if ((isImg && src[1] !== '[') || (!isImg && inLink)) {
    return null
  }
  const openIdx = isImg ? 1 : 0

  const closeBr = findMatchingBracket(src, openIdx)
  if (closeBr === -1) {
    return null
  }

  const label = src.slice(openIdx + 1, closeBr)

  const after = closeBr + 1
  if (src[after] === '(') {
    const d = parseLinkDest(src, after)
    if (!d) {
      return null
    }
    return {
      token: makeLinkToken(
        lexInlineFn,
        isImg,
        src.slice(0, d.end),
        d.href,
        d.title,
        label,
        opts,
        links,
      ),
      consumed: d.end,
    }
  }
  let refKey = label

  let endPos = after
  if (src[after] === '[') {
    const closeRef = findMatchingBracket(src, after)
    if (closeRef !== -1) {
      const explicit = src.slice(after + 1, closeRef)
      if (explicit) {
        refKey = explicit
      }
      endPos = closeRef + 1
    }
  }

  const def = links[refKey.trim().replace(RE_WS_RUN, ' ').toLowerCase()]
  if (!def) {
    return null
  }
  return {
    token: makeLinkToken(
      lexInlineFn,
      isImg,
      src.slice(0, endPos),
      def.href,
      def.title,
      label,
      opts,
      links,
    ),
    consumed: endPos,
  }
}

export function matchCodespan(src: string): { token: CodespanToken; consumed: number } | null {
  const len = src.length

  let ticks = 0
  while (ticks < len && src.charCodeAt(ticks) === 96) {
    ticks++
  }
  if (ticks === 0) {
    return null
  }
  const fence = ticks === 1 ? '`' : '`'.repeat(ticks)
  for (let pos = ticks; pos < len; ) {
    const idx = src.indexOf(fence, pos)
    if (idx === -1) {
      return null
    }
    if (
      (idx === ticks || src.charCodeAt(idx - 1) !== 96) &&
      (idx + ticks >= len || src.charCodeAt(idx + ticks) !== 96)
    ) {
      let inner = src.slice(ticks, idx)
      if (inner.indexOf('\n') >= 0) {
        inner = inner.replace(RE_LF, ' ')
      }
      if (
        inner.length >= 2 &&
        inner.charCodeAt(0) === 32 &&
        inner.charCodeAt(inner.length - 1) === 32 &&
        hasNonSpace(inner)
      ) {
        inner = inner.slice(1, -1)
      }
      const end = idx + ticks
      return { token: { type: 'codespan', raw: src.slice(0, end), text: inner }, consumed: end }
    }
    pos = idx + 1
  }
  return null
}
