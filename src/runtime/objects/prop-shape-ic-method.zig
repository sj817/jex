// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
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
const ShapeTableIcOps = _zls.ShapeTableIcOps;
const StubCache = _zls.StubCache;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
// @jex-zls:end

pub const ShapeTableIcMethod = struct {
    const dict_shape: u32 = ShapeTable.dict_shape;
    const hasDenseProto = ShapeTableIcOps.hasDenseProto;
    const getStrBorrowedIC = ShapeTableIcOps.getStrBorrowedIC;
    inline fn callMethodSlot(
        c: *Collection,
        base: V,
        args: []const V,
        slot_idx: u32,
        code: ?*const fn (Frame) V,
        comptime drop_base: bool,
    ) V {
        if (slot_idx == std.math.maxInt(u32)) {
            defer if (drop_base) base.drop();
            return code.?(.{ .receiver = base, .args = args });
        }
        const sl = &c.items[slot_idx];
        if (sl.isCall() and sl.asCall().env == null) {
            defer if (drop_base) base.drop();
            return sl.asCall().callWithReceiver(base, args);
        }
        const recv = if (drop_base) base else base.read();
        return CallableProps.invokeSlot(sl, recv, args);
    }

    const ResolvedMeth = struct { slot: u32, code: ?*const fn (Frame) V };

    inline fn resolveMethodIC(
        c: *Collection,
        name: []const u8,
        base: V,
        args: []const V,
        ic: *MethodIC,
        comptime drop_base: bool,
    ) ?V {
        const ep = StubCache.curEpoch();
        if (ic.lookup(c.shape_id, ep)) |idx| {
            return callMethodSlot(c, base, args, ic.slots[idx], ic.codes[idx], drop_base);
        }
        if (StubCache.getMeth(c.shape_id, name, ep)) |e| {
            ic.record(c.shape_id, e.slot, e.code, ep);
            return callMethodSlot(c, base, args, e.slot, e.code, drop_base);
        }
        return null;
    }

    fn populateMethodIC(c: *Collection, name: []const u8, ic: *MethodIC) ?ResolvedMeth {
        const bad_dense = Collection.use_dense_vals and !c.isDense() and c.items.len != 0;
        if (c.shape_id == dict_shape or bad_dense) return null;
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
        const code: ?*const fn (Frame) V = blk: {
            if (c.class_id) |cid| {
                if (Class.hasDynProps(cid)) break :blk null;
                const m = Class.findMethod(cid, c.is_class, name) orelse break :blk null;
                break :blk m.code;
            }
            if (c.kind == .object and c.shape_id != 0 and (c.has_proto or hasDenseProto(c.shape_id))) {
                const psl = CallableProps.lookupProtoSlot(c, name) orelse break :blk null;
                if (psl.isCall() and psl.asCall().env == null) break :blk psl.asCall().code;
            }
            break :blk null;
        };
        if (code) |mc| {
            ic.record(c.shape_id, std.math.maxInt(u32), mc, ep);
            StubCache.putMeth(c.shape_id, name, ep, std.math.maxInt(u32), mc);
            return .{ .slot = std.math.maxInt(u32), .code = mc };
        }
        return null;
    }

    inline fn methodICMode(
        comptime name: []const u8,
        base: V,
        args: []const V,
        ic: *MethodIC,
        comptime drop_base: bool,
    ) V {
        const op: MethodIC.BuiltinOp = comptime MethodIC.resolveBuiltinOp(name);
        if (!base.isCol()) {
            if (comptime MethodIC.isStrOp(op)) {
                if (base.isStr()) return MethodIC.dispatchStrMode(op, name, base, args, drop_base);
            }
            return Builtins.method(name, if (drop_base) base else base.read(), args);
        }
        const c = base.asCol();
        if (comptime op == .arr_push or op == .arr_pop or op == .arr_slice) {
            if (MethodIC.tryArrayFastMode(name, c, base, args, drop_base)) |res| return res;
        }
        if (comptime op == .map_get or op == .map_set or op == .set_has or op == .set_add) {
            if (MethodIC.tryMapSetFastMode(op, c, base, args, drop_base)) |res| return res;
        }
        const dense_ok = !Collection.use_dense_vals or c.isDense() or c.items.len == 0;
        const has_props = c.kind == .object or c.props != null or c.class_id != null;
        if (c.shape_id != dict_shape and dense_ok and has_props) {
            if (resolveMethodIC(c, name, base, args, ic, drop_base)) |res| return res;
            if (@call(.never_inline, populateMethodIC, .{ c, name, ic })) |r| {
                return callMethodSlot(c, base, args, r.slot, r.code, drop_base);
            }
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
                const fast: ?u32 = ic.lookupReadOrMega(s, key, StubCache.curEpoch(), negEpoch());
                if (fast) |si| {
                    if (si == PropIC.absent_slot and c.class_id == null) return false;
                    const sl = PropIC.slotAt(c, si);
                    if (!sl.isCall()) {
                        if (sl.isNum()) return sl.asNum() != 0 and !std.math.isNan(sl.asNum());
                        return sl.truthy();
                    }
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
                if (ClassCache.lookupSymbol(base.asCol(), sid, base)) |sv| return sv;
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
                const is_sync = gm == .sync_gen and sid == SymbolRuntime.ITERATOR_ID;
                const is_async = gm == .async_gen and sid == SymbolRuntime.ASYNC_ITERATOR_ID;
                if (is_sync or is_async) {
                    return Callable.make(GeneratorOps.selfIterThunk, 0, 0, &.{base.read()});
                }
            }
        }
        if (sid == SymbolRuntime.ITERATOR_ID) {
            const is_builtin_iter = base.isStr() or (base.isCol() and switch (base.asCol().kind) {
                .array,
                .map,
                .set,
                .iterator,
                .bytes,
                .typed_array,
                .search_params,
                .headers,
                .form_data,
                .mime_params,
                => true,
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
        const dense_ok = !Collection.use_dense_vals or self.isDense();
        const plain = self.kind == .object and self.shape_id != dict_shape and dense_ok and
            !self.has_proto and !self.has_accessor and self.class_id == null and self.props == null;
        if (res.isUndef() and plain and !isSpecialProtoKey(name)) {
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
            if (std.mem.eql(u8, name, "__proto__")) {
                return ObjectExtra.getPrototypeOf(&.{V.makeCol(self).read()});
            }
            if (self.kind == .array) {
                const ap = Objects.protoSentinel(1, &.{});
                defer ap.drop();
                if (ap.asCol().lookup(name)) |sl| return sl.read();
            }
            const is_obj_proto_key = std.mem.eql(u8, name, "toString") or
                std.mem.eql(u8, name, "hasOwnProperty") or
                std.mem.eql(u8, name, "valueOf") or
                std.mem.eql(u8, name, "propertyIsEnumerable") or
                std.mem.eql(u8, name, "constructor");
            if (is_obj_proto_key) {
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
            const cm = [_][]const u8{
                "set",  "get",    "has",     "delete",  "clear", "add",
                "keys", "values", "entries", "forEach", "next",
            };
            for (cm) |s| {
                if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            }
            return .undef;
        }
        if (self.kind == .date) {
            const dm = [_][]const u8{
                "getTime",         "setTime",            "toISOString",     "toUTCString",
                "toDateString",    "toTimeString",       "toJSON",          "getTimezoneOffset",
                "getFullYear",     "getUTCFullYear",     "getMonth",        "getUTCMonth",
                "getDate",         "getUTCDate",         "getDay",          "getUTCDay",
                "getHours",        "getUTCHours",        "getMinutes",      "getUTCMinutes",
                "getSeconds",      "getUTCSeconds",      "getMilliseconds", "getUTCMilliseconds",
                "setFullYear",     "setUTCFullYear",     "setMonth",        "setUTCMonth",
                "setDate",         "setUTCDate",         "setHours",        "setUTCHours",
                "setMinutes",      "setUTCMinutes",      "setSeconds",      "setUTCSeconds",
                "setMilliseconds", "setUTCMilliseconds",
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

            if (!self.is_extensible) {
                return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");
            }

            const old_len = self.items.len;
            self.resizeItems(@as(usize, idx) + 1);
            if (idx > old_len) @memset(self.items[old_len..idx], .undef);
            self.items[idx] = stored;
            return;
        }

        if (!self.is_extensible) {
            return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");
        }

        const props = CallableProps.ensureExpando(self);
        if (props.lookup(prop_name)) |dest| {
            dest.replace(stored);
        } else {
            props.appendPair(str(prop_name), stored);
        }
    }
};
