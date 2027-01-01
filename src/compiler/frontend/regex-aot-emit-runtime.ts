import { type RegexAotAlt, type RegexAotAtom, SPACE_MASK } from './regex-aot.ts'

// Shared Zig runtime prelude and lookup-table emitter for AOT-compiled regexes.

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
  out.push('pub const JexReAotFastFn = *const fn ([]const u8, usize, bool, *[32]isize) i32;')

  for (const e of entries) {
    out.push(
      `fn jex_re_aot_${e.id}_fast(input: []const u8, from: usize, anchored_only: bool, caps: *[32]isize) i32 {`,
      `    return switch (jex_re_aot_${e.id}_exec(input, from, anchored_only, caps)) {`,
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

export function isLazyUtf8Atom(atom: RegexAotAtom): boolean {
  return (
    atom.kind === 'dot' || (atom.kind === 'class' && (atom.negated || atom.mask === SPACE_MASK))
  )
}

function altsHaveWordBoundary(alts: RegexAotAlt[]): boolean {
  for (const alt of alts) {
    for (const q of alt) {
      if (q.atom.kind === 'anchor' && (q.atom.anchor === 'b' || q.atom.anchor === 'B')) {
        return true
      }
      if (q.atom.kind === 'group' && altsHaveWordBoundary(q.atom.alts)) {
        return true
      }
    }
  }
  return false
}

function altsHaveMixedSpaceClass(alts: RegexAotAlt[]): boolean {
  for (const alt of alts) {
    for (const q of alt) {
      if (q.atom.kind === 'class' && !q.atom.negated && q.atom.mask !== SPACE_MASK) {
        if ((q.atom.mask & SPACE_MASK) === SPACE_MASK) {
          return true
        }
      }
      if (q.atom.kind === 'group' && altsHaveMixedSpaceClass(q.atom.alts)) {
        return true
      }
    }
  }
  return false
}

export function needsFullAsciiScan(
  mayCrossNonAscii: boolean,
  multiline: boolean,
  ignoreCase: boolean,
  alts: RegexAotAlt[],
): boolean {
  return (
    mayCrossNonAscii &&
    (multiline || ignoreCase || altsHaveWordBoundary(alts) || altsHaveMixedSpaceClass(alts))
  )
}
