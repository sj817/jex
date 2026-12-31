import * as M from './marked-inline.ts'
import { RE_CRLF, RE_DEF, RE_HTML_BLK, RE_WS_RUN, countSp, emitInline, escRange, isBlankRange, isWs, nextLine, nlAfter, setInlineFlags, trA, trB, trimBounds } from './marked-fast-inline.ts'
let gEscPipe = false
function isFenceClose(s: string, a: number, b: number, fc: number, min: number): boolean {
  const ind = countSp(s, a, b); if (ind > 3) return false
  let k = a + ind; let n = 0; while (k < b && s.charCodeAt(k) === fc) { k++; n++ }
  if (n < min) return false; while (k < b && (s.charCodeAt(k) === 32 || s.charCodeAt(k) === 9)) k++; return k === b
}
function isIndented(s: string, a: number, b: number): boolean { return a < b && (s.charCodeAt(a) === 9 || (b - a >= 4 && s.charCodeAt(a) === 32 && s.charCodeAt(a + 1) === 32 && s.charCodeAt(a + 2) === 32 && s.charCodeAt(a + 3) === 32)) }
function isBq(s: string, a: number, b: number): boolean { const ind = countSp(s, a, b); return ind < 4 && a + ind < b && s.charCodeAt(a + ind) === 62 }
function stripBqStart(s: string, a: number, b: number): number { let k = a + countSp(s, a, b) + 1; if (k < b && s.charCodeAt(k) === 32) k++; return k }
function isHr(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b); if (ind > 3 || a + ind >= b) return false
  const fc = s.charCodeAt(a + ind); if (fc !== 45 && fc !== 42 && fc !== 95) return false
  let n = 0; for (let k = a + ind; k < b; k++) { const c = s.charCodeAt(k); if (c === fc) n++; else if (c !== 32 && c !== 9) return false }
  return n >= 3
}
function matchSetext(s: string, a: number, b: number): number {
  const ind = countSp(s, a, b); if (ind > 3 || a + ind >= b) return 0
  let k = a + ind; const fc = s.charCodeAt(k); if (fc !== 61 && fc !== 45) return 0
  while (k < b && s.charCodeAt(k) === fc) k++
  while (k < b && (s.charCodeAt(k) === 32 || s.charCodeAt(k) === 9)) k++
  return k === b ? (fc === 61 ? 1 : 2) : 0
}
let atxH = 0; let atxA = 0; let atxB = 0
function matchAtx(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b); if (ind > 3 || a + ind >= b || s.charCodeAt(a + ind) !== 35) return false
  let k = a + ind; let h = 0; while (k < b && s.charCodeAt(k) === 35 && h < 7) { k++; h++ }
  if (h > 6 || (k < b && s.charCodeAt(k) !== 32 && s.charCodeAt(k) !== 9)) return false
  let ta = k; while (ta < b && (s.charCodeAt(ta) === 32 || s.charCodeAt(ta) === 9)) ta++
  let tb = b; while (tb > ta && (s.charCodeAt(tb - 1) === 32 || s.charCodeAt(tb - 1) === 9)) tb--
  let ce = tb; while (ce > ta && s.charCodeAt(ce - 1) === 35) ce--
  if (ce < tb && (ce === ta || s.charCodeAt(ce - 1) === 32 || s.charCodeAt(ce - 1) === 9)) { tb = ce; while (tb > ta && (s.charCodeAt(tb - 1) === 32 || s.charCodeAt(tb - 1) === 9)) tb-- }
  atxH = h; atxA = ta; atxB = tb; return true
}
let lhInd = 0; let lhKind = 0; let lhMark = 0
function matchListHead(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b); if (ind > 3 || a + ind >= b) return false
  const k = a + ind; const c = s.charCodeAt(k); let be = k
  if (c === 45 || c === 42 || c === 43) be = k + 1
  else if (c >= 48 && c <= 57) {
    let d = k; while (d < b && d - k < 9 && s.charCodeAt(d) >= 48 && s.charCodeAt(d) <= 57) d++
    if (d === b || (s.charCodeAt(d) !== 46 && s.charCodeAt(d) !== 41)) return false
    be = d + 1
  } else return false
  let sp = be; while (sp < b && (s.charCodeAt(sp) === 32 || s.charCodeAt(sp) === 9)) sp++
  if (sp === be && sp < b) return false
  lhInd = sp - a; if (be === k + 1) { lhKind = 0; lhMark = c }
  else { lhKind = s.charCodeAt(be - 1) === 46 ? 1 : 2; let v = 0; for (let j = k; j < be - 1; j++) v = v * 10 + (s.charCodeAt(j) - 48); lhMark = v }
  return true }
