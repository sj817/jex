// AOT regex Zig code emitter: compiles RegexAotCompiled ASTs into tight,
// zero-recursion Zig state-machine functions with u128 ASCII bitmasks,
// u16/u32 QuickCheck prefilters, and safe UTF-8 fallback signaling.

import type { RegexAotAlt, RegexAotAtom, RegexAotCompiled, RegexAotFlags } from './regex-aot.ts'

import {
  collectGroupCaps,
  emitRegexAotAt,
  emitRegexAotPair,
  isLazyUtf8Atom,
  needsFullAsciiScan,
} from './regex-aot-emit-runtime.ts'
import { anchorCond, atomByteCond, isPossessiveDisjoint } from './regex-aot-possessive.ts'

export { emitRegexAotLookup, emitRegexAotPrelude } from './regex-aot-emit-runtime.ts'

class ZigEmitter {
  private readonly flags: RegexAotFlags
  private readonly lazyUtf8: boolean
  private readonly writeCaps: boolean
  private readonly lines: string[] = []
  private uid = 0
  private curOkVar: string | null = null
  private nonTailDepth = 0

  constructor(flags: RegexAotFlags, lazyUtf8: boolean, writeCaps = true) {
    this.flags = flags
    this.lazyUtf8 = lazyUtf8
    this.writeCaps = writeCaps
  }

  private nextId = () => this.uid++
  private emit = (indent: number, line: string) => {
    this.lines.push(`${'    '.repeat(indent)}${line}`)
  }

  private lastLineReturnsAt(indent: number): boolean {
    const last = this.lines[this.lines.length - 1] ?? ''
    const t = last.trimStart()
    return (
      last.length - t.length <= indent * 4 && (t === 'return .matched;' || t === 'return true;')
    )
  }

  getLines = () => this.lines

  private emitCapRestore(
    indent: number,
    capList: number[],
    sfx: (c: number) => [string, string],
  ): void {
    for (const c of capList) {
      const [vs, ve] = sfx(c)
      this.emit(indent, `caps[${c * 2}] = ${vs};`)
      this.emit(indent, `caps[${c * 2 + 1}] = ${ve};`)
    }
  }

