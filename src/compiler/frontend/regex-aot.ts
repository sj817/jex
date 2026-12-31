// AOT regex front-end: parses a high-frequency ASCII subset of static regex
// literals into a compact AST with 128-bit bitmasks and QuickCheck prefixes.
// Unsupported syntax conservatively returns null for runtime engine fallback.

export interface RegexAotFlags {
  ignoreCase: boolean
  multiline: boolean
  dotAll: boolean
  global: boolean
  sticky: boolean
}

export type RegexAotAnchor = '^' | '$' | 'b' | 'B'

export type RegexAotAtom =
  | { kind: 'lit'; byte: number }
  | { kind: 'class'; mask: bigint; negated: boolean }
  | { kind: 'dot' }
  | { kind: 'anchor'; anchor: RegexAotAnchor }
  | { kind: 'group'; capIndex: number; alts: RegexAotAlt[] }

export interface RegexAotQuant {
  atom: RegexAotAtom
  min: number
  max: number | null
  greedy: boolean
}

export type RegexAotAlt = RegexAotQuant[]

export type RegexAotPrefix =
  | { kind: 'none' }
  | { kind: 'byte'; byte: number }
  | { kind: 'class'; mask: bigint }
  | { kind: 'u16'; mask: number; val: number }
  | { kind: 'u32'; mask: number; val: number }

export interface RegexAotCompiled {
  pattern: string
  flags: string
  parsedFlags: RegexAotFlags
  capCount: number
  alts: RegexAotAlt[]
  minLen: number
  anchoredStart: boolean
  mayCrossNonAscii: boolean
  prefix: RegexAotPrefix
}

export const ALL_ASCII_MASK = (1n << 128n) - 1n
export const DIGIT_MASK = 0x3ff000000000000n
export const WORD_MASK = 0x7fffffe87fffffe03ff000000000000n
export const SPACE_MASK = 0x100003e00n
export const DOT_MASK = ALL_ASCII_MASK & ~0x2400n

