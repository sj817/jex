import { emitCodespan, emitLinkOrImg, findCloseDelim } from './marked-fast-links.ts'
import {
  decodeNumEntity,
  escRange,
  getAutoUrl,
  getEntEnd,
  getHardSp,
  isEntityAt,
  isPunct,
  isTrail,
  isWord,
  isWs,
  RE_AUTOLINK,
  RE_INL_STOP,
  RE_INL_STOP_URL,
  RE_INLINE_HTML,
} from './marked-fast-utils.ts'
import * as M from './marked-inline.ts'

export {
  countSp,
  escRange,
  isBlankRange,
  isWord,
  isWs,
  nextLine,
  nlAfter,
  RE_CRLF,
  RE_DEF,
  RE_HTML_BLK,
  RE_WS_RUN,
  setInlineFlags,
  trA,
  trB,
  trimBounds,
} from './marked-fast-utils.ts'

function emitEmph(
  s: string,
  pos: number,
  end: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  inLink: boolean,
  out: string[],
): number {
  const c0 = s.charCodeAt(pos)
  if (c0 === 126) {
    if (!gfm || pos + 2 >= end || s.charCodeAt(pos + 1) !== 126 || isWs(s.charCodeAt(pos + 2))) {
      return 0
    }

    const cl = findCloseDelim(s, '~~', pos + 2, end, false)
    if (cl <= pos + 2) {
      return 0
    }

    out.push('<del>')
    emitInline(s, pos + 2, cl, gfm, breaks, links, inLink, out)
    out.push('</del>')
    return cl + 2 - pos
  }

  const cw = c0 === 95
  if (cw && pos > 0 && isWord(s.charCodeAt(pos - 1))) {
    return 0
  }

  const ch = c0 === 42 ? '*' : '_'
  if (
    pos + 3 < end &&
    s.charCodeAt(pos + 1) === c0 &&
    s.charCodeAt(pos + 2) === c0 &&
    !isWs(s.charCodeAt(pos + 3))
  ) {
    const cl = findCloseDelim(s, ch + ch + ch, pos + 3, end, cw)
    if (cl > pos + 3) {
      out.push('<em><strong>')
      emitInline(s, pos + 3, cl, gfm, breaks, links, inLink, out)
      out.push('</strong></em>')
      return cl + 3 - pos
    }
  }

  if (pos + 2 < end && s.charCodeAt(pos + 1) === c0 && !isWs(s.charCodeAt(pos + 2))) {
    const cl = findCloseDelim(s, ch + ch, pos + 2, end, cw)
    if (cl > pos + 2) {
      out.push('<strong>')
      emitInline(s, pos + 2, cl, gfm, breaks, links, inLink, out)
      out.push('</strong>')
      return cl + 2 - pos
    }
  }

  if (pos + 1 < end && s.charCodeAt(pos + 1) !== c0 && !isWs(s.charCodeAt(pos + 1))) {
    const cl = findCloseDelim(s, ch, pos + 1, end, cw)
    if (cl > pos + 1) {
      out.push('<em>')
      emitInline(s, pos + 1, cl, gfm, breaks, links, inLink, out)
      out.push('</em>')
      return cl + 1 - pos
    }
  }

  return 0
}

