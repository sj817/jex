pub const std = @import("std");
pub const CANON_NAN: u64 = 0x7FF8_0000_0000_0000;
pub const TAG_SHIFT: u6 = 48;
pub const TAG_MASK: u64 = 0xFFFF_0000_0000_0000;
pub const PTR_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;
pub const TAG_NAN: u16 = 0x7FF8;
pub const TAG_SMI: u16 = 0x7FF9;
pub const TAG_CONST: u16 = 0x7FFA;
pub const TAG_SLICE_STR: u16 = 0x7FFB;
pub const TAG_SBO_STR: u16 = TAG_SLICE_STR;
pub const TAG_HEAP_STR: u16 = 0x7FFC;
pub const TAG_COL: u16 = 0x7FFD;
pub const TAG_CALL: u16 = 0x7FFE;
pub const TAG_STATIC_STR: u16 = 0x7FFF;
pub const TAG_EMPTY_STR: u16 = 0xFFF8;
pub const TAG_CHAR1_STR: u16 = 0xFFF9;
pub const TAG_CHAR2_STR: u16 = 0xFFFA;
pub const TAG_SMI_FULL: u64 = @as(u64, TAG_SMI) << TAG_SHIFT;
pub const TAG_CONST_FULL: u64 = @as(u64, TAG_CONST) << TAG_SHIFT;
pub const TAG_SLICE_STR_FULL: u64 = @as(u64, TAG_SLICE_STR) << TAG_SHIFT;
pub const TAG_SBO_FULL: u64 = TAG_SLICE_STR_FULL;
pub const TAG_HEAP_STR_FULL: u64 = @as(u64, TAG_HEAP_STR) << TAG_SHIFT;
pub const TAG_COL_FULL: u64 = @as(u64, TAG_COL) << TAG_SHIFT;
pub const TAG_CALL_FULL: u64 = @as(u64, TAG_CALL) << TAG_SHIFT;
pub const TAG_STATIC_STR_FULL: u64 = @as(u64, TAG_STATIC_STR) << TAG_SHIFT;
pub const TAG_EMPTY_STR_FULL: u64 = @as(u64, TAG_EMPTY_STR) << TAG_SHIFT;
pub const TAG_CHAR1_STR_FULL: u64 = @as(u64, TAG_CHAR1_STR) << TAG_SHIFT;
pub const TAG_CHAR2_STR_FULL: u64 = @as(u64, TAG_CHAR2_STR) << TAG_SHIFT;
pub const ValueNanbox = struct {
    // @jex-rt:begin
    pub const ONE_BYTE: [256]u8 = std.simd.iota(u8, 256);
    pub const TWO_ASCII: [32768]u8 = blk: {
        @setEvalBranchQuota(40000);
        var t: [32768]u8 = undefined;
        for (0..128) |a| for (0..128) |b| {
            const i = ((a << 7) | b) * 2;
            t[i], t[i + 1] = .{ @intCast(a), @intCast(b) };
        };
        break :blk t;
    };

    pub const StaticStr = extern struct { ptr: [*]const u8, len: usize };
    pub const SliceObj = extern struct {
        refs: u32 = 1,
        raw_hash: u32 = 0,
        ptr: [*]const u8,
        len: usize,
        owner: usize = 0,
    };

    pub const SlicePool = struct {
        const max_mag: usize = 512;
        var free_head: ?*anyopaque = null;
        var free_count: usize = 0;
        pub fn alloc(a: std.mem.Allocator, ptr: [*]const u8, len: usize, owner: usize) !*ValueNanbox.SliceObj {
            const obj: *ValueNanbox.SliceObj = if (free_head) |h| blk: {
                free_head = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                free_count -= 1;
                break :blk @ptrCast(@alignCast(h));
            } else try a.create(ValueNanbox.SliceObj);
            obj.* = .{ .refs = 1, .raw_hash = 0, .ptr = ptr, .len = len, .owner = owner };
            return obj;
        }

        pub fn recycle(a: std.mem.Allocator, obj: *ValueNanbox.SliceObj) void {
            if (free_count < max_mag) {
                @as(*?*anyopaque, @ptrCast(@alignCast(obj))).* = free_head;
                free_head, free_count = .{ obj, free_count + 1 };
                return;
            }
            a.destroy(obj);
        }

        pub fn cleanup(a: std.mem.Allocator) void {
            while (free_head) |h| {
                free_head = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                a.destroy(@as(*ValueNanbox.SliceObj, @ptrCast(@alignCast(h))));
            }
            free_count = 0;
        }
    };

    pub fn RtSlabPool(comptime T: type, comptime max_mag: usize) type {
        return struct {
            var head: ?*anyopaque = null;
            var count: usize = 0;
            pub inline fn alloc(a: std.mem.Allocator, val: T) *T {
                const o: *T = if (head) |h| blk: {
                    const next = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                    head = next;
                    count -= 1;
                    break :blk @ptrCast(@alignCast(h));
                } else a.create(T) catch @panic("out of memory");
                o.* = val;
                return o;
            }
            pub inline fn recycle(a: std.mem.Allocator, o: *T) void {
                if (count < max_mag) {
                    const slot: *?*anyopaque = @ptrCast(@alignCast(o));
                    slot.* = head;
                    head = o;
                    count += 1;
                    return;
                }
                a.destroy(o);
            }

            pub fn cleanup(a: std.mem.Allocator) void {
                while (head) |h| {
                    const next = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                    head = next;
                    a.destroy(@as(*T, @ptrCast(@alignCast(h))));
                }
                count = 0;
            }
        };
    }

    const static_pool_cap: usize = 16384;
    const static_hash_cap: usize = 32768;
    const static_probe_limit: usize = 64;
    var static_pool: [static_pool_cap]ValueNanbox.StaticStr = undefined;
    var static_hash: [static_hash_cap]u16 = @splat(0);
    var static_count: usize = 0;

    pub fn internStatic(s: []const u8) ?*const ValueNanbox.StaticStr {
        const ptr_addr: u64 = @intFromPtr(s.ptr);
        const len_u64: u64 = @intCast(s.len);
        const mix = (ptr_addr *% 0x9e37_79b9_7f4a_7c15) ^ (len_u64 *% 0xbf58_476d_1ce4_e5b9);
        const mask = static_hash_cap - 1;
        var slot: usize = @intCast((mix ^ (mix >> 32)) & mask);

        var probe: usize = 0;
        while (probe < static_probe_limit) : (probe += 1) {
            const hash_entry = static_hash[slot];
            if (hash_entry == 0) {
                if (static_count >= static_pool_cap) return null;
                const idx = static_count;
                static_count += 1;
                static_pool[idx] = .{ .ptr = s.ptr, .len = s.len };
                static_hash[slot] = @intCast(idx + 1);
                return &static_pool[idx];
            }

            const existing = &static_pool[hash_entry - 1];
            if (existing.ptr == s.ptr and existing.len == s.len) {
                return existing;
            }

            slot = (slot + 1) & mask;
        }

        return null;
    }
    // @jex-rt:end
};

pub const ONE_BYTE = ValueNanbox.ONE_BYTE;
pub const TWO_ASCII = ValueNanbox.TWO_ASCII;
pub const StaticStr = ValueNanbox.StaticStr;
pub const SliceObj = ValueNanbox.SliceObj;
pub const SlicePool = ValueNanbox.SlicePool;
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

const _nb_str = @import("value-nanbox-str.zig");
pub const STATIC_IMMORTAL = _nb_str.STATIC_IMMORTAL;
pub const CallableObj = _nb_str.CallableObj;
pub const CallablePool = _nb_str.CallablePool;
pub const HeapCallable = _nb_str.HeapCallable;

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
        if (a.isHeapStr() and b.isHeapStr()) return std.mem.eql(u8, a.asHeapStr().bytes(), b.asHeapStr().bytes());
        return false;
    }
};
comptime {
    if (@sizeOf(NanValue) != 8) @compileError("NanValue must be exactly 8 bytes");
    if (@alignOf(NanValue) != 8) @compileError("NanValue must be 8-byte aligned");

    if (@sizeOf(SliceObj) != 32) @compileError("SliceObj must be exactly 32 bytes");

    if (@sizeOf(CallableObj) != 32) @compileError("CallableObj must be exactly 32 bytes");
}
