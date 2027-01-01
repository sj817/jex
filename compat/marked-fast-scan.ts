import {
  countSp,
  isBlankRange,
  isWs,
  nextLine,
  nlAfter,
  RE_DEF,
  RE_HTML_BLK,
  RE_WS_RUN,
  trA,
  trB,
  trimBounds,
} from './marked-fast-inline.ts'
import * as M from './marked-inline.ts'

export let gEscPipe = false

export function isFenceClose(s: string, a: number, b: number, fc: number, min: number): boolean {
  const ind = countSp(s, a, b)
  if (ind > 3) {
    return false
  }
  let k = a + ind
  let n = 0
  while (k < b && s.charCodeAt(k) === fc) {
    k++
    n++
  }
  if (n < min) {
    return false
  }
  while (k < b && (s.charCodeAt(k) === 32 || s.charCodeAt(k) === 9)) {
    k++
  }
  return k === b
}

export function isIndented(s: string, a: number, b: number): boolean {
  return (
    a < b &&
    (s.charCodeAt(a) === 9 ||
      (b - a >= 4 &&
        s.charCodeAt(a) === 32 &&
        s.charCodeAt(a + 1) === 32 &&
        s.charCodeAt(a + 2) === 32 &&
        s.charCodeAt(a + 3) === 32))
  )
}

export function isBq(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b)
  return ind < 4 && a + ind < b && s.charCodeAt(a + ind) === 62
}

export function stripBqStart(s: string, a: number, b: number): number {
  let k = a + countSp(s, a, b) + 1
  if (k < b && s.charCodeAt(k) === 32) {
    k++
  }
  return k
}

export function isHr(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b)
  if (ind > 3 || a + ind >= b) {
    return false
  }

  const fc = s.charCodeAt(a + ind)
  if (fc !== 45 && fc !== 42 && fc !== 95) {
    return false
  }
  let n = 0
  for (let k = a + ind; k < b; k++) {
    const c = s.charCodeAt(k)
    if (c === fc) {
      n++
    } else if (c !== 32 && c !== 9) {
      return false
    }
  }
  return n >= 3
}

export function matchSetext(s: string, a: number, b: number): number {
  const ind = countSp(s, a, b)
  if (ind > 3 || a + ind >= b) {
    return 0
  }
  let k = a + ind

  const fc = s.charCodeAt(k)
  if (fc !== 61 && fc !== 45) {
    return 0
  }
  while (k < b && s.charCodeAt(k) === fc) {
    k++
  }
  while (k < b && (s.charCodeAt(k) === 32 || s.charCodeAt(k) === 9)) {
    k++
  }
  if (k !== b) {
    return 0
  }
  return fc === 61 ? 1 : 2
}

export let atxH = 0
export let atxA = 0
export let atxB = 0

export function matchAtx(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b)
  if (ind > 3 || a + ind >= b || s.charCodeAt(a + ind) !== 35) {
    return false
  }
  let k = a + ind
  let h = 0
  while (k < b && s.charCodeAt(k) === 35 && h < 7) {
    k++
    h++
  }
  if (h > 6 || (k < b && s.charCodeAt(k) !== 32 && s.charCodeAt(k) !== 9)) {
    return false
  }

  let ta = k
  while (ta < b && (s.charCodeAt(ta) === 32 || s.charCodeAt(ta) === 9)) {
    ta++
  }
  let tb = b
  while (tb > ta && (s.charCodeAt(tb - 1) === 32 || s.charCodeAt(tb - 1) === 9)) {
    tb--
  }
  let ce = tb
  while (ce > ta && s.charCodeAt(ce - 1) === 35) {
    ce--
  }
  if (ce < tb && (ce === ta || s.charCodeAt(ce - 1) === 32 || s.charCodeAt(ce - 1) === 9)) {
    tb = ce
    while (tb > ta && (s.charCodeAt(tb - 1) === 32 || s.charCodeAt(tb - 1) === 9)) {
      tb--
    }
  }
  atxH = h
  atxA = ta
  atxB = tb
  return true
}

export let lhInd = 0

export let lhKind = 0
export let lhMark = 0
export function matchListHead(s: string, a: number, b: number): boolean {
  const ind = countSp(s, a, b)
  if (ind > 3 || a + ind >= b) {
    return false
  }

  const k = a + ind
  const c = s.charCodeAt(k)
  let be = k
  if (c === 45 || c === 42 || c === 43) {
    be = k + 1
  } else if (c >= 48 && c <= 57) {
    let d = k
    while (d < b && d - k < 9 && s.charCodeAt(d) >= 48 && s.charCodeAt(d) <= 57) {
      d++
    }
    if (d === b || (s.charCodeAt(d) !== 46 && s.charCodeAt(d) !== 41)) {
      return false
    }
    be = d + 1
  } else {
    return false
  }

  let sp = be
  while (sp < b && (s.charCodeAt(sp) === 32 || s.charCodeAt(sp) === 9)) {
    sp++
  }
  if (sp === be && sp < b) {
    return false
  }
  lhInd = sp - a
  if (be === k + 1) {
    lhKind = 0
    lhMark = c
  } else {
    lhKind = s.charCodeAt(be - 1) === 46 ? 1 : 2
    let v = 0
    for (let j = k; j < be - 1; j++) {
      v = v * 10 + (s.charCodeAt(j) - 48)
    }
    lhMark = v
  }
  return true
}

