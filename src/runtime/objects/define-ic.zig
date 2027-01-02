// O(1) open-addressing property hash index for large JS objects (> 12 props),
// ArrayExtras, Collection kinds/payloads, and bump-first CollectionPool slabs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const LangOps = _zls.LangOps;
const PropIndex = _zls.PropIndex;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const DefineIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    from_shape: u32 = empty,
    to_shape: u32 = 0,
    slot_idx: u32 = 0,
    from_shape2: u32 = empty,
    to_shape2: u32 = 0,
    slot_idx2: u32 = 0,
    const Mega = struct {
        from: u32 = 0,
        to: u32 = 0,
        slot: u32 = 0,
        own: bool = false,
        key: []const u8 = &.{},
    };
    var mega: [1024]Mega = @splat(.{});
    var dirty: bool = false;

    inline fn megaIdx(s: u32, key: []const u8) usize {
        return ((s *% 2654435761) ^ PropIndex.hashKey(key)) & 1023;
    }

    inline fn checkFast(c: *Collection, comptime key: []const u8, value: V) void {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return;
        @setEvalBranchQuota(100_000);
        if (value.isCol() and !(use_arc and c.refs == 1 and !c.has_weak and value.asCol().id != c.id)) {
            CollectionOps.checkCycleNamed(c, key, value);
        }
    }

    inline fn tryApply(
        c: *Collection,
        from_s: u32,
        to_s: u32,
        slot_i: u32,
        comptime key: []const u8,
        value: V,
    ) bool {
        @setEvalBranchQuota(100_000);
        if (to_s == from_s) {
            checkFast(c, key, value);
            c.items[slot_i].replace(value);
            c.markHasRef(value);
            return true;
        }
        if (Collection.use_dense_vals) {
            if (c.isDense() and c.items.len == slot_i and c.cap >= slot_i + 1 and c.is_extensible) {
                checkFast(c, key, value);
                const idx: usize = slot_i;
                c.items = c.items.ptr[0 .. idx + 1];
                c.items[idx] = value;
                c.markHasRef(value);
                c.shape_id = to_s;
                return true;
            }
            return false;
        }
        if (c.items.len == slot_i and c.cap >= slot_i + 2 and c.is_extensible) {
            checkFast(c, key, value);
            const idx: usize = slot_i;
            c.items = c.items.ptr[0 .. idx + 2];
            c.items[idx] = str(key);
            c.items[idx + 1] = value;
            c.markHasRef(value);
            c.shape_id = to_s;
            return true;
        }

        return false;
    }

    inline fn defineStr(comptime own: bool, base: V, comptime key: []const u8, value: V, ic: *DefineIC) void {
        @setEvalBranchQuota(100_000);
        if (base.isCol()) {
            const c = base.asCol();

            if (!c.is_frozen and !value.isCall()) {
                const s = c.shape_id;
                if (s == ic.from_shape) {
                    if (Collection.use_dense_vals and use_arc and !value.isCol() and
                        c.isDense() and c.refs == 1)
                    {
                        const slot_i = ic.slot_idx;
                        if (ic.to_shape == s) {
                            c.items[slot_i].replace(value);
                            return;
                        }

                        if (c.items.len == slot_i and slot_i < c.cap and c.is_extensible) {
                            const idx: usize = slot_i;
                            c.items = c.items.ptr[0 .. idx + 1];
                            c.items[idx] = value;
                            c.shape_id = ic.to_shape;
                            return;
                        }
                    } else if (tryApply(c, ic.from_shape, ic.to_shape, ic.slot_idx, key, value)) {
                        return;
                    }
                } else if (s == ic.from_shape2) {
                    if (tryApply(c, ic.from_shape2, ic.to_shape2, ic.slot_idx2, key, value)) {
                        return;
                    }
                } else if (s != 0) {
                    const m = mega[megaIdx(s, key)];

                    if (m.from != 0 and m.from == s and m.own == own and m.key.len == key.len and
                        (m.key.ptr == key.ptr or std.mem.eql(u8, m.key, key)))
                    {
                        if (tryApply(c, m.from, m.to, m.slot, key, value)) return;
                    }
                }
            }
        }
        @call(.never_inline, defineStrMiss, .{ own, base, key, value, ic });
    }

    fn defineStrMiss(comptime own: bool, base: V, key: []const u8, value: V, ic: *DefineIC) void {
        var can_cache = false;
        var prev_shape: u32 = 0;
        var prev_len: usize = 0;

        if (base.isCol()) {
            const c = base.asCol();
            prev_shape = c.shape_id;
            prev_len = c.items.len;
            const cls_ok = own or cls_blk: {
                if (c.class_id) |cid| break :cls_blk Class.canCacheSet(cid);
                break :cls_blk true;
            };
            const no_proto_set = if (comptime @hasDecl(CallableProps, "hasProtoSetter"))
                !CallableProps.hasProtoSetter(c, key)
            else
                true;
            const dense_proto_ok = !c.has_proto or
                (ProtoSlackIC.hasProtoRoot(prev_shape) and no_proto_set);
            const len_ok = if (Collection.use_dense_vals)
                prev_len < ShapeTable.max_dense_props
            else
                prev_len + 2 < PropIndex.threshold_items;
            can_cache = c.kind == .object and prev_shape != 0 and
                (!Collection.use_dense_vals or c.isDense() or prev_len == 0) and
                prev_shape != ic.from_shape and prev_shape != ic.from_shape2 and
                !c.has_accessor and dense_proto_ok and len_ok and
                cls_ok and !ShapeTable.isUnsafeSpecialKey(key) and
                !std.mem.eql(u8, key, "__proto__") and
                !std.mem.eql(u8, key, "constructor");
        }

        if (comptime own) {
            LangOps.defineOwn(base, str(key), value);
        } else {
            CollectionOps.define(base, str(key), value);
        }

        if (pending == null and can_cache) {
            const c = base.asCol();
            const step_n: usize = if (Collection.use_dense_vals and c.isDense())
                1
            else
                2;
            const can_hit = c.items.len == prev_len + step_n and c.shape_id != 0 and
                c.data.prop_index == null;
            const hit: ?[2]u32 = if (can_hit)
                .{ c.shape_id, @intCast(prev_len) }
            else if (c.items.len == prev_len and c.shape_id == prev_shape and !c.is_frozen) idx_blk: {
                const vidx = c.lookupIdx(key) orelse break :idx_blk null;
                break :idx_blk .{ prev_shape, @intCast(vidx) };
            } else null;
            if (hit) |h| {
                if (ic.from_shape == empty) {
                    ic.from_shape = prev_shape;
                    ic.to_shape = h[0];
                    ic.slot_idx = h[1];
                } else if (ic.from_shape2 == empty) {
                    ic.from_shape2 = prev_shape;
                    ic.to_shape2 = h[0];
                    ic.slot_idx2 = h[1];
                } else {
                    mega[megaIdx(prev_shape, key)] = .{
                        .from = prev_shape,
                        .to = h[0],
                        .slot = h[1],
                        .own = own,
                        .key = key,
                    };
                    dirty = true;
                }
            }
        }
    }

    pub fn cleanup() void {
        if (!dirty) return;
        @memset(&mega, Mega{});
        dirty = false;
    }
};
