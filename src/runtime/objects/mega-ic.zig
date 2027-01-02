// Global secondary direct-mapped + victim MegaIC cache for property reads and method calls.
// Only caches ShapeTable-interned key slices for positive entries to avoid dangling heap pointers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Class = _zls.Class;
const Frame = _zls.Frame;
const PropIndex = _zls.PropIndex;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
// @jex-zls:end

pub const MegaIC = struct {
    pub const empty: u32 = 0;
    pub const absent_slot: u32 = 0xFFFF_FFFE;

    pub const PropEntry = struct {
        shape: u32 = empty,
        epoch: u32 = 0,
        slot: u32 = 0,
        can_set: bool = true,
        key: []const u8 = &.{},
    };

    pub const MethEntry = struct {
        shape: u32 = empty,
        epoch: u32 = 0,
        slot: u32 = 0,
        key: []const u8 = &.{},
        code: ?*const fn (Frame) V = null,
    };

    const get_cap: usize = 8192;
    const get_mask: usize = get_cap - 1;
    const get_shift: u6 = 13;
    const get_v_cap: usize = 1024;
    const get_v_mask: usize = get_v_cap - 1;
    const meth_cap: usize = 4096;
    const meth_mask: usize = meth_cap - 1;
    const meth_shift: u6 = 12;
    const meth_v_cap: usize = 256;
    const meth_v_mask: usize = meth_v_cap - 1;

    var mega_get: [get_cap]PropEntry = @splat(.{});
    var mega_get_v: [get_v_cap]PropEntry = @splat(.{});
    var mega_meth: [meth_cap]MethEntry = @splat(.{});
    var mega_meth_v: [meth_v_cap]MethEntry = @splat(.{});
    var dirty: bool = false;

    pub inline fn curEpoch() u32 {
        const c_ep: u32 = if (comptime @hasDecl(Class, "proto_epoch"))
            Class.proto_epoch
        else
            1;
        const p_ep: u32 = ProtoSlackIC.epoch();
        return c_ep +% p_ep;
    }

    inline fn hash(shape: u32, key: []const u8) usize {
        return (shape *% 2654435761) ^ PropIndex.hashKey(key);
    }

    inline fn matchKey(e: anytype, shape: u32, key: []const u8) bool {
        return e.shape == shape and e.key.len == key.len and
            (e.key.ptr == key.ptr or std.mem.eql(u8, e.key, key));
    }

    fn internedKey(shape: u32, key: []const u8) ?[]const u8 {
        if (shape == 0 or shape == empty or shape >= ShapeTable.nodes.len) return null;
        var cur = shape;
        const e_sh = ShapeTable.empty_obj_shape;
        const n_len = ShapeTable.nodes.len;
        while (cur > e_sh and cur < n_len) : (cur = ShapeTable.nodes[cur].parent) {
            const n = ShapeTable.nodes[cur];
            if (n.key.isUndef()) break;
            const kb = n.key.asStr().bytes;
            if (kb.len == key.len and (kb.ptr == key.ptr or std.mem.eql(u8, kb, key))) return kb;
        }
        return null;
    }

    pub inline fn getProp(shape: u32, key: []const u8, ep: u32, require_set: bool, neg_ep: u32) ?PropEntry {
        if (shape == 0) return null;
        const h = hash(shape, key);
        const e1 = mega_get[h & get_mask];
        if (matchKey(e1, shape, key)) {
            if (e1.slot == absent_slot) {
                if (!require_set and neg_ep != 0 and e1.epoch == neg_ep) return e1;
                return null;
            }
            if (e1.epoch == ep and (!require_set or e1.can_set)) return e1;
        }
        const e2 = mega_get_v[(h >> get_shift) & get_v_mask];
        if (matchKey(e2, shape, key)) {
            if (e2.slot == absent_slot) {
                if (!require_set and neg_ep != 0 and e2.epoch == neg_ep) return e2;
                return null;
            }
            if (e2.epoch == ep and (!require_set or e2.can_set)) return e2;
        }
        return null;
    }

    pub fn putProp(shape: u32, key: []const u8, ep: u32, slot: u32, can_set: bool) void {
        if (shape == 0 or shape == empty) return;
        // Do not cache dynamic heap keys for absent_slot to prevent dangling pointers after free.
        if (slot == absent_slot) return;
        const stable_key = internedKey(shape, key) orelse return;
        const h = hash(shape, stable_key);
        const p = &mega_get[h & get_mask];
        if (p.shape != empty and !(p.epoch == ep and matchKey(p.*, shape, stable_key))) {
            mega_get_v[(hash(p.shape, p.key) >> get_shift) & get_v_mask] = p.*;
        }
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .can_set = can_set, .key = stable_key };
        dirty = true;
    }

    pub inline fn getMeth(shape: u32, key: []const u8, ep: u32) ?MethEntry {
        if (shape == 0) return null;
        const h = hash(shape, key);
        const e1 = mega_meth[h & meth_mask];
        if (e1.epoch == ep and matchKey(e1, shape, key)) return e1;
        const e2 = mega_meth_v[(h >> meth_shift) & meth_v_mask];
        if (e2.epoch == ep and matchKey(e2, shape, key)) return e2;
        return null;
    }

    pub fn putMeth(shape: u32, key: []const u8, ep: u32, slot: u32, code: ?*const fn (Frame) V) void {
        if (shape == 0 or shape == empty) return;
        const stable_key = if (code == null)
            (internedKey(shape, key) orelse return)
        else
            key;
        const h = hash(shape, stable_key);
        const p = &mega_meth[h & meth_mask];
        if (p.shape != empty and !(p.epoch == ep and matchKey(p.*, shape, stable_key))) {
            mega_meth_v[(hash(p.shape, p.key) >> meth_shift) & meth_v_mask] = p.*;
        }
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .key = stable_key, .code = code };
        dirty = true;
    }

    pub fn cleanup() void {
        if (!dirty) return;
        @memset(&mega_get, PropEntry{});
        @memset(&mega_get_v, PropEntry{});
        @memset(&mega_meth, MethEntry{});
        @memset(&mega_meth_v, MethEntry{});
        dirty = false;
    }
};
