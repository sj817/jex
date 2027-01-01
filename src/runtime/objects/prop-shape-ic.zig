// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const PropIndex = _zls.PropIndex;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
// @jex-zls:end
pub const StubCache = struct {
    const empty: u32 = std.math.maxInt(u32);
    pub const absent_slot: u32 = 0xFFFF_FFFE;
    const Entry = struct { shape: u32 = empty, epoch: u32 = 0, slot: u32 = 0, can_set: bool = true, key: []const u8 = &.{}, code: ?*const fn (Frame) V = null };
    var prop_p: [1024]Entry = @splat(.{});
    var prop_s: [256]Entry = @splat(.{});
    var meth_p: [1024]Entry = @splat(.{});
    var meth_s: [256]Entry = @splat(.{});

    pub inline fn curEpoch() u32 {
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
            if (e1.slot == absent_slot) return if (!require_set and neg_ep != 0 and e1.epoch == neg_ep) e1 else null;
            if (e1.epoch == ep and (!require_set or e1.can_set)) return e1;
        }
        const e2 = prop_s[(h >> 10) & 255];
        if (matchKey(e2, shape, key)) {
            if (e2.slot == absent_slot) return if (!require_set and neg_ep != 0 and e2.epoch == neg_ep) e2 else null;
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
    pub const absent_slot: u32 = 0xFFFF_FFFE;
    const InlineNode4 = struct { col: Collection, tail: [4]V, slab: *anyopaque, slot_idx: u8 };
    const InlineNode8 = struct { col: Collection, tail: [8]V, slab: *anyopaque, slot_idx: u8 };
    const InlineNode16 = struct { col: Collection, tail: [16]V, slab: *anyopaque, slot_idx: u8 };
    pub const inline_tail_off: usize = @offsetOf(InlineNode4, "tail") - @offsetOf(InlineNode4, "col");

    comptime {
        if (inline_tail_off != @offsetOf(InlineNode8, "tail") - @offsetOf(InlineNode8, "col") or inline_tail_off != @offsetOf(InlineNode16, "tail") - @offsetOf(InlineNode16, "col") or (inline_tail_off % @alignOf(V)) != 0) @compileError("InlineNode tail offset mismatch");
    }

    pub inline fn slotAt(c: *const Collection, sl: u32) V {
        if (c.inline_attached) return @as([*]const V, @ptrCast(@alignCast(@as([*]const u8, @ptrCast(c)) + inline_tail_off)))[sl];
        return c.items[sl];
    }

    pub inline fn slotMutAt(c: *Collection, sl: u32) *V {
        if (c.inline_attached) return &@as([*]V, @ptrCast(@alignCast(@as([*]u8, @ptrCast(c)) + inline_tail_off)))[sl];
        return &c.items[sl];
    }
    shapes: [8]u32 align(32) = @splat(empty),
    slots: [8]u32 = @splat(0),
    epoch: u32 = 0,
    pos_epoch: u32 = 0,
    mono_shape: u32 = 0,
    can_set_mask: u8 = 0,
    mono_poly: bool = false,
    next: u8 = 0,
    w_from: [8]u32 = @splat(0),
    w_to: [8]u32 = @splat(0),
    w_slot: [8]u32 = @splat(0),
    w_epoch: u32 = 0,
    w_next: u8 = 0,

    inline fn lookupIdx(self: *const PropIC, shape: u32) ?usize {
        const v_shapes: @Vector(8, u32) = self.shapes;
        const mask: u8 = @bitCast(v_shapes == @as(@Vector(8, u32), @splat(shape)));
        return if (mask != 0) @ctz(mask) else null;
    }

    fn clearPositive(self: *PropIC) void {
        inline for (0..8) |i| if (self.slots[i] != absent_slot) {
            self.shapes[i], self.slots[i] = .{ empty, 0 };
        };
        self.mono_shape, self.mono_poly, self.can_set_mask = .{ 0, false, 0 };
    }

    inline fn lookupOrStub(self: *PropIC, shape: u32, key: []const u8, require_set: bool, neg_ep: u32) ?u32 {
        const ep = StubCache.curEpoch();
        if (self.lookupIdx(shape)) |i| {
            const sl = self.slots[i];
            if (sl == absent_slot) return if (!require_set and neg_ep != 0 and self.epoch == neg_ep) absent_slot else null;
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
            @branchHint(.unlikely);
            self.clearPositive();
            self.pos_epoch = ep;
        }
        self.record(shape, e.slot, e.can_set);
        return e.slot;
    }

    fn clearAbsent(self: *PropIC) void {
        inline for (0..8) |i| if (self.slots[i] == absent_slot) {
            self.shapes[i], self.slots[i] = .{ empty, 0 };
        };
    }

    fn recordAbsent(self: *PropIC, shape: u32, key: []const u8, neg_ep: u32) void {
        if (shape == 0 or shape == empty or neg_ep == 0) return;
        if (self.epoch != neg_ep) {
            self.clearAbsent();
            self.epoch = neg_ep;
        }
        if (self.pos_epoch == 0) self.pos_epoch = StubCache.curEpoch();
        self.record(shape, absent_slot, false);
        StubCache.putProp(shape, key, neg_ep, absent_slot, false);
    }

    pub inline fn lookupTransition(self: *const PropIC, shape: u32, ep: u32) ?usize {
        if (self.w_epoch != ep or shape == 0) return null;
        const v_from: @Vector(8, u32) = self.w_from;
        const mask: u8 = @bitCast(v_from == @as(@Vector(8, u32), @splat(shape)));
        return if (mask != 0) @ctz(mask) else null;
    }

    fn recordTransition(self: *PropIC, from: u32, to: u32, slot: u32, ep: u32) void {
        if (from == 0 or to == 0 or from == empty or to == empty) return;
        if (self.w_epoch != ep) {
            self.w_from, self.w_to, self.w_slot, self.w_epoch = .{ @splat(0), @splat(0), @splat(0), ep };
        }
        inline for (0..8) |i| if (self.w_from[i] == 0 or self.w_from[i] == from) {
            self.w_from[i], self.w_to[i], self.w_slot[i] = .{ from, to, slot };
            return;
        };
        const v: usize = self.w_next & 7;
        self.w_next +%= 1;
        self.w_from[v], self.w_to[v], self.w_slot[v] = .{ from, to, slot };
    }

    fn recordKey(self: *PropIC, shape: u32, slot: u32, key: []const u8, can_set: bool) void {
        const ep = StubCache.curEpoch();
        if (self.pos_epoch != ep) {
            @branchHint(.unlikely);
            self.clearPositive();
            self.pos_epoch = ep;
        }
        self.record(shape, slot, can_set);
        StubCache.putProp(shape, key, ep, slot, can_set);
    }

    inline fn noteMono(self: *PropIC, shape: u32, idx: usize) void {
        if (idx == 0 and !self.mono_poly and (self.mono_shape == 0 or self.mono_shape == shape)) self.mono_shape = shape else if (self.mono_shape != shape or idx != 0) {
            self.mono_shape, self.mono_poly = .{ 0, true };
        }
    }

    fn record(self: *PropIC, shape: u32, slot: u32, can_set: bool) void {
        if (shape == 0 or shape == empty) return;
        inline for (0..8) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i], self.slots[i] = .{ shape, slot };
            self.noteMono(shape, i);
            const bit: u8 = @as(u8, 1) << @intCast(i);
            self.can_set_mask = if (can_set and slot != absent_slot) (self.can_set_mask | bit) else (self.can_set_mask & ~bit);
            return;
        };
        const v: usize = self.next & 7;
        self.next +%= 1;
        self.shapes[v], self.slots[v] = .{ shape, slot };
        self.noteMono(shape, v);
        const bit: u8 = @as(u8, 1) << @intCast(v);
        self.can_set_mask = if (can_set and slot != absent_slot) (self.can_set_mask | bit) else (self.can_set_mask & ~bit);
    }

    pub inline fn eqlStrLit(comptime lit: []const u8, b: []const u8) bool {
        if (comptime lit.len == 0) return b.len == 0;
        if (b.len != lit.len) return false;
        if (comptime lit.len == 1) return b[0] == lit[0];
        if (comptime lit.len == 2) return std.mem.readInt(u16, b[0..2], .little) == std.mem.readInt(u16, lit[0..2], .little);
        if (comptime lit.len == 3) return (b[0] == lit[0]) and (b[1] == lit[1]) and (b[2] == lit[2]);
        if (comptime lit.len == 4) return std.mem.readInt(u32, b[0..4], .little) == std.mem.readInt(u32, lit[0..4], .little);
        if (comptime lit.len == 8) return std.mem.readInt(u64, b[0..8], .little) == std.mem.readInt(u64, lit[0..8], .little);
        if (comptime lit.len <= 8) {
            var ok = true;
            inline for (0..lit.len) |i| ok = ok and (b[i] == lit[i]);
            return ok;
        }
        return std.mem.eql(u8, b, lit);
    }

    pub inline fn lookupPosEpoch(self: *const PropIC, shape: u32, ep: u32) ?u32 {
        if (shape == 0 or shape == ShapeTable.dict_shape or self.pos_epoch != ep) return null;
        const mask: u8 = @bitCast(@as(@Vector(8, u32), self.shapes) == @as(@Vector(8, u32), @splat(shape)));
        if (mask == 0) return null;
        const sl = self.slots[@ctz(mask)];
        return if (sl == absent_slot) null else sl;
    }
    pub inline fn lookupPos(self: *const PropIC, shape: u32) ?u32 {
        return self.lookupPosEpoch(shape, StubCache.curEpoch());
    }

    pub inline fn eqlStrLitVal(comptime lit: []const u8, sv: V, lit_v: V) bool {
        if (sv.bits == lit_v.bits) return true;
        if (!sv.isStr()) return false;
        if ((comptime (lit.len == 0 or lit.len == 1 or (lit.len == 2 and lit[0] < 128 and lit[1] < 128))) and sv.tag16() >= V.TAG_EMPTY_STR) return false;
        return eqlStrLit(lit, sv.asStr().bytes);
    }

    pub inline fn getStrNumICEpoch(base: V, ic: *PropIC, ep: u32) ?f64 {
        if (!base.isCol()) return null;
        const c = base.asCol();
        const v = slotAt(c, ic.lookupPosEpoch(c.shape_id, ep) orelse return null);
        return if (v.isNum()) v.asNum() else null;
    }
    pub inline fn getStrNumIC(base: V, ic: *PropIC) ?f64 {
        return getStrNumICEpoch(base, ic, StubCache.curEpoch());
    }

    pub inline fn setStrNumIC(base: V, ic: *PropIC, num_val: f64) bool {
        if (!base.isCol()) return false;
        const c = base.asCol();
        if (c.is_frozen) return false;
        const s = c.shape_id;
        const ep = StubCache.curEpoch();
        if (ic.pos_epoch == ep and s != 0 and s != ShapeTable.dict_shape) {
            const v_shapes: @Vector(8, u32) = ic.shapes;
            const mask: u8 = @bitCast(v_shapes == @as(@Vector(8, u32), @splat(s)));
            const hit = mask & ic.can_set_mask;
            if (hit != 0) {
                const dst = slotMutAt(c, ic.slots[@ctz(hit)]);
                const nv = V.makeNum(num_val);
                if (!use_arc or dst.isNum()) dst.* = nv else dst.replace(nv);
                return true;
            }
        }
        if (Collection.use_dense_vals and c.isDense() and !c.is_sealed and c.is_extensible and !c.has_proto and !c.has_accessor) {
            if (ic.lookupTransition(s, ep)) |ti| {
                const ws = ic.w_slot[ti];
                if (c.items.len == ws and ws < c.cap) {
                    c.items = c.items.ptr[0 .. ws + 1];
                    c.items[ws] = V.makeNum(num_val);
                    c.shape_id = ic.w_to[ti];
                    return true;
                }
            }
        }
        return false;
    }

    pub inline fn propEqStrLitIC(base: V, lit: V, ic: *PropIC) ?bool {
        if (!base.isCol()) return null;
        const c = base.asCol();
        if (c.kind != .object) return null;
        const s = c.shape_id;
        if (s == 0 or s == ShapeTable.dict_shape or (Collection.use_dense_vals and !c.isDense())) return null;
        const ep = StubCache.curEpoch();
        const v_shapes: @Vector(8, u32) = ic.shapes;
        const mask: u8 = @bitCast(v_shapes == @as(@Vector(8, u32), @splat(s)));
        if (mask != 0) {
            const sl = ic.slots[@ctz(mask)];
            if (sl != absent_slot) return if (ic.pos_epoch == ep) V.same(slotAt(c, sl), lit) else null;
            const nep = ShapeTable.negEpoch();
            return if (nep != 0 and ic.epoch == nep) false else null;
        }
        return null;
    }

    pub inline fn tryAddIfPropEqLitElse(base: V, comptime lit: []const u8, lit_static_v: V, eq_ic: *PropIC, val_ic: *PropIC, else_delta: f64, acc: *f64) bool {
        if (!base.isCol()) return false;
        const c = base.asCol();
        if ((comptime Collection.use_dense_vals) and !c.isDense()) return false;
        const s = c.shape_id;
        const ep = StubCache.curEpoch();
        const eq_sl = eq_ic.lookupPosEpoch(s, ep) orelse {
            const nep = ShapeTable.negEpoch();
            if (nep != 0 and eq_ic.epoch == nep) {
                const idx = eq_ic.lookupIdx(s) orelse return false;
                if (eq_ic.slots[idx] == absent_slot) {
                    acc.* += else_delta;
                    return true;
                }
            }
            return false;
        };
        const sv = slotAt(c, eq_sl);
        if (sv.isCall()) return false;
        if (!eqlStrLitVal(lit, sv, lit_static_v)) {
            acc.* += else_delta;
            return true;
        }
        const vv = slotAt(c, val_ic.lookupPosEpoch(s, ep) orelse return false);
        if (!vv.isNum()) return false;
        acc.* += vv.asNum();
        return true;
    }
    pub inline fn tryAddIfPropEqLit(base: V, comptime lit: []const u8, lit_static_v: V, eq_ic: *PropIC, val_ic: *PropIC, acc: *f64) bool {
        return tryAddIfPropEqLitElse(base, lit, lit_static_v, eq_ic, val_ic, 0.0, acc);
    }
};
pub const MethodIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    pub const BuiltinOp = enum(u8) {
        unresolved = 0,
        none = 1,
        arr_push = 2,
        arr_pop = 3,
        arr_slice = 4,
        str_slice = 5,
        str_sub = 6,
        str_char_code_at = 7,
        str_index_of = 8,
        str_starts_with = 9,
        str_ends_with = 10,
        str_includes = 11,
        str_split = 12,
        str_trim = 13,
        str_char_at = 14,
        str_at = 15,
    };
    shapes: [8]u32 align(32) = @splat(empty),
    slots: [8]u32 = @splat(0),
    codes: [8]?*const fn (Frame) V = @splat(null),
    mono_shape: u32 = 0,
    epoch: u32 = 0,
    mono_poly: bool = false,
    next: u8 = 0,
    builtin_op: u8 = 0,

    pub fn builtinOp(self: *MethodIC, comptime name: []const u8) BuiltinOp {
        if (self.builtin_op == 0) {
            const op: BuiltinOp = comptime resolveBuiltinOp(name);
            self.builtin_op = @intFromEnum(op);
            return op;
        }
        return @enumFromInt(self.builtin_op);
    }

    pub fn resolveBuiltinOp(comptime name: []const u8) BuiltinOp {
        const map = .{
            .{ "push", BuiltinOp.arr_push },     .{ "pop", .arr_pop },                 .{ "slice", .arr_slice },
            .{ "substring", .str_sub },          .{ "substr", .str_sub },              .{ "charAt", .str_char_at },
            .{ "at", .str_at },                  .{ "charCodeAt", .str_char_code_at }, .{ "indexOf", .str_index_of },
            .{ "startsWith", .str_starts_with }, .{ "endsWith", .str_ends_with },      .{ "includes", .str_includes },
            .{ "split", .str_split },            .{ "trim", .str_trim },
        };
        inline for (map) |e| if (std.mem.eql(u8, name, e[0])) return e[1];
        return .none;
    }

    pub fn dispatchStrMode(op: BuiltinOp, comptime name: []const u8, base: V, args: []const V, comptime drop_base: bool) V {
        if (comptime !feat.obj_extra and std.mem.eql(u8, name, "substr")) return Builtins.method(name, if (drop_base) base else base.read(), args);
        defer if (drop_base) base.drop();
        defer Builtins.release(args);

        switch (op) {
            .str_trim => return StringExtra.trimUtf8(name, base),
            .str_char_at => if (args.len <= 1) return StringExtra.charAtFast(base, if (args.len == 1) args[0] else V.undef),
            .str_at => if (args.len <= 1) return StringExtra.atFast(base, if (args.len == 1) args[0] else V.undef),
            .str_starts_with, .str_ends_with, .str_includes => if (args.len <= 1 or args[1].isUndef()) return StringExtra.searchUtf8NoPos(name, base.asStr().bytes, Builtins.arg(args, 0)),
            .arr_slice, .str_slice, .str_sub, .str_char_code_at, .str_index_of => if (String.isAscii(base.asStr())) {
                if (StringExtra.unitMethod(u8, name, base, base.asStr().bytes, args)) |res| return res;
            },
            else => {},
        }
        return Builtins.string(name, base, args);
    }

    pub fn tryArrayFastMode(comptime name: []const u8, c: *Collection, base: V, args: []const V, comptime drop_base: bool) ?V {
        if (c.kind != .array or c.props != null or c.class_id != null or c.is_frozen or c.is_sealed or !c.is_extensible) return null;
        if (comptime std.mem.eql(u8, name, "push")) {
            if (args.len == 1) {
                const v = args[0];
                if ((!v.isCol() and (!v.isCall() or v.asCall().env == null)) or (use_arc and v.isCol() and c.refs == 1 and !c.has_weak and v.asCol().id != c.id)) {
                    if (c.items.len >= c.cap) c.reserveItems(c.items.len + 1);
                    c.items = c.items.ptr[0 .. c.items.len + 1];
                    c.items[c.items.len - 1] = v;
                    if (drop_base) base.drop();
                    return V.makeNum(@floatFromInt(c.items.len));
                }
            }
        } else if (comptime std.mem.eql(u8, name, "pop")) {
            if (args.len == 0 and c.items.len > 0 and c.data.array_extra == null) {
                const out = c.items[c.items.len - 1];
                c.items = c.items.ptr[0 .. c.items.len - 1];
                if (drop_base) base.drop();
                return out;
            }
        }
        return null;
    }

    inline fn lookup(self: *const MethodIC, shape: u32, ep: u32) ?usize {
        if (self.epoch != ep or shape == 0 or shape == ShapeTable.dict_shape) return null;
        const v_shapes: @Vector(8, u32) = self.shapes;
        const mask: u8 = @bitCast(v_shapes == @as(@Vector(8, u32), @splat(shape)));
        return if (mask != 0) @ctz(mask) else null;
    }

    inline fn noteMono(self: *MethodIC, shape: u32, idx: usize) void {
        if (idx == 0 and !self.mono_poly and (self.mono_shape == 0 or self.mono_shape == shape)) self.mono_shape = shape else if (self.mono_shape != shape or idx != 0) {
            self.mono_shape, self.mono_poly = .{ 0, true };
        }
    }

    fn record(self: *MethodIC, shape: u32, slot_idx: u32, code: ?*const fn (Frame) V, ep: u32) void {
        if (shape == 0 or shape == empty) return;
        if (self.epoch != ep) {
            self.shapes, self.mono_shape, self.mono_poly, self.epoch = .{ @splat(empty), 0, false, ep };
        }
        inline for (0..8) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i], self.slots[i], self.codes[i] = .{ shape, slot_idx, code };
            self.noteMono(shape, i);
            return;
        };
        const v: usize = self.next & 7;
        self.next +%= 1;
        self.shapes[v], self.slots[v], self.codes[v] = .{ shape, slot_idx, code };
        self.noteMono(shape, v);
    }
};
