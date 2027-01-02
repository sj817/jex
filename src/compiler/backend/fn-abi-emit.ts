import { createHash } from 'node:crypto'

export const FN_ABI_VERSION = 'jex-fn-abi-v2'

const NL = String.fromCharCode(10)
const BS = String.fromCharCode(92)

export function buildFnAbiHeader(): string {
  return [
    `// ${FN_ABI_VERSION}`,
    'pub const V = u64;',
    'pub const BITS_UNDEF: u64 = 0x7ffa_0000_0000_0000;',
    'pub const Frame = extern struct {',
    '    this_bits: u64 = BITS_UNDEF,',
    '    args_ptr: ?[*]const u64 = null,',
    '    args_len: usize = 0,',
    '    env_ptr: ?[*]const u64 = null,',
    '    env_len: usize = 0,',
    '    new_target_bits: u64 = BITS_UNDEF,',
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
    'pub extern fn jex_rt_read(bits: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_drop(bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_replace(slot_ptr: *u64, next_bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_truth(bits: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_truthy(bits: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_number(bits: u64) callconv(.c) f64;',
    'pub extern fn jex_rt_numeric(bits: u64) callconv(.c) f64;',
    'pub extern fn jex_rt_equal(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_same(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_num(x: f64) callconv(.c) u64;',
    'pub extern fn jex_rt_boolean(b: bool) callconv(.c) u64;',
    'pub extern fn jex_rt_str(ptr: [*]const u8, len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_loose_eq(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_plus(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_global_get(idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_global_read(idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_global_replace(idx: usize, next_bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_col_make(is_array: bool, ptr: ?[*]const u64, len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get(obj: u64, key: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set(obj: u64, key: u64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_call(callee: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_invoke(callee: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_arg(args_ptr: ?[*]const u64, args_len: usize, idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_release(args_ptr: ?[*]const u64, args_len: usize) callconv(.c) void;',
    'pub extern fn jex_rt_release_extra(cf: *const Frame, arity: usize) callconv(.c) void;',
    'pub extern fn jex_rt_call_stack_push(id: usize) callconv(.c) void;',
    'pub extern fn jex_rt_call_stack_pop() callconv(.c) void;',
    'pub extern fn jex_rt_pending_is_set() callconv(.c) bool;',
    'pub extern fn jex_rt_exiting() callconv(.c) bool;',
    'pub extern fn jex_rt_fail(msg_ptr: [*]const u8, msg_len: usize) callconv(.c) noreturn;',
    '',
  ].join(NL)
}

export function computeFnAbiHash(abiHeader: string): string {
  return createHash('sha256').update(abiHeader).digest('hex')
}

export function rewriteShardFnDecl(decl: string, name: string): string {
  const sigRx = new RegExp(
    `^fn${BS}s+${name}${BS}s*${BS}(${BS}s*frame${BS}s*:${BS}s*abi${BS}.Frame${BS}s*${BS})${BS}s*abi${BS}.V${BS}s*${BS}{`,
  )
  return decl.replace(
    sigRx,
    `export fn jex_shard_${name}(frame: *const abi.Frame) callconv(.c) u64 {`,
  )
}

