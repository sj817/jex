import { createHash } from 'node:crypto'

export const DEFAULT_FN_SHARD_MIN_BYTES = 524288
export const DEFAULT_FN_SHARD_TARGET_BYTES = 393216
export const DEFAULT_FN_SHARD_MAX_COUNT = 16

export const FN_SEC_BEGIN = '// @jex-fn-sec:begin'
export const FN_SEC_END = '// @jex-fn-sec:end'

export type FnShardUnit = {
  name: string
  source: string
  fnIds: string[]
}

export type SplitFnSectionResult = {
  mainZig: string
  abiHeader: string
  abiHash: string
  shards: FnShardUnit[]
  pinnedCount: number
  shardedCount: number
}

const NL = String.fromCharCode(10)
const BS = String.fromCharCode(92)

function skipQuoted(src: string, start: number): number {
  const quote = src[start]
  let i = start + 1
  while (i < src.length) {
    if (src[i] === BS) {
      i += 2
      continue
    }
    if (src[i] === quote) {
      return i + 1
    }
    i++
  }
  return i
}

function skipComment(src: string, start: number): number {
  const nl = src.indexOf(NL, start)
  return nl >= 0 ? nl + 1 : src.length
}

function splitTopLevelDecls(src: string): string[] {
  const decls: string[] = []
  let start = 0
  let depth = 0
  let i = 0
  while (i < src.length) {
    const ch = src[i]
    if (ch === '/' && src[i + 1] === '/') {
      i = skipComment(src, i)
      continue
    }
    if (ch === '"' || ch === "'") {
      i = skipQuoted(src, i)
      continue
    }
    if (ch === '{') {
      depth++
      i++
      continue
    }
    if (ch === '}') {
      depth = Math.max(0, depth - 1)
      i++
      if (depth === 0) {
        let j = i
        while (j < src.length && (src[j] === ' ' || src[j] === '\t')) {
          j++
        }
        if (src[j] === ';') {
          i = j + 1
        }
        const chunk = src.slice(start, i).trim()
        if (chunk.length > 0) {
          decls.push(chunk)
        }
        start = i
      }
      continue
    }
    if (ch === ';' && depth === 0) {
      const chunk = src.slice(start, i + 1).trim()
      if (chunk.length > 0) {
        decls.push(chunk)
      }
      start = i + 1
    }
    i++
  }
  const tail = src.slice(start).trim()
  if (tail.length > 0) {
    decls.push(tail)
  }
  return decls
}

function locateFnSection(
  rawZig: string,
): { start: number; end: number; hasMarkers: boolean } | null {
  const bi = rawZig.indexOf(FN_SEC_BEGIN)
  if (bi >= 0) {
    const ei = rawZig.indexOf(FN_SEC_END, bi + FN_SEC_BEGIN.length)
    if (ei >= 0) {
      return { start: bi, end: ei + FN_SEC_END.length, hasMarkers: true }
    }
  }
  const rx = new RegExp(
    `${NL}fn${BS}s+(?:jex_fn_|jex_native_|jex_bool_|jex_direct_|jex_raw_|jex_init_chunk_|entry${BS}s*${BS}()`,
  )
  const m = rx.exec(rawZig)
  if (!m) {
    return null
  }
  return { start: m.index + 1, end: rawZig.length, hasMarkers: false }
}

function parseFnName(decl: string): string | null {
  const rx = new RegExp(`^(?:pub${BS}s+)?fn${BS}s+([A-Za-z0-9_]+)${BS}s*${BS}(`)
  const m = rx.exec(decl)
  return m ? m[1] : null
}

function isPinnedName(name: string): boolean {
  return (
    name === 'entry' ||
    name.startsWith('jex_native_') ||
    name.startsWith('jex_bool_') ||
    name.startsWith('jex_direct_') ||
    name.startsWith('jex_raw_') ||
    name.startsWith('jex_init_chunk_')
  )
}

const UNBRIDGED_RT_RE = new RegExp(
  `${BS}b(?:V|Frame|Flow|CallStack|Builtins|RtHelpers|Callable|GeneratorOps|AsyncFrame|PropIC|MethodIC|DefineIC|globals|prop_ics|method_ics|lit_shapes|define_ics|globalSlot|fail|jex_init_|jex_step_|jex_direct_|jex_native_|jex_bool_|jex_raw_|jex_fn_)`,
)

function isShardableFn(decl: string, name: string | null): boolean {
  if (!name?.startsWith('jex_fn_') || isPinnedName(name)) {
    return false
  }
  const sigRx = new RegExp(
    `^fn${BS}s+${name}${BS}s*${BS}(${BS}s*frame${BS}s*:${BS}s*abi${BS}.Frame${BS}s*${BS})${BS}s*abi${BS}.V${BS}s*${BS}{`,
  )
  if (!sigRx.test(decl)) {
    return false
  }
  if (decl.includes('@import(') || decl.includes('comptime ')) {
    return false
  }
  const body = decl.slice(decl.indexOf('{') + 1)
  return !UNBRIDGED_RT_RE.test(body)
}

