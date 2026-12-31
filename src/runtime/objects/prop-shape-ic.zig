// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Class = _zls.Class;
const Frame = _zls.Frame;
const PropIndex = _zls.PropIndex;
const V = _zls.V;
// @jex-zls:end
pub const StubCache = struct {
    const empty: u32 = std.math.maxInt(u32);
    const Entry = struct { shape: u32 = empty, epoch: u32 = 0, slot: u32 = 0, key: []const u8 = &.{}, code: ?*const fn (Frame) V = null };
    var prop_p: [1024]Entry = @splat(.{});
    var prop_s: [256]Entry = @splat(.{});
    var meth_p: [1024]Entry = @splat(.{});
    var meth_s: [256]Entry = @splat(.{});
    inline fn curEpoch() u32 {
        return if (comptime @hasDecl(Class, "proto_epoch")) Class.proto_epoch else 1;
    }
    inline fn hash(shape: u32, key: []const u8) usize {
        return (shape *% 2654435761) ^ PropIndex.hashKey(key);
    }
    inline fn match(e: Entry, shape: u32, ep: u32, key: []const u8) bool {
        return e.shape == shape and e.epoch == ep and e.key.len == key.len and (e.key.ptr == key.ptr or std.mem.eql(u8, e.key, key));
    }
    inline fn getProp(shape: u32, key: []const u8, ep: u32) ?u32 {
        const h = hash(shape, key);
        const e1 = prop_p[h & 1023];
        if (match(e1, shape, ep, key)) return e1.slot;
        const e2 = prop_s[(h >> 10) & 255];
        return if (match(e2, shape, ep, key)) e2.slot else null;
    }
    fn putProp(shape: u32, key: []const u8, ep: u32, slot: u32) void {
        if (shape == 0 or shape == empty) return;
        const h = hash(shape, key);
        const p = &prop_p[h & 1023];
        if (p.shape != empty and !match(p.*, shape, ep, key)) prop_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .key = key, .code = null };
    }
    inline fn getMeth(shape: u32, key: []const u8, ep: u32) ?Entry {
        const h = hash(shape, key);
        const e1 = meth_p[h & 1023];
        if (match(e1, shape, ep, key)) return e1;
        const e2 = meth_s[(h >> 10) & 255];
        return if (match(e2, shape, ep, key)) e2 else null;
    }
    fn putMeth(shape: u32, key: []const u8, ep: u32, slot: u32, code: ?*const fn (Frame) V) void {
        if (shape == 0 or shape == empty) return;
        const h = hash(shape, key);
        const p = &meth_p[h & 1023];
        if (p.shape != empty and !match(p.*, shape, ep, key)) meth_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .key = key, .code = code };
    }
    fn cleanup() void {
        @memset(&prop_p, Entry{});
        @memset(&prop_s, Entry{});
        @memset(&meth_p, Entry{});
        @memset(&meth_s, Entry{});
    }
};
pub const PropIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    shapes: [4]u32 = @splat(empty),
    slots: [4]u32 = @splat(0),
    next: u8 = 0,
    inline fn lookup(self: *const PropIC, shape: u32) ?u32 {
        inline for (0..4) |i| if (self.shapes[i] == shape) return self.slots[i];
        return null;
    }
    inline fn lookupOrStub(self: *PropIC, shape: u32, key: []const u8) ?u32 {
        if (self.lookup(shape)) |sl| return sl;
        const sl = StubCache.getProp(shape, key, StubCache.curEpoch()) orelse return null;
        self.record(shape, sl);
        return sl;
    }
    fn recordKey(self: *PropIC, shape: u32, slot: u32, key: []const u8) void {
        self.record(shape, slot);
        StubCache.putProp(shape, key, StubCache.curEpoch(), slot);
    }
    fn record(self: *PropIC, shape: u32, slot: u32) void {
        if (shape == 0 or shape == empty) return;
        inline for (0..4) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i] = shape;
            self.slots[i] = slot;
            return;
        };
        const v: usize = self.next & 3;
        self.next +%= 1;
        self.shapes[v] = shape;
        self.slots[v] = slot;
    }
};
pub const MethodIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    shapes: [4]u32 = @splat(empty),
    slots: [4]u32 = @splat(0),
    codes: [4]?*const fn (Frame) V = @splat(null),
    epoch: u32 = 0,
    next: u8 = 0,
    inline fn lookup(self: *const MethodIC, shape: u32, ep: u32) ?usize {
        if (self.epoch != ep) return null;
        inline for (0..4) |i| if (self.shapes[i] == shape) return i;
        return null;
    }
    fn record(self: *MethodIC, shape: u32, slot_idx: u32, code: ?*const fn (Frame) V, ep: u32) void {
        if (shape == 0 or shape == empty) return;
        if (self.epoch != ep) {
            self.shapes = @splat(empty);
            self.epoch = ep;
        }
        inline for (0..4) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i] = shape;
            self.slots[i] = slot_idx;
            self.codes[i] = code;
            return;
        };
        const v: usize = self.next & 3;
        self.next +%= 1;
        self.shapes[v] = shape;
        self.slots[v] = slot_idx;
        self.codes[v] = code;
    }
};
