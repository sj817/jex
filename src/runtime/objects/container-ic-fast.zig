// Compact heap containers (<= 96B header), dense items, lazy PropIndex, 8B Payload.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Ops = _zls.Ops;
const PropIC = _zls.PropIC;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const StubCache = _zls.StubCache;
const V = _zls.V;
// @jex-zls:end
pub const CollectionIcFast = struct {
    pub inline fn getLengthBorrowed(base: V) V {
        if (base.fastAsciiLen()) |al| return V.makeNum(@floatFromInt(al));
        if (base.isStr() and String.isAscii(base.asStr())) {
            return V.makeNum(@floatFromInt(base.asStr().bytes.len));
        }
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and c.props == null) {
                return V.makeNum(@floatFromInt(c.items.len));
            }
            if (comptime feat.binary) {
                if (c.kind == .bytes) {
                    const bv = c.data.bytes.?;
                    if (!bv.storage.detached) return V.makeNum(@floatFromInt(bv.len));
                }
                if (c.kind == .typed_array) {
                    const ta = c.data.typed_array.?;
                    if (!ta.storage.detached) return V.makeNum(@floatFromInt(ta.len));
                }
            }
        }
        return @call(.never_inline, CollectionOps.getStrSlow, .{ base, "length", null });
    }

    pub fn getLength(base: V) V {
        defer base.drop();
        return getLengthBorrowed(base);
    }

    pub inline fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        @setEvalBranchQuota(200_000);
        if ((comptime Collection.use_dense_vals) and base.isCol()) {
            const c = base.asCol();
            const s = c.shape_id;
            const ep = StubCache.curEpoch();
            if (s != 0 and c.isDense() and ic.pos_epoch == ep) {
                if (s == ic.mono_shape) {
                    const sl = ic.slots[0];
                    if (sl == PropIC.absent_slot) {
                        if (c.class_id == null and ic.epoch == ShapeTable.negEpoch() and ic.epoch != 0) {
                            return .undef;
                        }
                        return @call(.never_inline, ShapeTable.getStrBorrowedIC, .{ base, key, ic });
                    }
                    const v = PropIC.slotAt(c, sl);
                    if (!v.isCall()) return v.read();
                } else {
                    inline for (0..4) |i| {
                        if (ic.shapes[i] == s) {
                            const sl = ic.slots[i];
                            if (sl < PropIC.absent_slot) {
                                const v = PropIC.slotAt(c, sl);
                                if (!v.isCall()) return v.read();
                            }
                            break;
                        }
                    }
                }
            }
        }
        return @call(.never_inline, ShapeTable.getStrBorrowedIC, .{ base, key, ic });
    }

    pub inline fn getStrSlotRawIC(base: V, key: []const u8, ic: *PropIC) ?V {
        _ = key;
        if ((comptime Collection.use_dense_vals) and base.isCol()) {
            const c = base.asCol();
            const s = c.shape_id;
            if (s == ic.mono_shape and s != 0 and c.isDense() and ic.pos_epoch == StubCache.curEpoch()) {
                const sl = ic.slots[0];
                if (sl < PropIC.absent_slot) {
                    const v = PropIC.slotAt(c, sl);
                    if (!v.isCall()) return v;
                }
            }
        }
        return null;
    }

    pub const propTruthIC = ShapeTable.propTruthIC;

    pub fn getStrIC(base: V, key: []const u8, ic: *PropIC) V {
        defer base.drop();
        return getStrBorrowedIC(base, key, ic);
    }

    pub fn getLengthNumBorrowed(base: V) ?f64 {
        if (base.fastAsciiLen()) |al| return @floatFromInt(al);
        if (base.isStr() and String.isAscii(base.asStr())) return @floatFromInt(base.asStr().bytes.len);
        if (base.isCol() and base.asCol().kind == .array and base.asCol().props == null) {
            return @floatFromInt(base.asCol().items.len);
        }
        return null;
    }

    pub inline fn tryAddPropNumF64(acc: *f64, obj: V, ic: *PropIC) bool {
        if (PropIC.getStrNumIC(obj, ic)) |f| {
            acc.* += f;
            return true;
        }
        return false;
    }

    pub const getStrNumIC = PropIC.getStrNumIC;
    pub const getStrNumICEpoch = PropIC.getStrNumICEpoch;

    pub inline fn tryAddPropNumIC(acc: *V, obj: V, ic: *PropIC) bool {
        if (acc.isNum()) {
            if (PropIC.getStrNumIC(obj, ic)) |f| {
                acc.* = V.makeNum(acc.asNum() + f);
                return true;
            }
        }
        return false;
    }

    pub fn addPropNumICSlow(acc: *V, obj: V, key: []const u8, ic: *PropIC) void {
        const rhs = Collection.getStrBorrowedIC(obj, key, ic);
        Ops.addInPlace(acc, rhs);
    }

    pub inline fn addPropNumIC(acc: *V, obj: V, key: []const u8, ic: *PropIC) void {
        if (tryAddPropNumIC(acc, obj, ic)) return;
        addPropNumICSlow(acc, obj, key, ic);
    }

    pub const propEqStrLitIC = PropIC.propEqStrLitIC;

    pub const tryAddIfPropEqLit = PropIC.tryAddIfPropEqLit;
    pub const tryAddIfPropEqLitElse = PropIC.tryAddIfPropEqLitElse;
    pub inline fn propEqStrLitFast(obj: V, comptime lit: []const u8, ic: *PropIC) ?bool {
        if (comptime Collection.use_dense_vals) {
            if (obj.isCol() and obj.asCol().isDense()) {
                if (ic.lookupPos(obj.asCol().shape_id)) |sl| {
                    const sv = PropIC.slotAt(obj.asCol(), sl);
                    if (!sv.isCall()) {
                        if (sv.isStr()) return PropIC.eqlStrLit(lit, sv.asStr().bytes);
                        return false;
                    }
                }
            }
        }
        return null;
    }

    pub const makeShapedObj = ShapeTable.makeShapedObj;
};
