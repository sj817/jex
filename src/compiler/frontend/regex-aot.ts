import { Parser } from './regex-aot-parser.ts'
import { validateRepeatingGroups } from './regex-aot-possessive.ts'
import {
  ALL_ASCII_MASK,
  DOT_MASK,
  foldAsciiLetterMask,
  isAsciiLetter,
  type RegexAotAlt,
  type RegexAotAtom,
  type RegexAotCompiled,
  type RegexAotFlags,
  type RegexAotPrefix,
} from './regex-aot-types.ts'

export {
  ALL_ASCII_MASK,
  DIGIT_MASK,
  DOT_MASK,
  type RegexAotAlt,
  type RegexAotAnchor,
  type RegexAotAtom,
  type RegexAotCompiled,
  type RegexAotFlags,
  type RegexAotPrefix,
  type RegexAotQuant,
  SPACE_MASK,
  WORD_MASK,
} from './regex-aot-types.ts'

function parseFlags(flags: string): RegexAotFlags | null {
  if (/[^imsgy]/.test(flags) || new Set(flags).size !== flags.length) {
    return null
  }
  return {
    ignoreCase: flags.includes('i'),
    multiline: flags.includes('m'),
    dotAll: flags.includes('s'),
    global: flags.includes('g'),
    sticky: flags.includes('y'),
  }
}

function altMinLen(alt: RegexAotAlt): number {
  let len = 0
  for (const q of alt) {
    if (q.atom.kind === 'anchor' || q.atom.kind === 'lookahead') {
      continue
    }
    if (q.atom.kind === 'group') {
      let best = Number.POSITIVE_INFINITY
      for (const sub of q.atom.alts) {
        best = Math.min(best, altMinLen(sub))
      }
      len += (Number.isFinite(best) ? best : 0) * q.min
    } else {
      len += q.min
    }
  }
  return len
}

function atomMask(atom: RegexAotAtom, flags: RegexAotFlags): bigint | null {
  if (atom.kind === 'lit') {
    const bit = 1n << BigInt(atom.byte)
    return flags.ignoreCase && isAsciiLetter(atom.byte) ? foldAsciiLetterMask(bit) : bit
  }
  if (atom.kind === 'class') {
    return atom.mask
  }
  if (atom.kind === 'dot') {
    return flags.dotAll ? ALL_ASCII_MASK : DOT_MASK
  }
  return atom.kind === 'group' ? firstByteMask(atom.alts, flags) : null
}

function firstByteMask(alts: RegexAotAlt[], flags: RegexAotFlags): bigint | null {
  let mask = 0n

  for (const alt of alts) {
    let acc = 0n
    let found = false
    for (const q of alt) {
      if (q.atom.kind === 'anchor' || q.atom.kind === 'lookahead') {
        continue
      }
      const am = atomMask(q.atom, flags)
      if (am === null) {
        return null
      }
      acc |= am
      if (q.min > 0) {
        found = true
        break
      }
    }
    if (!found) {
      return null
    }
    mask |= acc
  }

  return mask === ALL_ASCII_MASK || mask === 0n ? null : mask
}

function computePrefix(
  alts: RegexAotAlt[],
  flags: RegexAotFlags,
  anchored: boolean,
): RegexAotPrefix {
  if (anchored) {
    return { kind: 'none' }
  }

  if (alts.length === 1) {
    const lits: number[] = []
    for (const q of alts[0]) {
      if (q.atom.kind === 'anchor') {
        continue
      }
      if (q.atom.kind !== 'lit' || q.min !== 1 || q.max !== 1) {
        break
      }
      lits.push(q.atom.byte)
      if (lits.length >= 4) {
        break
      }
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
  let total = 0
  for (const alt of alts) {
    let paths = 1
    for (const q of alt) {
      if (q.atom.kind === 'group' || q.atom.kind === 'lookahead') {
        paths *= estimateExpansion(q.atom.alts) + (q.min === 0 ? 1 : 0)
        if (paths > 128) {
          return 999
        }
      }
    }
    total += paths
    if (total > 256) {
      return 999
    }
  }
  return total
}

export function tryCompileRegexAot(pattern: string, flags: string): RegexAotCompiled | null {
  if (pattern.length === 0 || pattern.length > 512) {
    return null
  }

  const parsedFlags = parseFlags(flags)
  if (!parsedFlags) {
    return null
  }

  for (let i = 0; i < pattern.length; i++) {
    if (pattern.charCodeAt(i) >= 0x80) {
      return null
    }
  }

  const parser = new Parser(pattern, parsedFlags)
  const alts = parser.parseTop()

  if (!alts || estimateExpansion(alts) > 256) {
    return null
  }
  if (!validateRepeatingGroups(alts, parsedFlags)) {
    return null
  }

  let minLen = Number.POSITIVE_INFINITY
  let anchoredStart = !parsedFlags.multiline

  for (const alt of alts) {
    minLen = Math.min(minLen, altMinLen(alt))
    if (alt.length === 0 || alt[0].atom.kind !== 'anchor' || alt[0].atom.anchor !== '^') {
      anchoredStart = false
    }
  }

  if (!Number.isFinite(minLen)) {
    minLen = 0
  }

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
