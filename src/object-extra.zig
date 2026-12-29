// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
const ErrorExtra = struct {
    fn extractCause(opt: V) ?V {
        if (opt == .collection and opt.collection.kind == .object) if (opt.collection.lookup("cause")) |slot| return slot.read();
        return null;
    }
    fn finishError(err_name: []const u8, msg_v: V, errs: ?V, opt: V) V {
        var pack: Pack = .{};
        defer pack.free();
        const text = if (msg_v == .undef) str("") else if (msg_v == .str) msg_v.read() else plus(str(""), msg_v.read());
        for ([_]V{ str("name"), str(err_name), str("message"), text }) |v| pack.add(v);
        if (errs) |arr| {
            pack.add(str("errors"));
            pack.add(arr);
        }
        if (extractCause(opt)) |c| {
            pack.add(str("cause"));
            pack.add(c);
        }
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
        if (value == .collection and value.collection.is_error) {
            if (value.collection.class_id) |cid| {
                var cursor: ?usize = cid;
                while (cursor) |id| : (cursor = Class.table[id].parent) {
                    if (Class.table[id].builtin_error) |bn| {
                        if (std.mem.eql(u8, bn, err_name)) return boolean(true);
                    }
                }
            }
            if (value.collection.lookup("name")) |slot| {
                if (slot.* == .str and std.mem.eql(u8, slot.str.bytes, err_name)) return boolean(true);
            }
        }
        return boolean(false);
    }
};

