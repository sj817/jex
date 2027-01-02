import { createHash } from 'node:crypto'

export const FN_ABI_VERSION = 'jex-fn-abi-v3'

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
    'pub inline fn isNumber(v: V) bool { return (v & QNAN_MASK) != QNAN_MASK; }',
    'pub inline fn asF64(v: V) f64 { return @bitCast(v); }',
    'pub inline fn fromF64(x: f64) V { return @bitCast(x); }',
    'pub extern fn jex_rt_read(bits: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_drop(bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_replace(slot_ptr: *u64, next_bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_truth(bits: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_truthy(bits: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_number(bits: u64) callconv(.c) f64;',
    'pub extern fn jex_rt_numeric(bits: u64) callconv(.c) f64;',
    'pub extern fn jex_rt_equal(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_same(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_same_value_zero(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_same_value(a: u64, b: u64) callconv(.c) bool;',

    'pub extern fn jex_rt_num(x: f64) callconv(.c) u64;',
    'pub extern fn jex_rt_boolean(b: bool) callconv(.c) u64;',
    'pub extern fn jex_rt_str(ptr: [*]const u8, len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_step_cell(cell_bits: u64, inc: bool, prefix: bool) callconv(.c) u64;',
    'pub extern fn jex_rt_step(slot_ptr: *u64, inc: bool, prefix: bool) callconv(.c) u64;',
    'pub extern fn jex_rt_plus(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_ops_sub(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_ops_mul(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_ops_div(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_ops_mod(a: u64, b: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_loose_eq(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_loose_eq_borrowed(a: u64, b: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_has_prop(obj: u64, key: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_delete_prop(obj: u64, key: u64) callconv(.c) u64;',

    'pub extern fn jex_rt_global_get(idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_global_read(idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_global_replace(idx: usize, next_bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_global_ptr(idx: usize) callconv(.c) *u64;',
    'pub extern fn jex_rt_prop_ic_ptr(idx: usize) callconv(.c) *anyopaque;',
    'pub extern fn jex_rt_method_ic_ptr(idx: usize) callconv(.c) *anyopaque;',
    'pub extern fn jex_rt_lit_shape_ptr(idx: usize) callconv(.c) *u32;',
    'pub extern fn jex_rt_define_ic_ptr(idx: usize) callconv(.c) *anyopaque;',
    'pub extern fn jex_rt_pending_ptr() callconv(.c) *u64;',
    'pub extern fn jex_rt_exiting_ptr() callconv(.c) *bool;',

    'pub extern fn jex_rt_col_make(is_array: bool, ptr: ?[*]const u64, len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get(obj: u64, key: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_borrowed(obj: u64, key: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set(obj: u64, key: u64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set_borrowed(obj: u64, key: u64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_define(obj: u64, key: u64, val: u64) callconv(.c) void;',
    'pub extern fn jex_rt_col_get_str_ic(o: u64, kp: [*]const u8, kl: usize, ic: *anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_str_borrowed_ic(o: u64, kp: [*]const u8, kl: usize, ic: *anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set_str_ic(o: u64, kp: [*]const u8, kl: usize, v: u64, ic: *anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set_str_borrowed_ic(o: u64, kp: [*]const u8, kl: usize, v: u64, ic: *anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_str_num_ic(o: u64, kp: [*]const u8, kl: usize, ic: *anyopaque) callconv(.c) f64;',
    'pub extern fn jex_rt_col_set_str_num_ic(o: u64, kp: [*]const u8, kl: usize, v: f64, ic: *anyopaque) callconv(.c) void;',
    'pub extern fn jex_rt_col_get_num(obj: u64, idx: f64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_num_borrowed(obj: u64, idx: f64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set_num(obj: u64, idx: f64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_set_num_borrowed(obj: u64, idx: f64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_length(obj: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_get_length_borrowed(obj: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_col_prop_truth_ic(o: u64, kp: [*]const u8, kl: usize, ic: *anyopaque) callconv(.c) bool;',
    'pub extern fn jex_rt_col_prop_eq_str_lit_fast(o: u64, kp: [*]const u8, kl: usize, lp: [*]const u8, ll: usize, ic: *anyopaque) callconv(.c) bool;',
    'pub extern fn jex_rt_col_step_field(o: u64, kp: [*]const u8, kl: usize, inc: bool, pre: bool, ic: *anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_col_append_prop_in_place(o: u64, kp: [*]const u8, kl: usize, rhs: u64, ic: *anyopaque) callconv(.c) void;',
    'pub extern fn jex_rt_define_ic_set(o: u64, kp: [*]const u8, kl: usize, v: u64, ic: *anyopaque) callconv(.c) void;',
    'pub extern fn jex_rt_method_ic_call(o: u64, kp: [*]const u8, kl: usize, ap: ?[*]const u64, al: usize, ic: *anyopaque) callconv(.c) u64;',

    'pub extern fn jex_rt_call(callee: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_invoke(callee: u64, this_bits: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_callable_make(fp: *const anyopaque, ep: ?[*]const u64, el: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_self_closure(cf: *const Frame, fp: *const anyopaque) callconv(.c) u64;',
    'pub extern fn jex_rt_bind_closure(fp: *const anyopaque, ep: ?[*]const u64, el: usize) callconv(.c) u64;',

    'pub extern fn jex_rt_builtin_arg(args_ptr: ?[*]const u64, args_len: usize, idx: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_release(args_ptr: ?[*]const u64, args_len: usize) callconv(.c) void;',
    'pub extern fn jex_rt_builtin_call(id: u32, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_method(id: u32, obj: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_math(id: u32, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_is_array(val: u64) callconv(.c) bool;',
    'pub extern fn jex_rt_builtin_push_fast(arr: u64, val: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_builtin_char_code_at_fast(s: u64, idx: f64) callconv(.c) u64;',
    'pub extern fn jex_rt_pack_rest(args_ptr: ?[*]const u64, args_len: usize, start: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_class_instance(ctor: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',
    'pub extern fn jex_rt_class_invoke(ctor: u64, this_bits: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64;',

    'pub extern fn jex_rt_release_extra(cf: *const Frame, arity: usize) callconv(.c) void;',
    'pub extern fn jex_rt_call_stack_push(id: usize) callconv(.c) void;',
    'pub extern fn jex_rt_call_stack_pop() callconv(.c) void;',
    'pub extern fn jex_rt_pending_is_set() callconv(.c) bool;',
    'pub extern fn jex_rt_exiting() callconv(.c) bool;',

    'pub extern fn jex_rt_flow_caught() callconv(.c) u64;',
    'pub extern fn jex_rt_flow_checked(bits: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_flow_ignore(bits: u64) callconv(.c) void;',
    'pub extern fn jex_rt_flow_type_name(bits: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_flow_type_name_borrowed(bits: u64) callconv(.c) u64;',
    'pub extern fn jex_rt_flow_is_kind(bits: u64, kp: [*]const u8, kl: usize) callconv(.c) bool;',
    'pub extern fn jex_rt_fail(msg_ptr: [*]const u8, msg_len: usize) callconv(.c) noreturn;',
    '',
  ].join(NL)
}