function buildAbiHeader(): string {
  return [
    'pub const V = u64;',
    'pub const Frame = extern struct {',
    '    receiver: V = 0,',
    '    args_ptr: ?[*]const V = null,',
    '    args_len: usize = 0,',
    '    env: ?*anyopaque = null,',
    '    self_env: ?*anyopaque = null,',
    '};',
    'pub const QNAN_MASK: u64 = 0x7ff8_0000_0000_0000;',
    'pub inline fn isNumber(v: V) bool {',
    '    return (v & QNAN_MASK) != QNAN_MASK;',
    '}',
    'pub inline fn asF64(v: V) f64 {',
    '    return @bitCast(v);',
    '}',
    'pub inline fn fromF64(x: f64) V {',
    '    return @bitCast(x);',
    '}',
    'extern fn jex_rt_global_ptr(idx: usize) *?V;',
    'extern fn jex_rt_prop_ic_ptr(idx: usize) *anyopaque;',
    'extern fn jex_rt_method_ic_ptr(idx: usize) *anyopaque;',
    'extern fn jex_rt_lit_shape_ptr(idx: usize) *u32;',
    'extern fn jex_rt_define_ic_ptr(idx: usize) *anyopaque;',
    '',
  ].join(NL)
}

function buildMainBridge(shardFnIds: readonly string[], hasDefineIc: boolean): string {
  const lines: string[] = [
    'pub export fn jex_rt_global_ptr(idx: usize) *?V { return &globals[idx]; }',
    'pub export fn jex_rt_prop_ic_ptr(idx: usize) *anyopaque { return @ptrCast(&prop_ics[idx]); }',
    'pub export fn jex_rt_method_ic_ptr(idx: usize) *anyopaque { return @ptrCast(&method_ics[idx]); }',
    'pub export fn jex_rt_lit_shape_ptr(idx: usize) *u32 { return &lit_shapes[idx]; }',
  ]
  if (hasDefineIc) {
    lines.push(
      'pub export fn jex_rt_define_ic_ptr(idx: usize) *anyopaque { return @ptrCast(&define_ics[idx]); }',
    )
  } else {
    lines.push('pub export fn jex_rt_define_ic_ptr(_: usize) *anyopaque { unreachable; }')
  }
  for (const id of shardFnIds) {
    lines.push(`extern fn jex_shard_${id}(frame: *const abi.Frame) u64;`)
  }
  return lines.join(NL)
}

export function splitFnSectionIntoShards(
  rawZig: string,
  options?: { minBytes?: number; targetBytes?: number; maxShards?: number },
): SplitFnSectionResult | null {
  const minBytes = options?.minBytes ?? DEFAULT_FN_SHARD_MIN_BYTES
  const targetBytes = options?.targetBytes ?? DEFAULT_FN_SHARD_TARGET_BYTES
  const maxShards = options?.maxShards ?? DEFAULT_FN_SHARD_MAX_COUNT
  const span = locateFnSection(rawZig)
  if (!span) {
    return null
  }
  const innerStart = span.hasMarkers ? span.start + FN_SEC_BEGIN.length : span.start
  const innerEnd = span.hasMarkers ? span.end - FN_SEC_END.length : span.end
  const body = rawZig.slice(innerStart, innerEnd).trim()
  if (body.length < minBytes) {
    return null
  }

  const decls = splitTopLevelDecls(body)
  const pinned: string[] = []
  const candidates: { name: string; decl: string }[] = []

  for (const decl of decls) {
    const name = parseFnName(decl)
    if (isShardableFn(decl, name) && name) {
      candidates.push({ name, decl })
    } else {
      pinned.push(decl)
    }
  }
  if (candidates.length < 2) {
    return null
  }

  const effectiveTarget = Math.max(targetBytes, Math.ceil(body.length / maxShards))
  const shards: FnShardUnit[] = []
  const abiHeader = buildAbiHeader()
  const abiHash = createHash('sha256').update(abiHeader).digest('hex')
  let curDecls: string[] = []
  let curIds: string[] = []
  let curBytes = abiHeader.length

  const flush = () => {
    if (curDecls.length === 0) {
      return
    }
    const header = `const abi = @import("fn_rt_abi.zig");${NL}`
    const source = `${header}${curDecls.join(NL)}${NL}`
    shards.push({ name: `fn_shard_${shards.length}`, source, fnIds: curIds })
    curDecls = []
    curIds = []
    curBytes = abiHeader.length
  }

  for (const item of candidates) {
    if (
      curDecls.length > 0 &&
      curBytes + item.decl.length + 1 > effectiveTarget &&
      shards.length + 1 < maxShards
    ) {
      flush()
    }
    curDecls.push(item.decl)
    curIds.push(item.name)
    curBytes += item.decl.length + 1
  }
  flush()
  if (shards.length < 2) {
    return null
  }

  const allShardIds = candidates.map((c) => c.name)
  const hasDefineIc = rawZig.includes('var define_ics:')
  const bridge = buildMainBridge(allShardIds, hasDefineIc)
  const mainBody = `${pinned.join(NL)}${NL}${bridge}${NL}`
  const mainZig = `${rawZig.slice(0, span.start)}${mainBody}${rawZig.slice(span.end)}`
  return {
    mainZig,
    abiHeader,
    abiHash,
    shards,
    pinnedCount: pinned.length,
    shardedCount: candidates.length,
  }
}