function emitSpecial(
  s: string,
  pos: number,
  end: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  inLink: boolean,
  out: string[],
): number {
  const c0 = s.charCodeAt(pos)
  if (c0 === 92) {
    if (pos + 1 < end) {
      const c1 = s.charCodeAt(pos + 1)
      if (c1 === 10 && pos + 2 < end) {
        out.push('<br>')
        return 2
      }

      if (isPunct(c1)) {
        escRange(s, pos + 1, pos + 2, true, out)
        return 2
      }
    }

    return 0
  }

  if (c0 === 32) {
    let k = pos
    while (k < end && s.charCodeAt(k) === 32) {
      k++
    }
    if (k - pos >= 2 && k < end && s.charCodeAt(k) === 10) {
      let p = k + 1
      while (p < end && isWs(s.charCodeAt(p))) {
        p++
      }

      if (p < end) {
        out.push('<br>')
        return k + 1 - pos
      }
    }

    return 0
  }

  if (c0 === 10) {
    if (gfm && breaks && pos + 1 < end) {
      out.push('<br>')
      return 1
    }

    return 0
  }

  if (c0 === 96) {
    return emitCodespan(s, pos, end, out)
  }

  if (c0 === 60) {
    const rest = s.slice(pos, end)
    const a = RE_AUTOLINK.exec(rest)
    if (a) {
      const t = a[1]
      const href = !t.includes(':') && t.includes('@') ? `mailto:${t}` : t
      const cl = M.cleanUrl(href)
      if (cl === null) {
        escRange(t, 0, t.length, false, out)
      } else {
        out.push('<a href="')
        escRange(cl, 0, cl.length, true, out)
        out.push('">')
        escRange(t, 0, t.length, false, out)
        out.push('</a>')
      }

      return a[0].length
    }
    const h = RE_INLINE_HTML.exec(rest)
    if (h) {
      out.push(h[0])
      return h[0].length
    }

    return 0
  }

  if (c0 === 91 || c0 === 33) {
    return emitLinkOrImg(emitInline, s, pos, end, gfm, breaks, links, inLink, out)
  }

  if (c0 === 42 || c0 === 95 || c0 === 126) {
    return emitEmph(s, pos, end, gfm, breaks, links, inLink, out)
  }

  if (
    gfm &&
    !inLink &&
    (c0 === 104 || c0 === 119) &&
    (pos === 0 || !isWord(s.charCodeAt(pos - 1)))
  ) {
    let p = 0
    if (c0 === 104) {
      p = isHttpAt(s, pos, end)
    } else if (
      pos + 4 <= end &&
      s.charCodeAt(pos + 1) === 119 &&
      s.charCodeAt(pos + 2) === 119 &&
      s.charCodeAt(pos + 3) === 46
    ) {
      p = 4
    }
    if (p === 0) {
      return 0
    }

    let e = pos + p
    while (e < end && !isWs(s.charCodeAt(e)) && s.charCodeAt(e) !== 60) {
      e++
    }

    if (e === pos + p) {
      return 0
    }

    while (e > pos + p && isTrail(s.charCodeAt(e - 1))) {
      e--
    }
    const rawUrl = s.slice(pos, e)
    const href = rawUrl.startsWith('www.') ? `http://${rawUrl}` : rawUrl
    const cl = M.cleanUrl(href)
    if (cl === null) {
      escRange(rawUrl, 0, rawUrl.length, false, out)
    } else {
      out.push('<a href="')
      escRange(cl, 0, cl.length, true, out)
      out.push('">')
      escRange(rawUrl, 0, rawUrl.length, false, out)
      out.push('</a>')
    }
    return e - pos
  }
  return 0
}

function isHttpAt(s: string, i: number, end: number): number {
  if (
    i + 7 > end ||
    s.charCodeAt(i + 1) !== 116 ||
    s.charCodeAt(i + 2) !== 116 ||
    s.charCodeAt(i + 3) !== 112
  ) {
    return 0
  }
  if (s.charCodeAt(i + 4) === 58 && s.charCodeAt(i + 5) === 47 && s.charCodeAt(i + 6) === 47) {
    return 7
  }
  if (
    i + 8 <= end &&
    s.charCodeAt(i + 4) === 115 &&
    s.charCodeAt(i + 5) === 58 &&
    s.charCodeAt(i + 6) === 47 &&
    s.charCodeAt(i + 7) === 47
  ) {
    return 8
  }
  return 0
}

