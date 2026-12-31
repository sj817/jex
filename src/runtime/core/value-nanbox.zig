pub const std = @import("std");

pub const CANON_NAN: u64 = 0x7FF8_0000_0000_0000;
pub const TAG_SHIFT: u6 = 48;
pub const TAG_MASK: u64 = 0xFFFF_0000_0000_0000;
pub const PTR_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;

pub const TAG_NAN: u16 = 0x7FF8;
pub const TAG_SMI: u16 = 0x7FF9;
pub const TAG_CONST: u16 = 0x7FFA;
pub const TAG_SBO_STR: u16 = 0x7FFB;
pub const TAG_HEAP_STR: u16 = 0x7FFC;
pub const TAG_COL: u16 = 0x7FFD;
pub const TAG_CALL: u16 = 0x7FFE;

pub const TAG_SMI_FULL: u64 = @as(u64, TAG_SMI) << TAG_SHIFT;
pub const TAG_CONST_FULL: u64 = @as(u64, TAG_CONST) << TAG_SHIFT;
pub const TAG_SBO_FULL: u64 = @as(u64, TAG_SBO_STR) << TAG_SHIFT;
pub const TAG_HEAP_STR_FULL: u64 = @as(u64, TAG_HEAP_STR) << TAG_SHIFT;
pub const TAG_COL_FULL: u64 = @as(u64, TAG_COL) << TAG_SHIFT;
pub const TAG_CALL_FULL: u64 = @as(u64, TAG_CALL) << TAG_SHIFT;

pub const BITS_UNDEF: u64 = TAG_CONST_FULL | 0;
pub const BITS_NIL: u64 = TAG_CONST_FULL | 1;
pub const BITS_FALSE: u64 = TAG_CONST_FULL | 2;
pub const BITS_TRUE: u64 = TAG_CONST_FULL | 3;

pub const SBO_MAX_LEN: usize = 5;
pub const SBO_LEN_SHIFT: u6 = 40;
pub const SBO_BYTES_MASK: u64 = 0x0000_00FF_FFFF_FFFF;

pub const FlatCallFn = *const fn (
    env: ?*anyopaque,
    recv: NanValue,
    argv: [*]const NanValue,
    argc: u32,
) NanValue;

pub const FlatFrame = struct {
    env: ?*anyopaque = null,
    recv: NanValue = NanValue.undef,
    argv: [*]const NanValue,
    argc: u32,

    pub inline fn init(env: ?*anyopaque, recv: NanValue, args: []const NanValue) FlatFrame {
        return .{ .env = env, .recv = recv, .argv = args.ptr, .argc = @intCast(args.len) };
    }
    pub inline fn arg(self: FlatFrame, index: usize) NanValue {
        return if (index < self.argc) self.argv[index] else NanValue.undef;
    }
    pub inline fn slice(self: FlatFrame) []const NanValue {
        return self.argv[0..self.argc];
    }
    pub inline fn invoke(self: FlatFrame, func: FlatCallFn) NanValue {
        return func(self.env, self.recv, self.argv, self.argc);
    }
};

pub const HeapString = struct {
    refs: u32,
    raw_hash: u32 = 0,
    len: usize,
    data: [*]u8,

    pub fn create(alloc: std.mem.Allocator, src: []const u8) !*HeapString {
        const hs = try alloc.create(HeapString);
        errdefer alloc.destroy(hs);
        const buf = try alloc.alloc(u8, src.len);
        @memcpy(buf, src);
        hs.* = .{ .refs = 1, .raw_hash = 0, .len = src.len, .data = buf.ptr };
        return hs;
    }
    pub inline fn bytes(self: *const HeapString) []const u8 {
        return self.data[0..self.len];
    }
    pub inline fn retain(self: *HeapString) *HeapString {
        self.refs += 1;
        return self;
    }

    pub fn release(self: *HeapString, alloc: std.mem.Allocator) void {
        self.refs -= 1;
        if (self.refs == 0) {
            alloc.free(self.data[0..self.len]);
            alloc.destroy(self);
        }
    }
};