export function computeFnAbiHash(abiHeader: string): string {
  return createHash('sha256').update(abiHeader).digest('hex')
}

export type DirectShardSig = {
  name: string
  paramNames: string[]
  paramTypes: string[]
  retType: string
}

export type NumShardSig = {
  name: string
  params: string
  paramNames: string[]
  retType: string
  alignAttr: string
}

export function rewriteShardFnDecl(decl: string, name: string): string {
  const sigRx = new RegExp(
    `^fn${BS}s+${name}${BS}s*${BS}(${BS}s*frame${BS}s*:${BS}s*(?:abi${BS}.)?Frame${BS}s*${BS})${BS}s*(?:abi${BS}.)?V${BS}s*${BS}{`,
  )
  return decl.replace(
    sigRx,
    `export fn jex_shard_${name}(frame: *const abi.Frame) callconv(.c) u64 {`,
  )
}

export function rewriteDirectShardDecl(decl: string, sig: DirectShardSig): string {
  const idx = decl.indexOf('{')
  if (idx < 0) {
    return decl
  }
  const cParams = sig.paramNames.map((pn, i) => `${pn}: ${sig.paramTypes[i]}`).join(', ')
  return `export fn jex_shard_${sig.name}(${cParams}) callconv(.c) ${sig.retType} ${decl.slice(idx)}`
}

export function rewriteNumShardDecl(decl: string, sig: NumShardSig): string {
  const idx = decl.indexOf('{')
  if (idx < 0) {
    return decl
  }
  const header = `export fn jex_shard_${sig.name}(${sig.params}) callconv(.c) ${sig.retType} `
  return header + decl.slice(idx)
}