function emitLineBreak(
  s: string,
  i: number,
  ts: number,
  end: number,
  breaks: boolean,
  out: string[],
): number {
  if (getHardSp() && i >= ts + 2 && s.charCodeAt(i - 1) === 32 && s.charCodeAt(i - 2) === 32) {
    let sp = i - 2
    while (sp > ts && s.charCodeAt(sp - 1) === 32) {
      sp--
    }
    let q = i + 1
    while (q < end && isWs(s.charCodeAt(q))) {
      q++
    }
    if (q < end) {
      if (sp > ts) {
        out.push(s.slice(ts, sp))
      }
      out.push('<br>')
      return i + 1
    }
  }
  if (breaks && i + 1 < end) {
    if (i > ts) {
      out.push(s.slice(ts, i))
    }
    out.push('<br>')
    return i + 1
  }
  return -1
}

function emitAmpEntity(s: string, i: number, ts: number, end: number, out: string[]): number {
  const cp = decodeNumEntity(s, i + 1, end)
  if (cp >= 0) {
    if (i > ts) {
      out.push(s.slice(ts, i))
    }
    let rep: string
    if (cp === 38) {
      rep = '&amp;'
    } else if (cp === 60) {
      rep = '&lt;'
    } else if (cp === 62) {
      rep = '&gt;'
    } else if (cp === 34) {
      rep = '&quot;'
    } else if (cp === 39) {
      rep = '&#39;'
    } else {
      rep = String.fromCodePoint(cp)
    }
    out.push(rep)
    return getEntEnd()
  }
  if (!isEntityAt(s, i + 1, end)) {
    if (i > ts) {
      out.push(s.slice(ts, i))
    }
    out.push('&amp;')
    return i + 1
  }
  return -1
}

export function emitInline(
  s: string,
  start: number,
  end: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  inLink: boolean,
  out: string[],
): void {
  const auto = getAutoUrl() && gfm && !inLink
  const re = auto ? RE_INL_STOP_URL : RE_INL_STOP
  let i = start
  let ts = start
  while (i < end) {
    re.lastIndex = i
    if (!re.test(s)) {
      break
    }
    const ep = re.lastIndex
    const lc = s.charCodeAt(ep - 1)
    let hit = ep - 1
    if (auto) {
      if (lc === 47) {
        hit = s.charCodeAt(ep - 4) === 115 ? ep - 8 : ep - 7
      } else if (lc === 46) {
        hit = ep - 4
      }
    }
    if (hit >= end) {
      break
    }
    i = hit
    const c = s.charCodeAt(i)
    if (c === 10) {
      const next = emitLineBreak(s, i, ts, end, breaks, out)
      if (next >= 0) {
        i = next
        ts = next
      } else {
        i++
      }
      continue
    }
    if (c === 38) {
      const next = emitAmpEntity(s, i, ts, end, out)
      if (next >= 0) {
        i = next
        ts = next
      } else {
        i++
      }
      continue
    }
    let esc = ''
    if (c === 62) {
      esc = '&gt;'
    } else if (c === 34) {
      esc = '&quot;'
    } else if (c === 39) {
      esc = '&#39;'
    }
    if (esc) {
      if (i > ts) {
        out.push(s.slice(ts, i))
      }
      out.push(esc)
      i++
      ts = i
      continue
    }
    if (
      ((c === 104 || c === 119) && i > 0 && isWord(s.charCodeAt(i - 1))) ||
      (c === 33 && (i + 1 >= end || s.charCodeAt(i + 1) !== 91)) ||
      (c === 95 && i > 0 && isWord(s.charCodeAt(i - 1))) ||
      (c === 126 && (i + 2 >= end || s.charCodeAt(i + 1) !== 126))
    ) {
      i++
      continue
    }
    if (i > ts) {
      out.push(s.slice(ts, i))
    }
    const n = emitSpecial(s, i, end, gfm, breaks, links, inLink, out)
    if (n > 0) {
      i += n
      ts = i
      continue
    }
    if (c === 60) {
      out.push('&lt;')
      i++
      ts = i
      continue
    }
    ts = i
    i++
  }
  if (ts < end) {
    out.push(s.slice(ts, end))
  }
}