function isTblDelim(s: string, a: number, b: number): boolean {
  let i = a + countSp(s, a, b); if (i >= b) return false
  let pipes = 0; if (s.charCodeAt(i) === 124) { pipes++; i++ }
  let cells = 0
  while (i < b) {
    while (i < b && (s.charCodeAt(i) === 32 || s.charCodeAt(i) === 9)) i++
    if (i >= b) break
    if (s.charCodeAt(i) === 58) i++
    let d = 0; while (i < b && s.charCodeAt(i) === 45) { i++; d++ }
    if (d === 0) return false
    if (i < b && s.charCodeAt(i) === 58) i++
    while (i < b && (s.charCodeAt(i) === 32 || s.charCodeAt(i) === 9)) i++
    cells++
    if (i < b) { if (s.charCodeAt(i) !== 124) return false; pipes++; i++ }
  }
  return cells > 0 && pipes >= 1
}
function isBlockStart(s: string, a: number, b: number, nA: number, nB: number, gfm: boolean): boolean {
  if (a === b) return true
  const ind = countSp(s, a, b); if (a + ind === b) return true
  const ch = s.charCodeAt(a + ind); if (isWs(ch)) return isBlankRange(s, a, b)
  if (ind > 3) return false
  if (ch === 35) return matchAtx(s, a, b)
  if (ch === 96 || ch === 126) { let k = a + ind; let n = 0; while (k < b && s.charCodeAt(k) === ch) { k++; n++ } return n >= 3 }
  if (ch === 62) return true
  if (ch === 45 || ch === 42 || ch === 95) return isHr(s, a, b) || matchListHead(s, a, b)
  if (ch === 43 || (ch >= 48 && ch <= 57)) return matchListHead(s, a, b)
  if (ch === 60) return RE_HTML_BLK.test(s.slice(a, b))
  if (!gfm || nA >= nB) return false; const pi = s.indexOf('|', a); return pi >= 0 && pi < b && isTblDelim(s, nA, nB)
}
function splitRow(line: string): string[] {
  if (line.indexOf("\\|") >= 0) return line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '').replace(/\\\|/g, '\0').split('|').map(c => c.replace(/\0/g, '|').trim())
  trimBounds(line, 0, line.length); let a = trA; let b = trB
  if (a < b && line.charCodeAt(a) === 124) a++; if (b > a && line.charCodeAt(b - 1) === 124) b--
  const out: string[] = []; let cs = a
  for (let i = a; i < b; i++) if (line.charCodeAt(i) === 124) { trimBounds(line, cs, i); out.push(line.slice(trA, trB)); cs = i + 1 }
  trimBounds(line, cs, b); out.push(line.slice(trA, trB)); return out
}
function collectDefs(s: string, len: number): M.Links | null {
  if (s.indexOf(']:') < 0) return null
  let links: M.Links | null = null; let p = 0
  while (p < len) {
    const nl = nlAfter(s, p, len); const ind = countSp(s, p, nl)
    if (ind < 4 && p + ind < nl && s.charCodeAt(p + ind) === 91) {
      const m = RE_DEF.exec(s.slice(p, nl))
      if (m) {
        const tag = m[1].trim().replace(RE_WS_RUN, ' ').toLowerCase()
        if (!links) links = {}
        if (!links[tag]) links[tag] = { href: M.unescapeBackslash(m[2]), title: m[3] ?? m[4] ?? m[5] ?? null }
      }
    }
    p = nextLine(nl, len)
  }
  return links
}
function emitFenced(s: string, a: number, nl: number, len: number, out: string[]): number {
  const ind = countSp(s, a, nl); let k = a + ind; const fc = s.charCodeAt(k); let fl = 0
  while (k < nl && s.charCodeAt(k) === fc) { k++; fl++ }
  if (fl < 3) return -1
  trimBounds(s, k, nl); const ia = trA; const ib = trB
  if (fc === 96) { const bi = s.indexOf('`', ia); if (bi >= 0 && bi < ib) return -1 }
  out.push('<pre><code')
  if (ia < ib) {
    let sp = ia; while (sp < ib && !isWs(s.charCodeAt(sp))) sp++
    const lang = M.unescapeBackslash(s.slice(ia, sp))
    out.push(' class="language-'); escRange(lang, 0, lang.length, true, out); out.push('"')
  }
  out.push('>')
  const bodyStart = nextLine(nl, len); let p = bodyStart; let bodyEnd = len; let after = len
  while (p < len) {
    const lnl = nlAfter(s, p, len)
    if (isFenceClose(s, p, lnl, fc, fl)) { bodyEnd = p; after = nextLine(lnl, len); break }
    p = nextLine(lnl, len)
  }
  if (bodyEnd > bodyStart) {
    const endTrim = s.charCodeAt(bodyEnd - 1) === 10 ? bodyEnd - 1 : bodyEnd
    escRange(s, bodyStart, endTrim, true, out)
    out.push(endTrim > bodyStart ? '\n</code></pre>\n' : '</code></pre>\n')
  } else out.push('</code></pre>\n')
  return after
}
const TH_TAGS = ['<th>', '<th align="left">', '<th align="right">', '<th align="center">']; const TD_TAGS = ['<td>', '<td align="left">', '<td align="right">', '<td align="center">']
const tblCells: number[] = []; const tblAligns: number[] = []
function splitRowBounds(s: string, p: number, q: number): number {
  tblCells.length = 0; trimBounds(s, p, q); let a = trA; let b = trB
  if (a < b && s.charCodeAt(a) === 124) a++; if (b > a && s.charCodeAt(b - 1) === 124) b--
  let cs = a
  while (cs <= b) {
    const np = s.indexOf('|', cs)
    if (np < 0 || np >= b) { trimBounds(s, cs, b); tblCells.push(trA); tblCells.push(trB); break }
    trimBounds(s, cs, np); tblCells.push(trA); tblCells.push(trB); cs = np + 1
  }
  return tblCells.length >> 1
}
function emitTable(s: string, a: number, nl: number, len: number, gfm: boolean, breaks: boolean, links: M.Links | null, out: string[]): number {
  const p2 = nextLine(nl, len); if (p2 >= len) return -1
  const nl2 = nlAfter(s, p2, len)
  if (!isTblDelim(s, p2, nl2)) return -1
  const dCnt = splitRowBounds(s, p2, nl2); tblAligns.length = 0
  for (let c = 0; c < dCnt; c++) {
    const da = Number(tblCells[c * 2]); const db = Number(tblCells[c * 2 + 1])
    const l = da < db && s.charCodeAt(da) === 58 ? 1 : 0; const r = db > da && s.charCodeAt(db - 1) === 58 ? 2 : 0
    tblAligns.push(l | r)
  }
  const escH = gEscPipe ? s.indexOf('\\|', a) : -1
  if (escH >= 0 && escH < nl) {
    const hRaw = splitRow(s.slice(a, nl)); if (hRaw.length !== dCnt) return -1
    out.push('<table>\n<thead>\n<tr>\n')
    for (let c = 0; c < dCnt; c++) { out.push(TH_TAGS[Number(tblAligns[c])]); const hc = String(hRaw[c]); emitInline(hc, 0, hc.length, gfm, breaks, links, false, out); out.push('</th>\n') }
  } else {
    const hCnt = splitRowBounds(s, a, nl); if (hCnt !== dCnt) return -1
    out.push('<table>\n<thead>\n<tr>\n')
    for (let c = 0; c < dCnt; c++) { out.push(TH_TAGS[Number(tblAligns[c])]); emitInline(s, Number(tblCells[c * 2]), Number(tblCells[c * 2 + 1]), gfm, breaks, links, false, out); out.push('</th>\n') }
  }
  out.push('</tr>\n</thead>\n')
  let p = nextLine(nl2, len); let hasBody = false
  while (p < len) {
    const lnl = nlAfter(s, p, len)
    if (isBlankRange(s, p, lnl)) break
    const rp = s.indexOf('|', p); if (rp < 0 || rp >= lnl) break
    const fcInd = countSp(s, p, lnl); const fc = p + fcInd < lnl ? s.charCodeAt(p + fcInd) : 0
    if (fcInd < 4 && (fc === 96 || fc === 126 || (fc === 35 && matchAtx(s, p, lnl)) || ((fc === 45 || fc === 42 || fc === 95) && isHr(s, p, lnl)))) break
    if (!hasBody) { out.push('<tbody>'); hasBody = true }
    out.push('<tr>\n')
    const escR = gEscPipe ? s.indexOf('\\|', p) : -1
    if (escR >= 0 && escR < lnl) {
      const cs = splitRow(s.slice(p, lnl))
      for (let c = 0; c < dCnt; c++) { const cell = String(cs[c] ?? ''); out.push(TD_TAGS[Number(tblAligns[c])]); emitInline(cell, 0, cell.length, gfm, breaks, links, false, out); out.push('</td>\n') }
    } else {
      const cCnt = splitRowBounds(s, p, lnl)
      for (let c = 0; c < dCnt; c++) { out.push(TD_TAGS[Number(tblAligns[c])]); if (c < cCnt) emitInline(s, Number(tblCells[c * 2]), Number(tblCells[c * 2 + 1]), gfm, breaks, links, false, out); out.push('</td>\n') }
    }
    out.push('</tr>\n'); p = nextLine(lnl, len)
  }
  out.push(hasBody ? '</tbody></table>\n' : '</table>\n')
  return p
}
function emitBlockquote(s: string, p0: number, len: number, gfm: boolean, breaks: boolean, links: M.Links | null, out: string[]): number {
  const nl0 = nlAfter(s, p0, len); const sa0 = stripBqStart(s, p0, nl0); const q0 = nextLine(nl0, len); const qnl = q0 < len ? nlAfter(s, q0, len) : len
  if (q0 >= len || (!isBq(s, q0, qnl) && (isBlankRange(s, sa0, nl0) || isBlankRange(s, q0, qnl) || isBlockStart(s, q0, qnl, nextLine(qnl, len), nlAfter(s, nextLine(qnl, len), len), gfm)))) { out.push('<blockquote>\n'); emitBlocks(s, sa0, nl0, gfm, breaks, links, out); out.push('</blockquote>\n'); return q0 }
  if (isBq(s, q0, qnl)) { const sa1 = stripBqStart(s, q0, qnl); const q1 = nextLine(qnl, len); if (isBq(s, sa1, qnl) && (q1 >= len || (!isBq(s, q1, nlAfter(s, q1, len)) && isBlankRange(s, q1, nlAfter(s, q1, len))))) { out.push('<blockquote>\n'); emitBlocks(s, sa0, nl0, gfm, breaks, links, out); emitBlocks(s, sa1, qnl, gfm, breaks, links, out); out.push('</blockquote>\n'); return q1 } }
  const parts: string[] = [s.slice(sa0, nl0)]; let p = q0; let prevBlank = isBlankRange(s, sa0, nl0)
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (isBq(s, p, nl)) {
      const sa = stripBqStart(s, p, nl); parts.push(s.slice(sa, nl)); prevBlank = isBlankRange(s, sa, nl); p = nextLine(nl, len)
    } else if (!isBlankRange(s, p, nl) && !prevBlank) {
      const np = nextLine(nl, len); const nnl = nlAfter(s, np, len)
      if (!isBlockStart(s, p, nl, np, nnl, gfm)) { parts.push(s.slice(p, nl)); prevBlank = false; p = np } else break
    } else break
  }
  const inner = parts.join('\n')
  out.push('<blockquote>\n'); emitBlocks(inner, 0, inner.length, gfm, breaks, links, out); out.push('</blockquote>\n')
  return p
}
const listBounds: number[] = []
function emitList(s: string, p0: number, len: number, gfm: boolean, breaks: boolean, links: M.Links | null, out: string[]): number {
  const nl0 = nlAfter(s, p0, len); if (isHr(s, p0, nl0) || !matchListHead(s, p0, nl0)) return -1
  const bKind = lhKind; const bMark = lhMark; const ordered = bKind > 0; const tag = ordered ? 'ol' : 'ul'; const startNum = ordered ? bMark : 1
  listBounds.length = 0; let fp = p0; let fastOk = true; let firstL = true
  while (fp < len) {
    const nl = nlAfter(s, fp, len); if (firstL) firstL = false; else if (isHr(s, fp, nl) || !matchListHead(s, fp, nl) || bKind !== lhKind || (bKind === 0 && bMark !== lhMark)) break
    const ia = fp + lhInd; const q = nextLine(nl, len)
    if (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        let pk = nextLine(qnl, len); while (pk < len) { const pknl = nlAfter(s, pk, len); if (!isBlankRange(s, pk, pknl)) break; pk = nextLine(pknl, len) }
        if (pk < len) { const pknl = nlAfter(s, pk, len); if (countSp(s, pk, pknl) >= lhInd || (!isHr(s, pk, pknl) && matchListHead(s, pk, pknl) && bKind === lhKind && (bKind > 0 || bMark === lhMark))) { fastOk = false; break } }
        listBounds.push(ia); listBounds.push(nl); fp = q; break
      }
      if (!isHr(s, q, qnl) && !(countSp(s, q, qnl) < lhInd && matchListHead(s, q, qnl) && bKind === lhKind && (bKind > 0 || bMark === lhMark))) { fastOk = false; break }
    }
    listBounds.push(ia); listBounds.push(nl); fp = q
  }
  if (fastOk && listBounds.length > 0) {
    out.push(ordered && startNum !== 1 ? '<' + tag + ' start="' + startNum + '">\n' : '<' + tag + '>\n')
    for (let i = 0; i < listBounds.length; i += 2) {
      let ia = Number(listBounds[i]); const ib = Number(listBounds[i + 1]); out.push('<li>')
      if (gfm && ib - ia >= 4 && s.charCodeAt(ia) === 91 && (s.charCodeAt(ia + 1) === 32 || s.charCodeAt(ia + 1) === 120 || s.charCodeAt(ia + 1) === 88) && s.charCodeAt(ia + 2) === 93 && (s.charCodeAt(ia + 3) === 32 || s.charCodeAt(ia + 3) === 9)) {
        out.push(s.charCodeAt(ia + 1) !== 32 ? '<input checked="" disabled="" type="checkbox"> ' : '<input disabled="" type="checkbox"> ')
        ia += 4; while (ia < ib && (s.charCodeAt(ia) === 32 || s.charCodeAt(ia) === 9)) ia++
      }
      if (!isBlockStart(s, ia, ib, 0, 0, gfm)) emitInline(s, ia, ib, gfm, breaks, links, false, out); else emitBlocks(s, ia, ib, gfm, breaks, links, out)
      out.push('</li>\n')
    }
    out.push('</' + tag + '>\n'); return fp
  }
  out.push(ordered && startNum !== 1 ? '<' + tag + ' start="' + startNum + '">\n' : '<' + tag + '>\n')
  const items: string[] = []; let p = p0; let loose = false
  while (p < len) {
    const nl = nlAfter(s, p, len); if (isHr(s, p, nl) || !matchListHead(s, p, nl) || (bKind !== lhKind || (bKind === 0 && bMark !== lhMark))) break
    const ind = lhInd; const b0 = s.slice(p + ind, nl); let bp: string[] | null = null; let q = nextLine(nl, len)
    while (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        let pk = nextLine(qnl, len); while (pk < len) { const pknl = nlAfter(s, pk, len); if (!isBlankRange(s, pk, pknl)) break; pk = nextLine(pknl, len) }
        if (pk >= len) break; const pknl = nlAfter(s, pk, len)
        if (countSp(s, pk, pknl) >= ind) { if (!bp) bp = [b0]; bp.push(''); loose = true; q = pk; continue }
        if (!isHr(s, pk, pknl) && matchListHead(s, pk, pknl) && bKind === lhKind && (bKind > 0 || bMark === lhMark)) { loose = true; q = pk }
        break
      }
      if (isHr(s, q, qnl)) break; const ci = countSp(s, q, qnl)
      if (ci < ind && matchListHead(s, q, qnl) && bKind === lhKind && (bKind > 0 || bMark === lhMark)) break
      if (ci >= ind) { if (!bp) bp = [b0]; bp.push(s.slice(q + ind, qnl)); q = nextLine(qnl, len) }
      else { const nq = nextLine(qnl, len); if (!isBlockStart(s, q, qnl, nq, nlAfter(s, nq, len), gfm)) { if (!bp) bp = [b0]; bp.push(s.slice(q + ci, qnl)); q = nq } else break }
    }
    items.push(bp ? bp.join('\n') : b0); p = q
  }
  for (let i = 0; i < items.length; i++) {
    let b = String(items[i]); out.push('<li>')
    if (gfm && b.length >= 4 && b.charCodeAt(0) === 91 && (b.charCodeAt(1) === 32 || b.charCodeAt(1) === 120 || b.charCodeAt(1) === 88) && b.charCodeAt(2) === 93 && (b.charCodeAt(3) === 32 || b.charCodeAt(3) === 9)) {
      out.push(b.charCodeAt(1) !== 32 ? '<input checked="" disabled="" type="checkbox"> ' : '<input disabled="" type="checkbox"> ')
      let k = 4; while (k < b.length && (b.charCodeAt(k) === 32 || b.charCodeAt(k) === 9)) k++; b = b.slice(k)
    }
    const bnl = nlAfter(b, 0, b.length); if (!loose && !isBlockStart(b, 0, bnl, 0, 0, gfm)) { emitInline(b, 0, bnl, gfm, breaks, links, false, out); if (bnl < b.length) emitBlocks(b, bnl + 1, b.length, gfm, breaks, links, out) } else emitBlocks(b, 0, b.length, gfm, breaks, links, out)
    out.push('</li>\n')
  }
  out.push('</' + tag + '>\n'); return p
}
function emitIndented(s: string, p0: number, len: number, out: string[]): number {
  let p = p0; let lastNl = p0; const parts: string[] = []
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (isIndented(s, p, nl)) { parts.push(s.slice(p + (s.charCodeAt(p) === 9 ? 1 : 4), nl)); lastNl = nl; p = nextLine(nl, len) }
    else if (isBlankRange(s, p, nl)) { parts.push(''); p = nextLine(nl, len) }
    else break
  }
  while (parts.length > 0 && parts[parts.length - 1] === '') parts.pop()
  const txt = parts.join('\n')
  out.push('<pre><code>'); escRange(txt, 0, txt.length, true, out); out.push(txt ? '\n</code></pre>\n' : '</code></pre>\n')
  return nextLine(lastNl, len)
}
function emitBlocks(s: string, start: number, len: number, gfm: boolean, breaks: boolean, links: M.Links | null, out: string[]): void {
  let p = start
  while (p < len) {
    const nl = nlAfter(s, p, len); const ind = countSp(s, p, nl)
    if (p + ind === nl || (isWs(s.charCodeAt(p + ind)) && isBlankRange(s, p, nl))) { p = nextLine(nl, len); continue }
    const ch = s.charCodeAt(p + ind)
    if (ind < 4 && s.charCodeAt(p) !== 9) {
      if (ch === 96 || ch === 126) { const np = emitFenced(s, p, nl, len, out); if (np >= 0) { p = np; continue } }
      else if (ch === 62) { p = emitBlockquote(s, p, len, gfm, breaks, links, out); continue }
      else if (ch === 45 || ch === 42 || ch === 95) {
        const np = emitList(s, p, len, gfm, breaks, links, out); if (np >= 0) { p = np; continue }
        if (isHr(s, p, nl)) { out.push('<hr>\n'); p = nextLine(nl, len); continue }
      } else if (ch === 43 || (ch >= 48 && ch <= 57)) {
        const np = emitList(s, p, len, gfm, breaks, links, out); if (np >= 0) { p = np; continue }
      } else if (ch === 35) {
        if (matchAtx(s, p, nl)) { out.push(`<h${atxH}>`); emitInline(s, atxA, atxB, gfm, breaks, links, false, out); out.push(`</h${atxH}>\n`); p = nextLine(nl, len); continue }
      } else if (ch === 91 && links && RE_DEF.test(s.slice(p, nl))) { p = nextLine(nl, len); continue }
      if (gfm && nl < len) { const pi = s.indexOf('|', p); if (pi >= 0 && pi < nl) {
        const np = emitTable(s, p, nl, len, gfm, breaks, links, out); if (np >= 0) { p = np; continue } } }
      if (ch === 60 && RE_HTML_BLK.test(s.slice(p, nl))) {
        let q = nextLine(nl, len); let lastNl = nl
        while (q < len) { const qnl = nlAfter(s, q, len); if (isBlankRange(s, q, qnl)) break; lastNl = qnl; q = nextLine(qnl, len) }
        out.push(s.slice(p, lastNl)); out.push('\n'); p = nextLine(lastNl, len); continue
      }
    }
    if (isIndented(s, p, nl)) { p = emitIndented(s, p, len, out); continue }
    const pStart = p; let q = nextLine(nl, len); let end = nl; let se = 0
    while (q < len) {
      const qnl = nlAfter(s, q, len); se = matchSetext(s, q, qnl)
      if (se > 0) { p = nextLine(qnl, len); break }
      const nq = nextLine(qnl, len); if (isBlockStart(s, q, qnl, nq, nlAfter(s, nq, len), gfm)) { p = q; break }
      end = qnl; q = nq
    }
    if (q >= len) p = len
    trimBounds(s, pStart, end); const ta = trA; const tb = trB
    if (se > 0) { out.push(`<h${se}>`); emitInline(s, ta, tb, gfm, breaks, links, false, out); out.push(`</h${se}>\n`) }
    else { out.push('<p>'); emitInline(s, ta, tb, gfm, breaks, links, false, out); out.push('</p>\n') }
}
  }
export function parseFastHtml(src: string, opts: M.MarkedOptions): string {
  const clean = String(src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src)
  if (!clean) return ''
  const gfm = opts.gfm !== false
  gEscPipe = clean.indexOf('\\|') >= 0
  setInlineFlags(clean.indexOf('  \n') >= 0, gfm && (clean.indexOf('http://') >= 0 || clean.indexOf('https://') >= 0 || clean.indexOf('www.') >= 0))
  const out: string[] = []
  emitBlocks(clean, 0, clean.length, gfm, gfm && Boolean(opts.breaks), collectDefs(clean, clean.length), out)
  return out.length === 1 ? out[0] : out.join('')
}