export function emitDirectShardBridge(sigs: readonly DirectShardSig[]): string {
  const out: string[] = []
  for (const sig of sigs) {
    const cParams = sig.paramNames.map((pn, i) => `${pn}: ${sig.paramTypes[i]}`).join(', ')
    const zigParams = sig.paramNames
      .map((pn, i) => `${pn}: ${sig.paramTypes[i] === 'u64' ? 'V' : sig.paramTypes[i]}`)
      .join(', ')
    const callArgs = sig.paramNames
      .map((pn, i) => (sig.paramTypes[i] === 'u64' ? `${pn}.bits` : pn))
      .join(', ')
    const retWrap = sig.retType === 'u64' ? 'V' : sig.retType
    const retExpr =
      sig.retType === 'u64'
        ? `return .{ .bits = jex_shard_${sig.name}(${callArgs}) };`
        : `return jex_shard_${sig.name}(${callArgs});`
    out.push(
      `extern fn jex_shard_${sig.name}(${cParams}) callconv(.c) ${sig.retType};`,
      `fn ${sig.name}(${zigParams}) ${retWrap} {`,
      `    ${retExpr}`,
      '}',
    )
  }
  return out.join(NL)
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

export function emitMainPinnedBridge(opts: {
  pinnedFnIds: readonly string[]
  pinnedDirectSigs: readonly DirectShardSig[]
}): string {
  const out: string[] = []

  for (const id of opts.pinnedFnIds) {
    out.push(
      `pub export fn jex_main_${id}(cf: *const JexCFrame) callconv(.c) u64 {`,
      '    const frame: Frame = .{',
      '        .receiver = .{ .bits = cf.this_bits },',
      '        .args = if (cf.args_len > 0) @as([*]const V, @ptrCast(cf.args_ptr.?))[0..cf.args_len] else &.{},',
      '        .env = if (cf.env_len > 0) @as([*]const V, @ptrCast(cf.env_ptr.?))[0..cf.env_len] else &.{},',
      '        .self_env = null,',
      '    };',
      `    return ${id}(frame).bits;`,
      '}',
    )
  }

  for (const sig of opts.pinnedDirectSigs) {
    const cParams = sig.paramNames.map((pn, i) => `${pn}: ${sig.paramTypes[i]}`).join(', ')
    const callArgs = sig.paramNames
      .map((pn, i) => (sig.paramTypes[i] === 'u64' ? `.{ .bits = ${pn} }` : pn))
      .join(', ')
    const retExpr =
      sig.retType === 'u64'
        ? `return ${sig.name}(${callArgs}).bits;`
        : `return ${sig.name}(${callArgs});`
    out.push(
      `pub export fn jex_main_${sig.name}(${cParams}) callconv(.c) ${sig.retType} {`,
      `    ${retExpr}`,
      '}',
    )
  }
  return out.join(NL)
}

export function buildShardMainBridge(opts: {
  shardFnIds: readonly string[]
  directShards?: readonly DirectShardSig[]
  numShards?: readonly NumShardSig[]
  pinnedFnIds?: readonly string[]
  pinnedDirectSigs?: readonly DirectShardSig[]
  hasDefineIc: boolean
  hasFnMeta: boolean
  hasLazyGlobal: boolean
}): string {
  const {
    shardFnIds,
    directShards,
    numShards,
    pinnedFnIds,
    pinnedDirectSigs,
    hasDefineIc,
    hasFnMeta,
    hasLazyGlobal,
  } = opts
  const lines: string[] = [
    'const JexCFrame = extern struct {',
    '    this_bits: u64 = V.BITS_UNDEF,',
    '    args_ptr: ?[*]const u64 = null,',
    '    args_len: usize = 0,',
    '    env_ptr: ?[*]const u64 = null,',
    '    env_len: usize = 0,',
    '    new_target_bits: u64 = V.BITS_UNDEF,',
    '};',
    'pub export fn jex_user_entry() callconv(.c) u64 { return entry().bits; }',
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
    'pub export fn jex_rt_pending_ptr() callconv(.c) *?V { return &pending; }',
    'pub export fn jex_rt_exiting_ptr() callconv(.c) *bool { return &process_exiting; }',
    'pub export fn jex_rt_global_ptr(idx: usize) callconv(.c) *?V {',
    '    if (globals.len == 0) unreachable;',
    '    return &globals[idx];',
    '}',
    'pub export fn jex_rt_prop_ic_ptr(idx: usize) callconv(.c) *anyopaque {',
    '    if (prop_ics.len == 0) unreachable;',
    '    return @ptrCast(&prop_ics[idx]);',
    '}',
    'pub export fn jex_rt_method_ic_ptr(idx: usize) callconv(.c) *anyopaque {',
    '    if (method_ics.len == 0) unreachable;',
    '    return @ptrCast(&method_ics[idx]);',
    '}',
    'pub export fn jex_rt_lit_shape_ptr(idx: usize) callconv(.c) *u32 {',
    '    if (lit_shapes.len == 0) unreachable;',
    '    return &lit_shapes[idx];',
    '}',
    hasDefineIc
      ? 'pub export fn jex_rt_define_ic_ptr(idx: usize) callconv(.c) *anyopaque { return @ptrCast(&define_ics[idx]); }'
      : 'pub export fn jex_rt_define_ic_ptr(_: usize) callconv(.c) *anyopaque { unreachable; }',
  ]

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

  if (directShards && directShards.length > 0) {
    lines.push(emitDirectShardBridge(directShards))
  }

  if (numShards && numShards.length > 0) {
    lines.push(emitNumShardBridge(numShards))
  }
  if (
    (pinnedFnIds && pinnedFnIds.length > 0) ||
    (pinnedDirectSigs && pinnedDirectSigs.length > 0)
  ) {
    lines.push(
      emitMainPinnedBridge({
        pinnedFnIds: pinnedFnIds ?? [],
        pinnedDirectSigs: pinnedDirectSigs ?? [],
      }),
    )
  }
  return lines.join(NL)
}
