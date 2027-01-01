import {
  ALL_ASCII_MASK,
  BACKSLASH,
  DIGIT_MASK,
  foldAsciiLetterMask,
  hexVal,
  type RegexAotAlt,
  type RegexAotAtom,
  type RegexAotFlags,
  type RegexAotQuant,
  SIMPLE_ESCAPES,
  SPACE_MASK,
  toLowerAscii,
  WORD_MASK,
} from './regex-aot-types.ts'

export class Parser {
  private readonly src: string
  private readonly flags: RegexAotFlags
  private pos = 0
  capCount = 0
  mayCrossNonAscii = false

  constructor(src: string, flags: RegexAotFlags) {
    this.src = src
    this.flags = flags
    if (flags.multiline || flags.ignoreCase) {
      this.mayCrossNonAscii = true
    }
  }

  parseTop(): RegexAotAlt[] | null {
    const alts = this.parseAlts(0)
    return alts && this.pos >= this.src.length ? alts : null
  }

  private parseAlts(depth: number): RegexAotAlt[] | null {
    if (depth > 8) {
      return null
    }
    const alts: RegexAotAlt[] = []
    while (true) {
      const seq = this.parseSeq(depth)
      if (!seq) {
        return null
      }
      alts.push(seq)
      if ((this.src[this.pos] ?? '') !== '|') {
        break
      }
      this.pos++
    }
    return alts
  }

  private parseSeq(depth: number): RegexAotAlt | null {
    const items: RegexAotQuant[] = []
    while (this.pos < this.src.length) {
      const ch = this.src[this.pos] ?? ''
      if (ch === '|' || ch === ')') {
        break
      }
      const atom = this.parseAtom(depth)
      if (!atom) {
        return null
      }
      const quant = this.parseQuant(atom)
      if (!quant) {
        return null
      }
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

    if (!hasQuant) {
      return { atom, min: 1, max: 1, greedy: true }
    }
    if (atom.kind === 'anchor' || atom.kind === 'lookahead') {
      return null
    }
    if (atom.kind === 'group' && (min !== 0 || max !== 1)) {
      if (atom.capIndex !== 0 || max !== null || (min !== 0 && min !== 1)) {
        return null
      }
    }

    const greedy = (this.src[this.pos] ?? '') !== '?'

    if (!greedy) {
      this.pos++
    }
    if (atom.kind === 'group' && (min !== 0 || max !== 1) && !greedy) {
      return null
    }

    return { atom, min, max, greedy }
  }

  private parseBraceRange(): { min: number; max: number | null } | null {
    if ((this.src[this.pos] ?? '') !== '{') {
      return null
    }

    this.pos++
    const min = this.parseUint()
    if (min === null) {
      return null
    }

    if ((this.src[this.pos] ?? '') === '}') {
      this.pos++
      return { min, max: min }
    }

    if ((this.src[this.pos] ?? '') !== ',') {
      return null
    }

    this.pos++

    if ((this.src[this.pos] ?? '') === '}') {
      this.pos++
      return { min, max: null }
    }

    const max = this.parseUint()

    if (max === null || max < min || (this.src[this.pos] ?? '') !== '}') {
      return null
    }

    this.pos++

    return { min, max }
  }

  private parseUint(): number | null {
    let val = 0
    let count = 0
    while (this.pos < this.src.length) {
      const code = this.src.charCodeAt(this.pos)
      if (code < 0x30 || code > 0x39) {
        break
      }
      val = val * 10 + (code - 0x30)
      if (val > 10000) {
        return null
      }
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

    if (ch === '[') {
      return this.parseCharClass()
    }
    if (ch === '(') {
      return this.parseGroup(depth)
    }
    if (ch === BACKSLASH) {
      return this.parseEscapeAtom()
    }
    if (ch === '*' || ch === '+' || ch === '?' || ch === ')') {
      return null
    }

    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) {
      return null
    }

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
      const next = this.src[this.pos + 1]
      if (next === '=' || next === '!') {
        this.pos += 2
        const laAlts = this.parseAlts(depth + 1)
        if (!laAlts || (this.src[this.pos] ?? '') !== ')') {
          return null
        }
        this.pos++
        return { kind: 'lookahead', negative: next === '!', alts: laAlts }
      }
      if (next !== ':') {
        return null
      }
      this.pos += 2
    } else {
      if (++this.capCount > 15) {
        return null
      }
      capIndex = this.capCount
    }

    const alts = this.parseAlts(depth + 1)

    if (!alts || (this.src[this.pos] ?? '') !== ')') {
      return null
    }

    this.pos++

    return { kind: 'group', capIndex, alts }
  }

