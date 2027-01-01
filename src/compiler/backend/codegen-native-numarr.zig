// Unboxed numeric array runtime helper template emission.
const std = @import("std");
const WriteError = std.Io.Writer.Error;

pub fn emitNumArrHelper(out: *std.Io.Writer) WriteError!void {
    try out.writeAll(
        \\    const NumArr = struct {
        \\        const Extra = struct { k: f64, v: f64 };
        \\        ptr: [*]f64 = undefined,
        \\        len: u32 = 0,
        \\        dense_len: u32 = 0,
        \\        cap: u32 = 0,
        \\        holes: ?[]u64 = null,
        \\        extra: std.ArrayList(Extra) = .empty,
    );

    try out.writeAll(
        \\        fn initFilled(n: u32, val: f64) NumArr {
        \\            if (n == 0) return .{};
        \\            const mem = allocator.alloc(f64, n) catch @panic("out of memory");
        \\            @memset(mem, val);
        \\            return .{ .ptr = mem.ptr, .len = n, .dense_len = n, .cap = n };
        \\        }
    );

    try out.writeAll(
        \\        fn fill(self: *NumArr, val: f64) void {
        \\            if (self.len > 0) @memset(self.ptr[0..self.len], val);
        \\            if (self.holes) |h| {
        \\                @memset(h, 0);
        \\                self.dense_len = self.len;
        \\            }
        \\        }
    );

    try out.writeAll(
        \\        fn deinit(self: *NumArr) void {
        \\            if (self.cap > 0) allocator.free(self.ptr[0..self.cap]);
        \\            if (self.holes) |h| allocator.free(h);
        \\            self.extra.deinit(allocator);
        \\            self.* = .{};
        \\        }
    );

    try out.writeAll(
        \\        fn grow(self: *NumArr, min_cap: u32) void {
        \\            @branchHint(.cold);
        \\            var nc: u32 = if (self.cap == 0) 8 else self.cap * 2;
        \\            while (nc < min_cap) nc *= 2;
        \\            const mem = allocator.alloc(f64, nc) catch @panic("out of memory");
        \\            if (self.len > 0) @memcpy(mem[0..self.len], self.ptr[0..self.len]);
        \\            if (self.cap > 0) allocator.free(self.ptr[0..self.cap]);
        \\            self.ptr = mem.ptr;
        \\            self.cap = nc;
        \\        }
    );

    try out.writeAll(
        \\        inline fn isHole(self: *const NumArr, i: usize) bool {
        \\            const h = self.holes orelse return false;
        \\            const w = i >> 6;
        \\            return w < h.len and ((h[w] >> @as(u6, @truncate(i))) & 1) != 0;
        \\        }
    );

    try out.writeAll(
        \\        fn clearHole(self: *NumArr, i: usize) void {
        \\            if (self.holes) |h| {
        \\                const w = i >> 6;
        \\                if (w < h.len) h[w] &= ~(@as(u64, 1) << @as(u6, @truncate(i)));
        \\            }
        \\        }
    );

    try out.writeAll(
        \\        fn setHoles(self: *NumArr, from: usize, to: usize) void {
        \\            @branchHint(.cold);
        \\            const need = (to + 63) >> 6;
        \\            if (self.holes == null or self.holes.?.len < need) {
        \\                const nw = @max(need, if (self.holes) |h| h.len * 2 else 4);
        \\                const mem = allocator.alloc(u64, nw) catch @panic("out of memory");
        \\                @memset(mem, 0);
        \\                if (self.holes) |old| {
        \\                    @memcpy(mem[0..old.len], old);
        \\                    allocator.free(old);
        \\                }
        \\                self.holes = mem;
        \\            }
        \\            self.dense_len = 0;
        \\            const h = self.holes.?;
        \\            var j = from;
        \\            while (j < to) : (j += 1) h[j >> 6] |= (@as(u64, 1) << @as(u6, @truncate(j)));
        \\        }
    );

    try out.writeAll(
        \\        inline fn sameKey(a: f64, b: f64) bool {
        \\            return a == b or (std.math.isNan(a) and std.math.isNan(b));
        \\        }
    );

    try out.writeAll(
        \\        fn getSlow(self: *const NumArr, idx_f: f64) V {
        \\            @branchHint(.cold);
        \\            if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.len))) {
        \\                const i: usize = @intCast(@as(i64, @intFromFloat(idx_f)));
        \\                if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) {
        \\                    return if (self.isHole(i)) .undef else num(self.ptr[i]);
        \\                }
        \\            }
        \\            for (self.extra.items) |it| if (sameKey(it.k, idx_f)) return num(it.v);
        \\            return .undef;
        \\        }
    );

    try out.writeAll(
        \\        fn getF64Slow(self: *const NumArr, idx_f: f64) f64 {
        \\            @branchHint(.cold);
        \\            const v = self.getSlow(idx_f);
        \\            return if (v.isNum()) v.asNum() else std.math.nan(f64);
        \\        }
    );

    try out.writeAll(
        \\        inline fn getF64(self: *const NumArr, idx_f: f64) f64 {
        \\            if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) {
        \\                const i: usize = @intCast(@as(i64, @intFromFloat(idx_f)));
        \\                if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) return self.ptr[i];
        \\            }
        \\            return @call(.never_inline, getF64Slow, .{ self, idx_f });
        \\        }
    );

    try out.writeAll(
        \\        inline fn getF64I32(self: *const NumArr, idx: i32) f64 {
        \\            const u: u32 = @bitCast(idx);
        \\            if (u < self.dense_len) return self.ptr[u];
        \\            return @call(.never_inline, getF64Slow, .{ self, @as(f64, @floatFromInt(idx)) });
        \\        }
    );

    try out.writeAll(
        \\        inline fn getF64U32(self: *const NumArr, idx: u32) f64 {
        \\            if (idx < self.dense_len) return self.ptr[idx];
        \\            return @call(.never_inline, getF64Slow, .{ self, @as(f64, @floatFromInt(idx)) });
        \\        }
    );

    try out.writeAll(
        \\        inline fn getV(self: *const NumArr, idx_f: f64) V {
        \\            if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) {
        \\                const i: usize = @intCast(@as(i64, @intFromFloat(idx_f)));
        \\                if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) {
        \\                    return num(self.ptr[i]);
        \\                }
        \\            }
        \\            return @call(.never_inline, getSlow, .{ self, idx_f });
        \\        }
    );

    try out.writeAll(
        \\        inline fn getVI32(self: *const NumArr, idx: i32) V {
        \\            const u: u32 = @bitCast(idx);
        \\            if (u < self.dense_len) return num(self.ptr[u]);
        \\            return @call(.never_inline, getSlow, .{ self, @as(f64, @floatFromInt(idx)) });
        \\        }
    );

    try out.writeAll(
        \\        inline fn getVU32(self: *const NumArr, idx: u32) V {
        \\            if (idx < self.dense_len) return num(self.ptr[idx]);
        \\            return @call(.never_inline, getSlow, .{ self, @as(f64, @floatFromInt(idx)) });
        \\        }
    );

    try out.writeAll(
        \\        fn setSlow(self: *NumArr, idx_f: f64, val: f64) void {
        \\            @branchHint(.cold);
        \\            if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 1_048_576.0) {
        \\                const i: u32 = @intCast(@as(i64, @intFromFloat(idx_f)));
        \\                if (i < self.len) {
        \\                    self.ptr[i] = val;
        \\                    self.clearHole(i);
        \\                    return;
        \\                }
        \\                if (i >= self.cap) self.grow(i + 1);
        \\                if (i > self.len) self.setHoles(self.len, i);
        \\                self.clearHole(i);
        \\                self.ptr[i] = val;
        \\                self.len = i + 1;
        \\                if (self.holes == null) self.dense_len = self.len;
        \\                return;
        \\            }
        \\            for (self.extra.items) |*it| if (sameKey(it.k, idx_f)) {
        \\                it.v = val;
        \\                return;
        \\            };
        \\            self.extra.append(allocator, .{ .k = idx_f, .v = val }) catch @panic("out of memory");
        \\        }
    );

    try out.writeAll(
        \\        inline fn setNum(self: *NumArr, idx_f: f64, val: f64) void {
        \\            if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) {
        \\                const i: usize = @intCast(@as(i64, @intFromFloat(idx_f)));
        \\                if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) {
        \\                    self.ptr[i] = val;
        \\                    return;
        \\                }
        \\            }
        \\            @call(.never_inline, setSlow, .{ self, idx_f, val });
        \\        }
    );

    try out.writeAll(
        \\        inline fn setI32(self: *NumArr, idx: i32, val: f64) void {
        \\            const u: u32 = @bitCast(idx);
        \\            if (u < self.dense_len) {
        \\                self.ptr[u] = val;
        \\                return;
        \\            }
        \\            @call(.never_inline, setSlow, .{ self, @as(f64, @floatFromInt(idx)), val });
        \\        }
    );

    try out.writeAll(
        \\        inline fn setU32(self: *NumArr, idx: u32, val: f64) void {
        \\            if (idx < self.dense_len) {
        \\                self.ptr[idx] = val;
        \\                return;
        \\            }
        \\            @call(.never_inline, setSlow, .{ self, @as(f64, @floatFromInt(idx)), val });
        \\        }
        \\        inline fn push1(self: *NumArr, val: f64) f64 {
        \\            if (self.len == self.cap) self.grow(self.len + 1);
        \\            const i = self.len;
        \\            self.ptr[i] = val;
        \\            self.len = i + 1;
        \\            if (self.holes == null) self.dense_len = self.len else self.clearHole(i);
        \\            return @floatFromInt(self.len);
        \\        }
        \\        fn pushSlice(self: *NumArr, vals: []const f64) f64 {
        \\            const n: u32 = @intCast(vals.len);
        \\            if (self.len + n > self.cap) self.grow(self.len + n);
        \\            const st = self.len;
        \\            @memcpy(self.ptr[st .. st + n], vals);
        \\            self.len = st + n;
        \\            if (self.holes == null) self.dense_len = self.len else {
        \\                var j: usize = st;
        \\                while (j < self.len) : (j += 1) self.clearHole(j);
        \\            }
        \\            return @floatFromInt(self.len);
        \\        }
        \\        inline fn popV(self: *NumArr) V {
        \\            if (self.len == 0) return .undef;
        \\            self.len -= 1;
        \\            if (self.holes == null) {
        \\                self.dense_len = self.len;
        \\                return num(self.ptr[self.len]);
        \\            }
        \\            if (self.isHole(self.len)) {
        \\                self.clearHole(self.len);
        \\                return .undef;
        \\            }
        \\            return num(self.ptr[self.len]);
        \\        }
        \\        inline fn popF64(self: *NumArr) f64 {
        \\            if (self.len == 0) return std.math.nan(f64);
        \\            self.len -= 1;
        \\            if (self.holes == null) {
        \\                self.dense_len = self.len;
        \\                return self.ptr[self.len];
        \\            }
        \\            if (self.isHole(self.len)) {
        \\                self.clearHole(self.len);
        \\                return std.math.nan(f64);
        \\            }
        \\            return self.ptr[self.len];
        \\        }
        \\    };
        \\
    );
}
