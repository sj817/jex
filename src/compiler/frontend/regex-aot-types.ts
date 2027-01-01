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
  | { kind: 'lookahead'; negative: boolean; alts: RegexAotAlt[] }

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

export const BACKSLASH = String.fromCharCode(92)
export const isAsciiLetter = (b: number) => (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
export const toLowerAscii = (b: number) => (b >= 0x41 && b <= 0x5a ? b + 32 : b)

export const SIMPLE_ESCAPES: Record<string, number> = {
  n: 0x0a,
  r: 0x0d,
  t: 0x09,
  f: 0x0c,
  v: 0x0b,
}

export function foldAsciiLetterMask(mask: bigint): bigint {
  let out = mask
  for (let b = 0x41; b <= 0x5a; b++) {
    const up = 1n << BigInt(b)
    const lo = 1n << BigInt(b + 32)
    if ((out & up) !== 0n || (out & lo) !== 0n) {
      out |= up | lo
    }
  }
  return out
}

export function hexVal(ch: number): number {
  if (ch >= 0x30 && ch <= 0x39) {
    return ch - 0x30
  }
  if (ch >= 0x41 && ch <= 0x46) {
    return ch - 0x37
  }
  if (ch >= 0x61 && ch <= 0x66) {
    return ch - 0x57
  }
  return -1
}