export function isTblDelim(s: string, a: number, b: number): boolean {
  let i = a + countSp(s, a, b)
  if (i >= b) {
    return false
  }
  let pipes = 0
  if (s.charCodeAt(i) === 124) {
    pipes++
    i++
  }
  let cells = 0
  while (i < b) {
    while (i < b && (s.charCodeAt(i) === 32 || s.charCodeAt(i) === 9)) {
      i++
    }
    if (i >= b) {
      break
    }
    if (s.charCodeAt(i) === 58) {
      i++
    }
    let d = 0
    while (i < b && s.charCodeAt(i) === 45) {
      i++
      d++
    }
    if (d === 0) {
      return false
    }
    if (i < b && s.charCodeAt(i) === 58) {
      i++
    }
    while (i < b && (s.charCodeAt(i) === 32 || s.charCodeAt(i) === 9)) {
      i++
    }
    cells++
    if (i < b) {
      if (s.charCodeAt(i) !== 124) {
        return false
      }
      pipes++
      i++
    }
  }
  return cells > 0 && pipes >= 1
}

export function isBlockStart(
  s: string,
  a: number,
  b: number,
  nA: number,
  nB: number,
  gfm: boolean,
): boolean {
  if (a === b) {
    return true
  }

  const ind = countSp(s, a, b)
  if (a + ind === b) {
    return true
  }
  const ch = s.charCodeAt(a + ind)
  if (isWs(ch)) {
    return isBlankRange(s, a, b)
  }
  if (ind > 3) {
    return false
  }
  if (ch === 35) {
    return matchAtx(s, a, b)
  }
  if (ch === 96 || ch === 126) {
    let k = a + ind
    let n = 0
    while (k < b && s.charCodeAt(k) === ch) {
      k++
      n++
    }
    return n >= 3
  }
  if (ch === 62) {
    return true
  }
  if (ch === 45 || ch === 42 || ch === 95) {
    return isHr(s, a, b) || matchListHead(s, a, b)
  }
  if (ch === 43 || (ch >= 48 && ch <= 57)) {
    return matchListHead(s, a, b)
  }
  if (ch === 60) {
    return RE_HTML_BLK.test(s.slice(a, b))
  }
  if (!gfm || nA >= nB) {
    return false
  }
  const pi = s.indexOf('|', a)
  return pi >= 0 && pi < b && isTblDelim(s, nA, nB)
}

export function splitRow(line: string): string[] {
  if (line.indexOf('\\|') >= 0) {
    return line
      .trim()
      .replace(/^\|/, '')
      .replace(/(?<!\\)\|$/, '')
      .replace(/\\\|/g, '\0')
      .split('|')
      .map((c) => c.replace(/\0/g, '|').trim())
  }
  trimBounds(line, 0, line.length)

  let a = trA
  let b = trB
  if (a < b && line.charCodeAt(a) === 124) {
    a++
  }
  if (b > a && line.charCodeAt(b - 1) === 124) {
    b--
  }
  const out: string[] = []

  let cs = a
  for (let i = a; i < b; i++) {
    if (line.charCodeAt(i) === 124) {
      trimBounds(line, cs, i)
      out.push(line.slice(trA, trB))
      cs = i + 1
    }
  }
  trimBounds(line, cs, b)
  out.push(line.slice(trA, trB))
  return out
}

export function collectDefs(s: string, len: number): M.Links | null {
  if (s.indexOf(']:') < 0) {
    return null
  }
  let links: M.Links | null = null
  let p = 0
  while (p < len) {
    const nl = nlAfter(s, p, len)
    const ind = countSp(s, p, nl)
    if (ind < 4 && p + ind < nl && s.charCodeAt(p + ind) === 91) {
      const m = RE_DEF.exec(s.slice(p, nl))
      if (m) {
        const tag = m[1].trim().replace(RE_WS_RUN, ' ').toLowerCase()
        if (!links) {
          links = {}
        }
        if (!links[tag]) {
          links[tag] = { href: M.unescapeBackslash(m[2]), title: m[3] ?? m[4] ?? m[5] ?? null }
        }
      }
    }
    p = nextLine(nl, len)
  }
  return links
}

export function setEscPipe(v: boolean): void {
  gEscPipe = v
}
