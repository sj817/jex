import { escRange, hasNonSpace, isPunct, isWord, isWs, RE_WS_RUN } from './marked-fast-utils.ts'
import * as M from './marked-inline.ts'

function findCodespanEnd(s: string, pos: number, end: number): number {
  let t = 0
  while (pos + t < end && s.charCodeAt(pos + t) === 96) {
    t++
  }
  if (t === 0) {
    return -1
  }

  const fence = t === 1 ? '`' : '`'.repeat(t)
  for (let p = pos + t; p < end; ) {
    const idx = s.indexOf(fence, p)
    if (idx === -1 || idx + t > end) {
      return -1
    }
    if (
      (idx === pos + t || s.charCodeAt(idx - 1) !== 96) &&
      (idx + t >= end || s.charCodeAt(idx + t) !== 96)
    ) {
      return idx
    }
    p = idx + 1
  }
  return -1
}

export function emitCodespan(s: string, pos: number, end: number, out: string[]): number {
  let t = 0
  while (pos + t < end && s.charCodeAt(pos + t) === 96) {
    t++
  }

  const close = findCodespanEnd(s, pos, end)
  if (close < 0) {
    return 0
  }

  const rawInner = s.slice(pos + t, close)

  const norm = rawInner.indexOf('\n') >= 0 ? rawInner.replace(/\n/g, ' ') : rawInner

  let ia = 0

  let ib = norm.length
  if (
    ib >= 2 &&
    norm.charCodeAt(0) === 32 &&
    norm.charCodeAt(ib - 1) === 32 &&
    hasNonSpace(norm, 0, ib)
  ) {
    ia = 1
    ib--
  }
  out.push('<code>')
  escRange(norm, ia, ib, true, out)
  out.push('</code>')
  return close + t - pos
}

function findBracket(s: string, start: number, end: number): number {
  let d = 0
  for (let i = start; i < end; i++) {
    const c = s.charCodeAt(i)
    if (c === 92) {
      i++
      continue
    }
    if (c === 96) {
      const cl = findCodespanEnd(s, i, end)
      if (cl >= 0) {
        let t = 0
        while (s.charCodeAt(i + t) === 96) {
          t++
        }
        i = cl + t - 1
        continue
      }
    }
    if (c === 91) {
      d++
    } else if (c === 93 && --d === 0) {
      return i
    }
  }
  return -1
}

export function findCloseDelim(
  s: string,
  delim: string,
  start: number,
  end: number,
  checkWord: boolean,
): number {
  const dl = delim.length

  const d0 = delim.charCodeAt(0)
  for (let i = start; i <= end - dl; i++) {
    const c = s.charCodeAt(i)
    if (c === 92) {
      i++
      continue
    }
    if (c === 96) {
      const cl = findCodespanEnd(s, i, end)
      if (cl >= 0) {
        let t = 0
        while (s.charCodeAt(i + t) === 96) {
          t++
        }
        i = cl + t - 1
        continue
      }
    }
    if (c === d0 && (dl === 1 || s.startsWith(delim, i))) {
      const prev = i > 0 ? s.charCodeAt(i - 1) : 0
      const next = i + dl < end ? s.charCodeAt(i + dl) : 0
      if (
        (prev === 0 || !isWs(prev)) &&
        (!checkWord || next === 0 || !isWord(next)) &&
        (dl !== 1 || (prev !== d0 && next !== d0))
      ) {
        return i
      }
    }
  }
  return -1
}

export function emitPlainText(s: string, a: number, b: number, out: string[]): void {
  let i = a
  while (i < b) {
    const c = s.charCodeAt(i)
    if (c === 92 && i + 1 < b && isPunct(s.charCodeAt(i + 1))) {
      escRange(s, i + 1, i + 2, true, out)
      i += 2
      continue
    }
    if (c === 96) {
      const cl = findCodespanEnd(s, i, b)
      if (cl >= 0) {
        let t = 0
        while (s.charCodeAt(i + t) === 96) {
          t++
        }
        out.push(s.slice(i + t, cl))
        i = cl + t
        continue
      }
    }
    if (c === 42 || c === 95 || c === 126) {
      i++
      continue
    }
    out.push(s.slice(i, i + 1))
    i++
  }
}

