// C-ABI bridge exported by precompiled jex_rt.{obj,o} for --fn-shards units.
// Concatenated after the generated runtime prefix in rt_entry.zig.
// @jex-zls:begin
const _zls = @import("rt-zls-hub.zig");
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DefineIC = _zls.DefineIC;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const MethodIC = _zls.MethodIC;
const PropIC = _zls.PropIC;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end

pub const globals: [0]?V = .{};
pub fn entry() V {
    unreachable;
}

pub const CFrame = extern struct {
    this_bits: u64 = V.BITS_UNDEF,
    args_ptr: ?[*]const u64 = null,
    args_len: usize = 0,
    env_ptr: ?[*]const u64 = null,
    env_len: usize = 0,
    new_target_bits: u64 = V.BITS_UNDEF,
};

inline fn valOf(bits: u64) V {
    return .{ .bits = bits };
}

inline fn u64SliceAsV(ptr: ?[*]const u64, len: usize) []const V {
    if (len == 0 or ptr == null) {
        return &.{};
    }
    const vp: [*]const V = @ptrCast(ptr.?);
    return vp[0..len];
}

inline fn toFrame(cf: *const CFrame) Frame {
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

export fn jex_rt_loose_eq(a: u64, b: u64) callconv(.c) bool {
    if (comptime @hasDecl(LangOps, "looseEqBorrowed")) {
        return LangOps.looseEqBorrowed(valOf(a), valOf(b));
    }
    return V.equal(valOf(a), valOf(b));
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

export fn jex_rt_col_make(is_array: bool, ptr: ?[*]const u64, len: usize) callconv(.c) u64 {
    return Collection.make(is_array, u64SliceAsV(ptr, len)).bits;
}

export fn jex_rt_col_get(obj: u64, key: u64) callconv(.c) u64 {
    if (comptime @hasDecl(CollectionOps, "get")) {
        return CollectionOps.get(valOf(obj), valOf(key)).bits;
    }
    return V.BITS_UNDEF;
}

export fn jex_rt_col_set(obj: u64, key: u64, val: u64) callconv(.c) u64 {
    if (comptime @hasDecl(CollectionOps, "set")) {
        return CollectionOps.set(valOf(obj), valOf(key), valOf(val)).bits;
    }
    return val;
}

export fn jex_rt_prop_ic_get(
    ic_ptr: *anyopaque,
    obj: u64,
    key_ptr: [*]const u8,
    key_len: usize,
) callconv(.c) u64 {
    const ic: *PropIC = @ptrCast(@alignCast(ic_ptr));
    if (comptime @hasDecl(PropIC, "get")) {
        return ic.get(valOf(obj), key_ptr[0..key_len]).bits;
    }
    return V.BITS_UNDEF;
}

export fn jex_rt_prop_ic_set(
    ic_ptr: *anyopaque,
    obj: u64,
    key_ptr: [*]const u8,
    key_len: usize,
    val: u64,
) callconv(.c) u64 {
    const ic: *PropIC = @ptrCast(@alignCast(ic_ptr));
    if (comptime @hasDecl(PropIC, "set")) {
        return ic.set(valOf(obj), key_ptr[0..key_len], valOf(val)).bits;
    }
    return val;
}

export fn jex_rt_method_ic_call(
    ic_ptr: *anyopaque,
    obj: u64,
    key_ptr: [*]const u8,
    key_len: usize,
    args_ptr: ?[*]const u64,
    args_len: usize,
) callconv(.c) u64 {
    const ic: *MethodIC = @ptrCast(@alignCast(ic_ptr));
    if (comptime @hasDecl(MethodIC, "call")) {
        return ic.call(valOf(obj), key_ptr[0..key_len], u64SliceAsV(args_ptr, args_len)).bits;
    }
    return V.BITS_UNDEF;
}

export fn jex_rt_define_ic_set(
    ic_ptr: *anyopaque,
    obj: u64,
    key_ptr: [*]const u8,
    key_len: usize,
    val: u64,
) callconv(.c) u64 {
    const ic: *DefineIC = @ptrCast(@alignCast(ic_ptr));
    if (comptime @hasDecl(DefineIC, "define")) {
        return ic.define(valOf(obj), key_ptr[0..key_len], valOf(val)).bits;
    }
    return val;
}

export fn jex_rt_make_obj_vals_cached(
    shape_ptr: *u32,
    keys_ptr: [*]const [*]const u8,
    lens_ptr: [*]const usize,
    vals_ptr: ?[*]const u64,
    count: usize,
) callconv(.c) u64 {
    _ = shape_ptr;
    _ = keys_ptr;
    _ = lens_ptr;
    return Collection.make(false, u64SliceAsV(vals_ptr, count)).bits;
}

export fn jex_rt_call(callee_bits: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64 {
    return valOf(callee_bits).asCall().call(u64SliceAsV(args_ptr, args_len)).bits;
}

export fn jex_rt_call_with_receiver(
    callee_bits: u64,
    recv_bits: u64,
    args_ptr: ?[*]const u64,
    args_len: usize,
) callconv(.c) u64 {
    const args = u64SliceAsV(args_ptr, args_len);
    return valOf(callee_bits).asCall().callWithReceiver(valOf(recv_bits), args).bits;
}

export fn jex_rt_invoke(callee_bits: u64, args_ptr: ?[*]const u64, args_len: usize) callconv(.c) u64 {
    return Callable.invoke(valOf(callee_bits), u64SliceAsV(args_ptr, args_len)).bits;
}

export fn jex_rt_builtin_arg(args_ptr: ?[*]const u64, args_len: usize, idx: usize) callconv(.c) u64 {
    return Builtins.arg(u64SliceAsV(args_ptr, args_len), idx).bits;
}

export fn jex_rt_builtin_release(args_ptr: ?[*]const u64, args_len: usize) callconv(.c) void {
    Builtins.release(u64SliceAsV(args_ptr, args_len));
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
    return pending != null;
}

export fn jex_rt_exiting() callconv(.c) bool {
    return process_exiting;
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
