// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DefineIC = _zls.DefineIC;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const MethodIC = _zls.MethodIC;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const Ops = _zls.Ops;
const PropIC = _zls.PropIC;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const StubCache = _zls.StubCache;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ShapeTableIcOps = struct {
    const defineStrIC = DefineIC.defineStr;
    const dict_shape: u32 = ShapeTable.dict_shape;
    const empty_obj_shape: u32 = ShapeTable.empty_obj_shape;
    const max_dense_props: usize = ShapeTable.max_dense_props;
    const isUnsafeSpecialKey = ShapeTable.isUnsafeSpecialKey;

    fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense())) {
                const s = c.shape_id;
                const fast_slot: ?u32 = if (ic.lookupOrStub(s, key, false, 0)) |sl| sl else ic.lookupOrStub(s, key, false, negEpoch());

                if (fast_slot) |slot_idx| {
                    if (slot_idx == PropIC.absent_slot and c.class_id == null) return .undef;
                    const slot = PropIC.slotMutAt(c, slot_idx);
                    if (slot.isCall()) {
                        if (slot.asCall().env) |env| {
                            if (env.owner_slots != 0) return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                        }
                    }
                    return slot.read();
                }
            } else if (c.kind == .array and std.mem.eql(u8, key, "length")) {
                return Builtins.size(c.items.len);
            } else if (c.kind == .object and (key.len == 0 or key[0] != 0)) {
                if (c.data.prop_index) |pi| {
                    if (pi.lookup(c.items, key)) |slot| {
                        if (slot.isCall() and slot.asCall().env != null and slot.asCall().env.?.owner_slots != 0) return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                        return slot.read();
                    }
                }
            }
            if (comptime feat.regex) {
                if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex")) return num(c.data.regex.?.last_index);
            }
        } else if (base.isStr()) {
            if (std.mem.eql(u8, key, "length")) {
                if (String.isAscii(base.asStr())) return Builtins.size(base.asStr().bytes.len);
            } else if (comptime !feat.obj_extra) {
                if (key.len == 0 or key[0] < '0' or key[0] > '9') return .undef;
            }
        }
        return @call(.never_inline, CollectionOps.getStrSlow, .{ base, key, ic });
    }

    inline fn classNoSetter(cid: usize, key: []const u8) bool {
        return Class.canCacheSet(cid) or (!Class.hasDynProps(cid) and Class.findAccessor(cid, false, true, key) == null);
    }

    fn recordWriteTrans(self: *Collection, old_shape: u32, slot: usize, prop_name: []const u8, ic: *PropIC) void {
        if (self.kind != .object or !self.isDense() or old_shape == dict_shape or self.shape_id == dict_shape or self.has_proto or self.has_accessor) return;
        if (std.mem.eql(u8, prop_name, "constructor") or isUnsafeSpecialKey(prop_name) or slot >= std.math.maxInt(u32)) return;
        if (self.class_id != null and !classNoSetter(self.class_id.?, prop_name)) return;
        ic.recordTransition(old_shape, self.shape_id, @intCast(slot), StubCache.curEpoch());
    }

    fn setStrBorrowedIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense() or (c.kind == .object and c.items.len == 0)) and !c.is_frozen) {
                const s = c.shape_id;
                const ep = StubCache.curEpoch();
                const safe_val = if (!value.isCall()) blk: {
                    if (!use_arc or !value.isCol()) break :blk true;
                    const vc = value.asCol();
                    if (vc.id != c.id and ((c.refs == 1 and !c.has_weak) or (vc.items.len == 0 and vc.props == null and ((vc.kind == .object and vc.data.prop_index == null) or (vc.kind == .array and vc.data.array_extra == null))))) break :blk true;
                    break :blk false;
                } else value.asCall().env == null;
                if (safe_val) {
                    if (s == ic.mono_shape and s != 0 and ic.pos_epoch == ep and (ic.can_set_mask & 1) != 0) {
                        PropIC.slotMutAt(c, ic.slots[0]).replace(value);
                        return;
                    }
                    if (ic.lookupOrStub(s, key, true, 0)) |slot_idx| {
                        PropIC.slotMutAt(c, slot_idx).replace(value);
                        return;
                    }
                    if (Collection.use_dense_vals and !c.is_sealed and c.is_extensible and !c.has_proto and !c.has_accessor) {
                        if (ic.lookupTransition(s, ep)) |ti| {
                            const ws = ic.w_slot[ti];
                            if (c.items.len == ws) {
                                if (!c.isDense()) c.setDense(true);
                                if (c.items.len >= c.cap) c.reserveItems(c.items.len + 1);
                                c.items = c.items.ptr[0 .. ws + 1];
                                c.items[ws] = value;
                                c.shape_id = ic.w_to[ti];
                                return;
                            }
                        }
                    }
                    if (c.kind == .object and !c.has_accessor and !c.has_proto and !std.mem.eql(u8, key, "constructor") and !isUnsafeSpecialKey(key) and (c.class_id == null or classNoSetter(c.class_id.?, key))) {
                        if (c.lookup(key)) |dest| {
                            dest.replace(value);
                            if (c.isDense() and s != dict_shape) ic.recordKey(s, @intCast(c.slotIndex(dest)), key, true);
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
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) CollectionOps.checkCycleIdx(c, idx, value);
        c.items[idx].replace(value);
        return true;
    }

    fn getNumBorrowed(base: V, idx_f: f64) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array) {
                if (arrayIdx(idx_f, c.items.len)) |idx| return c.items[idx].read();
                if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef;
            }
        } else if (base.isStr() and idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and String.isAscii(base.asStr())) {
            const bytes = base.asStr().bytes;
            const idx: usize = @intFromFloat(idx_f);
            return if (idx < bytes.len) V.mk(V.TAG_CHAR1_STR, bytes[idx]) else .undef;
        }
        return @call(.never_inline, getNumSlow, .{ base, idx_f });
    }

    fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (base.isCol() and base.asCol().kind == .array and !base.asCol().is_frozen) {
            if (arrayIdx(idx_f, base.asCol().items.len)) |idx| {
                if (setArrayFast(base.asCol(), idx, value)) return;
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
                return if (idx < s.len) Builtins.fromUnits(s[idx..][0..1]) else .undef;
            }
            return .undef;
        }
        if (comptime feat.binary) {
            if (base.isCol()) {
                const c = base.asCol();
                if (c.kind == .bytes) {
                    const s = c.data.bytes.?.slice();
                    return if (arrayIdx(idx_f, s.len)) |idx| num(@floatFromInt(s[idx])) else .undef;
                }
                if (c.kind == .typed_array) {
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| return if (ta.byteSlice().len == 0) .undef else if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, idx) else num(ta.getElem(idx));
                    if (c.props == null) return .undef;
                }
            }
        }
        return CollectionOps.getBorrowed(base, num(idx_f));
    }

    fn setNumSlow(base: V, idx_f: f64, value: V) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and !c.is_frozen and c.is_extensible and idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 1_048_576.0) {
                const idx: usize = @intFromFloat(idx_f);
                if (idx >= c.items.len) {
                    if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) CollectionOps.checkCycleIdx(c, idx, value);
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
                        if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) _ = BigIntTypedArray.writeElemV(ta, idx, value) else ta.setElem(idx, value);
                    }
                    return;
                }
            }
        }
        CollectionOps.define(base, num(idx_f), value);
    }

    inline fn callMethodSlot(c: *Collection, base: V, args: []const V, slot_idx: u32, code: ?*const fn (Frame) V, comptime drop_base: bool) V {
        if (slot_idx == std.math.maxInt(u32)) {
            defer if (drop_base) base.drop();
            return code.?(.{ .receiver = base, .args = args });
        }
        const sl = &c.items[slot_idx];
        if (sl.isCall() and sl.asCall().env == null) {
            defer if (drop_base) base.drop();
            return sl.asCall().callWithReceiver(base, args);
        }
        return CallableProps.invokeSlot(sl, if (drop_base) base else base.read(), args);
    }

    const ResolvedMeth = struct { slot: u32, code: ?*const fn (Frame) V };

    inline fn resolveMethodIC(c: *Collection, name: []const u8, base: V, args: []const V, ic: *MethodIC, comptime drop_base: bool) ?V {
        const ep = StubCache.curEpoch();
        if (ic.lookup(c.shape_id, ep)) |idx| return callMethodSlot(c, base, args, ic.slots[idx], ic.codes[idx], drop_base);
        if (StubCache.getMeth(c.shape_id, name, ep)) |e| {
            ic.record(c.shape_id, e.slot, e.code, ep);
            return callMethodSlot(c, base, args, e.slot, e.code, drop_base);
        }
        return null;
    }

    fn populateMethodIC(c: *Collection, name: []const u8, ic: *MethodIC) ?ResolvedMeth {
        if (c.shape_id == dict_shape or (Collection.use_dense_vals and !c.isDense() and c.items.len != 0)) return null;
        const ep = StubCache.curEpoch();
        if (c.lookup(name)) |slot| {
            const idx = c.slotIndex(slot);
            if (idx < std.math.maxInt(u32)) {
                const slot_i: u32 = @intCast(idx);
                ic.record(c.shape_id, slot_i, null, ep);
                StubCache.putMeth(c.shape_id, name, ep, slot_i, null);
                return .{ .slot = slot_i, .code = null };
            }
            return null;
        }
        if (c.class_id) |cid| {
            if (!Class.hasDynProps(cid)) {
                if (Class.findMethod(cid, c.is_class, name)) |m| {
                    ic.record(c.shape_id, std.math.maxInt(u32), m.code, ep);
                    StubCache.putMeth(c.shape_id, name, ep, std.math.maxInt(u32), m.code);
                    return .{ .slot = std.math.maxInt(u32), .code = m.code };
                }
            }
        }
        return null;
    }

    inline fn methodICMode(comptime name: []const u8, base: V, args: []const V, ic: *MethodIC, comptime drop_base: bool) V {
        const op: MethodIC.BuiltinOp = comptime MethodIC.resolveBuiltinOp(name);
        if (!base.isCol()) {
            if (comptime op != .none and op != .arr_push and op != .arr_pop) {
                if (base.isStr()) return MethodIC.dispatchStrMode(op, name, base, args, drop_base);
            }
            return Builtins.method(name, if (drop_base) base else base.read(), args);
        }
        const c = base.asCol();
        if (comptime op == .arr_push or op == .arr_pop) {
            if (MethodIC.tryArrayFastMode(name, c, base, args, drop_base)) |res| return res;
        }
        if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense() or c.items.len == 0) and (c.kind == .object or c.props != null or c.class_id != null)) {
            if (resolveMethodIC(c, name, base, args, ic, drop_base)) |res| return res;
            if (@call(.never_inline, populateMethodIC, .{ c, name, ic })) |r| return callMethodSlot(c, base, args, r.slot, r.code, drop_base);
        }
        return Builtins.method(name, if (drop_base) base else base.read(), args);
    }

    fn methodIC(comptime name: []const u8, base: V, args: []const V, ic: *MethodIC) V {
        return methodICMode(name, base, args, ic, true);
    }

    pub fn methodBorrowedIC(comptime name: []const u8, base: V, args: []const V, ic: *MethodIC) V {
        return methodICMode(name, base, args, ic, false);
    }

    pub fn propTruthIC(obj: V, key: []const u8, ic: *PropIC) bool {
        if (obj.isCol()) {
            const c = obj.asCol();
            const s = c.shape_id;
            if (s != dict_shape and (!Collection.use_dense_vals or c.isDense())) {
                const fast: ?u32 = if (ic.lookupOrStub(s, key, false, 0)) |sl| sl else ic.lookupOrStub(s, key, false, negEpoch());
                if (fast) |si| {
                    if (si == PropIC.absent_slot and c.class_id == null) return false;
                    const sl = PropIC.slotAt(c, si);
                    if (!sl.isCall()) return if (sl.isNum()) (sl.asNum() != 0 and !std.math.isNan(sl.asNum())) else sl.truthy();
                }
            }
        }
        return Ops.truth(getStrBorrowedIC(obj, key, ic));
    }

    fn getSymbolProp(base: V, sid: u64) V {
        if (comptime !feat.symbol) unreachable;
        if (base.isCol() and base.asCol().kind == .object) {
            if (base.asCol().lookupSymbol(sid)) |slot| return slot.read();
            if (base.asCol().class_id != null) {
                if (Class.lookupSymbol(base.asCol(), sid, base)) |sv| return sv;
            }
            if (CallableProps.lookupProtoSymbol(base.asCol(), sid)) |slot| return slot.read();
        } else if (base.isCol()) {
            if (base.asCol().props) |p| {
                if (p.lookupSymbol(sid)) |slot| return slot.read();
                if (CallableProps.lookupProtoSymbol(p, sid)) |slot| return slot.read();
            }
        }
        if (comptime feat.async_rt) {
            if (base.isCol() and base.asCol().kind == .async_frame) {
                const gm = base.asCol().data.async_frame.?.gen_mode;
                if ((gm == .sync_gen and sid == SymbolRuntime.ITERATOR_ID) or (gm == .async_gen and sid == SymbolRuntime.ASYNC_ITERATOR_ID)) {
                    return Callable.make(GeneratorOps.selfIterThunk, 0, 0, &.{base.read()});
                }
            }
        }
        if (sid == SymbolRuntime.ITERATOR_ID) {
            const is_builtin_iter = base.isStr() or (base.isCol() and switch (base.asCol().kind) {
                .array, .map, .set, .iterator, .bytes, .typed_array, .search_params, .headers, .form_data, .mime_params => true,
                else => false,
            });
            if (is_builtin_iter) {
                return V.makeCall(.{ .code = struct {
                    fn f(fr: Frame) V {
                        defer Builtins.release(fr.args);
                        return Collection.makeForOf(fr.receiver.read());
                    }
                }.f, .arity = 0, .named = 0, .env = null });
            }
        }
        return .undef;
    }

    const negEpoch = ShapeTable.negEpoch;
    const isSpecialProtoKey = ShapeTable.isSpecialProtoKey;

    fn fallbackOrRecordAbsent(self: *Collection, name: []const u8, ic: *PropIC) V {
        const res = fallbackProperty(self, name);
        if (res.isUndef() and self.kind == .object and self.shape_id != dict_shape and (!Collection.use_dense_vals or self.isDense()) and !self.has_proto and !self.has_accessor and self.class_id == null and self.props == null and !isSpecialProtoKey(name)) {
            const nep = negEpoch();
            if (nep != 0) ic.recordAbsent(self.shape_id, name, nep);
        }
        return res;
    }

    fn fallbackProperty(self: *Collection, name: []const u8) V {
        if (self.kind == .object and self.has_proto) {
            if (self.lookup("\x00proto")) |ps| {
                if (ps.isNil()) return .undef;
            }
        }
        if (comptime feat.obj_extra) {
            if (std.mem.eql(u8, name, "__proto__")) return ObjectExtra.getPrototypeOf(&.{V.makeCol(self).read()});
            if (self.kind == .array) {
                const ap = Objects.protoSentinel(1, &.{});
                defer ap.drop();
                if (ap.asCol().lookup(name)) |sl| return sl.read();
            }
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "hasOwnProperty") or std.mem.eql(u8, name, "valueOf") or std.mem.eql(u8, name, "propertyIsEnumerable") or std.mem.eql(u8, name, "constructor")) {
                const own_p = ObjectExtra.getPrototypeOf(&.{V.makeCol(self).read()});
                defer own_p.drop();
                if (own_p.isCol()) {
                    if (own_p.asCol().lookup(name)) |sl| return sl.read();
                }
                const proto = Objects.protoSentinel(0, &.{});
                defer proto.drop();
                if (proto.asCol().lookup(name)) |sl| return sl.read();
            }
        }
        if (isSpecialProtoKey(name)) return .undef;
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            for ([_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" }) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            return .undef;
        }
        if (self.kind == .date) {
            const dm = [_][]const u8{
                "getTime",     "setTime",        "toISOString", "toUTCString",   "toDateString",    "toTimeString",       "toJSON",          "getTimezoneOffset",
                "getFullYear", "getUTCFullYear", "getMonth",    "getUTCMonth",   "getDate",         "getUTCDate",         "getDay",          "getUTCDay",
                "getHours",    "getUTCHours",    "getMinutes",  "getUTCMinutes", "getSeconds",      "getUTCSeconds",      "getMilliseconds", "getUTCMilliseconds",
                "setFullYear", "setUTCFullYear", "setMonth",    "setUTCMonth",   "setDate",         "setUTCDate",         "setHours",        "setUTCHours",
                "setMinutes",  "setUTCMinutes",  "setSeconds",  "setUTCSeconds", "setMilliseconds", "setUTCMilliseconds",
            };

            for (dm) |s| if (std.mem.eql(u8, name, s)) fail("date methods require direct calls");
            return .undef;
        }

        return .undef;
    }

    fn defineArrayProp(self: *Collection, prop_name: []const u8, stored: V) void {
        if (std.mem.eql(u8, prop_name, "length")) {
            defer stored.drop();
            const n = NumberBuiltin.toNumber(stored);
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n) {
                _ = Flow.throwError("RangeError", "Invalid array length");
                return;
            }

            const new_len: usize = @intFromFloat(n);
            const old_len = self.items.len;
            if (new_len < old_len) for (self.items[new_len..]) |it| it.drop();
            if (new_len != old_len) self.resizeItems(new_len);
            if (new_len > old_len) @memset(self.items[old_len..], .undef);
            return;
        }

        if (Objects.arrayIndex(prop_name)) |idx| {
            if (idx >= 1_048_576) {
                stored.drop();
                fail("write requires an existing property or array index");
            }

            if (!self.is_extensible) return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");

            const old_len = self.items.len;
            self.resizeItems(@as(usize, idx) + 1);
            if (idx > old_len) @memset(self.items[old_len..idx], .undef);
            self.items[idx] = stored;
            return;
        }

        if (!self.is_extensible) return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");

        const props = CallableProps.ensureExpando(self);
        if (props.lookup(prop_name)) |dest| dest.replace(stored) else props.appendPair(str(prop_name), stored);
    }
};