export type EmitInlineFn = (
  s: string,
  start: number,
  end: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  inLink: boolean,
  out: string[],
) => void

export function emitLinkOrImg(
  emitInlineFn: EmitInlineFn,
  s: string,
  pos: number,
  end: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  inLink: boolean,
  out: string[],
): number {
  const isImg = s.charCodeAt(pos) === 33
  if ((isImg && (pos + 1 >= end || s.charCodeAt(pos + 1) !== 91)) || (!isImg && inLink)) {
    return 0
  }
  const open = isImg ? pos + 1 : pos

  const cb = findBracket(s, open, end)
  if (cb < 0) {
    return 0
  }

  const la = open + 1

  const lb = cb

  const after = cb + 1

  let href = ''

  let title: string | null = null

  let endPos = after
  if (after < end && s.charCodeAt(after) === 40) {
    let i = after + 1
    while (i < end && isWs(s.charCodeAt(i))) {
      i++
    }
    if (i < end && s.charCodeAt(i) === 60) {
      const cl = s.indexOf('>', i + 1)
      if (cl < 0 || cl >= end) {
        return 0
      }
      href = M.unescapeBackslash(s.slice(i + 1, cl))
      i = cl + 1
    } else {
      let p = 0
      const hs = i
      while (i < end) {
        const cc = s.charCodeAt(i)
        if (cc === 92 && i + 1 < end) {
          i += 2
          continue
        }
        if (cc === 40) {
          p++
        } else if (cc === 41) {
          if (p === 0) {
            break
          }
          p--
        } else if (cc === 32 || cc === 9 || cc === 10) {
          break
        }
        i++
      }
      href = M.unescapeBackslash(s.slice(hs, i))
    }
    while (i < end && isWs(s.charCodeAt(i))) {
      i++
    }
    if (i < end && (s.charCodeAt(i) === 34 || s.charCodeAt(i) === 39 || s.charCodeAt(i) === 40)) {
      const qc = s.charCodeAt(i) === 40 ? 41 : s.charCodeAt(i)
      const ts = ++i
      while (i < end && s.charCodeAt(i) !== qc) {
        i += s.charCodeAt(i) === 92 && i + 1 < end ? 2 : 1
      }
      if (i >= end) {
        return 0
      }
      title = M.unescapeBackslash(s.slice(ts, i++))
      while (i < end && isWs(s.charCodeAt(i))) {
        i++
      }
    }
    if (i >= end || s.charCodeAt(i) !== 41) {
      return 0
    }
    endPos = i + 1
  } else if (links) {
    let rk = s.slice(la, lb)
    if (after < end && s.charCodeAt(after) === 91) {
      const cr = findBracket(s, after, end)
      if (cr >= 0) {
        const ex = s.slice(after + 1, cr)
        if (ex) {
          rk = ex
        }
        endPos = cr + 1
      }
    }
    const def = links[rk.trim().replace(RE_WS_RUN, ' ').toLowerCase()]
    if (!def) {
      return 0
    }
    href = def.href
    title = def.title
  } else {
    return 0
  }
  const clean = M.cleanUrl(href)
  if (clean === null) {
    if (isImg) {
      emitPlainText(s, la, lb, out)
    } else {
      emitInlineFn(s, la, lb, gfm, breaks, links, true, out)
    }
    return endPos - pos
  }
  if (isImg) {
    out.push('<img src="')
    escRange(clean, 0, clean.length, true, out)
    out.push('" alt="')
    emitPlainText(s, la, lb, out)
    out.push('"')
    if (title) {
      out.push(' title="')
      escRange(title, 0, title.length, true, out)
      out.push('"')
    }
    out.push('>')
  } else {
    out.push('<a href="')
    escRange(clean, 0, clean.length, true, out)
    out.push('"')
    if (title) {
      out.push(' title="')
      escRange(title, 0, title.length, true, out)
      out.push('"')
    }
    out.push('>')
    emitInlineFn(s, la, lb, gfm, breaks, links, true, out)
    out.push('</a>')
  }
  return endPos - pos
}
