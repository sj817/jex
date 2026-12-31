// AOT regex Zig code emitter: compiles RegexAotCompiled ASTs into tight,
// zero-recursion Zig state-machine functions with u128 ASCII bitmasks,
// u16/u32 QuickCheck prefilters, and safe UTF-8 fallback signaling.

import type { RegexAotAlt, RegexAotAtom, RegexAotCompiled, RegexAotFlags } from './regex-aot.ts'

import { isLazyUtf8Atom, needsFullAsciiScan } from './regex-aot-emit-runtime.ts'

export { emitRegexAotLookup, emitRegexAotPrelude } from './regex-aot-emit-runtime.ts'

function fmtHexU128(mask: bigint): string {
  return `0x${mask.toString(16)}`
}

function fmtHexU32(val: number): string {
  return `0x${(val >>> 0).toString(16)}`
}

function fmtHexU16(val: number): string {
  return `0x${(val & 0xffff).toString(16)}`
}

function byteExpr(b: number): string {
  if (b >= 0x20 && b <= 0x7e && b !== 0x27 && b !== 0x5c) {
    return `'${String.fromCharCode(b)}'`
  }
  return `0x${b.toString(16).padStart(2, '0')}`
}

function isAsciiLetter(b: number): boolean {
  return (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
}

function atomByteCond(atom: RegexAotAtom, byteVar: string, flags: RegexAotFlags): string {
  if (atom.kind === 'lit') {
    if (flags.ignoreCase && isAsciiLetter(atom.byte)) {
      return `jex_re_aot_fold(${byteVar}) == ${byteExpr(atom.byte)}`
    }
    return `${byteVar} == ${byteExpr(atom.byte)}`
  }
  if (atom.kind === 'class') {
    return `jex_re_aot_match_mask(${byteVar}, ${fmtHexU128(atom.mask)})`
  }
  if (atom.kind === 'dot') {
    return flags.dotAll
      ? `${byteVar} < 128`
      : `(${byteVar} < 128 and ${byteVar} != 0x0a and ${byteVar} != 0x0d)`
  }
  return 'false'
}

function anchorCond(anchor: '^' | '$' | 'b' | 'B', flags: RegexAotFlags): string {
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

function collectGroupCaps(alts: RegexAotAlt[], out: Set<number>): void {
  for (const alt of alts) {
    for (const q of alt) {
      if (q.atom.kind === 'group') {
        if (q.atom.capIndex > 0) {
          out.add(q.atom.capIndex)
        }
        collectGroupCaps(q.atom.alts, out)
      }
    }
  }
}

class ZigEmitter {
  private readonly flags: RegexAotFlags
  private readonly lazyUtf8: boolean
  private readonly lines: string[] = []
  private uid = 0

  constructor(flags: RegexAotFlags, lazyUtf8: boolean) {
    this.flags = flags
    this.lazyUtf8 = lazyUtf8
  }

  private nextId(): number {
    return this.uid++
  }

  private emit(indent: number, line: string): void {
    this.lines.push(`${'    '.repeat(indent)}${line}`)
  }

  getLines(): string[] {
    return this.lines
  }

  emitTopAlts(alts: RegexAotAlt[], indent: number): void {
    for (const alt of alts) {
      this.emit(indent, '{')
      this.emit(indent + 1, 'var pos: usize = start;')
      this.emit(indent + 1, '_ = &pos;')
      this.emitSeq(alt, 0, indent + 1, () => {
        this.emit(indent + 1, 'caps[0] = @intCast(start);')
        this.emit(indent + 1, 'caps[1] = @intCast(pos);')
        this.emit(indent + 1, this.lazyUtf8 ? 'return .matched;' : 'return true;')
      })
      this.emit(indent, '}')
    }
  }

  private emitSeq(alt: RegexAotAlt, idx: number, indent: number, onSuccess: () => void): void {
    if (idx >= alt.length) {
      onSuccess()
      return
    }

    const q = alt[idx]

    if (q.atom.kind === 'anchor') {
      this.emit(indent, `if (${anchorCond(q.atom.anchor, this.flags)}) {`)
      this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
      this.emit(indent, '}')
      return
    }

    if (q.atom.kind === 'group') {
      this.emitGroup(alt, idx, indent, onSuccess)
      return
    }

    if (q.min === 1 && q.max === 1) {
      // Coalesce consecutive fixed-length single-byte checks.
      const run: RegexAotAtom[] = [q.atom]
      let next = idx + 1
      const isLazyFirst = this.lazyUtf8 && isLazyUtf8Atom(q.atom)
      while (!isLazyFirst && next < alt.length) {
        const nq = alt[next]
        if (
          nq.min === 1 &&
          nq.max === 1 &&
          (nq.atom.kind === 'lit' || nq.atom.kind === 'class' || nq.atom.kind === 'dot') &&
          !(this.lazyUtf8 && isLazyUtf8Atom(nq.atom))
        ) {
          run.push(nq.atom)
          next++
          continue
        }
        break
      }
      if (run.length === 1) {
        const cond = atomByteCond(run[0], 'input[pos]', this.flags)
        if (isLazyFirst) {
          this.emit(indent, 'if (pos < input.len) {')
          this.emit(indent + 1, 'if (input[pos] >= 0x80) return .fallback_utf8;')
          this.emit(indent + 1, `if (${cond}) {`)
          this.emit(indent + 2, 'pos += 1;')
          this.emitSeq(alt, next, indent + 2, onSuccess)
          this.emit(indent + 1, '}')
          this.emit(indent, '}')
          return
        }
        this.emit(indent, `if (pos < input.len and ${cond}) {`)
        this.emit(indent + 1, 'pos += 1;')
        this.emitSeq(alt, next, indent + 1, onSuccess)
        this.emit(indent, '}')
        return
      }
      const conds = run
        .map((a, i) => atomByteCond(a, `input[pos + ${i}]`, this.flags))
        .join(' and ')
      this.emit(indent, `if (pos + ${run.length} <= input.len and ${conds}) {`)
      this.emit(indent + 1, `pos += ${run.length};`)
      this.emitSeq(alt, next, indent + 1, onSuccess)
      this.emit(indent, '}')
      return
    }

    this.emitQuantLoop(alt, idx, indent, onSuccess)
  }

  private emitGroupAlts(
    group: Extract<RegexAotAtom, { kind: 'group' }>,
    alt: RegexAotAlt,
    idx: number,
    indent: number,
    onSuccess: () => void,
  ): void {
    const cap = group.capIndex
    const savedCaps = new Set<number>()
    if (cap > 0) {
      savedCaps.add(cap)
    }
    collectGroupCaps(group.alts, savedCaps)
    const capList = [...savedCaps]

    for (const sub of group.alts) {
      const id = this.nextId()
      this.emit(indent, '{')
      this.emit(indent + 1, `const gs_${id}: usize = pos;`)
      for (const c of capList) {
        this.emit(indent + 1, `const os_${id}_${c}: isize = caps[${c * 2}];`)
        this.emit(indent + 1, `const oe_${id}_${c}: isize = caps[${c * 2 + 1}];`)
      }
      this.emitSeq(sub, 0, indent + 1, () => {
        if (cap > 0) {
          this.emit(indent + 1, `caps[${cap * 2}] = @intCast(gs_${id});`)
          this.emit(indent + 1, `caps[${cap * 2 + 1}] = @intCast(pos);`)
        }
        this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
      })
      for (const c of capList) {
        this.emit(indent + 1, `caps[${c * 2}] = os_${id}_${c};`)
        this.emit(indent + 1, `caps[${c * 2 + 1}] = oe_${id}_${c};`)
      }
      this.emit(indent + 1, `pos = gs_${id};`)
      this.emit(indent, '}')
    }
  }

  private emitGroup(alt: RegexAotAlt, idx: number, indent: number, onSuccess: () => void): void {
    const q = alt[idx]
    if (q.atom.kind !== 'group') {
      return
    }
    const isOpt = q.min === 0 && q.max === 1

    if (isOpt && !q.greedy) {
      const id = this.nextId()
      this.emit(indent, '{')
      this.emit(indent + 1, `const skip_${id}: usize = pos;`)
      this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
      this.emit(indent + 1, `pos = skip_${id};`)
      this.emit(indent, '}')
      this.emitGroupAlts(q.atom, alt, idx, indent, onSuccess)
      return
    }

    this.emitGroupAlts(q.atom, alt, idx, indent, onSuccess)

    if (isOpt) {
      this.emitSeq(alt, idx + 1, indent, onSuccess)
    }
  }

  private emitQuantLoop(
    alt: RegexAotAlt,
    idx: number,
    indent: number,
    onSuccess: () => void,
  ): void {
    const q = alt[idx]
    const id = this.nextId()
    const cond = atomByteCond(q.atom, `input[p_${id}]`, this.flags)
    const maxCond = q.max === null ? '' : ` and c_${id} < ${q.max}`
    const isTail = idx === alt.length - 1
    this.emit(indent, `var p_${id}: usize = pos;`)
    this.emit(indent, `var c_${id}: usize = 0;`)

    const lazyAtom = this.lazyUtf8 && isLazyUtf8Atom(q.atom)
    if (q.greedy) {
      this.emit(indent, `while (p_${id} < input.len${maxCond} and ${cond}) : (p_${id} += 1) {`)
      this.emit(indent + 1, `c_${id} += 1;`)
      this.emit(indent, '}')
      if (lazyAtom) {
        this.emit(
          indent,
          `if (p_${id} < input.len${maxCond} and input[p_${id}] >= 0x80) return .fallback_utf8;`,
        )
      }
      if (isTail) {
        this.emit(indent, `if (c_${id} >= ${q.min}) {`)
        this.emit(indent + 1, `pos = p_${id};`)
        onSuccess()
        this.emit(indent, '}')
        return
      }
      this.emit(indent, `if (c_${id} >= ${q.min}) {`)
      this.emit(indent + 1, `const sp_${id}: usize = pos;`)
      this.emit(indent + 1, 'while (true) {')
      this.emit(indent + 2, `pos = p_${id};`)
      this.emitSeq(alt, idx + 1, indent + 2, onSuccess)
      this.emit(indent + 2, `pos = sp_${id};`)
      this.emit(indent + 2, `if (c_${id} == ${q.min}) break;`)
      this.emit(indent + 2, `c_${id} -= 1;`)
      this.emit(indent + 2, `p_${id} -= 1;`)
      this.emit(indent + 1, '}')
      this.emit(indent, '}')
      return
    }

    // Non-greedy quantifier loop
    this.emit(
      indent,
      `while (c_${id} < ${q.min} and p_${id} < input.len and ${cond}) : (p_${id} += 1) {`,
    )
    this.emit(indent + 1, `c_${id} += 1;`)
    this.emit(indent, '}')
    if (lazyAtom) {
      this.emit(
        indent,
        `if (c_${id} < ${q.min} and p_${id} < input.len and input[p_${id}] >= 0x80) return .fallback_utf8;`,
      )
    }

    if (isTail) {
      this.emit(indent, `if (c_${id} == ${q.min}) {`)
      this.emit(indent + 1, `pos = p_${id};`)
      onSuccess()
      this.emit(indent, `}`)
      return
    }

    this.emit(indent, `if (c_${id} == ${q.min}) {`)
    this.emit(indent + 1, `const sp_${id}: usize = pos;`)
    this.emit(indent + 1, `while (true) {`)
    this.emit(indent + 2, `pos = p_${id};`)
    this.emitSeq(alt, idx + 1, indent + 2, onSuccess)
    this.emit(indent + 2, `pos = sp_${id};`)
    const maxStop = q.max === null ? '' : ` or c_${id} >= ${q.max}`
    this.emit(indent + 2, `if (p_${id} >= input.len${maxStop}) break;`)
    if (lazyAtom) {
      this.emit(indent + 2, `if (input[p_${id}] >= 0x80) return .fallback_utf8;`)
    }
    this.emit(indent + 2, `if (!(${cond})) break;`)
    this.emit(indent + 2, `p_${id} += 1;`)
    this.emit(indent + 2, `c_${id} += 1;`)
    this.emit(indent + 1, `}`)
    this.emit(indent, `}`)
  }
}

function emitPrefixScan(compiled: RegexAotCompiled, out: string[]): void {
  const p = compiled.prefix
  if (p.kind === 'byte') {
    out.push(
      `        const hit = std.mem.indexOfScalarPos(u8, input, start, ${byteExpr(p.byte)}) orelse return .missed;`,
    )
    out.push(`        if (hit > max_start) return .missed;`)
    out.push(`        start = hit;`)
  } else if (p.kind === 'u32') {
    out.push(`        while (start <= max_start) : (start += 1) {`)
    out.push(
      `            if ((std.mem.readInt(u32, input[start..][0..4], .little) & ${fmtHexU32(p.mask)}) == ${fmtHexU32(p.val)}) break;`,
    )
    out.push(`        }`)
    out.push(`        if (start > max_start) return .missed;`)
  } else if (p.kind === 'u16') {
    out.push(`        while (start <= max_start) : (start += 1) {`)
    out.push(
      `            if ((std.mem.readInt(u16, input[start..][0..2], .little) & ${fmtHexU16(p.mask)}) == ${fmtHexU16(p.val)}) break;`,
    )
    out.push(`        }`)
    out.push(`        if (start > max_start) return .missed;`)
  } else if (p.kind === 'class') {
    out.push(`        while (start <= max_start) : (start += 1) {`)
    out.push(`            if (jex_re_aot_match_mask(input[start], ${fmtHexU128(p.mask)})) break;`)
    out.push(`        }`)
    out.push(`        if (start > max_start) return .missed;`)
  }
}

export function emitRegexAotZig(compiled: RegexAotCompiled, id: number): string {
  const out: string[] = []
  const atName = `jex_re_aot_${id}_at`
  const execName = `jex_re_aot_${id}_exec`
  const fnName = `jex_re_aot_${id}`

  const fullScan = needsFullAsciiScan(
    compiled.mayCrossNonAscii,
    compiled.parsedFlags.multiline,
    compiled.parsedFlags.ignoreCase,
    compiled.alts,
  )
  const lazyUtf8 = compiled.mayCrossNonAscii && !fullScan
  const atRet = lazyUtf8 ? 'RegexAotResult' : 'bool'
  const callAt = (s: string) =>
    lazyUtf8
      ? `${atName}(input, ${s}, caps)`
      : `if (${atName}(input, ${s}, caps)) .matched else .missed`

  out.push(`fn ${atName}(input: []const u8, start: usize, caps: []isize) ${atRet} {`)
  const bodyLines: string[] = []
  if (compiled.capCount > 0) {
    bodyLines.push(`    @memset(caps[2..${(compiled.capCount + 1) * 2}], -1);`)
  }

  const emitter = new ZigEmitter(compiled.parsedFlags, lazyUtf8)
  emitter.emitTopAlts(compiled.alts, 1)
  bodyLines.push(...emitter.getLines())
  if (!bodyLines.some((l) => l.includes('input'))) {
    out.push(`    _ = input;`)
  }
  if (!bodyLines.some((l) => l.includes('caps'))) {
    out.push(`    _ = caps;`)
  }
  out.push(...bodyLines)
  out.push(lazyUtf8 ? `    return .missed;` : `    return false;`)
  out.push(`}`, ``)
  out.push(
    `pub fn ${execName}(input: []const u8, from: usize, anchored_only: bool, caps: []isize) RegexAotResult {`,
  )
  out.push(`    if (from > input.len or input.len - from < ${compiled.minLen}) return .missed;`)

  if (fullScan) {
    out.push(`    if (!jex_re_aot_is_ascii(input)) return .fallback_utf8;`)
  }
  if (compiled.anchoredStart) {
    out.push(
      `    _ = anchored_only;`,
      `    if (from != 0) return .missed;`,
      `    return ${callAt('0')};`,
    )
  } else {
    out.push(`    if (anchored_only) return ${callAt('from')};`)
    out.push(
      `    const max_start: usize = input.len - ${compiled.minLen};`,
      `    var start: usize = from;`,
    )
    out.push(`    while (start <= max_start) : (start += 1) {`)
    emitPrefixScan(compiled, out)
    out.push(
      lazyUtf8
        ? `        const r = ${atName}(input, start, caps); if (r != .missed) return r;`
        : `        if (${atName}(input, start, caps)) return .matched;`,
      `    }`,
      `    return .missed;`,
    )
  }

  out.push(`}`)
  out.push(``)
  out.push(
    `pub fn ${fnName}(input: []const u8, from: usize, anchored_only: bool, caps: []isize) bool {`,
  )
  out.push(`    return ${execName}(input, from, anchored_only, caps) == .matched;`)
  out.push(`}`)
  out.push(``)

  return out.join(String.fromCharCode(10))
}
