export const RE_HTML_ESC = /[&<>"']/g
export const RE_INL_STOP = /[\n\\`*_~<[!&"'>]/g
export const RE_INL_STOP_URL = /[\n\\`*_~<[!&"'>]|https?:\/\/|www\./g
export const RE_AUTOLINK =
  /^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*|[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+)>/
export const RE_INLINE_HTML =
  /^<!--[\s\S]*?-->|^<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[a-zA-Z_:][a-zA-Z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/
export const RE_DEF =
  /^ {0,3}\[([^\]]+)\]:[ \t]*\n?[ \t]*<?([^\s>]+)>?(?:[ \t]+\n?[ \t]*(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*(?:\n|$)/
export const RE_HTML_BLK =
  /^ {0,3}(?:<!--[\s\S]*?-->|<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|script|search|section|style|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:\s|>|\/|$)[^\n]*)(?:\n|$)/i
export const RE_CRLF = /\r\n|\r/g
export const RE_WS_RUN = /\s+/g
export function isWs(c: number): boolean {
  return c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 11
}

export function isWord(c: number): boolean {
  return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95
}

export function isPunct(c: number): boolean {
  return (
    (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
  )
}

export function isTrail(c: number): boolean {
  return (
    c === 63 || c === 33 || c === 46 || c === 44 || c === 58 || c === 42 || c === 95 || c === 126
  )
}

export function isBlankRange(s: string, a: number, b: number): boolean {
  for (let i = a; i < b; i++) {
    if (!isWs(s.charCodeAt(i))) {
      return false
    }
  }
  return true
}

export function hasNonSpace(s: string, a: number, b: number): boolean {
  for (let i = a; i < b; i++) {
    if (s.charCodeAt(i) !== 32) {
      return true
    }
  }
  return false
}

export let trA = 0
export let trB = 0
export let gHardSp = true
export let gAutoUrl = true
export function setInlineFlags(hardSp: boolean, autoUrl: boolean): void {
  gHardSp = hardSp
  gAutoUrl = autoUrl
}

export function trimBounds(s: string, a: number, b: number): void {
  while (a < b && isWs(s.charCodeAt(a))) {
    a++
  }
  while (b > a && isWs(s.charCodeAt(b - 1))) {
    b--
  }
  trA = a
  trB = b
}

export function isHex(c: number): boolean {
  return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
}

export let entEnd = 0
export function decodeNumEntity(s: string, a: number, b: number): number {
  if (a + 2 >= b || s.charCodeAt(a) !== 35) {
    return -1
  }
  const lim = Math.min(b, a + 33)
  const c1 = s.charCodeAt(a + 1)
  let cp = 0
  let i = a + 1
  if (c1 === 120 || c1 === 88) {
    i = a + 2
    while (i < lim && i < a + 8 && isHex(s.charCodeAt(i))) {
      const d = s.charCodeAt(i)
      let nib = d - 87
      if (d <= 57) {
        nib = d - 48
      } else if (d <= 70) {
        nib = d - 55
      }
      cp = cp * 16 + nib
      i++
    }
    if (i === a + 2 || i >= lim || s.charCodeAt(i) !== 59) {
      return -1
    }
  } else {
    while (i < lim && i < a + 8 && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) {
      cp = cp * 10 + (s.charCodeAt(i) - 48)
      i++
    }
    if (i === a + 1 || i >= lim || s.charCodeAt(i) !== 59) {
      return -1
    }
  }
  entEnd = i + 1
  return cp === 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) ? 0xfffd : cp
}

export function isEntityAt(s: string, a: number, b: number): boolean {
  if (a >= b) {
    return false
  }
  const lim = Math.min(b, a + 33)
  const c0 = s.charCodeAt(a)
  if (c0 === 35) {
    if (a + 1 >= lim) {
      return false
    }
    const c1 = s.charCodeAt(a + 1)
    if (c1 === 120 || c1 === 88) {
      let i = a + 2
      while (i < lim && i < a + 8 && isHex(s.charCodeAt(i))) {
        i++
      }
      return i > a + 2 && i < lim && s.charCodeAt(i) === 59
    }
    let i = a + 1
    while (i < lim && i < a + 8 && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) {
      i++
    }
    return i > a + 1 && i < lim && s.charCodeAt(i) === 59
  }
  let i = a
  while (i < lim && isWord(s.charCodeAt(i))) {
    i++
  }
  return i > a && i < lim && s.charCodeAt(i) === 59
}

export function nlAfter(s: string, p: number, len: number): number {
  const i = s.indexOf('\n', p)
  return i === -1 || i > len ? len : i
}

export function nextLine(nl: number, len: number): number {
  return nl < len ? nl + 1 : len
}

export function countSp(s: string, a: number, b: number): number {
  let k = a
  while (k < b && s.charCodeAt(k) === 32) {
    k++
  }
  return k - a
}

export function escRange(s: string, a: number, b: number, enc: boolean, out: string[]): void {
  if (b <= a) {
    return
  }
  RE_HTML_ESC.lastIndex = a
  let hit = RE_HTML_ESC.test(s) ? RE_HTML_ESC.lastIndex - 1 : b
  if (hit >= b) {
    out.push(s.slice(a, b))
    return
  }
  let last = a
  while (hit < b) {
    const c = s.charCodeAt(hit)
    let rep = ''
    if (c === 38) {
      if (enc || !isEntityAt(s, hit + 1, b)) {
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
      if (hit > last) {
        out.push(s.slice(last, hit))
      }
      out.push(rep)
      last = hit + 1
    }
    RE_HTML_ESC.lastIndex = hit + 1
    hit = RE_HTML_ESC.test(s) ? RE_HTML_ESC.lastIndex - 1 : b
  }
  if (last === a) {
    out.push(s.slice(a, b))
  } else if (last < b) {
    out.push(s.slice(last, b))
  }
}

export function getHardSp(): boolean {
  return gHardSp
}
export function getAutoUrl(): boolean {
  return gAutoUrl
}
export function getEntEnd(): number {
  return entEnd
}
