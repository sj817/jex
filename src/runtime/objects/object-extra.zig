// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const MapTable = _zls.MapTable;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const SetExtra = _zls.SetExtra;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectExtra = struct {
    const eq = std.mem.eql;

    fn isCyclic(v: V, target: *Collection) bool {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return false;
        const node = v.storage() orelse return false;
        Collection.epoch += 1;
        return node.reaches(target);
    }

    fn writeProp(c: *Collection, k: V, value: V, frozen_msg: []const u8, ext_msg: []const u8) bool {
        const existing = c.lookup(k.asStr().bytes);
        if ((existing != null and c.is_frozen) or (existing == null and !c.is_extensible)) {
            value.drop();
            _ = Flow.throwError("TypeError", if (existing != null) frozen_msg else ext_msg);
            return false;
        }
        if (isCyclic(value, c)) fail("cyclic reference");
        if (existing) |dest| dest.replace(value) else c.appendPair(k.read(), value);
        return true;
    }

    fn setOrAppendProp(c: *Collection, key: V, value: V) void {
        defer key.drop();
        if (c.kind != .object) {
            value.drop();
            _ = Flow.throwError("TypeError", "Target must be a plain object");
            return;
        }
        const k = Objects.keyString(key);
        defer k.drop();
        _ = writeProp(c, k, value, "Cannot assign to read only property of object", "Cannot add property, object is not extensible");
    }

    fn tryApplyAccessor(c: *Collection, owner: ?*Collection, key: V, desc_v: V) ?bool {
        const g = desc_v.asCol().lookup("get");
        const s = desc_v.asCol().lookup("set");
        if (g == null and s == null) return null;
        if (owner) |o| {
            if (o.kind == .array) {
                var items: [4]V = undefined;
                var n: usize = 0;
                var detached = false;
                inline for (.{ .{ "get", g }, .{ "set", s } }) |p| if (p[1]) |sl| {
                    const raw = sl.read();
                    const d = CallableProps.detachClosureFor(o, raw);
                    if (d != null) detached = true;
                    items[n] = str(p[0]);
                    items[n + 1] = d orelse raw;
                    n += 2;
                };
                if (!detached) Builtins.release(items[0..n]) else {
                    const tmp = Collection.make(false, items[0..n]);
                    defer tmp.drop();
                    return Es2025Extra.applyAccessorDesc(c, owner, key, tmp);
                }
            }
        }
        return Es2025Extra.applyAccessorDesc(c, owner, key, desc_v);
    }

    fn applyDescriptor(c: *Collection, owner: ?*Collection, key: V, desc_v: V) bool {
        if (!desc_v.isCol() or desc_v.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        if (tryApplyAccessor(c, owner, key, desc_v)) |ok| return ok;
        const val_slot = desc_v.asCol().lookup("value");
        if (c.lookup(key.asStr().bytes) != null and val_slot == null) {
            if (c.is_frozen) {
                _ = Flow.throwError("TypeError", "Cannot redefine property");
                return false;
            }
            return true;
        }
        const val = if (val_slot) |slot| slot.read() else V.undef;
        return writeValueProp(c, owner, key, val);
    }

    fn writeValueProp(c: *Collection, owner: ?*Collection, key: V, raw_val: V) bool {
        var val = raw_val;
        if (CallableProps.detachClosureFor(owner orelse c, val)) |d| val = d;
        if (owner) |o| {
            if (isCyclic(val, o)) fail("cyclic reference");
        }
        return writeProp(c, key, val, "Cannot redefine property", "Cannot define property, object is not extensible");
    }

    pub fn defineValueFast(target: V, key: V, val: V, enumerable: bool, writable: bool, configurable: bool) V {
        _ = .{ enumerable, writable, configurable };
        if (!target.isCol() and !target.isCall()) return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        if (!use_arc) fail("Object.defineProperty requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return Flow.throwError("TypeError", "Object.defineProperty target must be a plain object");
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                resolved.props.assignProp(key.read(), val.read());
                return if (pending == null) target.read() else .undef;
            }
        }
        const k = Objects.keyString(key);
        defer k.drop();
        return if (writeValueProp(resolved.props, resolved.owner, k, val.read())) target.read() else .undef;
    }

    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() and !obj.isCall()) return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        const desc = Builtins.arg(args, 2);
        if (!desc.isCol() or desc.asCol().kind != .object) return Flow.throwError("TypeError", "Property description must be an object");
        if (!use_arc) fail("Object.defineProperty requires ARC");
        const target = CallableProps.resolveMetaTarget(obj, true) orelse return Flow.throwError("TypeError", "Object.defineProperty target must be a plain object");
        const raw_key = Builtins.arg(args, 1);
        if (comptime feat.symbol)
            if (raw_key.isCol() and raw_key.asCol().kind == .symbol)
                return if (Es2025Extra.applySymbolDescriptor(target.props, raw_key, desc)) obj.read() else .undef;
        const key = Objects.keyString(raw_key);
        defer key.drop();
        return if (applyDescriptor(target.props, target.owner, key, desc)) obj.read() else .undef;
    }

    fn applyPropsObject(dst: *Collection, props: *Collection) bool {
        if (props.kind == .object and !props.is_error) {
            if (props.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const n = ShapeTable.fillKeys(props.shape_id, kbuf[0..props.items.len]);
                var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
                for (0..n) |i| {
                    pbuf[i * 2] = kbuf[i];
                    pbuf[i * 2 + 1] = props.items[i];
                }
                const order = Objects.ownIndices(pbuf[0 .. n * 2]);
                defer allocator.free(order);
                for (order) |pos| if (!applyDescriptor(dst, dst, pbuf[pos], pbuf[pos + 1])) return false;
                return Es2025Extra.applyPropsSymbols(dst, props);
            }
            const order = Objects.ownIndices(props.items);
            defer allocator.free(order);
            for (order) |pos| if (!applyDescriptor(dst, dst, props.items[pos], props.items[pos + 1])) return false;
            return Es2025Extra.applyPropsSymbols(dst, props);
        }
        if (props.kind == .array) {
            for (props.items, 0..) |desc, i| {
                const key = Objects.indexKey(i);
                defer key.drop();
                if (!applyDescriptor(dst, dst, key, desc)) return false;
            }
        }
        return true;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const proto = Builtins.arg(args, 0);
        if (!proto.isNil() and !proto.isCol() and !proto.isCall())
            return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        const res = Collection.make(false, &.{});
        if (proto.isCol() and !proto.asCol().is_class and proto.asCol().class_id != null) {
            res.asCol().class_id = proto.asCol().class_id;
        }
        if ((proto.isNil() or proto.isCol() or proto.isCall()) and !isCyclic(proto, res.asCol()))
            res.asCol().appendPair(str("\x00proto"), proto.read());
        const props = Builtins.arg(args, 1);
        if (props.isUndef()) return res;
        if (!props.isCol()) {
            res.drop();
            return Flow.throwError("TypeError", "Object.create propertiesObject must be an object");
        }
        return if (applyPropsObject(res.asCol(), props.asCol())) res else SetExtra.abortSet(res);
    }

    fn getOwnPropertyNames(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var pack: Pack = .{};
        defer pack.free();
        if (obj.isStr()) {
            const len = std.unicode.calcUtf16LeLen(obj.asStr().bytes) catch fail("invalid UTF-8");
            for (0..len) |i| pack.add(Objects.indexKey(i));
            pack.add(str("length"));
            return Collection.make(true, pack.values.items);
        }
        if (obj.isCall()) {
            CallableProps.getCallableOwnNames(obj.asCall(), false, &pack);
            return Collection.make(true, pack.values.items);
        }
        if (!obj.isCol()) return Collection.make(true, &.{});
        const c = obj.asCol();
        switch (c.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(c, false);
                defer allocator.free(keys);
                for (keys) |kv| pack.add(kv);
            },
            .array => {
                for (0..c.items.len) |i| pack.add(Objects.indexKey(i));
                pack.add(str("length"));
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index != null) {
                        for ([_][]const u8{ "index", "input", "groups" }) |k| pack.add(str(k));
                    }
                }
            },
            .regexp => pack.add(str("lastIndex")),
            .bytes => if (comptime feat.binary) for (0..c.data.bytes.?.len) |i| pack.add(Objects.indexKey(i)),
            .typed_array => if (comptime feat.binary) for (0..c.data.typed_array.?.len) |i| pack.add(Objects.indexKey(i)),
            .proxy => if (comptime feat.proxy) {
                const keys = ProxyOps.trapOwnKeys(obj) orelse return .undef;
                defer allocator.free(keys);
                for (keys) |kv| if (kv.isStr()) pack.add(kv) else kv.drop();
            },
            else => {},
        }
        return Collection.make(true, pack.values.items);
    }

    fn makeDescriptor(val: V, writable: bool, enumerable: bool, configurable: bool) V {
        return Collection.make(false, &.{ str("value"), val, str("writable"), boolean(writable), str("enumerable"), boolean(enumerable), str("configurable"), boolean(configurable) });
    }

    fn getOwnPropertyDescriptor(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                return if (obj.asCol().data.proxy.?.checkRevoked()) getOwnPropertyDescriptor(&.{ obj.asCol().data.proxy.?.target.read(), Builtins.arg(args, 1).read() }) else .undef;
            }
        }
        var buf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 1), &buf);
        if (obj.isStr()) {
            if (eq(u8, key, "length")) {
                return makeDescriptor(Builtins.size(std.unicode.calcUtf16LeLen(obj.asStr().bytes) catch fail("invalid UTF-8")), false, false, false);
            }
            if (Objects.arrayIndex(key)) |idx| {
                const s = Builtins.units(obj.asStr().bytes);
                defer allocator.free(s);
                if (idx < s.len) {
                    return makeDescriptor(Builtins.fromUnits(s[idx..][0..1]), false, true, false);
                }
            }
            return .undef;
        }
        if (obj.isCall()) return CallableProps.getCallableDesc(obj.asCall(), key);
        if (!obj.isCol()) return .undef;
        const c = obj.asCol();
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        return switch (c.kind) {
            .object => blk: {
                if (key.len > 0 and key[0] == 0) break :blk .undef;
                if (c.lookup(key)) |slot| {
                    break :blk makeDescriptor(CallableProps.rehydrateOwner(slot.*, obj), wr, !LangOps.isErrorHiddenKey(c, key), cfg);
                }
                const g = LangOps.lookupAccessor(c, "\x00g:", key);
                const s = LangOps.lookupAccessor(c, "\x00s:", key);
                if (g != null or s != null) {
                    break :blk Collection.make(false, &.{ str("get"), if (g) |gv| gv.read() else .undef, str("set"), if (s) |sv| sv.read() else .undef, str("enumerable"), boolean(true), str("configurable"), boolean(cfg) });
                }
                break :blk .undef;
            },
            .array => blk: {
                if (eq(u8, key, "length")) {
                    break :blk makeDescriptor(Builtins.size(c.items.len), wr, false, false);
                }
                if (c.lookup(key)) |slot| {
                    break :blk makeDescriptor(slot.read(), wr, true, cfg);
                }
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index) |idx| {
                        if (eq(u8, key, "index")) break :blk makeDescriptor(Builtins.size(idx), wr, true, cfg);
                        if (eq(u8, key, "input")) break :blk makeDescriptor(if (ex.match_input) |iv| iv.read() else .undef, wr, true, cfg);
                        if (eq(u8, key, "groups")) break :blk makeDescriptor(if (ex.match_groups) |gv| gv.read() else .undef, wr, true, cfg);
                    }
                }
                break :blk .undef;
            },
            .regexp => if (comptime feat.regex) (if (eq(u8, key, "lastIndex")) makeDescriptor(num(c.data.regex.?.last_index), true, false, false) else .undef) else .undef,
            .bytes => if (comptime feat.binary) (if (Objects.arrayIndex(key)) |idx| (if (idx < c.data.bytes.?.len) makeDescriptor(num(@floatFromInt(c.data.bytes.?.slice()[idx])), true, true, true) else .undef) else .undef) else .undef,
            .typed_array => if (comptime feat.binary) (if (Objects.arrayIndex(key)) |idx| (if (idx < c.data.typed_array.?.len) makeDescriptor(if (BigIntTypedArray.isBigIntKind(c.data.typed_array.?.elem_kind)) BigIntTypedArray.readElemV(c.data.typed_array.?, idx) else num(c.data.typed_array.?.getElem(idx)), true, true, true) else .undef) else .undef) else .undef,
            else => .undef,
        };
    }

    fn setIntegrity(args: []const V, comptime frz: bool, comptime sl: bool) V {
        defer Builtins.release(args);
        const out = Builtins.arg(args, 0).read();
        const target_c: ?*Collection = if (out.isCol()) out.asCol() else if (out.isCall()) CallableProps.ensureProps(out.asCall()) else null;
        if (target_c) |c| {
            if (frz) {
                c.is_frozen = true;
                c.ensurePairs();
                c.shape_id = 0;
            }
            if (sl) c.is_sealed = true;
            c.is_extensible = false;
        }
        return out;
    }

    fn freeze(args: []const V) V {
        return setIntegrity(args, true, true);
    }

    fn seal(args: []const V) V {
        return setIntegrity(args, false, true);
    }

    fn preventExtensions(args: []const V) V {
        return setIntegrity(args, false, false);
    }

    fn checkIntegrity(args: []const V, comptime kind: enum { frozen, sealed, extensible }) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        const p: ?*Collection = if (v.isCol()) v.asCol() else if (v.isCall()) CallableProps.getProps(v.asCall()) else null;
        if (p) |c| {
            return boolean(if (kind == .frozen) c.is_frozen else if (kind == .sealed) c.is_sealed else c.is_extensible);
        }
        return boolean(if (v.isCall()) kind == .extensible else kind != .extensible);
    }

    fn isFrozen(args: []const V) V {
        return checkIntegrity(args, .frozen);
    }

    fn isSealed(args: []const V) V {
        return checkIntegrity(args, .sealed);
    }

    fn isExtensible(args: []const V) V {
        return checkIntegrity(args, .extensible);
    }

    fn groupByImpl(args: []const V, comptime as_map: bool) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(src)) {
            return Flow.throwError("TypeError", if (as_map) "Map.groupBy items is not iterable" else "Object.groupBy items is not iterable");
        }
        const cb = Builtins.arg(args, 1);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", if (as_map) "Map.groupBy callback must be a function" else "Object.groupBy callback must be a function");
        }
        const res = if (as_map) Collection.makeTable(.map) else Collection.make(false, &.{});
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        var idx: usize = 0;
        while (iter.next()) |item| : (idx += 1) {
            defer item.drop();
            const raw_key = cb.asCall().callback(&.{ item, Builtins.size(idx) });
            defer raw_key.drop();
            if (pending != null) return SetExtra.abortSet(res);
            if (as_map) {
                const table = res.asCol().data.table.?;
                const nk = MapTable.normalizeKey(raw_key);
                if (table.index.get(nk)) |pos| table.entries.items[pos].value.asCol().pushItem(item.read()) else {
                    const arr = Collection.make(true, &.{item.read()});
                    defer arr.drop();
                    table.set(res.asCol(), nk, arr, false);
                }
            } else {
                const key = Objects.keyString(raw_key);
                defer key.drop();
                if (res.asCol().lookup(key.asStr().bytes)) |slot| {
                    slot.asCol().pushItem(item.read());
                } else {
                    res.asCol().appendPair(key.read(), Collection.make(true, &.{item.read()}));
                }
            }
        }
        return res;
    }

    fn groupBy(args: []const V) V {
        return groupByImpl(args, false);
    }

    fn getPrototypeOf(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v.isNil() or v.isUndef()) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(v)) return ProxyOps.trapGetPrototypeOf(v);
        }
        if (CallableProps.resolveMetaTarget(v, false)) |t| {
            if (t.props.lookup("\x00proto")) |sl| return sl.read();
        }
        if (v.isCol() and v.asCol().kind == .object) {
            if (Objects.proto_sentinels[0]) |op| {
                if (v.asCol().id == op.id) return .nil;
            }
            if (comptime @hasDecl(Class, "protoOf")) {
                if (Class.protoOf(v.asCol())) |pv| return pv;
            }
        }
        if (comptime feat.obj_extra) {
            if (v.isCall()) return Objects.protoSentinel(4, &.{});
            if (v.isStr()) return Objects.protoSentinel(2, &.{});
            if (v.isNum()) return Objects.protoSentinel(3, &.{});
            if (v.isCol()) {
                inline for (.{
                    .{ .array, 1 },
                    .{ .regexp, 6 },
                    .{ .date, 7 },
                    .{ .map, 8 },
                    .{ .set, 9 },
                    .{ .weak_map, 10 },
                    .{ .weak_set, 11 },
                }) |m| {
                    if (v.asCol().kind == m[0]) return Objects.protoSentinel(m[1], &.{});
                }
            }
        }

        return Objects.protoSentinel(0, &.{});
    }

    fn setPrototypeOf(args: []const V) V {
        if (!use_arc) fail("Object.setPrototypeOf requires ARC");
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        const proto = Builtins.arg(args, 1);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Object.setPrototypeOf called on null or undefined");
        }

        if (!proto.isNil() and !ReflectOps.isObjectOrFn(proto)) {
            return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        }

        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                if (ProxyOps.trapSetPrototypeOf(obj, proto)) return obj.read();
                return if (pending != null) .undef else Flow.throwError("TypeError", "'setPrototypeOf' on proxy: trap returned falsish");
            }
        }

        const t = CallableProps.resolveMetaTarget(obj, true) orelse return obj.read();
        if (!t.props.is_extensible) {
            if (t.props.lookup("\x00proto")) |sl| {
                if (sl.same(proto)) return obj.read();
            }

            return Flow.throwError("TypeError", "Object is not extensible");
        }

        if (isCyclic(proto, t.props) or (t.owner != null and isCyclic(proto, t.owner.?))) {
            return Flow.throwError("TypeError", "Cyclic __proto__ value");
        }

        if (t.props.lookup("\x00proto")) |sl| {
            sl.replace(proto.read());
        } else {
            t.props.appendPair(str("\x00proto"), proto.read());
        }
        t.props.ensurePairs();
        t.props.shape_id = 0;
        return obj.read();
    }
};
