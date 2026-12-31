// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Class = _zls.Class;
const Frame = _zls.Frame;
const PropIndex = _zls.PropIndex;
const V = _zls.V;
// @jex-zls:end
pub const StubCache = struct {
    const empty: u32 = std.math.maxInt(u32);
    const absent_slot: u32 = std.math.maxInt(u32);
    const Entry = struct { shape: u32 = empty, epoch: u32 = 0, slot: u32 = 0, can_set: bool = true, key: []const u8 = &.{}, code: ?*const fn (Frame) V = null };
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

    inline fn matchKey(e: Entry, shape: u32, key: []const u8) bool {
        return e.shape == shape and e.key.len == key.len and (e.key.ptr == key.ptr or std.mem.eql(u8, e.key, key));
    }

    inline fn getPropEntry(shape: u32, key: []const u8, ep: u32, require_set: bool, neg_ep: u32) ?Entry {
        const h = hash(shape, key);
        const e1 = prop_p[h & 1023];
        if (matchKey(e1, shape, key)) {
            if (e1.slot == absent_slot) {
                return if (!require_set and neg_ep != 0 and e1.epoch == neg_ep) e1 else null;
            }
            if (e1.epoch == ep and (!require_set or e1.can_set)) return e1;
        }
        const e2 = prop_s[(h >> 10) & 255];
        if (matchKey(e2, shape, key)) {
            if (e2.slot == absent_slot) {
                return if (!require_set and neg_ep != 0 and e2.epoch == neg_ep) e2 else null;
            }
            if (e2.epoch == ep and (!require_set or e2.can_set)) return e2;
        }
        return null;
    }

    fn putProp(shape: u32, key: []const u8, ep: u32, slot: u32, can_set: bool) void {
        if (shape == 0 or shape == empty) return;
        const h = hash(shape, key);
        const p = &prop_p[h & 1023];
        if (p.shape != empty and !match(p.*, shape, ep, key)) {
            prop_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        }
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .can_set = can_set, .key = key, .code = null };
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
        if (p.shape != empty and !match(p.*, shape, ep, key)) {
            meth_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        }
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
    const absent_slot: u32 = std.math.maxInt(u32);
    shapes: [8]u32 = @splat(empty),
    slots: [8]u32 = @splat(0),
    epoch: u32 = 0,
    pos_epoch: u32 = 0,
    can_set_mask: u8 = 0,
    next: u8 = 0,
    w_from: u32 = 0,
    w_to: u32 = 0,
    w_slot: u32 = 0,
    w_epoch: u32 = 0,

    inline fn lookupIdx(self: *const PropIC, shape: u32) ?usize {
        inline for (0..8) |i| if (self.shapes[i] == shape) return i;
        return null;
    }

    fn clearPositive(self: *PropIC) void {
        inline for (0..8) |i| if (self.slots[i] != absent_slot) {
            self.shapes[i] = empty;
            self.slots[i] = 0;
        };
        self.can_set_mask = 0;
    }

    inline fn lookupOrStub(self: *PropIC, shape: u32, key: []const u8, require_set: bool, neg_ep: u32) ?u32 {
        const ep = StubCache.curEpoch();
        if (self.shapes[0] == shape) {
            const sl0 = self.slots[0];
            if (sl0 != absent_slot) {
                if (self.pos_epoch == ep and (!require_set or (self.can_set_mask & 1) != 0)) {
                    return sl0;
                }
                return null;
            }
            return if (!require_set and neg_ep != 0 and self.epoch == neg_ep) absent_slot else null;
        }
        if (self.lookupIdx(shape)) |i| {
            const sl = self.slots[i];
            if (sl == absent_slot) {
                return if (!require_set and neg_ep != 0 and self.epoch == neg_ep) absent_slot else null;
            }
            return if (self.pos_epoch == ep and (!require_set or (self.can_set_mask & (@as(u8, 1) << @intCast(i))) != 0)) sl else null;
        }
        const e = StubCache.getPropEntry(shape, key, ep, require_set, neg_ep) orelse return null;
        if (e.slot == absent_slot) {
            if (require_set or neg_ep == 0) return null;
            if (self.epoch != neg_ep) {
                self.clearAbsent();
                self.epoch = neg_ep;
            }
            self.record(shape, absent_slot, false);
            return absent_slot;
        }
        if (self.pos_epoch != ep) {
            self.clearPositive();
            self.pos_epoch = ep;
        }
        self.record(shape, e.slot, e.can_set);
        return e.slot;
    }

    fn clearAbsent(self: *PropIC) void {
        inline for (0..8) |i| if (self.slots[i] == absent_slot) {
            self.shapes[i] = empty;
            self.slots[i] = 0;
        };
    }

    fn recordAbsent(self: *PropIC, shape: u32, key: []const u8, neg_ep: u32) void {
        if (shape == 0 or shape == empty or neg_ep == 0) return;
        if (self.epoch != neg_ep) {
            self.clearAbsent();
            self.epoch = neg_ep;
        }
        self.record(shape, absent_slot, false);
        StubCache.putProp(shape, key, neg_ep, absent_slot, false);
    }

    fn recordTransition(self: *PropIC, from: u32, to: u32, slot: u32, ep: u32) void {
        if (from == 0 or to == 0 or from == empty or to == empty) return;
        self.w_from = from;
        self.w_to = to;
        self.w_slot = slot;
        self.w_epoch = ep;
    }

    fn recordKey(self: *PropIC, shape: u32, slot: u32, key: []const u8, can_set: bool) void {
        const ep = StubCache.curEpoch();
        if (self.pos_epoch != ep) {
            self.clearPositive();
            self.pos_epoch = ep;
        }
        self.record(shape, slot, can_set);
        StubCache.putProp(shape, key, ep, slot, can_set);
    }

    fn record(self: *PropIC, shape: u32, slot: u32, can_set: bool) void {
        if (shape == 0 or shape == empty) return;
        inline for (0..8) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i] = shape;
            self.slots[i] = slot;
            const bit: u8 = @as(u8, 1) << @intCast(i);
            self.can_set_mask = if (can_set and slot != absent_slot) (self.can_set_mask | bit) else (self.can_set_mask & ~bit);
            return;
        };
        const v: usize = self.next & 7;
        self.next +%= 1;
        self.shapes[v] = shape;
        self.slots[v] = slot;
        const bit: u8 = @as(u8, 1) << @intCast(v);
        self.can_set_mask = if (can_set and slot != absent_slot) (self.can_set_mask | bit) else (self.can_set_mask & ~bit);
    }

    pub inline fn getStrNumIC(base: V, ic: *PropIC) ?f64 {
        if (!base.isCol()) return null;
        const c = base.asCol();
        const s = c.shape_id;
        const ep = StubCache.curEpoch();
        if (s == ic.shapes[0] and ic.pos_epoch == ep and ic.slots[0] != absent_slot) {
            const v = c.items[ic.slots[0]];
            if (v.isNum()) return v.asNum();
            return null;
        }
        if (ic.pos_epoch != ep) return null;
        inline for (1..8) |k| {
            if (s == ic.shapes[k] and ic.slots[k] != absent_slot) {
                const v = c.items[ic.slots[k]];
                if (v.isNum()) return v.asNum();
                return null;
            }
        }
        return null;
    }

    pub inline fn setStrNumIC(base: V, ic: *PropIC, num_val: f64) bool {
        if (!base.isCol()) return false;
        const c = base.asCol();
        if (c.is_frozen) return false;
        const s = c.shape_id;
        const ep = StubCache.curEpoch();
        if (s == ic.shapes[0] and ic.pos_epoch == ep and (ic.can_set_mask & 1) != 0) {
            const slot = ic.slots[0];
            const nv = V.makeNum(num_val);
            if (!use_arc or c.items[slot].isNum()) {
                c.items[slot] = nv;
            } else {
                c.items[slot].replace(nv);
            }
            return true;
        }
        if (ic.pos_epoch != ep) return false;
        inline for (1..8) |k| {
            if (s == ic.shapes[k] and (ic.can_set_mask & (@as(u8, 1) << @intCast(k))) != 0) {
                const slot = ic.slots[k];
                const nv = V.makeNum(num_val);
                if (!use_arc or c.items[slot].isNum()) {
                    c.items[slot] = nv;
                } else {
                    c.items[slot].replace(nv);
                }
                return true;
            }
        }
        return false;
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
