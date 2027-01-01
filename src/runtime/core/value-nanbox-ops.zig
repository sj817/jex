// NanValue operations split from value-nanbox.zig (outside @jex-rt:begin..end).
const _nb = @import("value-nanbox.zig");
pub const std = _nb.std;
const CANON_NAN = _nb.CANON_NAN;
pub const PTR_MASK = _nb.PTR_MASK;
pub const TAG_SHIFT = _nb.TAG_SHIFT;
pub const TAG_NAN = _nb.TAG_NAN;
const TAG_SMI = _nb.TAG_SMI;
pub const TAG_SLICE_STR = _nb.TAG_SLICE_STR;
const TAG_SBO_STR = _nb.TAG_SBO_STR;
pub const TAG_HEAP_STR = _nb.TAG_HEAP_STR;
pub const TAG_COL = _nb.TAG_COL;
pub const TAG_CALL = _nb.TAG_CALL;
pub const TAG_STATIC_STR = _nb.TAG_STATIC_STR;
pub const TAG_EMPTY_STR = _nb.TAG_EMPTY_STR;
const TAG_SMI_FULL = _nb.TAG_SMI_FULL;
const TAG_SBO_FULL = _nb.TAG_SBO_FULL;
const TAG_HEAP_STR_FULL = _nb.TAG_HEAP_STR_FULL;
const TAG_COL_FULL = _nb.TAG_COL_FULL;
const TAG_CALL_FULL = _nb.TAG_CALL_FULL;
pub const BITS_UNDEF = _nb.BITS_UNDEF;
pub const BITS_NIL = _nb.BITS_NIL;
pub const BITS_FALSE = _nb.BITS_FALSE;
pub const BITS_TRUE = _nb.BITS_TRUE;
const SBO_MAX_LEN = _nb.SBO_MAX_LEN;
const SBO_LEN_SHIFT = _nb.SBO_LEN_SHIFT;
const SBO_BYTES_MASK = _nb.SBO_BYTES_MASK;
const HeapString = _nb.HeapString;
pub const Collection = _nb.Collection;
const HeapCallable = _nb.HeapCallable;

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
        if (x == 0) {
            if (std.math.signbit(x)) {
                return fromFloat(x);
            }
            return fromSmi(0);
        }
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
        return t <= TAG_NAN or (t >= 0x8000 and t < TAG_EMPTY_STR);
    }

    pub inline fn isSmi(self: NanValue) bool {
        return self.tag() == TAG_SMI;
    }

    pub inline fn isNum(self: NanValue) bool {
        const t = self.tag();
        return t <= TAG_SMI or (t >= 0x8000 and t < TAG_EMPTY_STR);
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
        return t == TAG_SLICE_STR or t == TAG_HEAP_STR or t == TAG_STATIC_STR or t >= TAG_EMPTY_STR;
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
        if (a.isHeapStr() and b.isHeapStr()) {
            return std.mem.eql(u8, a.asHeapStr().bytes(), b.asHeapStr().bytes());
        }
        return false;
    }
};
