// Disjointness analysis for single-pass possessive quantifier emission in AOT regexes.

import type { RegexAotAlt, RegexAotAtom, RegexAotFlags } from './regex-aot.ts'

function isAsciiLetterByte(b: number): boolean {
  return (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
}

export function atomAsciiMask(atom: RegexAotAtom, flags: RegexAotFlags): bigint | null {
  if (atom.kind === 'lit') {
    let m = 1n << BigInt(atom.byte)
    if (flags.ignoreCase && isAsciiLetterByte(atom.byte)) {
      const lower = atom.byte >= 0x41 && atom.byte <= 0x5a ? atom.byte + 32 : atom.byte
      m = (1n << BigInt(lower)) | (1n << BigInt(lower - 32))
    }
    return m
  }

  if (atom.kind === 'class' && !atom.negated) {
    return atom.mask
  }

  return null
}

export interface FollowSet {
  mask: bigint
  nullable: boolean
  endAnchored: boolean
  unknown: boolean
}

export function computeFollowSet(
  seq: RegexAotAlt,
  fromIdx: number,
  flags: RegexAotFlags,
  depth = 0,
): FollowSet {
  if (depth > 8) {
    return { mask: 0n, nullable: false, endAnchored: false, unknown: true }
  }

  let mask = 0n
  let endAnchored = false
  let i = fromIdx

  while (i < seq.length) {
    const q = seq[i]
    if (q.atom.kind === 'anchor') {
      if (q.atom.anchor === '$') {
        if (!flags.multiline) {
          return { mask, nullable: false, endAnchored: true, unknown: false }
        }
        mask |= (1n << 10n) | (1n << 13n)
        endAnchored = true
      }
      i++
      continue
    }

    if (q.atom.kind === 'lookahead') {
      return { mask: 0n, nullable: false, endAnchored: false, unknown: true }
    }

    if (q.atom.kind === 'group') {
      let groupNullable = q.min === 0
      for (const sub of q.atom.alts) {
        const fs = computeFollowSet(sub, 0, flags, depth + 1)
        if (fs.unknown) {
          return { mask: 0n, nullable: false, endAnchored: false, unknown: true }
        }
        mask |= fs.mask
        if (fs.endAnchored) {
          endAnchored = true
        }
        if (fs.nullable) {
          groupNullable = true
        }
      }
      if (!groupNullable) {
        return { mask, nullable: false, endAnchored, unknown: false }
      }
      i++
      continue
    }

    const nextMask = atomAsciiMask(q.atom, flags)
    if (nextMask === null) {
      return { mask: 0n, nullable: false, endAnchored: false, unknown: true }
    }
    mask |= nextMask
    if (q.min >= 1) {
      return { mask, nullable: false, endAnchored, unknown: false }
    }
    i++
  }

  return { mask, nullable: true, endAnchored, unknown: false }
}

export function isPossessiveDisjoint(alt: RegexAotAlt, idx: number, flags: RegexAotFlags): boolean {
  const q = alt[idx]
  if (!q.greedy || q.atom.kind === 'anchor' || q.atom.kind === 'group') {
    return false
  }

  const cMask = atomAsciiMask(q.atom, flags)
  if (cMask === null) {
    return false
  }

  const fs = computeFollowSet(alt, idx + 1, flags, 0)
  if (fs.unknown || (fs.mask & cMask) !== 0n) {
    return false
  }

  return !fs.nullable || fs.endAnchored
}

export const fmtHexU128 = (m: bigint) => `0x${m.toString(16)}`
export const fmtHexU32 = (v: number) => `0x${(v >>> 0).toString(16)}`
export const fmtHexU16 = (v: number) => `0x${(v & 0xffff).toString(16)}`
export const byteExpr = (b: number) =>
  b >= 0x20 && b <= 0x7e && b !== 0x27 && b !== 0x5c
    ? `'${String.fromCharCode(b)}'`
    : `0x${b.toString(16).padStart(2, '0')}`
const isAsciiLetter = (b: number) => (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)

export function maskToCond(mask: bigint, b: string): string {
  const ranges: [number, number][] = []
  let i = 0
  while (i < 128) {
    if (((mask >> BigInt(i)) & 1n) === 0n) {
      i++
      continue
    }
    const start = i
    while (i < 128 && ((mask >> BigInt(i)) & 1n) === 1n) {
      i++
    }
    ranges.push([start, i - 1])
    if (ranges.length > 2) {
      return `jex_re_aot_match_mask(${b}, ${fmtHexU128(mask)})`
    }
  }
  if (ranges.length === 0) {
    return 'false'
  }
  const part = ([lo, hi]: [number, number]) =>
    lo === hi ? `${b} == ${byteExpr(lo)}` : `(${b} >= ${byteExpr(lo)} and ${b} <= ${byteExpr(hi)})`
  return ranges.length === 1 ? part(ranges[0]) : `(${part(ranges[0])} or ${part(ranges[1])})`
}

export function atomByteCond(atom: RegexAotAtom, byteVar: string, flags: RegexAotFlags): string {
  if (atom.kind === 'lit') {
    if (flags.ignoreCase && isAsciiLetter(atom.byte)) {
      return `jex_re_aot_fold(${byteVar}) == ${byteExpr(atom.byte)}`
    }
    return `${byteVar} == ${byteExpr(atom.byte)}`
  }
  if (atom.kind === 'class') {
    return maskToCond(atom.mask, byteVar)
  }
  if (atom.kind === 'dot') {
    return flags.dotAll
      ? `${byteVar} < 128`
      : `(${byteVar} < 128 and ${byteVar} != 0x0a and ${byteVar} != 0x0d)`
  }
  return 'false'
}

export function anchorCond(anchor: '^' | '$' | 'b' | 'B', flags: RegexAotFlags): string {
  if (anchor === '^') {
    if (flags.multiline) {
      return '(pos == 0 or input[pos - 1] == 0x0a or input[pos - 1] == 0x0d)'
    }
    return 'pos == 0'
  }

  if (anchor === '$') {
    if (flags.multiline) {
      return '(pos == input.len or input[pos] == 0x0a or input[pos] == 0x0d)'
    }
    return 'pos == input.len'
  }

  const prev = '(pos > 0 and jex_re_aot_is_word(input[pos - 1]))'
  const curr = '(pos < input.len and jex_re_aot_is_word(input[pos]))'

  return anchor === 'b' ? `(${prev} != ${curr})` : `(${prev} == ${curr})`
}

function simpleAltFirstMask(sub: RegexAotAlt, flags: RegexAotFlags): bigint | null {
  let mask = 0n
  let consumed = false
  for (const q of sub) {
    if (q.atom.kind === 'group' || q.atom.kind === 'lookahead' || q.atom.kind === 'anchor') {
      return null
    }
    if (q.max === null) {
      return null
    }
    const am = atomAsciiMask(q.atom, flags)
    if (am === null) {
      return null
    }
    mask |= am
    if (q.min >= 1) {
      consumed = true
      break
    }
  }
  return consumed && mask !== 0n ? mask : null
}

function isSimpleAltPossessive(sub: RegexAotAlt, flags: RegexAotFlags): boolean {
  let minBytes = 0
  for (let i = 0; i < sub.length; i++) {
    const q = sub[i]
    if (q.atom.kind === 'group' || q.atom.kind === 'lookahead' || q.atom.kind === 'anchor') {
      return false
    }
    if (q.max === null || !q.greedy) {
      return false
    }
    if (q.min < q.max) {
      const am = atomAsciiMask(q.atom, flags)
      if (am === null) {
        return false
      }
      const fs = computeFollowSet(sub, i + 1, flags, 0)
      if (fs.unknown || fs.nullable || (fs.mask & am) !== 0n) {
        return false
      }
    }
    minBytes += q.min
  }
  return minBytes >= 1
}

export function isPossessiveRepeatingGroup(
  alt: RegexAotAlt,
  idx: number,
  flags: RegexAotFlags,
): boolean {
  const q = alt[idx]
  if (q.atom.kind !== 'group' || q.atom.capIndex !== 0 || !q.greedy) {
    return false
  }
  if (q.max !== null || (q.min !== 0 && q.min !== 1)) {
    return false
  }
  let unionMask = 0n
  for (const sub of q.atom.alts) {
    if (!isSimpleAltPossessive(sub, flags)) {
      return false
    }
    const fm = simpleAltFirstMask(sub, flags)
    if (fm === null || (unionMask & fm) !== 0n) {
      return false
    }
    unionMask |= fm
  }
  if (idx === alt.length - 1) {
    return true
  }
  const fs = computeFollowSet(alt, idx + 1, flags, 0)
  if (fs.unknown || (fs.mask & unionMask) !== 0n) {
    return false
  }
  return !fs.nullable || fs.endAnchored
}

export function validateRepeatingGroups(alts: RegexAotAlt[], flags: RegexAotFlags): boolean {
  for (const alt of alts) {
    for (let i = 0; i < alt.length; i++) {
      const q = alt[i]
      if (q.atom.kind === 'group') {
        if ((q.min !== 0 || q.max !== 1) && (q.min !== 1 || q.max !== 1)) {
          if (!isPossessiveRepeatingGroup(alt, i, flags)) {
            return false
          }
        }
        if (!validateRepeatingGroups(q.atom.alts, flags)) {
          return false
        }
      } else if (q.atom.kind === 'lookahead') {
        if (!validateRepeatingGroups(q.atom.alts, flags)) {
          return false
        }
      }
    }
  }
  return true
}