const BACKSLASH = String.fromCharCode(92)
const isAsciiLetter = (b: number) => (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
const toLowerAscii = (b: number) => (b >= 0x41 && b <= 0x5a ? b + 32 : b)
const SIMPLE_ESCAPES: Record<string, number> = { n: 0x0a, r: 0x0d, t: 0x09, f: 0x0c, v: 0x0b }

function foldAsciiLetterMask(mask: bigint): bigint {
  let out = mask
  for (let b = 0x41; b <= 0x5a; b++) {
    const up = 1n << BigInt(b)
    const lo = 1n << BigInt(b + 32)
    if ((out & up) !== 0n || (out & lo) !== 0n) out |= up | lo
  }
  return out
}

function parseFlags(flags: string): RegexAotFlags | null {
  if (/[^imsgy]/.test(flags) || new Set(flags).size !== flags.length) return null
  return {
    ignoreCase: flags.includes('i'),
    multiline: flags.includes('m'),
    dotAll: flags.includes('s'),
    global: flags.includes('g'),
    sticky: flags.includes('y'),
  }
}

function hexVal(ch: number): number {
  if (ch >= 0x30 && ch <= 0x39) return ch - 0x30
  if (ch >= 0x41 && ch <= 0x46) return ch - 0x37
  if (ch >= 0x61 && ch <= 0x66) return ch - 0x57
  return -1
}

class Parser {
  private readonly src: string
  private readonly flags: RegexAotFlags
  private pos = 0
  capCount = 0
  mayCrossNonAscii = false

  constructor(src: string, flags: RegexAotFlags) {
    this.src = src
    this.flags = flags
    if (flags.multiline || flags.ignoreCase) this.mayCrossNonAscii = true
  }

  parseTop(): RegexAotAlt[] | null {
    const alts = this.parseAlts(0)
    return alts && this.pos >= this.src.length ? alts : null
  }

  private parseAlts(depth: number): RegexAotAlt[] | null {
    if (depth > 8) return null
    const alts: RegexAotAlt[] = []
    while (true) {
      const seq = this.parseSeq(depth)
      if (!seq) return null
      alts.push(seq)
      if ((this.src[this.pos] ?? '') !== '|') break
      this.pos++
    }
    return alts
  }

  private parseSeq(depth: number): RegexAotAlt | null {
    const items: RegexAotQuant[] = []
    while (this.pos < this.src.length) {
      const ch = this.src[this.pos] ?? ''
      if (ch === '|' || ch === ')') break
      const atom = this.parseAtom(depth)
      if (!atom) return null
      const quant = this.parseQuant(atom)
      if (!quant) return null
      items.push(quant)
    }
    return items
  }

  private parseQuant(atom: RegexAotAtom): RegexAotQuant | null {
    const ch = this.src[this.pos] ?? ''
    let min = 1
    let max: number | null = 1
    let hasQuant = false
    if (ch === '*' || ch === '+' || ch === '?') {
      min = ch === '+' ? 1 : 0
      max = ch === '?' ? 1 : null
      this.pos++
      hasQuant = true
    } else if (ch === '{') {
      const saved = this.pos
      const range = this.parseBraceRange()
      if (range) {
        min = range.min
        max = range.max
        hasQuant = true
      } else {
        this.pos = saved
      }
    }
    if (!hasQuant) return { atom, min: 1, max: 1, greedy: true }
    if (atom.kind === 'anchor' || atom.kind === 'group') return null
    const greedy = (this.src[this.pos] ?? '') !== '?'
    if (!greedy) this.pos++
    return { atom, min, max, greedy }
  }

  private parseBraceRange(): { min: number; max: number | null } | null {
    if ((this.src[this.pos] ?? '') !== '{') return null
    this.pos++
    const min = this.parseUint()
    if (min === null) return null
    if ((this.src[this.pos] ?? '') === '}') {
      this.pos++
      return { min, max: min }
    }
    if ((this.src[this.pos] ?? '') !== ',') return null
    this.pos++
    if ((this.src[this.pos] ?? '') === '}') {
      this.pos++
      return { min, max: null }
    }
    const max = this.parseUint()
    if (max === null || max < min || (this.src[this.pos] ?? '') !== '}') return null
    this.pos++
    return { min, max }
  }

  private parseUint(): number | null {
    let val = 0
    let count = 0
    while (this.pos < this.src.length) {
      const code = this.src.charCodeAt(this.pos)
      if (code < 0x30 || code > 0x39) break
      val = val * 10 + (code - 0x30)
      if (val > 10000) return null
      this.pos++
      count++
    }
    return count > 0 ? val : null
  }

  private parseAtom(depth: number): RegexAotAtom | null {
    const ch = this.src[this.pos] ?? ''
    if (ch === '^' || ch === '$') {
      this.pos++
      return { kind: 'anchor', anchor: ch }
    }
    if (ch === '.') {
      this.pos++
      this.mayCrossNonAscii = true
      return { kind: 'dot' }
    }
    if (ch === '[') return this.parseCharClass()
    if (ch === '(') return this.parseGroup(depth)
    if (ch === BACKSLASH) return this.parseEscapeAtom()
    if (ch === '*' || ch === '+' || ch === '?' || ch === ')') return null
    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) return null
    this.pos++
    return {
      kind: 'lit',
      byte: this.flags.ignoreCase ? toLowerAscii(code) : code,
    }
  }

  private parseGroup(depth: number): RegexAotAtom | null {
    this.pos++
    let capIndex = 0
    if ((this.src[this.pos] ?? '') === '?') {
      if (this.src[this.pos + 1] !== ':') return null
      this.pos += 2
    } else {
      if (++this.capCount > 15) return null
      capIndex = this.capCount
    }
    const alts = this.parseAlts(depth + 1)
    if (!alts || (this.src[this.pos] ?? '') !== ')') return null
    this.pos++
    return { kind: 'group', capIndex, alts }
  }

  private parseEscapeAtom(): RegexAotAtom | null {
    this.pos++
    if (this.pos >= this.src.length) return null
    const ch = this.src[this.pos] ?? ''
    if (ch === 'b' || ch === 'B') {
      this.pos++
      return { kind: 'anchor', anchor: ch }
    }
    const cls = this.parseShorthand(ch)
    if (cls) {
      this.pos++
      return cls
    }
    const byte = this.parseEscapedByte(false)
    if (byte === null) return null
    return {
      kind: 'lit',
      byte: this.flags.ignoreCase ? toLowerAscii(byte) : byte,
    }
  }

  private parseShorthand(ch: string): { kind: 'class'; mask: bigint; negated: boolean } | null {
    if (ch === 'd') return { kind: 'class', mask: DIGIT_MASK, negated: false }
    if (ch === 'w') return { kind: 'class', mask: WORD_MASK, negated: false }
    if (ch === 's') {
      this.mayCrossNonAscii = true
      return { kind: 'class', mask: SPACE_MASK, negated: false }
    }
    if (ch === 'D' || ch === 'W' || ch === 'S') {
      this.mayCrossNonAscii = true
      const base = ch === 'D' ? DIGIT_MASK : ch === 'W' ? WORD_MASK : SPACE_MASK
      return { kind: 'class', mask: ALL_ASCII_MASK & ~base, negated: true }
    }
    return null
  }

  private parseEscapedByte(inClass: boolean): number | null {
    const ch = this.src[this.pos] ?? ''
    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) return null
    if (ch in SIMPLE_ESCAPES) {
      this.pos++
      return SIMPLE_ESCAPES[ch]
    }
    if (ch === '0') {
      const next = this.src.charCodeAt(this.pos + 1)
      if (!Number.isNaN(next) && next >= 0x30 && next <= 0x39) return null
      this.pos++
      return 0x00
    }
    if (ch === 'x') {
      const h1 = hexVal(this.src.charCodeAt(this.pos + 1))
      const h2 = hexVal(this.src.charCodeAt(this.pos + 2))
      if (h1 < 0 || h2 < 0 || ((h1 << 4) | h2) >= 0x80) return null
      this.pos += 3
      return (h1 << 4) | h2
    }
    if (inClass && ch === 'b') {
      this.pos++
      return 0x08
    }
    if ((ch >= '1' && ch <= '9') || 'ucpPk'.includes(ch)) return null
    this.pos++
    return code
  }

  private parseCharClass(): RegexAotAtom | null {
    this.pos++
    const negated = (this.src[this.pos] ?? '') === '^'
    if (negated) {
      this.mayCrossNonAscii = true
      this.pos++
    }
    let mask = 0n
    while (this.pos < this.src.length && (this.src[this.pos] ?? '') !== ']') {
      const first = this.readClassMember()
      if (!first) return null
      if (first.kind === 'mask') {
        mask |= first.mask
        continue
      }
      if ((this.src[this.pos] ?? '') === '-' && this.src[this.pos + 1] !== ']') {
        this.pos++
        const second = this.readClassMember()
        if (second?.kind !== 'byte' || second.byte < first.byte) return null
        for (let b = first.byte; b <= second.byte; b++) mask |= 1n << BigInt(b)
      } else {
        mask |= 1n << BigInt(first.byte)
      }
    }
    if ((this.src[this.pos] ?? '') !== ']') return null
    this.pos++
    if (this.flags.ignoreCase) mask = foldAsciiLetterMask(mask)
    if (negated) mask = ALL_ASCII_MASK & ~mask
    return { kind: 'class', mask, negated }
  }

  private readClassMember():
    | { kind: 'byte'; byte: number }
    | { kind: 'mask'; mask: bigint }
    | null {
    if (this.pos >= this.src.length) return null
    if ((this.src[this.pos] ?? '') === BACKSLASH) {
      this.pos++
      if (this.pos >= this.src.length) return null
      const sh = this.parseShorthand(this.src[this.pos] ?? '')
      if (sh) {
        this.pos++
        return { kind: 'mask', mask: sh.mask }
      }
      const b = this.parseEscapedByte(true)
      return b === null ? null : { kind: 'byte', byte: b }
    }
    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) return null
    this.pos++
    return { kind: 'byte', byte: code }
  }
}

