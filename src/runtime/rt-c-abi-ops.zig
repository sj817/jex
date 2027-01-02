// Extended C-ABI runtime operation exports for --fn-shards units.
// Concatenated after rt-c-abi.zig in rt_entry.zig.
// @jex-zls:begin
const _zls = @import("rt-zls-hub.zig");
const Builtins = _zls.Builtins;
const CFrame = _zls.CFrame;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DefineIC = _zls.DefineIC;
const Flow = _zls.Flow;
const LangOps = _zls.LangOps;
const Pack = _zls.Pack;
const V = _zls.V;
const str = _zls.str;
const u64SliceAsV = _zls.u64SliceAsV;
const valOf = _zls.valOf;
// @jex-zls:end

const _jex_ops_std = @import("std");

export fn jex_rt_loose_eq(a: u64, b: u64) callconv(.c) bool {
    if (comptime @hasDecl(LangOps, "looseEqual")) return LangOps.looseEqual(valOf(a), valOf(b));
    return V.equal(valOf(a), valOf(b));
}

export fn jex_rt_loose_eq_borrowed(a: u64, b: u64) callconv(.c) bool {
    if (comptime @hasDecl(LangOps, "looseEqBorrowed")) return LangOps.looseEqBorrowed(valOf(a), valOf(b));
    return V.equal(valOf(a), valOf(b));
}

export fn jex_rt_has_prop(obj: u64, key: u64) callconv(.c) bool {
    if (comptime @hasDecl(LangOps, "hasProp")) return LangOps.hasProp(valOf(obj), valOf(key)).truthy();
    return false;
}

export fn jex_rt_delete_prop(obj: u64, key: u64) callconv(.c) u64 {
    if (comptime @hasDecl(LangOps, "deleteProp")) return LangOps.deleteProp(valOf(obj), valOf(key)).bits;
    return V.BITS_UNDEF;
}

export fn jex_rt_col_make(is_array: bool, ptr: ?[*]const u64, len: usize) callconv(.c) u64 {
    return Collection.make(is_array, u64SliceAsV(ptr, len)).bits;
}

export fn jex_rt_col_get(obj: u64, key: u64) callconv(.c) u64 {
    return Collection.get(valOf(obj), valOf(key)).bits;
}

export fn jex_rt_col_get_borrowed(obj: u64, key: u64) callconv(.c) u64 {
    return Collection.getBorrowed(valOf(obj), valOf(key)).bits;
}

export fn jex_rt_col_set(obj: u64, key: u64, val: u64) callconv(.c) u64 {
    if (comptime @hasDecl(CollectionOps, "set")) {
        return CollectionOps.set(valOf(obj), valOf(key), valOf(val)).bits;
    }
    return val;
}

export fn jex_rt_col_set_borrowed(obj: u64, key: u64, val: u64) callconv(.c) u64 {
    if (comptime @hasDecl(Collection, "setBorrowed")) {
        Collection.setBorrowed(valOf(obj), valOf(key), valOf(val));
    }
    return val;
}

export fn jex_rt_col_define(obj: u64, key: u64, val: u64) callconv(.c) void {
    Collection.define(valOf(obj), valOf(key), valOf(val));
}

export fn jex_rt_col_get_str_ic(o: u64, kp: [*]const u8, kl: usize, icp: *anyopaque) callconv(.c) u64 {
    return Collection.getStrIC(valOf(o), kp[0..kl], @ptrCast(@alignCast(icp))).bits;
}

export fn jex_rt_col_get_str_borrowed_ic(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    icp: *anyopaque,
) callconv(.c) u64 {
    return Collection.getStrBorrowedIC(valOf(o), kp[0..kl], @ptrCast(@alignCast(icp))).bits;
}

export fn jex_rt_col_set_str_ic(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    val: u64,
    icp: *anyopaque,
) callconv(.c) u64 {
    Collection.setStrIC(valOf(o), kp[0..kl], valOf(val), @ptrCast(@alignCast(icp)));
    return val;
}

export fn jex_rt_col_set_str_borrowed_ic(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    val: u64,
    icp: *anyopaque,
) callconv(.c) u64 {
    Collection.setStrBorrowedIC(valOf(o), kp[0..kl], valOf(val), @ptrCast(@alignCast(icp)));
    return val;
}

export fn jex_rt_col_get_str_num_ic(o: u64, _: [*]const u8, _: usize, icp: *anyopaque) callconv(.c) f64 {
    return Collection.getStrNumIC(valOf(o), @ptrCast(@alignCast(icp))) orelse _jex_ops_std.math.nan(f64);
}

export fn jex_rt_col_set_str_num_ic(
    o: u64,
    _: [*]const u8,
    _: usize,
    val: f64,
    icp: *anyopaque,
) callconv(.c) void {
    _ = Collection.setStrNumIC(valOf(o), @ptrCast(@alignCast(icp)), val);
}

export fn jex_rt_col_get_num(obj: u64, idx: f64) callconv(.c) u64 {
    return Collection.getNum(valOf(obj), idx).bits;
}

export fn jex_rt_col_get_num_borrowed(obj: u64, idx: f64) callconv(.c) u64 {
    return Collection.getNumBorrowed(valOf(obj), idx).bits;
}

