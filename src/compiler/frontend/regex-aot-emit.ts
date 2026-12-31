// AOT regex Zig code emitter: compiles RegexAotCompiled ASTs into tight,
// zero-recursion Zig state-machine functions with u128 ASCII bitmasks,
// u16/u32 QuickCheck prefilters, and safe UTF-8 fallback signaling.

import {
  ALL_ASCII_MASK,
  DOT_MASK,
  type RegexAotAlt,
  type RegexAotAtom,
  type RegexAotCompiled,
  type RegexAotFlags,
} from './regex-aot.ts'

export function emitRegexAotPrelude(): string {
  return [
    'pub const RegexAotResult = enum { matched, missed, fallback_utf8 };',
    '',
    'inline fn jex_re_aot_is_ascii(input: []const u8) bool {',
    '    var i: usize = 0;',
    '    while (i + 8 <= input.len) : (i += 8) {',
    '        if ((std.mem.readInt(u64, input[i..][0..8], .little) & 0x8080_8080_8080_8080) != 0) return false;',
    '    }',
    '    while (i < input.len) : (i += 1) {',
    '        if (input[i] >= 0x80) return false;',
    '    }',
    '    return true;',
    '}',
    '',
    'inline fn jex_re_aot_is_word(b: u8) bool {',
    "    return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_';",
    '}',
    '',
    'inline fn jex_re_aot_match_mask(b: u8, mask: u128) bool {',
    '    return b < 128 and ((mask >> @as(u7, @intCast(b))) & 1) != 0;',
    '}',
    '',
    'inline fn jex_re_aot_fold(b: u8) u8 {',
    "    return if (b >= 'A' and b <= 'Z') b + 32 else b;",
    '}',
    '',
  ].join(String.fromCharCode(10))
}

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
    const mask = flags.dotAll ? ALL_ASCII_MASK : DOT_MASK
    return `jex_re_aot_match_mask(${byteVar}, ${fmtHexU128(mask)})`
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

class ZigEmitter {
  private readonly flags: RegexAotFlags
  private readonly lines: string[] = []
  private uid = 0

  constructor(flags: RegexAotFlags) {
    this.flags = flags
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
        this.emit(indent + 1, 'return true;')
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
      const cap = q.atom.capIndex
      for (const sub of q.atom.alts) {
        const id = this.nextId()
        this.emit(indent, '{')
        this.emit(indent + 1, `const gs_${id}: usize = pos;`)
        if (cap > 0) {
          const sIdx = cap * 2
          const eIdx = cap * 2 + 1
          this.emit(indent + 1, `const os_${id}: isize = caps[${sIdx}];`)
          this.emit(indent + 1, `const oe_${id}: isize = caps[${eIdx}];`)
          this.emitSeq(sub, 0, indent + 1, () => {
            this.emit(indent + 1, `caps[${sIdx}] = @intCast(gs_${id});`)
            this.emit(indent + 1, `caps[${eIdx}] = @intCast(pos);`)
            this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
          })
          this.emit(indent + 1, `caps[${sIdx}] = os_${id};`)
          this.emit(indent + 1, `caps[${eIdx}] = oe_${id};`)
        } else {
          this.emitSeq(sub, 0, indent + 1, () => {
            this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
          })
        }
        this.emit(indent + 1, `pos = gs_${id};`)
        this.emit(indent, '}')
      }
      return
    }

