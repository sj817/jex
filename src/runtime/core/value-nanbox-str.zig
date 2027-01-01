// Extracted CallableObj/CallablePool/HeapCallable and unit tests from value-nanbox.zig.
const std = @import("std");
const nb = @import("value-nanbox.zig");
const FlatCallFn = nb.FlatCallFn;
const FlatFrame = nb.FlatFrame;
const HeapString = nb.HeapString;
const Collection = nb.Collection;
const NanValue = nb.NanValue;
const ValueNanbox = nb.ValueNanbox;
const CANON_NAN = nb.CANON_NAN;
const SliceObj = nb.SliceObj;
const SlicePool = nb.SlicePool;
const ONE_BYTE = nb.ONE_BYTE;
const TWO_ASCII = nb.TWO_ASCII;
const SBO_MAX_LEN = nb.SBO_MAX_LEN;
const TAG_EMPTY_STR_FULL = nb.TAG_EMPTY_STR_FULL;
const TAG_CHAR1_STR_FULL = nb.TAG_CHAR1_STR_FULL;
const TAG_CHAR2_STR_FULL = nb.TAG_CHAR2_STR_FULL;

pub const STATIC_IMMORTAL: u32 = std.math.maxInt(u32);
pub const CallableObj = struct {
    code: FlatCallFn,
    env: ?*anyopaque = null,
    refs: u32 = 1,
    named: u32 = 0,
    arity: u16 = 0,
    fn_kind: u8 = 0,
    flags: u8 = 0,
    reserved: u32 = 0,
    pub inline fn isStatic(self: *const CallableObj) bool {
        return self.refs == STATIC_IMMORTAL;
    }

    pub inline fn retain(self: *CallableObj) *CallableObj {
        if (self.refs != STATIC_IMMORTAL) self.refs += 1;
        return self;
    }

    pub inline fn call(self: *const CallableObj, recv: NanValue, args: []const NanValue) NanValue {
        return self.code(self.env, recv, args.ptr, @intCast(args.len));
    }
};

pub const CallablePool = struct {
    const max_mag: usize = 256;
    var free_head: ?*anyopaque = null;
    var free_count: usize = 0;
    pub fn alloc(
        allocator: std.mem.Allocator,
        code: FlatCallFn,
        arity: u16,
        named: u32,
        env: ?*anyopaque,
        fn_kind: u8,
    ) !*CallableObj {
        const obj: *CallableObj = if (free_head) |h| blk: {
            free_head = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
            free_count -= 1;
            break :blk @ptrCast(@alignCast(h));
        } else try allocator.create(CallableObj);
        obj.* = .{
            .code = code,
            .env = env,
            .refs = 1,
            .named = named,
            .arity = arity,
            .fn_kind = fn_kind,
            .flags = 0,
            .reserved = 0,
        };
        return obj;
    }

    pub fn release(allocator: std.mem.Allocator, obj: *CallableObj) void {
        if (obj.refs == STATIC_IMMORTAL) return;
        obj.refs -= 1;
        if (obj.refs != 0) return;
        if (free_count < max_mag) {
            @as(*?*anyopaque, @ptrCast(@alignCast(obj))).* = free_head;
            free_head = obj;
            free_count += 1;
            return;
        }
        allocator.destroy(obj);
    }

    pub fn cleanup(allocator: std.mem.Allocator) void {
        while (free_head) |h| {
            free_head = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
            allocator.destroy(@as(*CallableObj, @ptrCast(@alignCast(h))));
        }
        free_count = 0;
    }
};

pub const HeapCallable = struct {
    refs: u32,
    arity: u16,
    flags: u16 = 0,
    code: FlatCallFn,
    env: ?*anyopaque = null,
    pub fn create(alloc: std.mem.Allocator, code: FlatCallFn, arity: u16, env: ?*anyopaque) !*HeapCallable {
        const hc = try alloc.create(HeapCallable);
        hc.* = .{ .refs = 1, .arity = arity, .flags = 0, .code = code, .env = env };
        return hc;
    }

    pub inline fn retain(self: *HeapCallable) *HeapCallable {
        self.refs += 1;
        return self;
    }

    pub inline fn call(self: *const HeapCallable, recv: NanValue, args: []const NanValue) NanValue {
        return self.code(self.env, recv, args.ptr, @intCast(args.len));
    }

    pub fn release(self: *HeapCallable, alloc: std.mem.Allocator) void {
        self.refs -= 1;
        if (self.refs == 0) alloc.destroy(self);
    }
};

