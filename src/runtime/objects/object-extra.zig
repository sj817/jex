// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const BufferVarInt = _zls.BufferVarInt;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const MapTable = _zls.MapTable;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const PromiseComb = _zls.PromiseComb;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const StringExtra = _zls.StringExtra;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ErrorExtra = struct {
    fn extractCause(opt: V) ?V {
        if (opt == .collection and opt.collection.kind == .object) if (opt.collection.lookup("cause")) |slot| return slot.read();
        return null;
    }
    fn finishError(err_name: []const u8, msg_v: V, errs: ?V, opt: V) V {
        var pack: Pack = .{};
        defer pack.free();
        const text = if (msg_v == .undef) str("") else if (msg_v == .str) msg_v.read() else plus(str(""), msg_v.read());
        for ([_]V{ str("name"), str(err_name), str("message"), text }) |v| pack.add(v);
        if (errs) |arr| for ([_]V{ str("errors"), arr }) |v| pack.add(v);
        if (extractCause(opt)) |c| for ([_]V{ str("cause"), c }) |v| pack.add(v);
        const value = Collection.make(false, pack.values.items);
        value.collection.is_error = true;
        CallStack.attach(value.collection);
        return value;
    }
    fn makeSpecificError(comptime err_name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        return finishError(err_name, Builtins.arg(args, 0), null, Builtins.arg(args, 1));
    }
    fn makeAggregateError(args: []const V) V {
        defer Builtins.release(args);
        const errors_src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(errors_src)) return Flow.throwError("TypeError", "AggregateError errors is not iterable");
        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(errors_src);
        defer iter.deinit();
        while (iter.next()) |item| pack.add(item);
        return finishError("AggregateError", Builtins.arg(args, 1), Collection.make(true, pack.values.items), Builtins.arg(args, 2));
    }
    fn isErrorNamed(comptime err_name: []const u8, value: V) V {
        defer value.drop();
        if (value != .collection or !value.collection.is_error) return boolean(false);
        var cursor = value.collection.class_id;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            if (Class.table[id].builtin_error) |bn| if (std.mem.eql(u8, bn, err_name)) return boolean(true);
        }
        if (value.collection.lookup("name")) |slot| if (slot.* == .str and std.mem.eql(u8, slot.str.bytes, err_name)) return boolean(true);
        return boolean(false);
    }
};
pub const ObjectExtra = struct {
    const eq = std.mem.eql;
    fn isCyclic(v: V, target: *Collection) bool {
        const node = v.storage() orelse return false;
        Collection.epoch += 1;
        return node.reaches(target);
    }
    fn writeProp(c: *Collection, k: V, value: V, frozen_msg: []const u8, ext_msg: []const u8) bool {
        const existing = c.lookup(k.str.bytes);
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
        const g = desc_v.collection.lookup("get");
        const s = desc_v.collection.lookup("set");
        if (g == null and s == null) return null;
        if (owner) |o| if (o.kind == .array) {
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
        };
        return Es2025Extra.applyAccessorDesc(c, owner, key, desc_v);
    }
    fn applyDescriptor(c: *Collection, owner: ?*Collection, key: V, desc_v: V) bool {
        if (desc_v != .collection or desc_v.collection.kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        if (tryApplyAccessor(c, owner, key, desc_v)) |ok| return ok;
        const val_slot = desc_v.collection.lookup("value");
        if (c.lookup(key.str.bytes) != null and val_slot == null) {
            if (c.is_frozen) {
                _ = Flow.throwError("TypeError", "Cannot redefine property");
                return false;
            }
            return true;
        }
        var val = if (val_slot) |slot| slot.read() else .undef;
        if (CallableProps.detachClosureFor(owner orelse c, val)) |d| val = d;
        if (owner) |o| if (isCyclic(val, o)) fail("cyclic reference");
        return writeProp(c, key, val, "Cannot redefine property", "Cannot define property, object is not extensible");
    }
    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj != .collection and obj != .callable) return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        const desc = Builtins.arg(args, 2);
        if (desc != .collection or desc.collection.kind != .object) return Flow.throwError("TypeError", "Property description must be an object");
        if (!use_arc) fail("Object.defineProperty requires ARC");
        const target = CallableProps.resolveMetaTarget(obj, true) orelse return Flow.throwError("TypeError", "Object.defineProperty target must be a plain object");
        const raw_key = Builtins.arg(args, 1);
        if (comptime feat.symbol) if (raw_key == .collection and raw_key.collection.kind == .symbol)
            return if (Es2025Extra.applySymbolDescriptor(target.props, raw_key, desc)) obj.read() else .undef;
        const key = Objects.keyString(raw_key);
        defer key.drop();
        return if (applyDescriptor(target.props, target.owner, key, desc)) obj.read() else .undef;
    }
    fn applyPropsObject(dst: *Collection, props: *Collection) bool {
        if (props.kind == .object and !props.is_error) {
            props.ensurePairs();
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
        if (proto != .nil and proto != .collection and proto != .callable)
            return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        const res = Collection.make(false, &.{});
        if (proto == .collection and !proto.collection.is_class and proto.collection.class_id != null) res.collection.class_id = proto.collection.class_id;
        if ((proto == .nil or proto == .collection or proto == .callable) and !isCyclic(proto, res.collection))
            res.collection.appendPair(str("\x00proto"), proto.read());
        const props = Builtins.arg(args, 1);
        if (props == .undef) return res;
        if (props != .collection) {
            res.drop();
            return Flow.throwError("TypeError", "Object.create propertiesObject must be an object");
        }
        return if (applyPropsObject(res.collection, props.collection)) res else SetExtra.abortSet(res);
    }
    fn getOwnPropertyNames(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var pack: Pack = .{};
        defer pack.free();
        if (obj == .str) {
            const len = std.unicode.calcUtf16LeLen(obj.str.bytes) catch fail("invalid UTF-8");
            for (0..len) |i| pack.add(Objects.indexKey(i));
            pack.add(str("length"));
            return Collection.make(true, pack.values.items);
        }
        if (obj == .callable) {
            CallableProps.getCallableOwnNames(obj.callable, false, &pack);
            return Collection.make(true, pack.values.items);
        }
        if (obj != .collection) return Collection.make(true, &.{});
        const c = obj.collection;
        switch (c.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(c, false);
                defer allocator.free(keys);
                for (keys) |kv| pack.add(kv);
            },
            .array => {
                for (0..c.items.len) |i| pack.add(Objects.indexKey(i));
                pack.add(str("length"));
                if (c.arrayExtras()) |ex| if (ex.match_index != null) for ([_][]const u8{ "index", "input", "groups" }) |k| pack.add(str(k));
            },
            .regexp => pack.add(str("lastIndex")),
            .bytes => if (comptime feat.binary) for (0..c.data.bytes.?.len) |i| pack.add(Objects.indexKey(i)),
            .typed_array => if (comptime feat.binary) for (0..c.data.typed_array.?.len) |i| pack.add(Objects.indexKey(i)),
            .proxy => if (comptime feat.proxy) {
                const keys = ProxyOps.trapOwnKeys(obj) orelse return .undef;
                defer allocator.free(keys);
                for (keys) |kv| if (kv == .str) pack.add(kv) else kv.drop();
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
        if (obj == .nil or obj == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (comptime feat.proxy) if (ProxyOps.isProxy(obj)) return if (obj.collection.data.proxy.?.checkRevoked()) getOwnPropertyDescriptor(&.{ obj.collection.data.proxy.?.target.read(), Builtins.arg(args, 1).read() }) else .undef;
        var buf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 1), &buf);
        if (obj == .str) {
            if (eq(u8, key, "length")) return makeDescriptor(Builtins.size(std.unicode.calcUtf16LeLen(obj.str.bytes) catch fail("invalid UTF-8")), false, false, false);
            if (Objects.arrayIndex(key)) |idx| {
                const s = Builtins.units(obj.str.bytes);
                defer allocator.free(s);
                if (idx < s.len) return makeDescriptor(Builtins.fromUnits(s[idx..][0..1]), false, true, false);
            }
            return .undef;
        }
        if (obj == .callable) return CallableProps.getCallableDesc(obj.callable, key);
        if (obj != .collection) return .undef;
        const c = obj.collection;
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        return switch (c.kind) {
            .object => blk: {
                if (key.len > 0 and key[0] == 0) break :blk .undef;
                if (c.lookup(key)) |slot| break :blk makeDescriptor(CallableProps.rehydrateOwner(slot.*, obj), wr, !LangOps.isErrorHiddenKey(c, key), cfg);
                const g = LangOps.lookupAccessor(c, "\x00g:", key);
                const s = LangOps.lookupAccessor(c, "\x00s:", key);
                if (g != null or s != null) break :blk Collection.make(false, &.{ str("get"), if (g) |gv| gv.read() else .undef, str("set"), if (s) |sv| sv.read() else .undef, str("enumerable"), boolean(true), str("configurable"), boolean(cfg) });
                break :blk .undef;
            },
            .array => blk: {
                if (eq(u8, key, "length")) break :blk makeDescriptor(Builtins.size(c.items.len), wr, false, false);
                if (c.lookup(key)) |slot| break :blk makeDescriptor(slot.read(), wr, true, cfg);
                if (c.arrayExtras()) |ex| if (ex.match_index) |idx| {
                    if (eq(u8, key, "index")) break :blk makeDescriptor(Builtins.size(idx), wr, true, cfg);
                    if (eq(u8, key, "input")) break :blk makeDescriptor(if (ex.match_input) |iv| iv.read() else .undef, wr, true, cfg);
                    if (eq(u8, key, "groups")) break :blk makeDescriptor(if (ex.match_groups) |gv| gv.read() else .undef, wr, true, cfg);
                };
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
        const target_c: ?*Collection = if (out == .collection) out.collection else if (out == .callable) CallableProps.ensureProps(out.callable) else null;
        if (target_c) |c| {
            if (frz) {
                c.is_frozen = true;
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
        const p: ?*Collection = if (v == .collection) v.collection else if (v == .callable) CallableProps.getProps(v.callable) else null;
        if (p) |c| return boolean(if (kind == .frozen) c.is_frozen else if (kind == .sealed) c.is_sealed else c.is_extensible);
        return boolean(if (v == .callable) kind == .extensible else kind != .extensible);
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
        if (!Iterator.canIterate(src)) return Flow.throwError("TypeError", if (as_map) "Map.groupBy items is not iterable" else "Object.groupBy items is not iterable");
        const cb = Builtins.arg(args, 1);
        if (cb != .callable) return Flow.throwError("TypeError", if (as_map) "Map.groupBy callback must be a function" else "Object.groupBy callback must be a function");
        const res = if (as_map) Collection.makeTable(.map) else Collection.make(false, &.{});
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        var idx: usize = 0;
        while (iter.next()) |item| : (idx += 1) {
            defer item.drop();
            const raw_key = cb.callable.callback(&.{ item, Builtins.size(idx) });
            defer raw_key.drop();
            if (pending != null) return SetExtra.abortSet(res);
            if (as_map) {
                const table = res.collection.data.table.?;
                const nk = MapTable.normalizeKey(raw_key);
                if (table.index.get(nk)) |pos| table.entries.items[pos].value.collection.pushItem(item.read()) else {
                    const arr = Collection.make(true, &.{item.read()});
                    defer arr.drop();
                    table.set(res.collection, nk, arr, false);
                }
            } else {
                const key = Objects.keyString(raw_key);
                defer key.drop();
                if (res.collection.lookup(key.str.bytes)) |slot| slot.collection.pushItem(item.read()) else res.collection.appendPair(key.read(), Collection.make(true, &.{item.read()}));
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
        if (v == .nil or v == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (comptime feat.proxy) if (ProxyOps.isProxy(v)) return ProxyOps.trapGetPrototypeOf(v);
        if (CallableProps.resolveMetaTarget(v, false)) |t| {
            if (t.props.lookup("\x00proto")) |sl| return sl.read();
        }
        if (v == .collection and v.collection.kind == .object) {
            if (Objects.proto_sentinels[0]) |op| if (v.collection.id == op.id) return .nil;
            if (comptime @hasDecl(Class, "protoOf")) if (Class.protoOf(v.collection)) |pv| return pv;
        }
        if (comptime feat.obj_extra) {
            if (v == .callable) return Objects.protoSentinel(4, &.{});
            if (v == .str) return Objects.protoSentinel(2, &.{});
            if (v == .num) return Objects.protoSentinel(3, &.{});
            if (v == .collection) {
                inline for (.{ .{ .array, 1 }, .{ .regexp, 6 }, .{ .date, 7 }, .{ .map, 8 }, .{ .set, 9 }, .{ .weak_map, 10 }, .{ .weak_set, 11 } }) |m| {
                    if (v.collection.kind == m[0]) return Objects.protoSentinel(m[1], &.{});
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
        if (obj == .nil or obj == .undef) return Flow.throwError("TypeError", "Object.setPrototypeOf called on null or undefined");
        if (proto != .nil and !ReflectOps.isObjectOrFn(proto)) return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        if (comptime feat.proxy) if (ProxyOps.isProxy(obj)) {
            if (ProxyOps.trapSetPrototypeOf(obj, proto)) return obj.read();
            return if (pending != null) .undef else Flow.throwError("TypeError", "'setPrototypeOf' on proxy: trap returned falsish");
        };
        const t = CallableProps.resolveMetaTarget(obj, true) orelse return obj.read();
        if (!t.props.is_extensible) {
            if (t.props.lookup("\x00proto")) |sl| if (sl.same(proto)) return obj.read();
            return Flow.throwError("TypeError", "Object is not extensible");
        }
        if (isCyclic(proto, t.props) or (t.owner != null and isCyclic(proto, t.owner.?))) return Flow.throwError("TypeError", "Cyclic __proto__ value");
        if (t.props.lookup("\x00proto")) |sl| sl.replace(proto.read()) else t.props.appendPair(str("\x00proto"), proto.read());
        t.props.shape_id = 0;
        return obj.read();
    }
};
pub const SetExtra = struct {
    const eq = std.mem.eql;
    const SetLike = struct {
        table: ?*MapTable = null,
        size: f64,
        has_fn: ?Callable = null,
        keys_fn: ?Callable = null,
        fn typeErr(msg: []const u8) ?SetLike {
            _ = Flow.throwError("TypeError", msg);
            return null;
        }
        fn parse(other: V) ?SetLike {
            if (other != .collection) return typeErr("Argument must be a Set or Set-like object");
            const c = other.collection;
            if (c.kind == .set or c.kind == .map) return .{ .table = c.data.table.?, .size = @floatFromInt(c.data.table.?.count) };
            if (c.kind != .object) return typeErr("Argument must be a Set or Set-like object");
            const size_slot = c.lookup("size") orelse return typeErr("Set-like size is missing");
            if (size_slot.* == .callable or (size_slot.* == .collection and size_slot.collection.kind != .date)) return typeErr("Set-like size must be a number");
            const raw = NumberBuiltin.toNumber(size_slot.*);
            if (std.math.isNan(raw)) return typeErr("Set-like size must not be NaN");
            const sz = if (std.math.isInf(raw)) raw else @trunc(raw);
            if (sz < 0) {
                _ = Flow.throwError("RangeError", "Set-like size must be non-negative");
                return null;
            }
            const hs = c.lookup("has") orelse return typeErr("Set-like has is not callable");
            const ks = c.lookup("keys") orelse return typeErr("Set-like keys is not callable");
            if (hs.* != .callable or ks.* != .callable) return typeErr("Set-like method is not callable");
            return .{ .size = sz, .has_fn = hs.callable, .keys_fn = ks.callable };
        }
        fn has(self: SetLike, val: V) ?bool {
            if (self.table) |t| return t.has(val);
            const res = self.has_fn.?.callback(&.{val});
            if (pending != null) {
                res.drop();
                return null;
            }
            return res.truth();
        }
    };
    const SetLikeIter = struct {
        table: ?*MapTable = null,
        cursor: usize = 0,
        iter_v: V = .undef,
        next_fn: ?Callable = null,
        fn open(rec: SetLike) ?SetLikeIter {
            if (rec.table) |t| {
                t.iterators += 1;
                return .{ .table = t };
            }
            const iv = rec.keys_fn.?.call(&.{});
            if (pending != null) {
                iv.drop();
                return null;
            }
            if (iv == .collection and iv.collection.kind == .iterator) return .{ .iter_v = iv };
            if (iv == .collection and iv.collection.kind == .object) if (iv.collection.lookup("next")) |slot| if (slot.* == .callable) return .{ .iter_v = iv, .next_fn = slot.callable };
            iv.drop();
            _ = Flow.throwError("TypeError", "Set-like keys() did not return an iterator");
            return null;
        }
        fn deinit(self: *SetLikeIter) void {
            if (self.table) |t| {
                t.iterators -= 1;
                t.compact();
                self.table = null;
            }
            self.iter_v.drop();
            self.iter_v = .undef;
        }
        fn next(self: *SetLikeIter) ?V {
            if (self.table) |t| {
                while (self.cursor < t.entries.items.len) : (self.cursor += 1) if (t.entries.items[self.cursor].active) {
                    self.cursor += 1;
                    return t.entries.items[self.cursor - 1].key.read();
                };
                return null;
            }
            if (self.next_fn) |nf| {
                const step = nf.call(&.{});
                defer step.drop();
                if (pending != null) return null;
                if (step != .collection or step.collection.kind != .object) {
                    _ = Flow.throwError("TypeError", "Iterator result is not an object");
                    return null;
                }
                if (step.collection.lookup("done")) |d| if (d.truthy()) return null;
                return if (step.collection.lookup("value")) |v| v.read() else .undef;
            }
            return self.iter_v.collection.data.iter.?.step();
        }
    };
    fn mapGroupBy(args: []const V) V {
        return ObjectExtra.groupByImpl(args, true);
    }
    fn abortSet(res: V) V {
        res.drop();
        return .undef;
    }
    fn cloneSet(src: *MapTable) V {
        const res = Collection.makeTable(.set);
        for (src.entries.items) |row| if (row.active) res.collection.data.table.?.set(res.collection, row.key, .undef, true);
        return res;
    }
    fn scanSrcWithOther(src: *MapTable, rec: SetLike, comptime mode: enum { inter, diff, subset, disjoint }) V {
        const builds_set = comptime mode == .inter or mode == .diff;
        const expect = comptime mode == .inter or mode == .subset;
        const res: V = if (builds_set) Collection.makeTable(.set) else .undef;
        src.iterators += 1;
        defer {
            src.iterators -= 1;
            src.compact();
        }
        for (src.entries.items) |row| {
            if (!row.active) continue;
            const k = row.key.read();
            defer k.drop();
            const found = rec.has(k) orelse return if (builds_set) abortSet(res) else .undef;
            if (builds_set) {
                if (found == expect) res.collection.data.table.?.set(res.collection, k, .undef, true);
            } else if (found != expect) return boolean(false);
        }
        return if (builds_set) res else boolean(true);
    }
    fn allOtherInSrc(src: *MapTable, rec: SetLike, expect: bool) V {
        var it = SetLikeIter.open(rec) orelse return .undef;
        defer it.deinit();
        while (it.next()) |item| {
            defer item.drop();
            if (src.has(item) != expect) return boolean(false);
        }
        return if (pending != null) .undef else boolean(true);
    }
    fn setCombine(src: *MapTable, rec: SetLike, comptime op: enum { uni, inter, diff, sym }) V {
        const this_size: f64 = @floatFromInt(src.count);
        if (comptime op == .inter or op == .diff) if (this_size <= rec.size) return scanSrcWithOther(src, rec, if (comptime op == .inter) .inter else .diff);
        var it = SetLikeIter.open(rec) orelse return .undef;
        defer it.deinit();
        const res = if (comptime op == .inter) Collection.makeTable(.set) else cloneSet(src);
        while (it.next()) |item| {
            defer item.drop();
            const rt = res.collection.data.table.?;
            if (comptime op == .uni) rt.set(res.collection, item, .undef, true) else if (comptime op == .inter) {
                if (src.has(item)) rt.set(res.collection, item, .undef, true);
            } else if (comptime op == .diff) _ = rt.delete(item) else if (src.has(item)) _ = rt.delete(item) else rt.set(res.collection, item, .undef, true);
        }
        return if (pending != null) abortSet(res) else res;
    }
    fn setMethodExtra(comptime name: []const u8, base: V, args: []const V) ?V {
        const is_op = comptime eq(u8, name, "union") or eq(u8, name, "intersection") or eq(u8, name, "difference") or eq(u8, name, "symmetricDifference") or eq(u8, name, "isSubsetOf") or eq(u8, name, "isSupersetOf") or eq(u8, name, "isDisjointFrom");
        if (comptime !is_op) return null;
        const rec = SetLike.parse(Builtins.arg(args, 0)) orelse return .undef;
        const src = base.collection.data.table.?;
        const this_size: f64 = @floatFromInt(src.count);
        if (comptime eq(u8, name, "union")) return setCombine(src, rec, .uni);
        if (comptime eq(u8, name, "intersection")) return setCombine(src, rec, .inter);
        if (comptime eq(u8, name, "difference")) return setCombine(src, rec, .diff);
        if (comptime eq(u8, name, "symmetricDifference")) return setCombine(src, rec, .sym);
        if (comptime eq(u8, name, "isSubsetOf")) return if (this_size > rec.size) boolean(false) else scanSrcWithOther(src, rec, .subset);
        if (comptime eq(u8, name, "isSupersetOf")) return if (this_size < rec.size) boolean(false) else allOtherInSrc(src, rec, true);
        return if (this_size <= rec.size) scanSrcWithOther(src, rec, .disjoint) else allOtherInSrc(src, rec, false);
    }
};
pub const GlobalStatics = struct {
    const BASE_ID: u32 = 0x7F00_0000;
    const OBJ_ID: u32 = BASE_ID + 1;
    fn wrapFn(comptime f: *const fn ([]const V) V, comptime arity: u16, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                return f(frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = BASE_ID + id, .env = null } };
    }
    fn wrapTag(comptime f: anytype, comptime tag: anytype, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                return if (@TypeOf(tag) == IterMode) f(tag, frame.args) else f(frame.args, tag);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = 1, .named = BASE_ID + id, .env = null } };
    }
    fn attachObject(p: *Collection) void {
        inline for (.{ .{ "keys", .keys, 100 }, .{ "values", .values, 101 }, .{ "entries", .entries, 102 } }) |e| CallableProps.appendRaw(p, str(e[0]), wrapTag(Objects.objectEnum, @as(IterMode, e[1]), e[2]));
        inline for (.{ .{ "fromEntries", Objects.objectFromEntries, 1, 103 }, .{ "assign", Objects.objectAssign, 2, 104 }, .{ "hasOwn", Objects.objectHasOwn, 2, 105 }, .{ "is", Objects.objectIs, 2, 106 }, .{ "create", ObjectExtra.create, 2, 107 }, .{ "defineProperty", ObjectExtra.defineProperty, 3, 108 }, .{ "defineProperties", Es2025Extra.defineProperties, 2, 109 }, .{ "getOwnPropertyNames", ObjectExtra.getOwnPropertyNames, 1, 110 }, .{ "getOwnPropertyDescriptor", ObjectExtra.getOwnPropertyDescriptor, 2, 111 }, .{ "getOwnPropertyDescriptors", Es2025Extra.getOwnPropertyDescriptors, 1, 112 }, .{ "getPrototypeOf", ObjectExtra.getPrototypeOf, 1, 113 }, .{ "setPrototypeOf", ObjectExtra.setPrototypeOf, 2, 114 }, .{ "freeze", ObjectExtra.freeze, 1, 115 }, .{ "isFrozen", ObjectExtra.isFrozen, 1, 116 }, .{ "seal", ObjectExtra.seal, 1, 117 }, .{ "isSealed", ObjectExtra.isSealed, 1, 118 }, .{ "preventExtensions", ObjectExtra.preventExtensions, 1, 119 }, .{ "isExtensible", ObjectExtra.isExtensible, 1, 120 }, .{ "groupBy", ObjectExtra.groupBy, 2, 121 } }) |e| CallableProps.appendRaw(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
        if (comptime feat.symbol) CallableProps.appendRaw(p, str("getOwnPropertySymbols"), wrapFn(SymbolRuntime.getOwnPropertySymbols, 1, 122));
    }
    fn attachCommon(p: *Collection, comptime kind: enum { arr, str_t, num_t, sym, date, buf, u8a, prom }) void {
        const put = CallableProps.appendRaw;
        switch (comptime kind) {
            .arr => inline for (.{ .{ "isArray", Builtins.isArray, 1, 130 }, .{ "from", Objects.arrayFrom, 1, 131 }, .{ "of", Objects.arrayOf, 0, 132 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .str_t => inline for (.{ .{ "fromCharCode", StringExtra.fromCharCode, 1, 135 }, .{ "fromCodePoint", StringExtra.fromCodePoint, 1, 136 }, .{ "raw", NumberFmt.stringRaw, 1, 137 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .num_t => {
                inline for (.{ .{ "isNaN", NumberBuiltin.numberIsNaN, 1, 140 }, .{ "isFinite", NumberBuiltin.numberIsFinite, 1, 141 }, .{ "isInteger", NumberBuiltin.numberIsInteger, 1, 142 }, .{ "isSafeInteger", NumberBuiltin.numberIsSafeInteger, 1, 143 }, .{ "parseInt", NumberBuiltin.parseInt, 2, 144 }, .{ "parseFloat", NumberBuiltin.parseFloat, 1, 145 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
                inline for (.{ .{ "MAX_VALUE", std.math.floatMax(f64) }, .{ "MIN_VALUE", 5e-324 }, .{ "MAX_SAFE_INTEGER", 9007199254740991.0 }, .{ "MIN_SAFE_INTEGER", -9007199254740991.0 }, .{ "EPSILON", std.math.floatEps(f64) }, .{ "NaN", std.math.nan(f64) }, .{ "POSITIVE_INFINITY", std.math.inf(f64) }, .{ "NEGATIVE_INFINITY", -std.math.inf(f64) } }) |c| put(p, str(c[0]), num(c[1]));
            },
            .sym => if (comptime feat.symbol) {
                inline for (.{ .{ "for", SymbolRuntime.forKey, 1, 150 }, .{ "keyFor", SymbolRuntime.keyFor, 1, 151 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
                inline for (.{ .{ "iterator", SymbolRuntime.ITERATOR_ID, "Symbol.iterator" }, .{ "asyncIterator", SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator" }, .{ "toStringTag", SymbolRuntime.TO_STRING_TAG_ID, "Symbol.toStringTag" }, .{ "dispose", SymbolRuntime.DISPOSE_ID, "Symbol.dispose" }, .{ "asyncDispose", SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose" }, .{ "hasInstance", SymbolRuntime.HAS_INSTANCE_ID, "Symbol.hasInstance" }, .{ "species", SymbolRuntime.SPECIES_ID, "Symbol.species" }, .{ "toPrimitive", SymbolRuntime.TO_PRIMITIVE_ID, "Symbol.toPrimitive" } }) |wk| put(p, str(wk[0]), SymbolRuntime.makeWellKnown(wk[1], wk[2]));
            },
            .date => if (comptime feat.date) inline for (.{ .{ "now", DateBuiltin.dateNow, 0, 155 }, .{ "UTC", DateBuiltin.dateUtc, 7, 156 }, .{ "parse", DateBuiltin.dateParse, 1, 157 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .buf => if (comptime feat.binary) {
                inline for (.{ .{ "alloc", true, 160 }, .{ "allocUnsafe", false, 161 } }) |e| put(p, str(e[0]), wrapTag(BufferBuiltin.bufferAlloc, @as(bool, e[1]), e[2]));
                inline for (.{ .{ "from", BufferBuiltin.bufferFrom, 1, 162 }, .{ "isBuffer", BufferOps.isBuffer, 1, 163 }, .{ "concat", BufferOps.bufferConcat, 1, 164 }, .{ "byteLength", BufferOps.byteLength, 1, 165 }, .{ "compare", BufferOps.bufferCompare, 2, 166 }, .{ "isEncoding", BufferVarInt.isEncoding, 1, 167 }, .{ "of", BufferVarInt.bufOf, 0, 168 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
            },
            .u8a => if (comptime feat.binary) inline for (.{ .{ "from", BufferOps.uint8From, 1, 170 }, .{ "of", BufferOps.uint8Of, 0, 171 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .prom => if (comptime feat.async_rt) inline for (.{ .{ "resolve", PromiseComb.resolve, 1, 175 }, .{ "reject", PromiseComb.reject, 1, 176 }, .{ "all", PromiseComb.all, 1, 177 }, .{ "allSettled", PromiseComb.allSettled, 1, 178 }, .{ "race", PromiseComb.race, 1, 179 }, .{ "any", PromiseComb.any, 1, 180 }, .{ "try", PromiseComb.tryCall, 1, 181 }, .{ "withResolvers", PromiseComb.withResolvers, 0, 182 } }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
        }
    }
};