const ObjectExtra = struct {
    const eq = std.mem.eql;

    fn appendPair(c: *Collection, key: V, value: V) void {
        const len = c.items.len;
        c.items = allocator.realloc(c.items, len + 2) catch @panic("out of memory");
        c.items[len] = key;
        c.items[len + 1] = value;
    }
    fn pushItem(arr: *Collection, val: V) void {
        const len = arr.items.len;
        arr.items = allocator.realloc(arr.items, len + 1) catch @panic("out of memory");
        arr.items[len] = val;
    }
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
        if (existing) |dest| dest.replace(value) else appendPair(c, k.read(), value);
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
    fn applyDescriptor(c: *Collection, key: V, desc_v: V) bool {
        if (desc_v != .collection or desc_v.collection.kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        const val_slot = desc_v.collection.lookup("value");
        if (c.lookup(key.str.bytes) != null and val_slot == null) {
            if (c.is_frozen) {
                _ = Flow.throwError("TypeError", "Cannot redefine property");
                return false;
            }
            return true;
        }
        return writeProp(c, key, if (val_slot) |slot| slot.read() else .undef, "Cannot redefine property", "Cannot define property, object is not extensible");
    }
    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj != .collection) return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        const desc = Builtins.arg(args, 2);
        if (desc != .collection or desc.collection.kind != .object) return Flow.throwError("TypeError", "Property description must be an object");
        if (!use_arc) fail("Object.defineProperty requires ARC");
        if (obj.collection.kind != .object) return Flow.throwError("TypeError", "Object.defineProperty target must be a plain object");
        const key = Objects.keyString(Builtins.arg(args, 1));
        defer key.drop();
        return if (applyDescriptor(obj.collection, key, desc)) obj.read() else .undef;
    }
    fn applyPropsObject(dst: *Collection, props: *Collection) bool {
        if (props.kind == .object and !props.is_error) {
            const order = Objects.ownIndices(props.items);
            defer allocator.free(order);
            for (order) |pos| if (!applyDescriptor(dst, props.items[pos], props.items[pos + 1])) return false;
            return true;
        }
        if (props.kind == .array) {
            for (props.items, 0..) |desc, i| {
                const key = Objects.indexKey(i);
                defer key.drop();
                if (!applyDescriptor(dst, key, desc)) return false;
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
        if (proto == .collection and proto.collection.kind == .object and !proto.collection.is_error) {
            const pc = proto.collection;
            const order = Objects.ownIndices(pc.items);
            defer allocator.free(order);
            for (order) |pos| {
                const val = pc.items[pos + 1];
                if (isCyclic(val, res.collection)) continue;
                appendPair(res.collection, pc.items[pos].read(), val.read());
            }
        }
        if ((proto == .nil or proto == .collection or proto == .callable) and !isCyclic(proto, res.collection))
            appendPair(res.collection, str("\x00proto"), proto.read());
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
                if (c.match_index != null) for ([_][]const u8{ "index", "input", "groups" }) |k| pack.add(str(k));
            },
            .regexp => pack.add(str("lastIndex")),
            .bytes => if (comptime feat.binary) for (0..c.bytes.?.len) |i| pack.add(Objects.indexKey(i)),
            .typed_array => if (comptime feat.binary) for (0..c.typed_array.?.len) |i| pack.add(Objects.indexKey(i)),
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
        if (comptime feat.proxy) if (ProxyOps.isProxy(obj)) return if (obj.collection.proxy.?.checkRevoked()) getOwnPropertyDescriptor(&.{ obj.collection.proxy.?.target.read(), Builtins.arg(args, 1).read() }) else .undef;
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
        if (obj != .collection) return .undef;
        const c = obj.collection;
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        return switch (c.kind) {
            .object => blk: {
                if (key.len > 0 and key[0] == 0) break :blk .undef;
                if (c.lookup(key)) |slot| {
                    const is_enum = !LangOps.isErrorHiddenKey(c, key);
                    break :blk makeDescriptor(slot.read(), wr, is_enum, cfg);
                }
                const g = LangOps.lookupAccessor(c, "\x00g:", key);
                const s = LangOps.lookupAccessor(c, "\x00s:", key);
                if (g != null or s != null) {
                    break :blk Collection.make(false, &.{
                        str("get"),          if (g) |gv| gv.read() else .undef,
                        str("set"),          if (s) |sv| sv.read() else .undef,
                        str("enumerable"),   boolean(true),
                        str("configurable"), boolean(cfg),
                    });
                }
                break :blk .undef;
            },
            .array => blk: {
                if (eq(u8, key, "length")) break :blk makeDescriptor(Builtins.size(c.items.len), wr, false, false);
                if (c.lookup(key)) |slot| break :blk makeDescriptor(slot.read(), wr, true, cfg);
                if (c.match_index) |idx| {
                    if (eq(u8, key, "index")) break :blk makeDescriptor(Builtins.size(idx), wr, true, cfg);
                    if (eq(u8, key, "input")) break :blk makeDescriptor(if (c.match_input) |iv| iv.read() else .undef, wr, true, cfg);
                    if (eq(u8, key, "groups")) break :blk makeDescriptor(if (c.match_groups) |gv| gv.read() else .undef, wr, true, cfg);
                }
                break :blk .undef;
            },
            .regexp => if (comptime feat.regex) (if (eq(u8, key, "lastIndex")) makeDescriptor(num(c.regex.?.last_index), true, false, false) else .undef) else .undef,
            .bytes => if (comptime feat.binary) (if (Objects.arrayIndex(key)) |idx| (if (idx < c.bytes.?.len) makeDescriptor(num(@floatFromInt(c.bytes.?.slice()[idx])), true, true, true) else .undef) else .undef) else .undef,
            .typed_array => if (comptime feat.binary) (if (Objects.arrayIndex(key)) |idx| (if (idx < c.typed_array.?.len) makeDescriptor(if (BigIntTypedArray.isBigIntKind(c.typed_array.?.elem_kind)) BigIntTypedArray.readElemV(c.typed_array.?, idx) else num(c.typed_array.?.getElem(idx)), true, true, true) else .undef) else .undef) else .undef,
            else => .undef,
        };
    }
    fn setIntegrity(args: []const V, comptime frz: bool, comptime sl: bool) V {
        defer Builtins.release(args);
        const out = Builtins.arg(args, 0).read();
        if (out == .collection) {
            if (frz) out.collection.is_frozen = true;
            if (sl) out.collection.is_sealed = true;
            out.collection.is_extensible = false;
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
    fn isFrozen(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(if (v == .collection) v.collection.is_frozen else v != .callable);
    }
    fn isSealed(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(if (v == .collection) v.collection.is_sealed else v != .callable);
    }
    fn isExtensible(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(if (v == .collection) v.collection.is_extensible else v == .callable);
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
            if (pending != null) {
                raw_key.drop();
                res.drop();
                return .undef;
            }
            defer raw_key.drop();
            if (as_map) {
                const table = res.collection.table.?;
                const nk = MapTable.normalizeKey(raw_key);
                if (table.index.get(nk)) |pos| {
                    pushItem(table.entries.items[pos].value.collection, item.read());
                } else {
                    const arr = Collection.make(true, &.{item.read()});
                    defer arr.drop();
                    table.set(res.collection, nk, arr, false);
                }
            } else {
                const key = Objects.keyString(raw_key);
                defer key.drop();
                if (res.collection.lookup(key.str.bytes)) |slot| {
                    pushItem(slot.collection, item.read());
                } else appendPair(res.collection, key.read(), Collection.make(true, &.{item.read()}));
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
        if (v == .collection and v.collection.kind == .object) {
            if (v.collection.lookup("\x00proto")) |sl| return sl.read();
            if (v.collection.class_id) |cid| {
                const target: ?usize = if (v.collection.is_class) Class.table[cid].parent else cid;
                if (comptime globals.len > 0) if (target) |tid| if (tid < globals.len) if (globals[tid]) |gv| return gv.read();
            }
        }
        return Collection.make(false, &.{});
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
        if (obj != .collection or obj.collection.kind != .object) return obj.read();
        if (!obj.collection.is_extensible) {
            if (obj.collection.lookup("\x00proto")) |sl| if (sl.same(proto)) return obj.read();
            return Flow.throwError("TypeError", "Object is not extensible");
        }
        if (isCyclic(proto, obj.collection)) return Flow.throwError("TypeError", "Cyclic __proto__ value");
        if (obj.collection.lookup("\x00proto")) |sl| sl.replace(proto.read()) else appendPair(obj.collection, str("\x00proto"), proto.read());
        return obj.read();
    }
};

const SetExtra = struct {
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
            if (c.kind == .set or c.kind == .map) return .{ .table = c.table.?, .size = @floatFromInt(c.table.?.count) };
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
                while (self.cursor < t.entries.items.len) {
                    const row = t.entries.items[self.cursor];
                    self.cursor += 1;
                    if (row.active) return row.key.read();
                }
                return null;
            }
            if (self.next_fn) |nf| {
                const step = nf.call(&.{});
                if (pending != null) {
                    step.drop();
                    return null;
                }
                defer step.drop();
                if (step != .collection or step.collection.kind != .object) {
                    _ = Flow.throwError("TypeError", "Iterator result is not an object");
                    return null;
                }
                if (step.collection.lookup("done")) |d| if (d.truthy()) return null;
                return if (step.collection.lookup("value")) |v| v.read() else .undef;
            }
            return self.iter_v.collection.iter.?.step();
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
        for (src.entries.items) |row| if (row.active) res.collection.table.?.set(res.collection, row.key, .undef, true);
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
        var i: usize = 0;
        while (i < src.entries.items.len) : (i += 1) {
            const row = src.entries.items[i];
            if (!row.active) continue;
            const k = row.key.read();
            defer k.drop();
            const found = rec.has(k) orelse return if (builds_set) abortSet(res) else .undef;
            if (builds_set) {
                if (found == expect) res.collection.table.?.set(res.collection, k, .undef, true);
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
        if (comptime op == .inter or op == .diff) {
            if (this_size <= rec.size) return scanSrcWithOther(src, rec, if (comptime op == .inter) .inter else .diff);
        }
        var it = SetLikeIter.open(rec) orelse return .undef;
        defer it.deinit();
        const res = if (comptime op == .inter) Collection.makeTable(.set) else cloneSet(src);
        while (it.next()) |item| {
            defer item.drop();
            const rt = res.collection.table.?;
            if (comptime op == .uni) {
                rt.set(res.collection, item, .undef, true);
            } else if (comptime op == .inter) {
                if (src.has(item)) rt.set(res.collection, item, .undef, true);
            } else if (comptime op == .diff) {
                _ = rt.delete(item);
            } else if (src.has(item)) {
                _ = rt.delete(item);
            } else rt.set(res.collection, item, .undef, true);
        }
        return if (pending != null) abortSet(res) else res;
    }
    fn setMethodExtra(comptime name: []const u8, base: V, args: []const V) ?V {
        const is_op = comptime eq(u8, name, "union") or eq(u8, name, "intersection") or eq(u8, name, "difference") or eq(u8, name, "symmetricDifference") or eq(u8, name, "isSubsetOf") or eq(u8, name, "isSupersetOf") or eq(u8, name, "isDisjointFrom");
        if (comptime !is_op) return null;
        const rec = SetLike.parse(Builtins.arg(args, 0)) orelse return .undef;
        const src = base.collection.table.?;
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

const RegexEscape = struct {
    const hex = "0123456789abcdef";

    fn appendHex(out: *std.ArrayList(u8), c: u21) void {
        if (c < 0x100) {
            out.appendSlice(allocator, &.{ '\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        } else {
            out.appendSlice(allocator, &.{ '\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        }
    }
    fn escapeChar(out: *std.ArrayList(u8), cp: u21, slice: []const u8, is_first: bool) void {
        if (is_first and ((cp >= '0' and cp <= '9') or (cp >= 'A' and cp <= 'Z') or (cp >= 'a' and cp <= 'z'))) return appendHex(out, cp);
        switch (cp) {
            '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' => out.appendSlice(allocator, &.{ '\\', @as(u8, @intCast(cp)) }) catch @panic("out of memory"),
            0x09...0x0D => out.appendSlice(allocator, &.{ '\\', "tnvfr"[@as(usize, cp - 0x09)] }) catch @panic("out of memory"),
            ',', '-', '=', '<', '>', '#', '&', '!', '%', ':', ';', '@', '~', '\'', '`', '"', 0x0020, 0x00A0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => appendHex(out, cp),
            else => out.appendSlice(allocator, slice) catch @panic("out of memory"),
        }
    }
    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .str) return Flow.throwError("TypeError", "RegExp.escape requires a string argument");
        const bytes = v.str.bytes;
        if (bytes.len == 0) return str("");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var pos: usize = 0;
        while (pos < bytes.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(bytes[pos]) catch fail("invalid UTF-8");
            if (pos + seq_len > bytes.len) fail("invalid UTF-8");
            const slice = bytes[pos .. pos + seq_len];
            const cp = std.unicode.utf8Decode(slice) catch fail("invalid UTF-8");
            escapeChar(&out, cp, slice, pos == 0);
            pos += seq_len;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