pub const Collection = struct {
    refs: u32,
    id: u32,
    kind: u8 = 0,
    payload: usize = 0,

    pub fn create(alloc: std.mem.Allocator, id: u32, kind: u8) !*Collection {
        const col = try alloc.create(Collection);
        col.* = .{ .refs = 1, .id = id, .kind = kind, .payload = 0 };
        return col;
    }
    pub inline fn retain(self: *Collection) *Collection {
        self.refs += 1;
        return self;
    }

    pub fn release(self: *Collection, alloc: std.mem.Allocator) void {
        self.refs -= 1;
        if (self.refs == 0) alloc.destroy(self);
    }
};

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

    pub fn alloc(allocator: std.mem.Allocator, code: FlatCallFn, arity: u16, named: u32, env: ?*anyopaque, fn_kind: u8) !*CallableObj {
        const obj: *CallableObj = if (free_head) |h| blk: {
            free_head = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
            free_count -= 1;
            break :blk @ptrCast(@alignCast(h));
        } else try allocator.create(CallableObj);
        obj.* = .{ .code = code, .env = env, .refs = 1, .named = named, .arity = arity, .fn_kind = fn_kind, .flags = 0, .reserved = 0 };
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

pub const NanValue = extern struct {
    bits: u64,

    pub const undef: NanValue = .{ .bits = BITS_UNDEF };
    pub const nil: NanValue = .{ .bits = BITS_NIL };
    pub const bool_false: NanValue = .{ .bits = BITS_FALSE };
    pub const bool_true: NanValue = .{ .bits = BITS_TRUE };
    pub const nan: NanValue = .{ .bits = CANON_NAN };

    inline fn tag(self: NanValue) u16 {
        return @intCast(self.bits >> TAG_SHIFT);
    }
    inline fn packPtr(prefix: u64, ptr: anytype) NanValue {
        const addr: u64 = @intFromPtr(ptr);
        std.debug.assert((addr & ~PTR_MASK) == 0);
        return .{ .bits = prefix | addr };
    }
    inline fn unpackPtr(self: NanValue, comptime T: type) T {
        return @ptrFromInt(self.bits & PTR_MASK);
    }
    pub inline fn fromFloat(x: f64) NanValue {
        if (std.math.isNan(x)) return nan;
        return .{ .bits = @bitCast(x) };
    }
    pub inline fn fromSmi(i: i32) NanValue {
        return .{ .bits = TAG_SMI_FULL | @as(u64, @as(u32, @bitCast(i))) };
    }
    pub inline fn fromNum(x: f64) NanValue {
        if (std.math.isNan(x)) return nan;
        if (x == 0) return if (std.math.signbit(x)) fromFloat(x) else fromSmi(0);
        if (x >= @as(f64, std.math.minInt(i32)) and x <= @as(f64, std.math.maxInt(i32))) {
            const truncated = @trunc(x);
            if (truncated == x) return fromSmi(@intFromFloat(truncated));
        }
        return .{ .bits = @bitCast(x) };
    }
    pub inline fn fromBool(b: bool) NanValue {
        return if (b) bool_true else bool_false;
    }
    pub inline fn fromInlineStr(src: []const u8) ?NanValue {
        if (src.len > SBO_MAX_LEN) return null;
        var packed_bytes: u64 = 0;
        for (src, 0..) |b, idx| {
            if (b >= 128) return null;
            packed_bytes |= @as(u64, b) << @intCast(idx * 8);
        }
        return .{ .bits = TAG_SBO_FULL | (@as(u64, src.len) << SBO_LEN_SHIFT) | packed_bytes };
    }
    pub inline fn fromHeapStr(ptr: *HeapString) NanValue {
        return packPtr(TAG_HEAP_STR_FULL, ptr);
    }
    pub inline fn fromCol(ptr: *Collection) NanValue {
        return packPtr(TAG_COL_FULL, ptr);
    }
    pub inline fn fromCall(ptr: *HeapCallable) NanValue {
        return packPtr(TAG_CALL_FULL, ptr);
    }
    pub inline fn isFloat(self: NanValue) bool {
        const t = self.tag();
        return t <= TAG_NAN or t >= 0x8000;
    }
    pub inline fn isSmi(self: NanValue) bool {
        return self.tag() == TAG_SMI;
    }
    pub inline fn isNum(self: NanValue) bool {
        const t = self.tag();
        return t <= TAG_SMI or t >= 0x8000;
    }
    pub inline fn isUndef(self: NanValue) bool {
        return self.bits == BITS_UNDEF;
    }
    pub inline fn isNil(self: NanValue) bool {
        return self.bits == BITS_NIL;
    }
    pub inline fn isBool(self: NanValue) bool {
        return self.bits == BITS_FALSE or self.bits == BITS_TRUE;
    }
    pub inline fn isInlineStr(self: NanValue) bool {
        return self.tag() == TAG_SBO_STR;
    }
    pub inline fn isHeapStr(self: NanValue) bool {
        return self.tag() == TAG_HEAP_STR;
    }
    pub inline fn isStr(self: NanValue) bool {
        const t = self.tag();
        return t == TAG_SBO_STR or t == TAG_HEAP_STR;
    }
    pub inline fn isCol(self: NanValue) bool {
        return self.tag() == TAG_COL;
    }
    pub inline fn isCall(self: NanValue) bool {
        return self.tag() == TAG_CALL;
    }
    pub inline fn isHeap(self: NanValue) bool {
        const t = self.tag();
        return t == TAG_HEAP_STR or t == TAG_COL or t == TAG_CALL;
    }
    pub inline fn asSmi(self: NanValue) i32 {
        std.debug.assert(self.isSmi());
        return @bitCast(@as(u32, @truncate(self.bits)));
    }
    pub inline fn asFloat(self: NanValue) f64 {
        std.debug.assert(self.isFloat());
        return @bitCast(self.bits);
    }
    pub inline fn asNum(self: NanValue) f64 {
        if (self.isSmi()) return @floatFromInt(self.asSmi());
        std.debug.assert(self.isFloat());
        return @bitCast(self.bits);
    }
    pub inline fn asBool(self: NanValue) bool {
        std.debug.assert(self.isBool());
        return self.bits == BITS_TRUE;
    }
    pub inline fn inlineStrLen(self: NanValue) usize {
        std.debug.assert(self.isInlineStr());
        return @intCast((self.bits >> SBO_LEN_SHIFT) & 0xFF);
    }
    pub inline fn inlineStrBytes(self: NanValue, buf: *[SBO_MAX_LEN]u8) []const u8 {
        const len = self.inlineStrLen();
        const raw = self.bits & SBO_BYTES_MASK;
        for (0..len) |idx| buf[idx] = @intCast((raw >> @intCast(idx * 8)) & 0xFF);
        return buf[0..len];
    }
    pub inline fn asHeapStr(self: NanValue) *HeapString {
        std.debug.assert(self.isHeapStr());
        return self.unpackPtr(*HeapString);
    }
    pub inline fn asCol(self: NanValue) *Collection {
        std.debug.assert(self.isCol());
        return self.unpackPtr(*Collection);
    }
    pub inline fn asCall(self: NanValue) *HeapCallable {
        std.debug.assert(self.isCall());
        return self.unpackPtr(*HeapCallable);
    }
    pub inline fn add(a: NanValue, b: NanValue) NanValue {
        if (a.isSmi() and b.isSmi()) {
            const ov = @addWithOverflow(a.asSmi(), b.asSmi());
            if (ov[1] == 0) return fromSmi(ov[0]);
            return fromFloat(@as(f64, @floatFromInt(a.asSmi())) + @as(f64, @floatFromInt(b.asSmi())));
        }
        return fromFloat(a.asNum() + b.asNum());
    }
    pub inline fn sub(a: NanValue, b: NanValue) NanValue {
        if (a.isSmi() and b.isSmi()) {
            const ov = @subWithOverflow(a.asSmi(), b.asSmi());
            if (ov[1] == 0) return fromSmi(ov[0]);
            return fromFloat(@as(f64, @floatFromInt(a.asSmi())) - @as(f64, @floatFromInt(b.asSmi())));
        }
        return fromFloat(a.asNum() - b.asNum());
    }
    pub inline fn mul(a: NanValue, b: NanValue) NanValue {
        if (a.isSmi() and b.isSmi()) {
            const ai, const bi = .{ a.asSmi(), b.asSmi() };
            if ((ai == 0 and bi < 0) or (ai < 0 and bi == 0)) return fromFloat(-0.0);
            const ov = @mulWithOverflow(ai, bi);
            if (ov[1] == 0) return fromSmi(ov[0]);
            return fromFloat(@as(f64, @floatFromInt(ai)) * @as(f64, @floatFromInt(bi)));
        }
        return fromFloat(a.asNum() * b.asNum());
    }
    pub inline fn retain(self: NanValue) NanValue {
        switch (self.tag()) {
            TAG_HEAP_STR => _ = self.unpackPtr(*HeapString).retain(),
            TAG_COL => _ = self.unpackPtr(*Collection).retain(),
            TAG_CALL => _ = self.unpackPtr(*HeapCallable).retain(),
            else => {},
        }
        return self;
    }

    pub fn release(self: NanValue, alloc: std.mem.Allocator) void {
        switch (self.tag()) {
            TAG_HEAP_STR => self.unpackPtr(*HeapString).release(alloc),
            TAG_COL => self.unpackPtr(*Collection).release(alloc),
            TAG_CALL => self.unpackPtr(*HeapCallable).release(alloc),
            else => {},
        }
    }

    pub fn sameValue(a: NanValue, b: NanValue) bool {
        if (a.isNum() and b.isNum()) {
            const an, const bn = .{ a.asNum(), b.asNum() };
            if (std.math.isNan(an) and std.math.isNan(bn)) return true;
            if (an == 0 and bn == 0) return std.math.signbit(an) == std.math.signbit(bn);
            return an == bn;
        }
        if (a.bits == b.bits) return true;
        if (a.isHeapStr() and b.isHeapStr()) return std.mem.eql(u8, a.asHeapStr().bytes(), b.asHeapStr().bytes());
        return false;
    }
};

comptime {
    if (@sizeOf(NanValue) != 8) @compileError("NanValue must be exactly 8 bytes");
    if (@alignOf(NanValue) != 8) @compileError("NanValue must be 8-byte aligned");
    if (@sizeOf(CallableObj) != 32) @compileError("CallableObj must be exactly 32 bytes");
}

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
    const max_i, const min_i = .{ NanValue.fromSmi(std.math.maxInt(i32)), NanValue.fromSmi(std.math.minInt(i32)) };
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
    try std.testing.expectEqual(@as(i32, 42), NanValue.add(NanValue.fromSmi(19), NanValue.fromSmi(23)).asSmi());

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
    const v_str, const v_col, const v_call = .{ NanValue.fromHeapStr(hs), NanValue.fromCol(col), NanValue.fromCall(hc) };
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