test "NanValue size, constants, and float edge cases" {
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(NanValue));
    try std.testing.expect(NanValue.undef.isUndef() and !NanValue.undef.isNil() and !NanValue.undef.isNum());
    try std.testing.expect(NanValue.nil.isNil() and !NanValue.bool_true.isStr());
    try std.testing.expect(NanValue.bool_false.isBool() and !NanValue.bool_false.asBool());
    try std.testing.expect(NanValue.bool_true.isBool() and NanValue.bool_true.asBool());
    const pos_zero = NanValue.fromFloat(0.0);
    const neg_zero = NanValue.fromFloat(-0.0);
    try std.testing.expect(pos_zero.isFloat() and !std.math.signbit(pos_zero.asNum()));
    try std.testing.expect(neg_zero.isFloat() and std.math.signbit(neg_zero.asNum()));
    try std.testing.expect(!NanValue.sameValue(pos_zero, neg_zero));
    try std.testing.expect(std.math.isPositiveInf(NanValue.fromFloat(std.math.inf(f64)).asNum()));
    try std.testing.expect(std.math.isNegativeInf(NanValue.fromFloat(-std.math.inf(f64)).asNum()));
    const qnan1 = NanValue.fromFloat(@bitCast(@as(u64, 0x7FF8_0000_0000_1234)));
    const qnan2 = NanValue.fromFloat(@bitCast(@as(u64, 0xFFF8_1234_5678_9ABC)));
    try std.testing.expectEqual(CANON_NAN, qnan1.bits);
    try std.testing.expectEqual(CANON_NAN, qnan2.bits);
    try std.testing.expect(NanValue.sameValue(qnan1, qnan2) and std.math.isNan(qnan1.asNum()));
}
test "NanValue Smi arithmetic, overflow promotion, and short ASCII strings" {
    const max_i = NanValue.fromSmi(std.math.maxInt(i32));
    const min_i = NanValue.fromSmi(std.math.minInt(i32));
    try std.testing.expect(max_i.isSmi() and max_i.isNum() and max_i.asSmi() == std.math.maxInt(i32));
    try std.testing.expect(min_i.isSmi() and min_i.asSmi() == std.math.minInt(i32));
    const sum_ov = NanValue.add(max_i, NanValue.fromSmi(1));
    const sub_ov = NanValue.sub(min_i, NanValue.fromSmi(1));
    const mul_ov = NanValue.mul(max_i, NanValue.fromSmi(2));
    const neg_z = NanValue.mul(NanValue.fromSmi(0), NanValue.fromSmi(-1));
    try std.testing.expect(sum_ov.isFloat() and sum_ov.asNum() == 2147483648.0);
    try std.testing.expect(sub_ov.isFloat() and sub_ov.asNum() == -2147483649.0);
    try std.testing.expect(mul_ov.isFloat() and mul_ov.asNum() == 4294967294.0);
    try std.testing.expect(neg_z.isFloat() and std.math.signbit(neg_z.asNum()));
    const sum = NanValue.add(NanValue.fromSmi(19), NanValue.fromSmi(23));
    try std.testing.expectEqual(@as(i32, 42), sum.asSmi());
    const samples = [_][]const u8{ "", "a", "hi", "jex", "code", "hello" };
    var buf: [SBO_MAX_LEN]u8 = undefined;
    for (samples) |s| {
        const v = NanValue.fromInlineStr(s) orelse return error.ExpectedInline;
        try std.testing.expect(v.isStr() and v.isInlineStr() and !v.isHeapStr());
        try std.testing.expectEqualStrings(s, v.inlineStrBytes(&buf));
    }

    try std.testing.expect(NanValue.fromInlineStr("toolng") == null);
    try std.testing.expect(NanValue.fromInlineStr("\x80") == null);
}