export function buildShardMainBridge(opts: {
  shardFnIds: readonly string[]
  hasDefineIc: boolean
  hasFnMeta: boolean
  hasLazyGlobal: boolean
  numShards?: readonly NumShardSig[]
}): string {
  const { shardFnIds, hasDefineIc, hasFnMeta, hasLazyGlobal, numShards } = opts
  const lines: string[] = [
    'const JexCFrame = extern struct {',
    '    this_bits: u64 = V.BITS_UNDEF,',
    '    args_ptr: ?[*]const u64 = null,',
    '    args_len: usize = 0,',
    '    env_ptr: ?[*]const u64 = null,',
    '    env_len: usize = 0,',
    '    new_target_bits: u64 = V.BITS_UNDEF,',
    '};',
    'pub export fn jex_user_entry() callconv(.c) u64 {',
    '    return entry().bits;',
    '}',
    'pub export var jex_globals_ptr: ?*anyopaque = if (globals.len > 0) @ptrCast(&globals[0]) else null;',
    'pub export var jex_globals_len: usize = globals.len;',
    hasLazyGlobal
      ? 'pub export fn jex_init_lazy_global(idx: usize) callconv(.c) u64 { if (initLazyGlobal(idx)) |v| return v.bits; return V.BITS_UNDEF; }'
      : 'pub export fn jex_init_lazy_global(_: usize) callconv(.c) u64 { return V.BITS_UNDEF; }',
    hasFnMeta
      ? 'pub export var jex_fn_meta_ptr: ?*const anyopaque = if (fn_meta.len > 0) @ptrCast(&fn_meta[0]) else null;'
      : 'pub export var jex_fn_meta_ptr: ?*const anyopaque = null;',
    hasFnMeta
      ? 'pub export var jex_fn_meta_len: usize = fn_meta.len;'
      : 'pub export var jex_fn_meta_len: usize = 0;',
    'pub export fn jex_rt_global_ptr(idx: usize) *?V {',
    '    if (globals.len == 0) unreachable; return &globals[idx];',
    '}',
    'pub export fn jex_rt_prop_ic_ptr(idx: usize) *anyopaque {',
    '    if (prop_ics.len == 0) unreachable; return @ptrCast(&prop_ics[idx]);',
    '}',
    'pub export fn jex_rt_method_ic_ptr(idx: usize) *anyopaque {',
    '    if (method_ics.len == 0) unreachable; return @ptrCast(&method_ics[idx]);',
    '}',
    'pub export fn jex_rt_lit_shape_ptr(idx: usize) *u32 {',
    '    if (lit_shapes.len == 0) unreachable; return &lit_shapes[idx];',
    '}',
  ]

  if (hasDefineIc) {
    lines.push(
      'pub export fn jex_rt_define_ic_ptr(idx: usize) *anyopaque {',
      '    return @ptrCast(&define_ics[idx]);',
      '}',
    )
  } else {
    lines.push('pub export fn jex_rt_define_ic_ptr(_: usize) *anyopaque {', '    unreachable;', '}')
  }

  for (const id of shardFnIds) {
    lines.push(
      `extern fn jex_shard_${id}(frame: *const JexCFrame) callconv(.c) u64;`,
      `fn ${id}(frame: Frame) V {`,
      '    const cf: JexCFrame = .{',
      '        .this_bits = frame.receiver.bits,',
      '        .args_ptr = if (frame.args.len > 0) @ptrCast(frame.args.ptr) else null,',
      '        .args_len = frame.args.len,',
      '        .env_ptr = if (frame.env.len > 0) @ptrCast(frame.env.ptr) else null,',
      '        .env_len = frame.env.len,',
      '    };',
      `    return .{ .bits = jex_shard_${id}(&cf) };`,
      '}',
    )
  }

  if (numShards && numShards.length > 0) {
    lines.push(emitNumShardBridge(numShards))
  }
  return lines.join(NL)
}

export type NumShardSig = {
  name: string
  params: string
  paramNames: string[]
  retType: string
  alignAttr: string
}

export function rewriteNumShardDecl(decl: string, sig: NumShardSig): string {
  const idx = decl.indexOf('{')
  if (idx < 0) {
    return decl
  }
  const header = `export fn jex_shard_${sig.name}(${sig.params}) callconv(.c) ${sig.retType} `
  return header + decl.slice(idx)
}

export function emitNumShardBridge(sigs: readonly NumShardSig[]): string {
  const out: string[] = []
  for (const sig of sigs) {
    const callArgs = sig.paramNames.join(', ')
    const align = sig.alignAttr ? `${sig.alignAttr} ` : ''
    out.push(
      `extern fn jex_shard_${sig.name}(${sig.params}) callconv(.c) ${sig.retType};`,
      `fn ${sig.name}(${sig.params}) ${align}${sig.retType} {`,
      `    return jex_shard_${sig.name}(${callArgs});`,
      '}',
    )
  }
  return out.join(NL)
}