function altMinLen(alt: RegexAotAlt): number {
  let len = 0
  for (const q of alt) {
    if (q.atom.kind === 'anchor') continue
    if (q.atom.kind === 'group') {
      let best = Number.POSITIVE_INFINITY
      for (const sub of q.atom.alts) best = Math.min(best, altMinLen(sub))
      len += (Number.isFinite(best) ? best : 0) * q.min
    } else len += q.min
  }
  return len
}

function atomMask(atom: RegexAotAtom, flags: RegexAotFlags): bigint | null {
  if (atom.kind === 'lit') {
    const bit = 1n << BigInt(atom.byte)
    return flags.ignoreCase && isAsciiLetter(atom.byte) ? foldAsciiLetterMask(bit) : bit
  }
  if (atom.kind === 'class') return atom.mask
  if (atom.kind === 'dot') return flags.dotAll ? ALL_ASCII_MASK : DOT_MASK
  return atom.kind === 'group' ? firstByteMask(atom.alts, flags) : null
}

function firstByteMask(alts: RegexAotAlt[], flags: RegexAotFlags): bigint | null {
  let mask = 0n
  for (const alt of alts) {
    let acc = 0n
    let found = false
    for (const q of alt) {
      if (q.atom.kind === 'anchor') continue
      const am = atomMask(q.atom, flags)
      if (am === null) return null
      acc |= am
      if (q.min > 0) {
        found = true
        break
      }
    }
    if (!found) return null
    mask |= acc
  }
  return mask === ALL_ASCII_MASK || mask === 0n ? null : mask
}