export fn jex_rt_col_set_num(obj: u64, idx: f64, val: u64) callconv(.c) u64 {
    Collection.setNum(valOf(obj), idx, valOf(val));
    return val;
}

export fn jex_rt_col_set_num_borrowed(obj: u64, idx: f64, val: u64) callconv(.c) u64 {
    Collection.setNumBorrowed(valOf(obj), idx, valOf(val));
    return val;
}

export fn jex_rt_col_get_length(obj: u64) callconv(.c) u64 {
    return Collection.getLength(valOf(obj)).bits;
}

export fn jex_rt_col_get_length_borrowed(obj: u64) callconv(.c) u64 {
    return Collection.getLengthBorrowed(valOf(obj)).bits;
}

export fn jex_rt_col_prop_truth_ic(o: u64, kp: [*]const u8, kl: usize, icp: *anyopaque) callconv(.c) bool {
    return Collection.propTruthIC(valOf(o), kp[0..kl], @ptrCast(@alignCast(icp)));
}

export fn jex_rt_col_prop_eq_str_lit_fast(
    _: u64,
    _: [*]const u8,
    _: usize,
    _: [*]const u8,
    _: usize,
    _: *anyopaque,
) callconv(.c) bool {
    return false;
}

export fn jex_rt_col_step_field(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    inc: bool,
    pre: bool,
    _: *anyopaque,
) callconv(.c) u64 {
    return Collection.stepField(valOf(o), str(kp[0..kl]), inc, pre).bits;
}

export fn jex_rt_col_append_prop_in_place(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    rhs: u64,
    icp: *anyopaque,
) callconv(.c) void {
    Collection.appendPropInPlace(valOf(o), kp[0..kl], valOf(rhs), @ptrCast(@alignCast(icp)));
}

export fn jex_rt_define_ic_set(
    o: u64,
    kp: [*]const u8,
    kl: usize,
    val: u64,
    icp: *anyopaque,
) callconv(.c) void {
    if (comptime @hasDecl(DefineIC, "define")) {
        DefineIC.define(@ptrCast(@alignCast(icp)), valOf(o), kp[0..kl], valOf(val));
    } else {
        Collection.define(valOf(o), str(kp[0..kl]), valOf(val));
    }
}

export fn jex_rt_method_ic_call(
    _: u64,
    _: [*]const u8,
    _: usize,
    _: ?[*]const u64,
    _: usize,
    _: *anyopaque,
) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_call(callee: u64, ap: ?[*]const u64, al: usize) callconv(.c) u64 {
    return Callable.invoke(valOf(callee), u64SliceAsV(ap, al)).bits;
}

export fn jex_rt_invoke(callee: u64, _: u64, ap: ?[*]const u64, al: usize) callconv(.c) u64 {
    return Callable.invoke(valOf(callee), u64SliceAsV(ap, al)).bits;
}

export fn jex_rt_callable_make(_: *const anyopaque, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_self_closure(_: *const CFrame, _: *const anyopaque) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_bind_closure(_: *const anyopaque, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_builtin_arg(ap: ?[*]const u64, al: usize, idx: usize) callconv(.c) u64 {
    return Builtins.arg(u64SliceAsV(ap, al), idx).bits;
}

export fn jex_rt_builtin_release(ap: ?[*]const u64, al: usize) callconv(.c) void {
    Builtins.release(u64SliceAsV(ap, al));
}

export fn jex_rt_builtin_call(_: u32, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_builtin_method(_: u32, _: u64, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_builtin_math(_: u32, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_builtin_is_array(val: u64) callconv(.c) bool {
    const args: [1]V = .{valOf(val)};
    return V.truthy(Builtins.isArray(&args));
}

export fn jex_rt_builtin_push_fast(arr: u64, val: u64) callconv(.c) u64 {
    return Builtins.pushFast(valOf(arr), valOf(val)).bits;
}

export fn jex_rt_builtin_char_code_at_fast(s: u64, idx: f64) callconv(.c) u64 {
    return Builtins.charCodeAtFast(valOf(s), V.makeNum(idx), false).bits;
}

export fn jex_rt_pack_rest(ap: ?[*]const u64, al: usize, start: usize) callconv(.c) u64 {
    return Pack.rest(u64SliceAsV(ap, al), start).bits;
}

export fn jex_rt_class_instance(ctor: u64, ap: ?[*]const u64, al: usize) callconv(.c) u64 {
    const args = u64SliceAsV(ap, al);
    const val = if (args.len > 0) args[0] else V.undef;
    return Class.instance(val, valOf(ctor)).bits;
}

export fn jex_rt_class_invoke(_: u64, _: u64, _: ?[*]const u64, _: usize) callconv(.c) u64 {
    return V.BITS_UNDEF;
}

export fn jex_rt_flow_ignore(bits: u64) callconv(.c) void {
    _ = Flow.ignore(valOf(bits));
}

export fn jex_rt_flow_type_name(bits: u64) callconv(.c) u64 {
    return Flow.typeName(valOf(bits)).bits;
}

export fn jex_rt_flow_type_name_borrowed(bits: u64) callconv(.c) u64 {
    return Flow.typeNameBorrowed(valOf(bits)).bits;
}

export fn jex_rt_flow_is_kind(_: u64, _: [*]const u8, _: usize) callconv(.c) bool {
    return false;
}