    if (q.min === 1 && q.max === 1) {
      // Coalesce consecutive fixed-length single-byte checks.
      const run: RegexAotAtom[] = [q.atom]
      let next = idx + 1
      while (next < alt.length) {
        const nq = alt[next]
        if (
          nq.min === 1 &&
          nq.max === 1 &&
          (nq.atom.kind === 'lit' || nq.atom.kind === 'class' || nq.atom.kind === 'dot')
        ) {
          run.push(nq.atom)
          next++
          continue
        }
        break
      }
      if (run.length === 1) {
        const cond = atomByteCond(run[0], 'input[pos]', this.flags)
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

    if (q.greedy) {
      this.emit(indent, `while (p_${id} < input.len${maxCond} and ${cond}) : (p_${id} += 1) {`)
      this.emit(indent + 1, `c_${id} += 1;`)
      this.emit(indent, '}')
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

  out.push(`fn ${atName}(input: []const u8, start: usize, caps: []isize) bool {`)
  const bodyLines: string[] = []

  if (compiled.capCount > 0) {
    bodyLines.push(`    @memset(caps[2..${(compiled.capCount + 1) * 2}], -1);`)
  }

  const emitter = new ZigEmitter(compiled.parsedFlags)
  emitter.emitTopAlts(compiled.alts, 1)
  bodyLines.push(...emitter.getLines())
  if (!bodyLines.some((l) => l.includes('input'))) {
    out.push(`    _ = input;`)
  }
  if (!bodyLines.some((l) => l.includes('caps'))) {
    out.push(`    _ = caps;`)
  }
  out.push(...bodyLines)
  out.push(`    return false;`)
  out.push(`}`)
  out.push(``)
  out.push(
    `pub fn ${execName}(input: []const u8, from: usize, anchored_only: bool, caps: []isize) RegexAotResult {`,
  )
  out.push(`    if (from > input.len or input.len - from < ${compiled.minLen}) return .missed;`)

  if (compiled.mayCrossNonAscii) {
    out.push(`    if (!jex_re_aot_is_ascii(input)) return .fallback_utf8;`)
  }

  if (compiled.anchoredStart) {
    out.push(`    _ = anchored_only;`)
    out.push(`    if (from != 0) return .missed;`)
    out.push(`    return if (${atName}(input, 0, caps)) .matched else .missed;`)
  } else {
    out.push(`    if (anchored_only) {`)
    out.push(`        return if (${atName}(input, from, caps)) .matched else .missed;`)
    out.push(`    }`)
    out.push(`    const max_start: usize = input.len - ${compiled.minLen};`)
    out.push(`    var start: usize = from;`)
    out.push(`    while (start <= max_start) : (start += 1) {`)
    emitPrefixScan(compiled, out)
    out.push(`        if (${atName}(input, start, caps)) return .matched;`)
    out.push(`    }`)
    out.push(`    return .missed;`)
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

function fmtZigStr(s: string): string {
  const buf = Buffer.from(s, 'utf8')
  let out = '"'

  for (let i = 0; i < buf.length; i++) {
    const b = buf[i]
    if (b === 0x5c) {
      out += '\\\\'
    } else if (b === 0x22) {
      out += '\\"'
    } else if (b === 0x0a) {
      out += '\\n'
    } else if (b === 0x0d) {
      out += '\\r'
    } else if (b === 0x09) {
      out += '\\t'
    } else if (b >= 0x20 && b <= 0x7e) {
      out += String.fromCharCode(b)
    } else {
      out += `\\x${b.toString(16).padStart(2, '0')}`
    }
  }

  return `${out}"`
}

export function emitRegexAotLookup(
  entries: readonly { readonly id: number; readonly pattern: string; readonly flags: string }[],
): string {
  const out: string[] = []
  out.push('pub const JexReAotFastFn = *const fn ([]const u8, *[32]isize) i32;')

  for (const e of entries) {
    out.push(
      `fn jex_re_aot_${e.id}_fast(input: []const u8, caps: *[32]isize) i32 {`,
      `    return switch (jex_re_aot_${e.id}_exec(input, 0, false, caps)) {`,
      `        .matched => @intCast(caps[0]),`,
      `        .missed => -1,`,
      `        .fallback_utf8 => -2,`,
      `    };`,
      `}`,
    )
  }

  const byLen = new Map<number, { id: number; pattern: string; flags: string }[]>()

  for (const e of entries) {
    const len = Buffer.byteLength(e.pattern, 'utf8')
    const bucket = byLen.get(len)
    if (bucket) {
      bucket.push(e)
    } else {
      byLen.set(len, [e])
    }
  }

  out.push('pub fn jex_re_aot_lookup(pat: []const u8, flags: []const u8) ?JexReAotFastFn {')
  out.push('    return switch (pat.len) {')

  for (const [len, bucket] of byLen) {
    out.push(`        ${len} => blk: {`)
    for (const e of bucket) {
      out.push(
        `            if (std.mem.eql(u8, pat, ${fmtZigStr(e.pattern)}) and std.mem.eql(u8, flags, ${fmtZigStr(e.flags)})) break :blk &jex_re_aot_${e.id}_fast;`,
      )
    }
    out.push('            break :blk null;', '        },')
  }

  out.push('        else => null,', '    };', '}', '')

  return out.join(String.fromCharCode(10))
}