fn flatAdder(env: ?*anyopaque, recv: NanValue, argv: [*]const NanValue, argc: u32) NanValue {
    const bias = if (env) |p| @as(*const i32, @ptrCast(@alignCast(p))).* else 0;
    var acc = NanValue.add(recv, NanValue.fromSmi(bias));
    var i: u32 = 0;
    while (i < argc) : (i += 1) acc = NanValue.add(acc, argv[i]);
    return acc;
}
test "NanValue 48-bit heap pointers, FlatCallFn, and ARC" {
    const alloc = std.testing.allocator;
    const hs = try HeapString.create(alloc, "nanbox-heap-string");
    const col = try Collection.create(alloc, 7, 1);
    var bias: i32 = 10;
    const hc = try HeapCallable.create(alloc, flatAdder, 2, &bias);
    const v_str = NanValue.fromHeapStr(hs);
    const v_col = NanValue.fromCol(col);
    const v_call = NanValue.fromCall(hc);
    defer v_str.release(alloc);
    defer v_col.release(alloc);
    defer v_call.release(alloc);
    try std.testing.expect(v_str.isStr() and v_str.isHeapStr() and v_str.isHeap());
    try std.testing.expectEqualStrings("nanbox-heap-string", v_str.asHeapStr().bytes());
    try std.testing.expect(v_col.isCol() and v_col.asCol().id == 7 and v_call.isCall());
    const r1, const r2, const r3 = .{ v_str.retain(), v_col.retain(), v_call.retain() };
    try std.testing.expect(hs.refs == 2 and col.refs == 2 and hc.refs == 2);
    r1.release(alloc);
    r2.release(alloc);
    r3.release(alloc);
    const args = [_]NanValue{ NanValue.fromSmi(3), NanValue.fromSmi(5) };
    const frame = FlatFrame.init(&bias, NanValue.fromSmi(2), &args);
    try std.testing.expectEqual(@as(i32, 20), frame.invoke(flatAdder).asSmi());
    try std.testing.expectEqual(@as(i32, 20), v_call.asCall().call(NanValue.fromSmi(2), &args).asSmi());
}
test "CallablePool 32B slab, STATIC_IMMORTAL, and cleanup" {
    const alloc = std.testing.allocator;
    defer CallablePool.cleanup(alloc);
    const obj = try CallablePool.alloc(alloc, flatAdder, 2, 0, null, 0);
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(CallableObj));
    _ = obj.retain();
    try std.testing.expectEqual(@as(u32, 2), obj.refs);
    CallablePool.release(alloc, obj);
    CallablePool.release(alloc, obj);
    var static_obj: CallableObj = .{ .code = flatAdder, .refs = STATIC_IMMORTAL };
    try std.testing.expect(static_obj.isStatic());
    _ = static_obj.retain();
    CallablePool.release(alloc, &static_obj);
    try std.testing.expectEqual(STATIC_IMMORTAL, static_obj.refs);
}
test "SlicePool 32B slab and immediate 0/1/2-byte string tables" {
    const alloc = std.testing.allocator;
    defer SlicePool.cleanup(alloc);
    const so = try SlicePool.alloc(alloc, "abcdef".ptr, 6, 0);
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(SliceObj));
    try std.testing.expectEqualStrings("abcdef", so.ptr[0..so.len]);
    SlicePool.recycle(alloc, so);
    try std.testing.expectEqual(@as(u8, 'A'), ONE_BYTE['A']);
    try std.testing.expectEqual(@as(u8, 255), ONE_BYTE[255]);
    const idx = ((@as(usize, 'o') << 7) | 'k') * 2;
    try std.testing.expectEqualStrings("ok", TWO_ASCII[idx..][0..2]);
    const e: NanValue = .{ .bits = TAG_EMPTY_STR_FULL };
    const c1: NanValue = .{ .bits = TAG_CHAR1_STR_FULL | 'x' };
    const c2: NanValue = .{ .bits = TAG_CHAR2_STR_FULL | ((@as(u64, 'a') << 7) | 'b') };
    try std.testing.expect(e.isStr() and !e.isNum());
    try std.testing.expect(c1.isStr() and !c1.isNum());
    try std.testing.expect(c2.isStr() and !c2.isNum());
}

test "internStatic caches static slices with zero heap allocation" {
    const a: []const u8 = "string";
    const b: []const u8 = "object";
    const sub: []const u8 = a[0..3];

    const p1 = ValueNanbox.internStatic(a) orelse return error.InternFailed;
    const p2 = ValueNanbox.internStatic(a) orelse return error.InternFailed;
    const p3 = ValueNanbox.internStatic(b) orelse return error.InternFailed;
    const p4 = ValueNanbox.internStatic(sub) orelse return error.InternFailed;

    try std.testing.expectEqual(p1, p2);
    try std.testing.expect(p1 != p3);
    try std.testing.expect(p1 != p4);

    try std.testing.expectEqualStrings("string", p1.ptr[0..p1.len]);

    try std.testing.expectEqualStrings("object", p3.ptr[0..p3.len]);

    try std.testing.expectEqualStrings("str", p4.ptr[0..p4.len]);
}
