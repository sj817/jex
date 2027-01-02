// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DefineIC = _zls.DefineIC;
const NumberBuiltin = _zls.NumberBuiltin;
const PropIC = _zls.PropIC;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ShapeTable = _zls.ShapeTable;
const ShapeTableIcMethod = _zls.ShapeTableIcMethod;
const String = _zls.String;
const StubCache = _zls.StubCache;
const V = _zls.V;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ShapeTableIcOps = struct {
    const defineStrIC = DefineIC.defineStr;

    const dict_shape: u32 = ShapeTable.dict_shape;

    const empty_obj_shape: u32 = ShapeTable.empty_obj_shape;

    const max_dense_props: usize = ShapeTable.max_dense_props;

    const isUnsafeSpecialKey = ShapeTable.isUnsafeSpecialKey;
    const negEpoch = ShapeTable.negEpoch;

    fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense())) {
                const s = c.shape_id;
                const fast_slot: ?u32 = ic.lookupReadOrMega(s, key, StubCache.curEpoch(), negEpoch());

                if (fast_slot) |slot_idx| {
                    if (slot_idx == PropIC.absent_slot and c.class_id == null) return .undef;
                    const slot = PropIC.slotMutAt(c, slot_idx);
                    if (slot.isCall()) {
                        if (slot.asCall().env) |env| {
                            if (env.owner_slots != 0) {
                                return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                            }
                        }
                    }

                    return slot.read();
                }
            } else if (c.kind == .array and std.mem.eql(u8, key, "length")) {
                return Builtins.size(c.items.len);
            } else if (c.kind == .object and (key.len == 0 or key[0] != 0)) {
                if (c.data.prop_index) |pi| {
                    if (pi.lookup(c.items, key)) |slot| {
                        if (slot.isCall() and slot.asCall().env != null and
                            slot.asCall().env.?.owner_slots != 0)
                        {
                            return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                        }

                        return slot.read();
                    }
                }
            }

            if (comptime feat.regex) {
                if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex")) {
                    return num(c.data.regex.?.last_index);
                }
            }
        } else if (base.isStr()) {
            if (std.mem.eql(u8, key, "length")) {
                if (String.isAscii(base.asStr())) return Builtins.size(base.asStr().bytes.len);
            } else if (comptime !feat.obj_extra and !@hasDecl(@import("root"), "StringMethodsThunk")) {
                if (key.len == 0 or key[0] < '0' or key[0] > '9') return .undef;
            }
        }
        return @call(.never_inline, CollectionOps.getStrSlow, .{ base, key, ic });
    }

    inline fn hasDenseProto(s: u32) bool {
        return ProtoSlackIC.hasProtoRoot(s);
    }

    inline fn noProtoSetter(c: *Collection, key: []const u8) bool {
        if (!ProtoSlackIC.hasAnyProtoSetter()) return true;
        if (comptime @hasDecl(CallableProps, "hasProtoSetter")) {
            return !CallableProps.hasProtoSetter(c, key);
        }
        return true;
    }

    inline fn classNoSetter(cid: usize, key: []const u8) bool {
        if (Class.canCacheSet(cid)) return true;
        return !Class.hasDynProps(cid) and Class.findAccessor(cid, false, true, key) == null;
    }

    fn recordWriteTrans(
        self: *Collection,
        old_shape: u32,
        slot: usize,
        prop_name: []const u8,
        ic: *PropIC,
    ) void {
        const bad = self.kind != .object or !self.isDense() or old_shape == dict_shape or
            self.shape_id == dict_shape or self.has_proto or self.has_accessor;
        if (bad) return;
        if (std.mem.eql(u8, prop_name, "constructor") or isUnsafeSpecialKey(prop_name)) return;
        if (slot >= std.math.maxInt(u32)) return;
        if (self.class_id != null and !classNoSetter(self.class_id.?, prop_name)) return;
        ic.recordTransition(old_shape, self.shape_id, @intCast(slot), StubCache.curEpoch());
    }

    fn setStrBorrowedIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (base.isCol()) {
            const c = base.asCol();
            const dense_ok = !Collection.use_dense_vals or c.isDense() or
                (c.kind == .object and c.items.len == 0);
            if (c.shape_id != dict_shape and dense_ok and !c.is_frozen) {
                const s = c.shape_id;
                const ep = StubCache.curEpoch();

                const is_strict = comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic;
                const safe_val = if (!value.isCall()) blk: {
                    if (!use_arc or !value.isCol()) break :blk true;
                    const vc = value.asCol();
                    if (!is_strict and c.kind == .object and !c.has_weak and vc.id != c.id) {
                        break :blk true;
                    }
                    const empty_obj = vc.kind == .object and vc.data.prop_index == null;
                    const empty_arr = vc.kind == .array and vc.data.array_extra == null;
                    const empty_vc = vc.items.len == 0 and vc.props == null and (empty_obj or empty_arr);
                    if (vc.id != c.id and ((c.refs == 1 and !c.has_weak) or empty_vc)) break :blk true;
                    break :blk false;
                } else value.asCall().env == null;
                if (safe_val) {
                    if (s != 0 and ic.pos_epoch == ep) {
                        if (s == ic.mono_shape and (ic.can_set_mask & 1) != 0) {
                            PropIC.slotMutAt(c, ic.slots[0]).replace(value);
                            c.markHasRef(value);
                            ProtoSlackIC.bumpIfProtoObj(c);
                            return;
                        }
                        inline for (0..4) |i| {
                            const bit: u8 = @as(u8, 1) << @intCast(i);
                            if (ic.shapes[i] == s and (ic.can_set_mask & bit) != 0) {
                                PropIC.slotMutAt(c, ic.slots[i]).replace(value);
                                c.markHasRef(value);
                                ProtoSlackIC.bumpIfProtoObj(c);
                                return;
                            }
                        }
                    }
                    if (ic.lookupOrStub(s, key, true, 0)) |slot_idx| {
                        PropIC.slotMutAt(c, slot_idx).replace(value);
                        c.markHasRef(value);
                        ProtoSlackIC.bumpIfProtoObj(c);
                        return;
                    }
                    const proto_ok = !c.has_proto or (hasDenseProto(s) and noProtoSetter(c, key));
                    const can_ext = Collection.use_dense_vals and !c.is_sealed and
                        c.is_extensible and !c.has_accessor;
                    if (can_ext and proto_ok) {
                        if (ic.lookupTransition(s, ep)) |ti| {
                            const ws = ic.w_slot[ti];
                            if (c.items.len == ws) {
                                if (!c.isDense()) c.setDense(true);
                                if (c.items.len >= c.cap) c.reserveItems(c.items.len + 1);
                                c.items = c.items.ptr[0 .. ws + 1];
                                c.items[ws] = value;
                                c.markHasRef(value);
                                c.shape_id = ic.w_to[ti];
                                ProtoSlackIC.bumpIfProtoObj(c);
                                return;
                            }
                        }
                    }
                    const cls_ok = c.class_id == null or classNoSetter(c.class_id.?, key);
                    const key_ok = !std.mem.eql(u8, key, "constructor") and !isUnsafeSpecialKey(key);
                    if (c.kind == .object and !c.has_accessor and !c.has_proto and key_ok and cls_ok) {
                        if (c.lookup(key)) |dest| {
                            dest.replace(value);
                            c.markHasRef(value);
                            ProtoSlackIC.bumpIfProtoObj(c);
                            if (c.isDense() and s != dict_shape) {
                                ic.recordKey(s, @intCast(c.slotIndex(dest)), key, true);
                            }
                            return;
                        }
                    }
                }
            }
            if (comptime feat.regex) {
                if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex") and value.isNum()) {
                    c.data.regex.?.last_index = value.asNum();
                    return;
                }
            }
        }
        @call(.never_inline, CollectionOps.setStrSlow, .{ base, key, value, ic });
    }

    inline fn arrayIdx(idx_f: f64, len: usize) ?usize {
        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(len))) {
            const idx: usize = @intFromFloat(idx_f);
            if (@as(f64, @floatFromInt(idx)) == idx_f) return idx;
        }
        return null;
    }

    inline fn setArrayFast(c: *Collection, idx: usize, value: V) bool {
        if (!value.isCol() and !value.isCall()) {
            c.items[idx].replace(value);
            return true;
        }
        if (comptime use_arc) {
            if (value.isCol() and c.refs == 1 and !c.has_weak and value.asCol().id != c.id) {
                c.items[idx].replace(value);
                return true;
            }
        }
        if (value.isCol() and value.asCol().kind == .object and c.items.len == 1) return false;
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            CollectionOps.checkCycleIdx(c, idx, value);
        }
        c.items[idx].replace(value);
        return true;
    }

    inline fn readTaFast(ta: anytype, idx: usize) ?V {
        const s = if (ta.byte_offset == 0 and !ta.storage.detached)
            ta.storage.data
        else
            ta.byteSlice();

        if (s.len == 0) return .undef;
        return switch (ta.elem_kind) {
            .int8 => num(@floatFromInt(@as(i8, @bitCast(s[idx])))),
            .uint8_clamped => num(@floatFromInt(s[idx])),
            .int16 => num(@floatFromInt(std.mem.readInt(i16, s[idx * 2 ..][0..2], .little))),
            .uint16 => num(@floatFromInt(std.mem.readInt(u16, s[idx * 2 ..][0..2], .little))),
            .int32 => num(@floatFromInt(std.mem.readInt(i32, s[idx * 4 ..][0..4], .little))),
            .uint32 => num(@floatFromInt(std.mem.readInt(u32, s[idx * 4 ..][0..4], .little))),
            .float64 => num(@bitCast(std.mem.readInt(u64, s[idx * 8 ..][0..8], .little))),
            else => null,
        };
    }

    inline fn writeTaFast(ta: anytype, idx: usize, x: f64) bool {
        const s = if (ta.byte_offset == 0 and !ta.storage.detached)
            ta.storage.data
        else
            ta.byteSlice();

        if (s.len == 0) return true;
        switch (ta.elem_kind) {
            .int8 => s[idx] = @truncate(NumberBuiltin.toUint32(x)),
            .int16, .uint16 => std.mem.writeInt(
                u16,
                s[idx * 2 ..][0..2],
                @truncate(NumberBuiltin.toUint32(x)),
                .little,
            ),
            .int32, .uint32 => std.mem.writeInt(
                u32,
                s[idx * 4 ..][0..4],
                NumberBuiltin.toUint32(x),
                .little,
            ),
            .float64 => std.mem.writeInt(u64, s[idx * 8 ..][0..8], @bitCast(x), .little),
            else => return false,
        }
        return true;
    }

    inline fn getNumBorrowed(base: V, idx_f: f64) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array) {
                if (arrayIdx(idx_f, c.items.len)) |idx| return c.items[idx].read();
                const in_u32 = idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f;
                if (in_u32 and c.props == null) return .undef;
            } else if (comptime feat.binary) {
                if (c.kind == .bytes) {
                    const bv = c.data.bytes.?;
                    const s = if (bv.offset == 0 and !bv.storage.detached)
                        bv.storage.data
                    else
                        bv.slice();
                    if (arrayIdx(idx_f, s.len)) |idx| return num(@floatFromInt(s[idx]));
                    return .undef;
                }
                if (c.kind == .typed_array) {
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| {
                        if (readTaFast(ta, idx)) |v| return v;
                    } else if (c.props == null) {
                        return .undef;
                    }
                }
            }
        } else if (base.isStr() and idx_f >= 0.0 and idx_f < 4294967295.0 and
            @trunc(idx_f) == idx_f and String.isAscii(base.asStr()))
        {
            const bytes = base.asStr().bytes;
            const idx: usize = @intFromFloat(idx_f);
            if (idx < bytes.len) return V.mk(V.TAG_CHAR1_STR, bytes[idx]);
            return .undef;
        }
        return @call(.never_inline, getNumSlow, .{ base, idx_f });
    }

    inline fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and !c.is_frozen) {
                if (arrayIdx(idx_f, c.items.len)) |idx| {
                    if (setArrayFast(c, idx, value)) return;
                }
            } else if (comptime feat.binary) {
                if (c.kind == .bytes and value.isNum()) {
                    const bv = c.data.bytes.?;
                    const s = if (bv.offset == 0 and !bv.storage.detached)
                        bv.storage.data
                    else
                        bv.slice();
                    if (arrayIdx(idx_f, s.len)) |idx| s[idx] = BufferBuiltin.toByte(value);
                    return;
                }
                if (c.kind == .typed_array and value.isNum()) {
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| {
                        if (writeTaFast(ta, idx, value.asNum())) return;
                    } else {
                        return;
                    }
                }
            }
        }
        @call(.never_inline, setNumSlow, .{ base, idx_f, value });
    }

    fn getNumSlow(base: V, idx_f: f64) V {
        if (base.isStr()) {
            const bytes = base.asStr().bytes;
            if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < @as(f64, @floatFromInt(bytes.len))) {
                const idx: usize = @intFromFloat(idx_f);
                if (String.isAscii(base.asStr())) return V.mk(V.TAG_CHAR1_STR, bytes[idx]);
                const s = Builtins.units(bytes);
                defer allocator.free(s);
                if (idx < s.len) return Builtins.fromUnits(s[idx..][0..1]);
                return .undef;
            }
            return .undef;
        }
        if (comptime feat.binary) {
            if (base.isCol()) {
                const c = base.asCol();
                if (c.kind == .bytes) {
                    const s = c.data.bytes.?.slice();
                    if (arrayIdx(idx_f, s.len)) |idx| return num(@floatFromInt(s[idx]));
                    return .undef;
                }
                if (c.kind == .typed_array) {
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| {
                        if (ta.byteSlice().len == 0) return .undef;
                        if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                            return BigIntTypedArray.readElemV(ta, idx);
                        }
                        return num(ta.getElem(idx));
                    }
                    if (c.props == null) return .undef;
                }
            }
        }
        return CollectionOps.getBorrowed(base, num(idx_f));
    }

    fn setNumSlow(base: V, idx_f: f64, value: V) void {
        if (base.isCol()) {
            const c = base.asCol();
            const valid_idx = idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 1_048_576.0;
            if (c.kind == .array and !c.is_frozen and c.is_extensible and valid_idx) {
                const idx: usize = @intFromFloat(idx_f);
                if (idx >= c.items.len) {
                    if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                        CollectionOps.checkCycleIdx(c, idx, value);
                    }
                    const old_len = c.items.len;
                    c.resizeItems(idx + 1);
                    if (idx > old_len) @memset(c.items[old_len..idx], .undef);
                    c.items[idx] = value;
                    return;
                }
            }
            if (comptime feat.binary) {
                if (c.kind == .bytes) {
                    defer value.drop();
                    const s = c.data.bytes.?.slice();
                    if (arrayIdx(idx_f, s.len)) |idx| s[idx] = BufferBuiltin.toByte(value);
                    return;
                }
                if (c.kind == .typed_array) {
                    defer value.drop();
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| {
                        if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                            _ = BigIntTypedArray.writeElemV(ta, idx, value);
                        } else {
                            ta.setElem(idx, value);
                        }
                    }
                    return;
                }
            }
        }
        CollectionOps.define(base, num(idx_f), value);
    }

    const callMethodSlot = ShapeTableIcMethod.callMethodSlot;
    const ResolvedMeth = ShapeTableIcMethod.ResolvedMeth;
    const resolveMethodIC = ShapeTableIcMethod.resolveMethodIC;
    const populateMethodIC = ShapeTableIcMethod.populateMethodIC;
    const methodIC = ShapeTableIcMethod.methodIC;
    pub const methodBorrowedIC = ShapeTableIcMethod.methodBorrowedIC;
    pub const propTruthIC = ShapeTableIcMethod.propTruthIC;
    const getSymbolProp = ShapeTableIcMethod.getSymbolProp;
    const fallbackOrRecordAbsent = ShapeTableIcMethod.fallbackOrRecordAbsent;
    const fallbackProperty = ShapeTableIcMethod.fallbackProperty;
    const defineArrayProp = ShapeTableIcMethod.defineArrayProp;
};
