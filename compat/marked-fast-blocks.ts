import {
  countSp,
  emitInline,
  escRange,
  isBlankRange,
  isWs,
  nextLine,
  nlAfter,
  trA,
  trB,
  trimBounds,
} from './marked-fast-inline.ts'
import {
  gEscPipe,
  isFenceClose,
  isHr,
  isIndented,
  isTblDelim,
  matchAtx,
  splitRow,
} from './marked-fast-scan.ts'
import * as M from './marked-inline.ts'

export function emitFenced(s: string, a: number, nl: number, len: number, out: string[]): number {
  const ind = countSp(s, a, nl)

  let k = a + ind

  const fc = s.charCodeAt(k)

  let fl = 0
  while (k < nl && s.charCodeAt(k) === fc) {
    k++
    fl++
  }

  if (fl < 3) {
    return -1
  }
  trimBounds(s, k, nl)

  const ia = trA

  const ib = trB
  if (fc === 96) {
    const bi = s.indexOf('`', ia)
    if (bi >= 0 && bi < ib) {
      return -1
    }
  }

  out.push('<pre><code')
  if (ia < ib) {
    let sp = ia
    while (sp < ib && !isWs(s.charCodeAt(sp))) {
      sp++
    }
    const lang = M.unescapeBackslash(s.slice(ia, sp))
    out.push(' class="language-')
    escRange(lang, 0, lang.length, true, out)
    out.push('"')
  }

  out.push('>')
  const bodyStart = nextLine(nl, len)
  let p = bodyStart
  let bodyEnd = len
  let after = len
  while (p < len) {
    const lnl = nlAfter(s, p, len)
    if (isFenceClose(s, p, lnl, fc, fl)) {
      bodyEnd = p
      after = nextLine(lnl, len)
      break
    }
    p = nextLine(lnl, len)
  }
  if (bodyEnd > bodyStart) {
    const endTrim = s.charCodeAt(bodyEnd - 1) === 10 ? bodyEnd - 1 : bodyEnd
    escRange(s, bodyStart, endTrim, true, out)
    out.push(endTrim > bodyStart ? '\n</code></pre>\n' : '</code></pre>\n')
  } else {
    out.push('</code></pre>\n')
  }
  return after
}

const TH_TAGS = ['<th>', '<th align="left">', '<th align="right">', '<th align="center">']
const TD_TAGS = ['<td>', '<td align="left">', '<td align="right">', '<td align="center">']
const tblCells: number[] = []
const tblAligns: number[] = []
function splitRowBounds(s: string, p: number, q: number): number {
  tblCells.length = 0
  trimBounds(s, p, q)
  let a = trA
  let b = trB
  if (a < b && s.charCodeAt(a) === 124) {
    a++
  }

  if (b > a && s.charCodeAt(b - 1) === 124) {
    b--
  }
  let cs = a
  while (cs <= b) {
    const np = s.indexOf('|', cs)
    if (np < 0 || np >= b) {
      trimBounds(s, cs, b)
      tblCells.push(trA)
      tblCells.push(trB)
      break
    }
    trimBounds(s, cs, np)
    tblCells.push(trA)
    tblCells.push(trB)
    cs = np + 1
  }
  return tblCells.length >> 1
}