function computePrefix(
  alts: RegexAotAlt[],
  flags: RegexAotFlags,
  anchored: boolean,
): RegexAotPrefix {
  if (anchored) return { kind: 'none' }
  if (alts.length === 1) {
    const lits: number[] = []
    for (const q of alts[0]) {
      if (q.atom.kind === 'anchor') continue
      if (q.atom.kind !== 'lit' || q.min !== 1 || q.max !== 1) break
      lits.push(q.atom.byte)
      if (lits.length >= 4) break
    }
    if (lits.length >= 2) {
      const n = lits.length >= 4 ? 4 : 2
      let mask = 0
      let val = 0
      for (let i = 0; i < n; i++) {
        const b = lits[i]
        const m = flags.ignoreCase && isAsciiLetter(b) ? 0xdf : 0xff
        mask |= m << (i * 8)
        val |= (b & m) << (i * 8)
      }
      return n === 4
        ? { kind: 'u32', mask: mask >>> 0, val: val >>> 0 }
        : { kind: 'u16', mask: mask >>> 0, val: val >>> 0 }
    }
    if (lits.length === 1 && (!flags.ignoreCase || !isAsciiLetter(lits[0]))) {
      return { kind: 'byte', byte: lits[0] }
    }
  }
  const leadMask = firstByteMask(alts, flags)
  return leadMask !== null ? { kind: 'class', mask: leadMask } : { kind: 'none' }
}

function estimateExpansion(alts: RegexAotAlt[]): number {
  let total = 1
  for (const alt of alts) {
    let cost = 1
    for (const q of alt) {
      cost = q.atom.kind === 'group' ? cost * estimateExpansion(q.atom.alts) : cost + 1
      if (cost > 128) return 999
    }
    total += cost
    if (total > 256) return 999
  }
  return total
}

export function tryCompileRegexAot(pattern: string, flags: string): RegexAotCompiled | null {
  if (pattern.length === 0 || pattern.length > 512) return null
  const parsedFlags = parseFlags(flags)
  if (!parsedFlags) return null
  for (let i = 0; i < pattern.length; i++) if (pattern.charCodeAt(i) >= 0x80) return null
  const parser = new Parser(pattern, parsedFlags)
  const alts = parser.parseTop()
  if (!alts || estimateExpansion(alts) > 256) return null
  let minLen = Number.POSITIVE_INFINITY
  let anchoredStart = !parsedFlags.multiline
  for (const alt of alts) {
    minLen = Math.min(minLen, altMinLen(alt))
    if (alt.length === 0 || alt[0].atom.kind !== 'anchor' || alt[0].atom.anchor !== '^')
      anchoredStart = false
  }
  if (!Number.isFinite(minLen)) minLen = 0
  return {
    pattern,
    flags,
    parsedFlags,
    capCount: parser.capCount,
    alts,
    minLen,
    anchoredStart,
    mayCrossNonAscii: parser.mayCrossNonAscii,
    prefix: computePrefix(alts, parsedFlags, anchoredStart),
  }
}