  emitTopAlts(alts: RegexAotAlt[], indent: number): void {
    for (const alt of alts) {
      this.emit(indent, '{')
      this.emit(indent + 1, 'var pos: usize = start;')
      this.emit(indent + 1, '_ = &pos;')
      this.emitSeq(alt, 0, indent + 1, () => {
        if (this.writeCaps) {
          this.emit(indent + 1, 'caps[0] = @intCast(start);')
          this.emit(indent + 1, 'caps[1] = @intCast(pos);')
        }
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

    if (q.atom.kind === 'lookahead') {
      this.emitLookahead(alt, idx, indent, onSuccess)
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
    const cap = this.writeCaps ? group.capIndex : 0
    const savedCaps = new Set<number>()
    if (this.writeCaps) {
      if (cap > 0) {
        savedCaps.add(cap)
      }
      collectGroupCaps(group.alts, savedCaps)
    }
    const capList = [...savedCaps]
    const isNonTail = idx < alt.length - 1
    for (const sub of group.alts) {
      const id = this.nextId()
      if (this.curOkVar !== null) {
        this.emit(indent, `if (!${this.curOkVar}) {`)
      } else {
        this.emit(indent, '{')
      }
      const gsIdx = this.lines.length
      this.emit(indent + 1, `const gs_${id}: usize = pos;`)
      const savedStart = this.lines.length
      for (const c of capList) {
        this.emit(indent + 1, `const os_${id}_${c}: isize = caps[${c * 2}];`)
        this.emit(indent + 1, `const oe_${id}_${c}: isize = caps[${c * 2 + 1}];`)
      }
      if (isNonTail) {
        this.nonTailDepth++
      }
      this.emitSeq(sub, 0, indent + 1, () => {
        if (cap > 0) {
          this.emit(indent + 1, `caps[${cap * 2}] = @intCast(gs_${id});`)
          this.emit(indent + 1, `caps[${cap * 2 + 1}] = @intCast(pos);`)
        }
        if (isNonTail) {
          this.nonTailDepth--
        }
        this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
        if (isNonTail) {
          this.nonTailDepth++
        }
      })
      if (isNonTail) {
        this.nonTailDepth--
      }
      if (this.lastLineReturnsAt(indent + 1)) {
        this.lines.splice(savedStart, capList.length * 2)
        if (cap === 0) {
          this.lines.splice(gsIdx, 1)
        }
        this.emit(indent, '}')
        break
      }
      const rInd = this.curOkVar !== null ? indent + 2 : indent + 1
      if (this.curOkVar !== null) {
        this.emit(indent + 1, `if (!${this.curOkVar}) {`)
      }
      this.emitCapRestore(rInd, capList, (c) => [`os_${id}_${c}`, `oe_${id}_${c}`])
      this.emit(rInd, `pos = gs_${id};`)
      if (this.curOkVar !== null) {
        this.emit(indent + 1, '}')
      }
      this.emit(indent, '}')
    }
  }

  private emitLookahead(
    alt: RegexAotAlt,
    idx: number,
    indent: number,
    onSuccess: () => void,
  ): void {
    const q = alt[idx]
    if (q.atom.kind !== 'lookahead') {
      return
    }
    const id = this.nextId()
    const savedCaps = new Set<number>()
    if (this.writeCaps) {
      collectGroupCaps(q.atom.alts, savedCaps)
    }
    const capList = [...savedCaps]
    this.emit(indent, '{')
    this.emit(indent + 1, `const la_${id}_pos: usize = pos;`)
    this.emit(indent + 1, `var la_${id}_ok: bool = false;`)
    for (const c of capList) {
      this.emit(indent + 1, `const la_${id}_s${c}: isize = caps[${c * 2}];`)
      this.emit(indent + 1, `const la_${id}_e${c}: isize = caps[${c * 2 + 1}];`)
    }
    const prevOk = this.curOkVar
    const prevNonTail = this.nonTailDepth
    this.curOkVar = `la_${id}_ok`
    this.nonTailDepth = 0
    for (const sub of q.atom.alts) {
      this.emit(indent + 1, `if (!la_${id}_ok) {`)
      this.emit(indent + 2, `pos = la_${id}_pos;`)
      this.emitSeq(sub, 0, indent + 2, () => this.emit(indent + 2, `la_${id}_ok = true;`))
      if (capList.length > 0) {
        this.emit(indent + 2, `if (!la_${id}_ok) {`)
        this.emitCapRestore(indent + 3, capList, (c) => [`la_${id}_s${c}`, `la_${id}_e${c}`])
        this.emit(indent + 2, '}')
      }
      this.emit(indent + 1, '}')
    }
    this.curOkVar = prevOk
    this.nonTailDepth = prevNonTail
    this.emit(indent + 1, `pos = la_${id}_pos;`)
    if (q.atom.negative && capList.length > 0) {
      this.emitCapRestore(indent + 1, capList, (c) => [`la_${id}_s${c}`, `la_${id}_e${c}`])
    }
    const okCond = q.atom.negative ? `!la_${id}_ok` : `la_${id}_ok`
    this.emit(indent + 1, `if (${okCond}) {`)
    this.emitSeq(alt, idx + 1, indent + 2, onSuccess)
    this.emit(indent + 1, '}')
    this.emit(indent, '}')
  }

  private emitRepeatingGroup(
    alt: RegexAotAlt,
    idx: number,
    indent: number,
    onSuccess: () => void,
  ): void {
    const q = alt[idx]
    if (q.atom.kind !== 'group') {
      return
    }
    const id = this.nextId()
    this.emit(indent, `var rg_${id}_pos: usize = pos;`)
    this.emit(indent, `var rg_${id}_cnt: usize = 0;`)
    this.emit(indent, 'while (true) {')
    this.emit(indent + 1, `var rg_${id}_adv: bool = false;`)
    for (const sub of q.atom.alts) {
      this.emit(indent + 1, `if (!rg_${id}_adv) {`)
      this.emit(indent + 2, `pos = rg_${id}_pos;`)
      this.emitSeq(sub, 0, indent + 2, () => {
        this.emit(indent + 2, `rg_${id}_pos = pos;`)
        this.emit(indent + 2, `rg_${id}_cnt += 1;`)
        this.emit(indent + 2, `rg_${id}_adv = true;`)
      })
      this.emit(indent + 1, '}')
    }
    this.emit(indent + 1, `if (!rg_${id}_adv) break;`)
    this.emit(indent, '}')
    this.emit(indent, `pos = rg_${id}_pos;`)
    this.emit(indent, `if (rg_${id}_cnt >= ${q.min}) {`)
    this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
    this.emit(indent, '}')
  }

  private emitGroup(alt: RegexAotAlt, idx: number, indent: number, onSuccess: () => void): void {
    const q = alt[idx]
    if (q.atom.kind !== 'group') {
      return
    }
    if (q.max === null) {
      this.emitRepeatingGroup(alt, idx, indent, onSuccess)
      return
    }
    const isOpt = q.min === 0 && q.max === 1

    if (isOpt && !q.greedy) {
      const id = this.nextId()
      this.emit(indent, '{')
      const skipIdx = this.lines.length
      this.emit(indent + 1, `const skip_${id}: usize = pos;`)
      this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
      if (this.lastLineReturnsAt(indent + 1)) {
        this.lines.splice(skipIdx, 1)
        this.emit(indent, '}')
        return
      }
      this.emit(indent + 1, `pos = skip_${id};`)
      this.emit(indent, '}')
      this.emitGroupAlts(q.atom, alt, idx, indent, onSuccess)
      return
    }

    this.emitGroupAlts(q.atom, alt, idx, indent, onSuccess)

    if (isOpt) {
      if (this.curOkVar !== null) {
        this.emit(indent, `if (!${this.curOkVar}) {`)
        this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
        this.emit(indent, '}')
      } else {
        this.emitSeq(alt, idx + 1, indent, onSuccess)
      }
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
    const isTail = idx === alt.length - 1 && this.nonTailDepth === 0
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
      if (isTail || isPossessiveDisjoint(alt, idx, this.flags)) {
        this.emit(indent, `if (c_${id} >= ${q.min}) {`)
        this.emit(indent + 1, `pos = p_${id};`)
        this.emitSeq(alt, idx + 1, indent + 1, onSuccess)
        this.emit(indent, '}')
        return
      }
      this.emit(indent, `if (c_${id} >= ${q.min}) {`)
      const spIdx = this.lines.length
      this.emit(indent + 1, `const sp_${id}: usize = pos;`)
      this.emit(indent + 1, 'while (true) {')
      this.emit(indent + 2, `pos = p_${id};`)
      this.emitSeq(alt, idx + 1, indent + 2, onSuccess)
      if (this.lastLineReturnsAt(indent + 2)) {
        this.lines.splice(spIdx, 1)
        this.emit(indent + 1, '}')
        this.emit(indent, '}')
        return
      }
      if (this.curOkVar !== null) {
        this.emit(indent + 2, `if (${this.curOkVar}) break;`)
      }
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
    const spIdx = this.lines.length
    this.emit(indent + 1, `const sp_${id}: usize = pos;`)
    this.emit(indent + 1, `while (true) {`)
    this.emit(indent + 2, `pos = p_${id};`)
    this.emitSeq(alt, idx + 1, indent + 2, onSuccess)
    if (this.lastLineReturnsAt(indent + 2)) {
      this.lines.splice(spIdx, 1)
      this.emit(indent + 1, `}`)
      this.emit(indent, `}`)
      return
    }
    if (this.curOkVar !== null) {
      this.emit(indent + 2, `if (${this.curOkVar}) break;`)
    }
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

export function emitRegexAotZig(compiled: RegexAotCompiled, id: number): string {
  const out: string[] = []
  const atName = `jex_re_aot_${id}_at`
  const execName = `jex_re_aot_${id}_exec`
  const fullScan = needsFullAsciiScan(
    compiled.mayCrossNonAscii,
    compiled.parsedFlags.multiline,
    compiled.parsedFlags.ignoreCase,
    compiled.alts,
  )
  const lazyUtf8 = compiled.mayCrossNonAscii && !fullScan
  const atRet = lazyUtf8 ? 'RegexAotResult' : 'bool'
  const bodyLines: string[] =
    compiled.capCount > 0 ? [`    @memset(caps[2..${(compiled.capCount + 1) * 2}], -1);`] : []
  const emitter = new ZigEmitter(compiled.parsedFlags, lazyUtf8, true)
  emitter.emitTopAlts(compiled.alts, 1)
  bodyLines.push(...emitter.getLines())
  const testEmitter = new ZigEmitter(compiled.parsedFlags, lazyUtf8, false)
  testEmitter.emitTopAlts(compiled.alts, 1)
  const testBody = testEmitter.getLines()
  const kw = 'fn'
  const emitAt = (sig: string, lines: string[], chkCaps: boolean) => {
    emitRegexAotAt(out, lazyUtf8, sig, lines, chkCaps)
  }
  const mkPair = (base: string, at: string, extra: string, arg: string) => {
    emitRegexAotPair(compiled, fullScan, lazyUtf8, out, base, at, extra, arg)
  }
  emitAt(
    `${kw} ${atName}(input: []const u8, start: usize, caps: []isize) ${atRet} {`,
    bodyLines,
    true,
  )
  mkPair(execName, atName, ', caps: []isize', ', caps')
  const tAt = `jex_re_aot_${id}_test_at`
  emitAt(`${kw} ${tAt}(input: []const u8, start: usize) ${atRet} {`, testBody, false)
  mkPair(`jex_re_aot_${id}_test`, tAt, '', '')
  out.push(
    `pub const jex_re_aot_${id}_ncaps: usize = ${compiled.capCount + 1};`,
    `pub fn jex_re_aot_${id}(input: []const u8, from: usize, anchored_only: bool, caps: []isize) bool {`,
    `    return ${execName}(input, from, anchored_only, caps) == .matched;`,
    `}`,
    ``,
  )
  return out.join(String.fromCharCode(10))
}