export function emitTable(
  s: string,
  a: number,
  nl: number,
  len: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  out: string[],
): number {
  const p2 = nextLine(nl, len)
  if (p2 >= len) {
    return -1
  }

  const nl2 = nlAfter(s, p2, len)
  if (!isTblDelim(s, p2, nl2)) {
    return -1
  }
  const dCnt = splitRowBounds(s, p2, nl2)
  tblAligns.length = 0
  for (let c = 0; c < dCnt; c++) {
    const da = Number(tblCells[c * 2])
    const db = Number(tblCells[c * 2 + 1])
    const l = da < db && s.charCodeAt(da) === 58 ? 1 : 0
    const r = db > da && s.charCodeAt(db - 1) === 58 ? 2 : 0
    tblAligns.push(l | r)
  }
  const escH = gEscPipe ? s.indexOf('\\|', a) : -1
  if (escH >= 0 && escH < nl) {
    const hRaw = splitRow(s.slice(a, nl))
    if (hRaw.length !== dCnt) {
      return -1
    }

    out.push('<table>\n<thead>\n<tr>\n')
    for (let c = 0; c < dCnt; c++) {
      out.push(TH_TAGS[Number(tblAligns[c])])
      const hc = String(hRaw[c])
      emitInline(hc, 0, hc.length, gfm, breaks, links, false, out)
      out.push('</th>\n')
    }
  } else {
    const hCnt = splitRowBounds(s, a, nl)
    if (hCnt !== dCnt) {
      return -1
    }
    out.push('<table>\n<thead>\n<tr>\n')
    for (let c = 0; c < dCnt; c++) {
      out.push(TH_TAGS[Number(tblAligns[c])])
      emitInline(
        s,
        Number(tblCells[c * 2]),
        Number(tblCells[c * 2 + 1]),
        gfm,
        breaks,
        links,
        false,
        out,
      )
      out.push('</th>\n')
    }
  }
  out.push('</tr>\n</thead>\n')
  let p = nextLine(nl2, len)
  let hasBody = false
  while (p < len) {
    const lnl = nlAfter(s, p, len)
    if (isBlankRange(s, p, lnl)) {
      break
    }

    const rp = s.indexOf('|', p)
    if (rp < 0 || rp >= lnl) {
      break
    }
    const fcInd = countSp(s, p, lnl)
    const fc = p + fcInd < lnl ? s.charCodeAt(p + fcInd) : 0
    if (
      fcInd < 4 &&
      (fc === 96 ||
        fc === 126 ||
        (fc === 35 && matchAtx(s, p, lnl)) ||
        ((fc === 45 || fc === 42 || fc === 95) && isHr(s, p, lnl)))
    ) {
      break
    }
    if (!hasBody) {
      out.push('<tbody>')
      hasBody = true
    }

    out.push('<tr>\n')
    const escR = gEscPipe ? s.indexOf('\\|', p) : -1
    if (escR >= 0 && escR < lnl) {
      const cs = splitRow(s.slice(p, lnl))
      for (let c = 0; c < dCnt; c++) {
        const cell = String(cs[c] ?? '')
        out.push(TD_TAGS[Number(tblAligns[c])])
        emitInline(cell, 0, cell.length, gfm, breaks, links, false, out)
        out.push('</td>\n')
      }
    } else {
      const cCnt = splitRowBounds(s, p, lnl)
      for (let c = 0; c < dCnt; c++) {
        out.push(TD_TAGS[Number(tblAligns[c])])
        if (c < cCnt) {
          emitInline(
            s,
            Number(tblCells[c * 2]),
            Number(tblCells[c * 2 + 1]),
            gfm,
            breaks,
            links,
            false,
            out,
          )
        }
        out.push('</td>\n')
      }
    }
    out.push('</tr>\n')
    p = nextLine(lnl, len)
  }

  out.push(hasBody ? '</tbody></table>\n' : '</table>\n')
  return p
}

export function emitIndented(s: string, p0: number, len: number, out: string[]): number {
  let p = p0
  let lastNl = p0
  const parts: string[] = []
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (isIndented(s, p, nl)) {
      parts.push(s.slice(p + (s.charCodeAt(p) === 9 ? 1 : 4), nl))
      lastNl = nl
      p = nextLine(nl, len)
    } else if (isBlankRange(s, p, nl)) {
      parts.push('')
      p = nextLine(nl, len)
    } else {
      break
    }
  }
  while (parts.length > 0 && parts[parts.length - 1] === '') {
    parts.pop()
  }
  const txt = parts.join('\n')
  out.push('<pre><code>')
  escRange(txt, 0, txt.length, true, out)
  out.push(txt ? '\n</code></pre>\n' : '</code></pre>\n')
  return nextLine(lastNl, len)
}
