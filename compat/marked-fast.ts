import { emitFenced, emitIndented, emitTable } from './marked-fast-blocks.ts'
import {
  countSp,
  emitInline,
  isBlankRange,
  isWs,
  nextLine,
  nlAfter,
  RE_CRLF,
  RE_DEF,
  RE_HTML_BLK,
  setInlineFlags,
  trA,
  trB,
  trimBounds,
} from './marked-fast-inline.ts'
import { emitList } from './marked-fast-list.ts'
import {
  atxA,
  atxB,
  atxH,
  collectDefs,
  isBlockStart,
  isBq,
  isHr,
  isIndented,
  matchAtx,
  matchSetext,
  setEscPipe,
  stripBqStart,
} from './marked-fast-scan.ts'
import type * as M from './marked-inline.ts'

function emitBlockquote(
  s: string,
  p0: number,
  len: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  out: string[],
): number {
  const nl0 = nlAfter(s, p0, len)

  const sa0 = stripBqStart(s, p0, nl0)

  const q0 = nextLine(nl0, len)

  const qnl = q0 < len ? nlAfter(s, q0, len) : len
  if (
    q0 >= len ||
    (!isBq(s, q0, qnl) &&
      (isBlankRange(s, sa0, nl0) ||
        isBlankRange(s, q0, qnl) ||
        isBlockStart(s, q0, qnl, nextLine(qnl, len), nlAfter(s, nextLine(qnl, len), len), gfm)))
  ) {
    out.push('<blockquote>\n')
    emitBlocks(s, sa0, nl0, gfm, breaks, links, out)
    out.push('</blockquote>\n')
    return q0
  }

  if (isBq(s, q0, qnl)) {
    const sa1 = stripBqStart(s, q0, qnl)
    const q1 = nextLine(qnl, len)
    if (
      isBq(s, sa1, qnl) &&
      (q1 >= len || (!isBq(s, q1, nlAfter(s, q1, len)) && isBlankRange(s, q1, nlAfter(s, q1, len))))
    ) {
      out.push('<blockquote>\n')
      emitBlocks(s, sa0, nl0, gfm, breaks, links, out)
      emitBlocks(s, sa1, qnl, gfm, breaks, links, out)
      out.push('</blockquote>\n')
      return q1
    }
  }

  const parts: string[] = [s.slice(sa0, nl0)]

  let p = q0

  let prevBlank = isBlankRange(s, sa0, nl0)
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (isBq(s, p, nl)) {
      const sa = stripBqStart(s, p, nl)
      parts.push(s.slice(sa, nl))
      prevBlank = isBlankRange(s, sa, nl)
      p = nextLine(nl, len)
    } else if (!isBlankRange(s, p, nl) && !prevBlank) {
      const np = nextLine(nl, len)
      const nnl = nlAfter(s, np, len)
      if (!isBlockStart(s, p, nl, np, nnl, gfm)) {
        parts.push(s.slice(p, nl))
        prevBlank = false
        p = np
      } else {
        break
      }
    } else {
      break
    }
  }

  const inner = parts.join('\n')
  out.push('<blockquote>\n')
  emitBlocks(inner, 0, inner.length, gfm, breaks, links, out)
  out.push('</blockquote>\n')
  return p
}

function emitBlocks(
  s: string,
  start: number,
  len: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  out: string[],
): void {
  let p = start
  while (p < len) {
    const nl = nlAfter(s, p, len)
    const ind = countSp(s, p, nl)
    if (p + ind === nl || (isWs(s.charCodeAt(p + ind)) && isBlankRange(s, p, nl))) {
      p = nextLine(nl, len)
      continue
    }
    const ch = s.charCodeAt(p + ind)
    if (ind < 4 && s.charCodeAt(p) !== 9) {
      if (ch === 96 || ch === 126) {
        const np = emitFenced(s, p, nl, len, out)
        if (np >= 0) {
          p = np
          continue
        }
      } else if (ch === 62) {
        p = emitBlockquote(s, p, len, gfm, breaks, links, out)
        continue
      } else if (ch === 45 || ch === 42 || ch === 95) {
        const np = emitList(emitBlocks, s, p, len, gfm, breaks, links, out)
        if (np >= 0) {
          p = np
          continue
        }

        if (isHr(s, p, nl)) {
          out.push('<hr>\n')
          p = nextLine(nl, len)
          continue
        }
      } else if (ch === 43 || (ch >= 48 && ch <= 57)) {
        const np = emitList(emitBlocks, s, p, len, gfm, breaks, links, out)
        if (np >= 0) {
          p = np
          continue
        }
      } else if (ch === 35) {
        if (matchAtx(s, p, nl)) {
          out.push(`<h${atxH}>`)
          emitInline(s, atxA, atxB, gfm, breaks, links, false, out)
          out.push(`</h${atxH}>\n`)
          p = nextLine(nl, len)
          continue
        }
      } else if (ch === 91 && links && RE_DEF.test(s.slice(p, nl))) {
        p = nextLine(nl, len)
        continue
      }
      if (gfm && nl < len) {
        const pi = s.indexOf('|', p)
        if (pi >= 0 && pi < nl) {
          const np = emitTable(s, p, nl, len, gfm, breaks, links, out)
          if (np >= 0) {
            p = np
            continue
          }
        }
      }

      if (ch === 60 && RE_HTML_BLK.test(s.slice(p, nl))) {
        let q = nextLine(nl, len)
        let lastNl = nl
        while (q < len) {
          const qnl = nlAfter(s, q, len)
          if (isBlankRange(s, q, qnl)) {
            break
          }
          lastNl = qnl
          q = nextLine(qnl, len)
        }

        out.push(s.slice(p, lastNl))
        out.push('\n')
        p = nextLine(lastNl, len)
        continue
      }
    }
    if (isIndented(s, p, nl)) {
      p = emitIndented(s, p, len, out)
      continue
    }

    const pStart = p
    let q = nextLine(nl, len)
    let end = nl
    let se = 0
    while (q < len) {
      const qnl = nlAfter(s, q, len)
      se = matchSetext(s, q, qnl)
      if (se > 0) {
        p = nextLine(qnl, len)
        break
      }
      const nq = nextLine(qnl, len)
      if (isBlockStart(s, q, qnl, nq, nlAfter(s, nq, len), gfm)) {
        p = q
        break
      }

      end = qnl
      q = nq
    }
    if (q >= len) {
      p = len
    }
    trimBounds(s, pStart, end)
    const ta = trA
    const tb = trB
    if (se > 0) {
      out.push(`<h${se}>`)
      emitInline(s, ta, tb, gfm, breaks, links, false, out)
      out.push(`</h${se}>\n`)
    } else {
      out.push('<p>')
      emitInline(s, ta, tb, gfm, breaks, links, false, out)
      out.push('</p>\n')
    }
  }
}

export function parseFastHtml(src: string, opts: M.MarkedOptions): string {
  const clean = String(src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src)
  if (!clean) {
    return ''
  }

  const gfm = opts.gfm !== false
  setEscPipe(clean.indexOf('\\|') >= 0)
  setInlineFlags(
    clean.indexOf('  \n') >= 0,
    gfm &&
      (clean.indexOf('http://') >= 0 ||
        clean.indexOf('https://') >= 0 ||
        clean.indexOf('www.') >= 0),
  )

  const out: string[] = []
  emitBlocks(
    clean,
    0,
    clean.length,
    gfm,
    gfm && Boolean(opts.breaks),
    collectDefs(clean, clean.length),
    out,
  )
  return out.length === 1 ? out[0] : out.join('')
}
