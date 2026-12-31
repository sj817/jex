import * as M from './marked-inline.ts'
const RE_HTML_ESC = /[&<>"']/g
const RE_INL_STOP = /[\n\\`*_~<[!&"'>]/g
const RE_INL_STOP_URL = /[\n\\`*_~<[!&"'>]|https?:\/\/|www\./g
const RE_AUTOLINK = /^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*|[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+)>/
const RE_INLINE_HTML = /^<!--[\s\S]*?-->|^<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[a-zA-Z_:][a-zA-Z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/
export const RE_DEF = /^ {0,3}\[([^\]]+)\]:[ \t]*\n?[ \t]*<?([^\s>]+)>?(?:[ \t]+\n?[ \t]*(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*(?:\n|$)/
export const RE_HTML_BLK = /^ {0,3}(?:<!--[\s\S]*?-->|<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|script|search|section|style|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:\s|>|\/|$)[^\n]*)(?:\n|$)/i
export const RE_CRLF = /\r\n|\r/g
export const RE_WS_RUN = /\s+/g
export function isWs(c: number): boolean { return c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11 }
export function isWord(c: number): boolean { return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95 }
function isPunct(c: number): boolean { return (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126) }
function isTrail(c: number): boolean { return c === 63 || c === 33 || c === 46 || c === 44 || c === 58 || c === 42 || c === 95 || c === 126 }
export function isBlankRange(s: string, a: number, b: number): boolean { for (let i = a; i < b; i++) if (!isWs(s.charCodeAt(i))) return false; return true }
function hasNonSpace(s: string, a: number, b: number): boolean { for (let i = a; i < b; i++) if (s.charCodeAt(i) !== 32) return true; return false }
export let trA = 0; export let trB = 0; let gHardSp = true; let gAutoUrl = true
export function setInlineFlags(hardSp: boolean, autoUrl: boolean): void { gHardSp = hardSp; gAutoUrl = autoUrl }
export function trimBounds(s: string, a: number, b: number): void { while (a < b && isWs(s.charCodeAt(a))) a++; while (b > a && isWs(s.charCodeAt(b - 1))) b--; trA = a; trB = b }
function isHex(c: number): boolean { return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
let entEnd = 0
function decodeNumEntity(s: string, a: number, b: number): number {
  if (a + 2 >= b || s.charCodeAt(a) !== 35) return -1
  const lim = b < a + 33 ? b : a + 33; const c1 = s.charCodeAt(a + 1); let cp = 0; let i = a + 1
  if (c1 === 120 || c1 === 88) {
    i = a + 2; while (i < lim && i < a + 8 && isHex(s.charCodeAt(i))) { const d = s.charCodeAt(i); cp = cp * 16 + (d <= 57 ? d - 48 : d <= 70 ? d - 55 : d - 87); i++ }
    if (i === a + 2 || i >= lim || s.charCodeAt(i) !== 59) return -1
  } else {
    while (i < lim && i < a + 8 && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) { cp = cp * 10 + (s.charCodeAt(i) - 48); i++ }
    if (i === a + 1 || i >= lim || s.charCodeAt(i) !== 59) return -1
  }
  entEnd = i + 1; return cp === 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) ? 0xfffd : cp
}
function isEntityAt(s: string, a: number, b: number): boolean {
  if (a >= b) return false
  const lim = b < a + 33 ? b : a + 33
  const c0 = s.charCodeAt(a)
  if (c0 === 35) {
    if (a + 1 >= lim) return false
    const c1 = s.charCodeAt(a + 1)
    if (c1 === 120 || c1 === 88) {
      let i = a + 2; while (i < lim && i < a + 8 && isHex(s.charCodeAt(i))) i++
      return i > a + 2 && i < lim && s.charCodeAt(i) === 59
    }
    let i = a + 1; while (i < lim && i < a + 8 && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) i++
    return i > a + 1 && i < lim && s.charCodeAt(i) === 59
  }
  let i = a; while (i < lim && isWord(s.charCodeAt(i))) i++
  return i > a && i < lim && s.charCodeAt(i) === 59
}
export function nlAfter(s: string, p: number, len: number): number { const i = s.indexOf('\n', p); return i === -1 || i > len ? len : i }
export function nextLine(nl: number, len: number): number { return nl < len ? nl + 1 : len }
export function countSp(s: string, a: number, b: number): number { let k = a; while (k < b && s.charCodeAt(k) === 32) k++; return k - a }
export function escRange(s: string, a: number, b: number, enc: boolean, out: string[]): void {
  if (b <= a) return; RE_HTML_ESC.lastIndex = a
  let hit = RE_HTML_ESC.test(s) ? RE_HTML_ESC.lastIndex - 1 : b
  if (hit >= b) { out.push(s.slice(a, b)); return }
  let last = a
  while (hit < b) {
    const c = s.charCodeAt(hit)
    let rep = ''
    if (c === 38) { if (enc || !isEntityAt(s, hit + 1, b)) rep = '&amp;' }
    else if (c === 60) rep = '&lt;'
    else if (c === 62) rep = '&gt;'
    else if (c === 34) rep = '&quot;'
    else if (c === 39) rep = '&#39;'
    if (rep) { if (hit > last) out.push(s.slice(last, hit)); out.push(rep); last = hit + 1 }
    RE_HTML_ESC.lastIndex = hit + 1
    hit = RE_HTML_ESC.test(s) ? RE_HTML_ESC.lastIndex - 1 : b
  }
  if (last === a) out.push(s.slice(a, b))
  else if (last < b) out.push(s.slice(last, b))
}
function findCodespanEnd(s: string, pos: number, end: number): number {
  let t = 0; while (pos + t < end && s.charCodeAt(pos + t) === 96) t++
  if (t === 0) return -1
  const fence = t === 1 ? '`' : '`'.repeat(t)
  for (let p = pos + t; p < end; ) {
    const idx = s.indexOf(fence, p); if (idx === -1 || idx + t > end) return -1
    if ((idx === pos + t || s.charCodeAt(idx - 1) !== 96) && (idx + t >= end || s.charCodeAt(idx + t) !== 96)) return idx
    p = idx + 1
  }
  return -1
}
function emitCodespan(s: string, pos: number, end: number, out: string[]): number {
  let t = 0; while (pos + t < end && s.charCodeAt(pos + t) === 96) t++
  const close = findCodespanEnd(s, pos, end); if (close < 0) return 0
  const rawInner = s.slice(pos + t, close)
  const norm = rawInner.indexOf('\n') >= 0 ? rawInner.replace(/\n/g, ' ') : rawInner
  let ia = 0; let ib = norm.length
  if (ib >= 2 && norm.charCodeAt(0) === 32 && norm.charCodeAt(ib - 1) === 32 && hasNonSpace(norm, 0, ib)) { ia = 1; ib-- }
  out.push('<code>'); escRange(norm, ia, ib, true, out); out.push('</code>')
  return close + t - pos
}
function findBracket(s: string, start: number, end: number): number {
  let d = 0
  for (let i = start; i < end; i++) {
    const c = s.charCodeAt(i)
    if (c === 92) { i++; continue }
    if (c === 96) { const cl = findCodespanEnd(s, i, end); if (cl >= 0) { let t = 0; while (s.charCodeAt(i + t) === 96) t++; i = cl + t - 1; continue } }
    if (c === 91) d++
    else if (c === 93 && --d === 0) return i
  }
  return -1
}
function findCloseDelim(s: string, delim: string, start: number, end: number, checkWord: boolean): number {
  const dl = delim.length; const d0 = delim.charCodeAt(0)
  for (let i = start; i <= end - dl; i++) {
    const c = s.charCodeAt(i)
    if (c === 92) { i++; continue }
    if (c === 96) { const cl = findCodespanEnd(s, i, end); if (cl >= 0) { let t = 0; while (s.charCodeAt(i + t) === 96) t++; i = cl + t - 1; continue } }
    if (c === d0 && (dl === 1 || s.startsWith(delim, i))) {
      const prev = i > 0 ? s.charCodeAt(i - 1) : 0
      const next = i + dl < end ? s.charCodeAt(i + dl) : 0
      if ((prev === 0 || !isWs(prev)) && (!checkWord || next === 0 || !isWord(next)) && (dl !== 1 || (prev !== d0 && next !== d0))) return i
    }
  }
  return -1
}
function emitPlainText(s: string, a: number, b: number, out: string[]): void {
  let i = a
  while (i < b) {
    const c = s.charCodeAt(i)
    if (c === 92 && i + 1 < b && isPunct(s.charCodeAt(i + 1))) { escRange(s, i + 1, i + 2, true, out); i += 2; continue }
    if (c === 96) { const cl = findCodespanEnd(s, i, b); if (cl >= 0) { let t = 0; while (s.charCodeAt(i + t) === 96) t++; out.push(s.slice(i + t, cl)); i = cl + t; continue } }
    if (c === 42 || c === 95 || c === 126) { i++; continue }
    out.push(s.slice(i, i + 1)); i++
  }
}
function emitLinkOrImg(s: string, pos: number, end: number, gfm: boolean, breaks: boolean, links: M.Links | null, inLink: boolean, out: string[]): number {
  const isImg = s.charCodeAt(pos) === 33
  if ((isImg && (pos + 1 >= end || s.charCodeAt(pos + 1) !== 91)) || (!isImg && inLink)) return 0
  const open = isImg ? pos + 1 : pos; const cb = findBracket(s, open, end); if (cb < 0) return 0
  const la = open + 1; const lb = cb; const after = cb + 1
  let href = ''; let title: string | null = null; let endPos = after
  if (after < end && s.charCodeAt(after) === 40) {
    let i = after + 1; while (i < end && isWs(s.charCodeAt(i))) i++
    if (i < end && s.charCodeAt(i) === 60) { const cl = s.indexOf('>', i + 1); if (cl < 0 || cl >= end) return 0; href = M.unescapeBackslash(s.slice(i + 1, cl)); i = cl + 1 }
    else {
      let p = 0; const hs = i
      while (i < end) { const cc = s.charCodeAt(i); if (cc === 92 && i + 1 < end) { i += 2; continue } if (cc === 40) p++; else if (cc === 41) { if (p === 0) break; p-- } else if (cc === 32 || cc === 9 || cc === 10) break; i++ }
      href = M.unescapeBackslash(s.slice(hs, i))
    }
    while (i < end && isWs(s.charCodeAt(i))) i++
    if (i < end && (s.charCodeAt(i) === 34 || s.charCodeAt(i) === 39 || s.charCodeAt(i) === 40)) {
      const qc = s.charCodeAt(i) === 40 ? 41 : s.charCodeAt(i); const ts = ++i
      while (i < end && s.charCodeAt(i) !== qc) i += s.charCodeAt(i) === 92 && i + 1 < end ? 2 : 1
      if (i >= end) return 0; title = M.unescapeBackslash(s.slice(ts, i++)); while (i < end && isWs(s.charCodeAt(i))) i++
    }
    if (i >= end || s.charCodeAt(i) !== 41) return 0; endPos = i + 1
  } else if (links) {
    let rk = s.slice(la, lb)
    if (after < end && s.charCodeAt(after) === 91) { const cr = findBracket(s, after, end); if (cr >= 0) { const ex = s.slice(after + 1, cr); if (ex) rk = ex; endPos = cr + 1 } }
    const def = links[rk.trim().replace(RE_WS_RUN, ' ').toLowerCase()]; if (!def) return 0
    href = def.href; title = def.title
  } else return 0
  const clean = M.cleanUrl(href)
  if (clean === null) { if (isImg) emitPlainText(s, la, lb, out); else emitInline(s, la, lb, gfm, breaks, links, true, out); return endPos - pos }
  if (isImg) { out.push('<img src="'); escRange(clean, 0, clean.length, true, out); out.push('" alt="'); emitPlainText(s, la, lb, out); out.push('"'); if (title) { out.push(' title="'); escRange(title, 0, title.length, true, out); out.push('"') } out.push('>') }
  else { out.push('<a href="'); escRange(clean, 0, clean.length, true, out); out.push('"'); if (title) { out.push(' title="'); escRange(title, 0, title.length, true, out); out.push('"') } out.push('>'); emitInline(s, la, lb, gfm, breaks, links, true, out); out.push('</a>') }
  return endPos - pos
}
function emitEmph(s: string, pos: number, end: number, gfm: boolean, breaks: boolean, links: M.Links | null, inLink: boolean, out: string[]): number {
  const c0 = s.charCodeAt(pos)
  if (c0 === 126) {
    if (!gfm || pos + 2 >= end || s.charCodeAt(pos + 1) !== 126 || isWs(s.charCodeAt(pos + 2))) return 0
    const cl = findCloseDelim(s, '~~', pos + 2, end, false); if (cl <= pos + 2) return 0
    out.push('<del>'); emitInline(s, pos + 2, cl, gfm, breaks, links, inLink, out); out.push('</del>'); return cl + 2 - pos
  }
  const cw = c0 === 95; if (cw && pos > 0 && isWord(s.charCodeAt(pos - 1))) return 0
  const ch = c0 === 42 ? '*' : '_'
  if (pos + 3 < end && s.charCodeAt(pos + 1) === c0 && s.charCodeAt(pos + 2) === c0 && !isWs(s.charCodeAt(pos + 3))) {
    const cl = findCloseDelim(s, ch + ch + ch, pos + 3, end, cw)
    if (cl > pos + 3) { out.push('<em><strong>'); emitInline(s, pos + 3, cl, gfm, breaks, links, inLink, out); out.push('</strong></em>'); return cl + 3 - pos }
  }
  if (pos + 2 < end && s.charCodeAt(pos + 1) === c0 && !isWs(s.charCodeAt(pos + 2))) {
    const cl = findCloseDelim(s, ch + ch, pos + 2, end, cw)
    if (cl > pos + 2) { out.push('<strong>'); emitInline(s, pos + 2, cl, gfm, breaks, links, inLink, out); out.push('</strong>'); return cl + 2 - pos }
  }
  if (pos + 1 < end && s.charCodeAt(pos + 1) !== c0 && !isWs(s.charCodeAt(pos + 1))) {
    const cl = findCloseDelim(s, ch, pos + 1, end, cw)
    if (cl > pos + 1) { out.push('<em>'); emitInline(s, pos + 1, cl, gfm, breaks, links, inLink, out); out.push('</em>'); return cl + 1 - pos }
  }
  return 0
}
function emitSpecial(s: string, pos: number, end: number, gfm: boolean, breaks: boolean, links: M.Links | null, inLink: boolean, out: string[]): number {
  const c0 = s.charCodeAt(pos)
  if (c0 === 92) {
    if (pos + 1 < end) {
      const c1 = s.charCodeAt(pos + 1)
      if (c1 === 10 && pos + 2 < end) { out.push('<br>'); return 2 }
      if (isPunct(c1)) { escRange(s, pos + 1, pos + 2, true, out); return 2 }
    }
    return 0
  }
  if (c0 === 32) {
    let k = pos; while (k < end && s.charCodeAt(k) === 32) k++
    if (k - pos >= 2 && k < end && s.charCodeAt(k) === 10) {
      let p = k + 1; while (p < end && isWs(s.charCodeAt(p))) p++
      if (p < end) { out.push('<br>'); return k + 1 - pos }
    }
    return 0
  }
  if (c0 === 10) { if (gfm && breaks && pos + 1 < end) { out.push('<br>'); return 1 } return 0 }
  if (c0 === 96) return emitCodespan(s, pos, end, out)
  if (c0 === 60) {
    const rest = s.slice(pos, end)
    const a = RE_AUTOLINK.exec(rest)
    if (a) {
      const t = a[1]; const href = !t.includes(':') && t.includes('@') ? `mailto:${t}` : t
      const cl = M.cleanUrl(href)
      if (cl === null) escRange(t, 0, t.length, false, out)
      else { out.push('<a href="'); escRange(cl, 0, cl.length, true, out); out.push('">'); escRange(t, 0, t.length, false, out); out.push('</a>') }
      return a[0].length
    }
    const h = RE_INLINE_HTML.exec(rest)
    if (h) { out.push(h[0]); return h[0].length }
    return 0
  }
  if (c0 === 91 || c0 === 33) return emitLinkOrImg(s, pos, end, gfm, breaks, links, inLink, out)
  if (c0 === 42 || c0 === 95 || c0 === 126) return emitEmph(s, pos, end, gfm, breaks, links, inLink, out)
  if (gfm && !inLink && (c0 === 104 || c0 === 119) && (pos === 0 || !isWord(s.charCodeAt(pos - 1)))) {
    let p = c0 === 104 ? isHttpAt(s, pos, end) : (pos + 4 <= end && s.charCodeAt(pos + 1) === 119 && s.charCodeAt(pos + 2) === 119 && s.charCodeAt(pos + 3) === 46 ? 4 : 0)
    if (p === 0) return 0
    let e = pos + p; while (e < end && !isWs(s.charCodeAt(e)) && s.charCodeAt(e) !== 60) e++
    if (e === pos + p) return 0
    while (e > pos + p && isTrail(s.charCodeAt(e - 1))) e--
    const rawUrl = s.slice(pos, e); const href = rawUrl.startsWith('www.') ? `http://${rawUrl}` : rawUrl
    const cl = M.cleanUrl(href)
    if (cl === null) escRange(rawUrl, 0, rawUrl.length, false, out)
    else { out.push('<a href="'); escRange(cl, 0, cl.length, true, out); out.push('">'); escRange(rawUrl, 0, rawUrl.length, false, out); out.push('</a>') }
    return e - pos
  }
  return 0
}
function isHttpAt(s: string, i: number, end: number): number {
  if (i + 7 > end || s.charCodeAt(i + 1) !== 116 || s.charCodeAt(i + 2) !== 116 || s.charCodeAt(i + 3) !== 112) return 0
  if (s.charCodeAt(i + 4) === 58 && s.charCodeAt(i + 5) === 47 && s.charCodeAt(i + 6) === 47) return 7
  if (i + 8 <= end && s.charCodeAt(i + 4) === 115 && s.charCodeAt(i + 5) === 58 && s.charCodeAt(i + 6) === 47 && s.charCodeAt(i + 7) === 47) return 8
  return 0
}
function isUrlAt(s: string, i: number, end: number, c: number): boolean {
  if (i > 0 && isWord(s.charCodeAt(i - 1))) return false
  if (c === 104) return isHttpAt(s, i, end) > 0
  return c === 119 && i + 4 <= end && s.charCodeAt(i + 1) === 119 && s.charCodeAt(i + 2) === 119 && s.charCodeAt(i + 3) === 46
}
export function emitInline(s: string, start: number, end: number, gfm: boolean, breaks: boolean, links: M.Links | null, inLink: boolean, out: string[]): void {
  const auto = gAutoUrl && gfm && !inLink
  const re = auto ? RE_INL_STOP_URL : RE_INL_STOP
  let i = start; let ts = start
  while (i < end) {
    re.lastIndex = i
    if (!re.test(s)) break
    const ep = re.lastIndex
    const lc = s.charCodeAt(ep - 1)
    const hit = auto ? (lc === 47 ? (s.charCodeAt(ep - 4) === 115 ? ep - 8 : ep - 7) : lc === 46 ? ep - 4 : ep - 1) : ep - 1
    if (hit >= end) break
    i = hit
    const c = s.charCodeAt(i)
    if (c === 10) {
      if (gHardSp && i >= ts + 2 && s.charCodeAt(i - 1) === 32 && s.charCodeAt(i - 2) === 32) {
        let sp = i - 2; while (sp > ts && s.charCodeAt(sp - 1) === 32) sp--
        let p = i + 1; while (p < end && isWs(s.charCodeAt(p))) p++
        if (p < end) { if (sp > ts) out.push(s.slice(ts, sp)); out.push('<br>'); i++; ts = i; continue }
      }
      if (breaks && i + 1 < end) { if (i > ts) out.push(s.slice(ts, i)); out.push('<br>'); i++; ts = i; continue }
      i++; continue
    }
    if (c === 38) { const cp = decodeNumEntity(s, i + 1, end); if (cp >= 0) { if (i > ts) out.push(s.slice(ts, i)); out.push(cp === 38 ? '&amp;' : cp === 60 ? '&lt;' : cp === 62 ? '&gt;' : cp === 34 ? '&quot;' : cp === 39 ? '&#39;' : String.fromCodePoint(cp)); i = entEnd; ts = i; continue } if (!isEntityAt(s, i + 1, end)) { if (i > ts) out.push(s.slice(ts, i)); out.push('&amp;'); i++; ts = i; continue } i++; continue }
    if (c === 62) { if (i > ts) out.push(s.slice(ts, i)); out.push('&gt;'); i++; ts = i; continue }
    if (c === 34) { if (i > ts) out.push(s.slice(ts, i)); out.push('&quot;'); i++; ts = i; continue }; if (c === 39) { if (i > ts) out.push(s.slice(ts, i)); out.push('&#39;'); i++; ts = i; continue }
    if ((c === 104 || c === 119) && i > 0 && isWord(s.charCodeAt(i - 1))) { i++; continue }
    if ((c === 33 && (i + 1 >= end || s.charCodeAt(i + 1) !== 91)) || (c === 95 && i > 0 && isWord(s.charCodeAt(i - 1))) || (c === 126 && (i + 2 >= end || s.charCodeAt(i + 1) !== 126))) { i++; continue }
    if (i > ts) out.push(s.slice(ts, i))
    const n = emitSpecial(s, i, end, gfm, breaks, links, inLink, out)
    if (n > 0) { i += n; ts = i; continue }
    if (c === 60) { out.push('&lt;'); i++; ts = i; continue }
    ts = i; i++
  }
  if (ts < end) out.push(s.slice(ts, end))
}