  private parseEscapeAtom(): RegexAotAtom | null {
    this.pos++
    if (this.pos >= this.src.length) {
      return null
    }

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
    if (byte === null) {
      return null
    }

    return {
      kind: 'lit',
      byte: this.flags.ignoreCase ? toLowerAscii(byte) : byte,
    }
  }

  private parseShorthand(ch: string): { kind: 'class'; mask: bigint; negated: boolean } | null {
    if (ch === 'd') {
      return { kind: 'class', mask: DIGIT_MASK, negated: false }
    }
    if (ch === 'w') {
      return { kind: 'class', mask: WORD_MASK, negated: false }
    }
    if (ch === 's') {
      this.mayCrossNonAscii = true
      return { kind: 'class', mask: SPACE_MASK, negated: false }
    }
    if (ch === 'D' || ch === 'W' || ch === 'S') {
      this.mayCrossNonAscii = true
      let base = SPACE_MASK
      if (ch === 'D') {
        base = DIGIT_MASK
      } else if (ch === 'W') {
        base = WORD_MASK
      }
      return { kind: 'class', mask: ALL_ASCII_MASK & ~base, negated: true }
    }
    return null
  }

  private parseEscapedByte(inClass: boolean): number | null {
    const ch = this.src[this.pos] ?? ''
    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) {
      return null
    }

    if (ch in SIMPLE_ESCAPES) {
      this.pos++
      return SIMPLE_ESCAPES[ch]
    }

    if (ch === '0') {
      const next = this.src.charCodeAt(this.pos + 1)
      if (!Number.isNaN(next) && next >= 0x30 && next <= 0x39) {
        return null
      }
      this.pos++
      return 0x00
    }

    if (ch === 'x') {
      const h1 = hexVal(this.src.charCodeAt(this.pos + 1))
      const h2 = hexVal(this.src.charCodeAt(this.pos + 2))
      if (h1 < 0 || h2 < 0 || ((h1 << 4) | h2) >= 0x80) {
        return null
      }
      this.pos += 3
      return (h1 << 4) | h2
    }

    if (inClass && ch === 'b') {
      this.pos++
      return 0x08
    }

    if (ch === 'u') {
      const h1 = hexVal(this.src.charCodeAt(this.pos + 1))
      const h2 = hexVal(this.src.charCodeAt(this.pos + 2))
      const h3 = hexVal(this.src.charCodeAt(this.pos + 3))
      const h4 = hexVal(this.src.charCodeAt(this.pos + 4))
      if (h1 < 0 || h2 < 0 || h3 < 0 || h4 < 0) {
        return null
      }
      const val = (h1 << 12) | (h2 << 8) | (h3 << 4) | h4
      if (val >= 0x80) {
        return null
      }
      this.pos += 5
      return val
    }

    if ((ch >= '1' && ch <= '9') || 'cpPk'.includes(ch)) {
      return null
    }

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
      if (!first) {
        return null
      }
      if (first.kind === 'mask') {
        mask |= first.mask
        continue
      }
      if ((this.src[this.pos] ?? '') === '-' && this.src[this.pos + 1] !== ']') {
        this.pos++
        const second = this.readClassMember()
        if (second?.kind !== 'byte' || second.byte < first.byte) {
          return null
        }
        for (let b = first.byte; b <= second.byte; b++) {
          mask |= 1n << BigInt(b)
        }
      } else {
        mask |= 1n << BigInt(first.byte)
      }
    }

    if ((this.src[this.pos] ?? '') !== ']') {
      return null
    }

    this.pos++
    if (this.flags.ignoreCase) {
      mask = foldAsciiLetterMask(mask)
    }
    if (negated) {
      mask = ALL_ASCII_MASK & ~mask
    }

    return { kind: 'class', mask, negated }
  }

  private readClassMember():
    | { kind: 'byte'; byte: number }
    | { kind: 'mask'; mask: bigint }
    | null {
    if (this.pos >= this.src.length) {
      return null
    }

    if ((this.src[this.pos] ?? '') === BACKSLASH) {
      this.pos++
      if (this.pos >= this.src.length) {
        return null
      }
      const sh = this.parseShorthand(this.src[this.pos] ?? '')
      if (sh) {
        this.pos++
        return { kind: 'mask', mask: sh.mask }
      }
      const b = this.parseEscapedByte(true)
      return b === null ? null : { kind: 'byte', byte: b }
    }

    const code = this.src.charCodeAt(this.pos)
    if (code >= 0x80) {
      return null
    }

    this.pos++

    return { kind: 'byte', byte: code }
  }
}
