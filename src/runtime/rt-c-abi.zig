// C-ABI bridge exported by precompiled jex_rt.{obj,o} for --fn-shards units.
// Concatenated after the generated runtime prefix in rt_entry.zig.
// @jex-zls:begin
const _zls = @import("rt-zls-hub.zig");
const CallStack = _zls.CallStack;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
// @jex-zls:end

pub const globals: [0]?V = .{};
pub const fn_meta: [0]CallStack.Meta = .{};
extern fn jex_user_entry() callconv(.c) u64;
pub fn entry() V {
    return .{ .bits = jex_user_entry() };
}
const _JexRtReResult = enum(u8) { matched, not_matched, fallback_utf8 };
pub fn jex_re_aot_dispatch(_: usize, _: []const u8, _: usize, _: bool, _: []isize) _JexRtReResult {
    return .fallback_utf8;
}
pub const jex_rt_meta_size: usize = @sizeOf(CallStack.Meta);

extern fn jex_rt_pending_ptr() callconv(.c) *?V;
extern fn jex_rt_exiting_ptr() callconv(.c) *bool;

pub const CFrame = extern struct {
    this_bits: u64 = V.BITS_UNDEF,
    args_ptr: ?[*]const u64 = null,
    args_len: usize = 0,
    env_ptr: ?[*]const u64 = null,
    env_len: usize = 0,
    new_target_bits: u64 = V.BITS_UNDEF,
};

pub inline fn valOf(bits: u64) V {
    return .{ .bits = bits };
}

pub inline fn u64SliceAsV(ptr: ?[*]const u64, len: usize) []const V {
    if (len == 0 or ptr == null) {
        return &.{};
    }
    const vp: [*]const V = @ptrCast(ptr.?);
    return vp[0..len];
}

pub inline fn toFrame(cf: *const CFrame) Frame {
    return .{
        .receiver = valOf(cf.this_bits),
        .args = u64SliceAsV(cf.args_ptr, cf.args_len),
        .env = u64SliceAsV(cf.env_ptr, cf.env_len),
        .self_env = null,
    };
}

export fn jex_rt_read(bits: u64) callconv(.c) u64 {
    return valOf(bits).read().bits;
}

export fn jex_rt_drop(bits: u64) callconv(.c) void {
    valOf(bits).drop();
}

export fn jex_rt_replace(slot_ptr: *u64, next_bits: u64) callconv(.c) void {
    const slot: *V = @ptrCast(slot_ptr);
    slot.replace(valOf(next_bits));
}

export fn jex_rt_truth(bits: u64) callconv(.c) bool {
    return V.truth(valOf(bits));
}

export fn jex_rt_truthy(bits: u64) callconv(.c) bool {
    return V.truthy(valOf(bits));
}

export fn jex_rt_number(bits: u64) callconv(.c) f64 {
    return V.number(valOf(bits));
}

export fn jex_rt_numeric(bits: u64) callconv(.c) f64 {
    return V.numeric(valOf(bits));
}

export fn jex_rt_equal(a: u64, b: u64) callconv(.c) bool {
    return V.equal(valOf(a), valOf(b));
}

export fn jex_rt_same(a: u64, b: u64) callconv(.c) bool {
    return V.same(valOf(a), valOf(b));
}

export fn jex_rt_same_value_zero(a: u64, b: u64) callconv(.c) bool {
    return V.sameValueZero(valOf(a), valOf(b));
}

export fn jex_rt_same_value(a: u64, b: u64) callconv(.c) bool {
    return V.sameValue(valOf(a), valOf(b));
}

export fn jex_rt_num(x: f64) callconv(.c) u64 {
    return num(x).bits;
}

export fn jex_rt_boolean(b: bool) callconv(.c) u64 {
    return boolean(b).bits;
}

export fn jex_rt_str(ptr: [*]const u8, len: usize) callconv(.c) u64 {
    if (len == 0) {
        return V.empty_str.bits;
    }
    return str(ptr[0..len]).bits;
}

export fn jex_rt_step_cell(cell_bits: u64, inc: bool, prefix: bool) callconv(.c) u64 {
    return V.stepCell(valOf(cell_bits), inc, prefix).bits;
}

export fn jex_rt_step(slot_ptr: *u64, inc: bool, prefix: bool) callconv(.c) u64 {
    const slot: *V = @ptrCast(slot_ptr);
    return V.step(slot, inc, prefix).bits;
}

export fn jex_rt_plus(a: u64, b: u64) callconv(.c) u64 {
    return plus(valOf(a), valOf(b)).bits;
}

export fn jex_rt_ops_sub(a: u64, b: u64) callconv(.c) u64 {
    return num(V.number(valOf(a)) - V.number(valOf(b))).bits;
}

export fn jex_rt_ops_mul(a: u64, b: u64) callconv(.c) u64 {
    return num(V.number(valOf(a)) * V.number(valOf(b))).bits;
}

export fn jex_rt_ops_div(a: u64, b: u64) callconv(.c) u64 {
    return num(V.number(valOf(a)) / V.number(valOf(b))).bits;
}

export fn jex_rt_ops_mod(a: u64, b: u64) callconv(.c) u64 {
    return num(@rem(V.number(valOf(a)), V.number(valOf(b)))).bits;
}

export fn jex_rt_global_get(idx: usize) callconv(.c) u64 {
    return globalSlot(idx).*.bits;
}

export fn jex_rt_global_read(idx: usize) callconv(.c) u64 {
    return globalSlot(idx).read().bits;
}

export fn jex_rt_global_replace(idx: usize, next_bits: u64) callconv(.c) void {
    globalSlot(idx).replace(valOf(next_bits));
}

export fn jex_rt_release_extra(cf: *const CFrame, arity: usize) callconv(.c) void {
    toFrame(cf).releaseExtra(arity);
}

export fn jex_rt_call_stack_push(id: usize) callconv(.c) void {
    CallStack.push(id);
}

export fn jex_rt_call_stack_pop() callconv(.c) void {
    CallStack.pop();
}

export fn jex_rt_pending_is_set() callconv(.c) bool {
    return jex_rt_pending_ptr().* != null;
}

export fn jex_rt_exiting() callconv(.c) bool {
    return jex_rt_exiting_ptr().*;
}

export fn jex_rt_flow_caught() callconv(.c) u64 {
    return Flow.caught().bits;
}

export fn jex_rt_flow_checked(bits: u64) callconv(.c) u64 {
    if (Flow.checked(valOf(bits))) |v| {
        return v.bits;
    }
    return V.BITS_UNDEF;
}

export fn jex_rt_fail(msg_ptr: [*]const u8, msg_len: usize) callconv(.c) noreturn {
    fail(msg_ptr[0..msg_len]);
}
