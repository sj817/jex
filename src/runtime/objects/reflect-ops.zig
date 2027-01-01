// Native ES2015 Reflect.*, Function/Object prototype methods,
// Annex B escape/unescape, and global navigator.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const LangOps = _zls.LangOps;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ReflectOps = struct {
    const eq = std.mem.eql;

    fn isObjectTarget(v: V) bool {
        if (!v.isCol()) return false;
        if ((comptime feat.bigint) and v.asCol().kind == .bigint) return false;
        if ((comptime feat.symbol) and v.asCol().kind == .symbol) return false;
        return true;
    }

    fn isObjectOrFn(v: V) bool {
        return isObjectTarget(v) or v.isCall();
    }
    const makeDesc = ObjectExtra.makeDescriptor;

    fn createListFromArrayLike(list_v: V) ?[]V {
        if (!isObjectTarget(list_v)) {
            _ = Flow.throwError("TypeError", "CreateListFromArrayLike called on non-object");
            return null;
        }
        const c = list_v.asCol();
        if (c.kind == .array) {
            const out = allocator.alloc(V, c.items.len) catch @panic("out of memory");
            for (c.items, 0..) |item, i| out[i] = item.read();
            return out;
        }
        const len_v = CollectionOps.getBorrowed(list_v, str("length"));
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v.isUndef()) 0.0 else Builtins.integer(len_v);
        var len: usize = 0;
        if (raw > 0 and std.math.isFinite(raw)) len = @intFromFloat(@min(raw, 65536.0));
        const out = allocator.alloc(V, len) catch @panic("out of memory");
        for (0..len) |i| {
            out[i] = CollectionOps.getBorrowed(list_v, Builtins.size(i));
            if (pending != null) {
                Builtins.release(out[0 .. i + 1]);
                allocator.free(out);
                return null;
            }
        }
        return out;
    }

    fn get(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.get called on non-object");
        }
        const prop = Builtins.arg(args, 1);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const recv = if (args.len >= 3) args[2] else target;
                return ProxyOps.trapGet(target, prop, recv);
            }
        }

        const is_sym = if (comptime feat.symbol)
            prop.isCol() and prop.asCol().kind == .symbol
        else
            false;
        if (target.isCall()) return CallableProps.getProp(target, prop);
        if (args.len >= 3 and !is_sym and target.asCol().kind == .object) {
            var buf: [64]u8 = undefined;
            const name = Collection.property(prop, &buf);
            const c = target.asCol();
            if ((name.len == 0 or name[0] != 0) and c.lookup(name) == null) {
                if (LangOps.lookupAccessor(c, "\x00g:", name)) |g| {
                    if (g.*.isCall()) return g.asCall().callWithReceiver(args[2], &.{});
                    return .undef;
                }
                if (c.class_id) |cid| {
                    if (Class.findAccessor(cid, c.is_class, false, name)) |m| {
                        return m.code(.{ .receiver = args[2], .args = &.{} });
                    }
                }
            }
        }
        return CollectionOps.getBorrowed(target, prop.read());
    }

    fn setObject(target: V, prop: V, val: V, recv: V) V {
        const c = target.asCol();
        if (comptime feat.symbol) {
            if (prop.isCol() and prop.asCol().kind == .symbol) {
                const sym_id = prop.asCol().data.symbol.?.id;
                if (c.is_frozen or (c.lookupSymbol(sym_id) == null and !c.is_extensible)) {
                    return boolean(false);
                }
                CollectionOps.define(target, prop.read(), val.read());
                if (pending != null) return .undef;
                return boolean(true);
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(prop, &buf);
        if (name.len == 0 or name[0] != 0) {
            if (LangOps.lookupAccessor(c, "\x00s:", name)) |s| {
                if (s.*.isCall()) s.asCall().callWithReceiver(recv, &.{val.read()}).drop();
                if (pending != null) return .undef;
                return boolean(true);
            }
            if (LangOps.lookupAccessor(c, "\x00g:", name) != null) return boolean(false);
            if (c.class_id) |cid| {
                if (Class.findAccessor(cid, c.is_class, true, name)) |m| {
                    m.code(.{ .receiver = recv, .args = &.{val.read()} }).drop();
                    if (pending != null) return .undef;
                    return boolean(true);
                }
                if (Class.findAccessor(cid, c.is_class, false, name) != null) {
                    return boolean(false);
                }
            }
        }
        if (c.is_frozen or (c.lookup(name) == null and !c.is_extensible)) {
            return boolean(false);
        }
        CollectionOps.define(target, prop.read(), val.read());

        if (pending != null) return .undef;
        return boolean(true);
    }

    fn setArray(c: *Collection, prop: V, val: V) V {
        if (c.is_frozen) return boolean(false);
        if (comptime feat.symbol) {
            if (prop.isCol() and prop.asCol().kind == .symbol) return boolean(false);
        }
        var buf: [64]u8 = undefined;
        const idx = Objects.arrayIndex(Collection.property(prop, &buf)) orelse return boolean(false);
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (val.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(c)) fail("cyclic reference");
            }
        }
        if (idx < c.items.len) {
            c.items[idx].replace(val.read());
            return boolean(true);
        }
        if (!c.is_extensible) return boolean(false);
        const old_len = c.items.len;
        c.resizeItems(@as(usize, idx) + 1);
        for (old_len..idx) |i| c.items[i] = .undef;
        c.items[idx] = val.read();
        return boolean(true);
    }

    fn set(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.set called on non-object");
        }
        if (!use_arc) fail("Reflect.set requires ARC");
        const prop = Builtins.arg(args, 1);
        const val = Builtins.arg(args, 2);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const recv = if (args.len >= 4) args[3] else target;
                const ok = ProxyOps.trapSet(target, prop, val, recv);
                if (pending != null) return .undef;
                return boolean(ok);
            }
        }
        if (target.isCall()) {
            const p = CallableProps.ensureProps(target.asCall());
            if (p.is_frozen) return boolean(false);
            CallableProps.setProp(target, prop, val.read());
            if (pending != null) return .undef;
            return boolean(true);
        }
        if (target.asCol().kind == .object) {
            const recv = if (args.len >= 4) args[3] else target;
            return setObject(target, prop, val, recv);
        }
        if (target.asCol().kind == .array) return setArray(target.asCol(), prop, val);
        if (target.asCol().is_frozen) return boolean(false);
        if (comptime feat.symbol) {
            if (prop.isCol() and prop.asCol().kind == .symbol) return boolean(false);
        }
        CollectionOps.define(target, prop.read(), val.read());
        if (pending != null) return .undef;
        return boolean(true);
    }

    fn has(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.has called on non-object");
        }
        const prop = Builtins.arg(args, 1);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const ok = ProxyOps.trapHas(target, prop);
                if (pending != null) return .undef;
                return boolean(ok);
            }
        }
        if (comptime feat.lang_ops) return LangOps.hasProp(prop.read(), target.read());
        if (comptime feat.symbol) {
            if (prop.isCol() and prop.asCol().kind == .symbol) {
                const sym_id = prop.asCol().data.symbol.?.id;
                const found = target.isCol() and target.asCol().kind == .object and
                    target.asCol().lookupSymbol(sym_id) != null;
                return boolean(found);
            }
        }
        var buf: [64]u8 = undefined;
        const k = Collection.property(prop, &buf);
        if (target.isCall()) {
            const is_fn_prop = eq(u8, k, "length") or eq(u8, k, "name") or
                eq(u8, k, "call") or eq(u8, k, "apply") or eq(u8, k, "bind");
            return boolean(is_fn_prop);
        }
        const c = target.asCol();
        if (c.kind == .object) return boolean(LangOps.hasOwnPublic(c, k));
        if (c.kind == .array) return boolean(eq(u8, k, "length") or c.lookup(k) != null);
        return boolean(false);
    }

    fn deleteProperty(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.deleteProperty called on non-object");
        }
        if (!use_arc) fail("Reflect.deleteProperty requires ARC");
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const ok = ProxyOps.trapDeleteProperty(target, Builtins.arg(args, 1));
                if (pending != null) return .undef;
                return boolean(ok);
            }
        }
        if (comptime !feat.lang_ops) {
            if (target.isCol()) {
                return boolean(!target.asCol().is_frozen and !target.asCol().is_sealed);
            }
            return boolean(true);
        }
        const res = LangOps.deleteProp(target.read(), Builtins.arg(args, 1).read());
        if (pending != null) {
            res.drop();
            Flow.caught().drop();
            return boolean(false);
        }
        return res;
    }

    fn ownKeys(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.ownKeys called on non-object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const keys = ProxyOps.trapOwnKeys(target) orelse return .undef;
                defer allocator.free(keys);
                return Collection.make(true, keys);
            }
        }
        var pack: Pack = .{};
        defer pack.free();
        if (target.isCall()) {
            CallableProps.getCallableOwnNames(target.asCall(), true, &pack);
            return Collection.make(true, pack.values.items);
        }
        const c = target.asCol();
        switch (c.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(c, false);
                defer allocator.free(keys);
                for (keys) |kv| pack.add(kv);
                if (comptime feat.symbol) {
                    const sym_c: ?*Collection = sym_blk: {
                        if (c.isDense()) break :sym_blk c.props;
                        if (c.items.len == 0 and c.props != null) break :sym_blk c.props;
                        break :sym_blk c;
                    };
                    if (sym_c) |sc| {
                        var si: usize = 0;
                        while (si < sc.items.len) : (si += 2) {
                            if (sc.items[si].isCol() and sc.items[si].asCol().kind == .symbol) {
                                pack.add(sc.items[si].read());
                            }
                        }
                    }
                }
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
            .typed_array => if (comptime feat.binary) {
                for (0..c.data.typed_array.?.len) |i| pack.add(Objects.indexKey(i));
            },
            else => {},
        }
        return Collection.make(true, pack.values.items);
    }

    fn apply(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        const is_proxy = (comptime feat.proxy) and ProxyOps.isProxy(target);

        const not_callable = if (is_proxy)
            !target.asCol().data.proxy.?.is_callable
        else
            !target.isCall();
        if (not_callable) {
            return Flow.throwError("TypeError", "Reflect.apply target is not callable");
        }
        const owned = createListFromArrayLike(Builtins.arg(args, 2)) orelse return .undef;
        defer allocator.free(owned);
        if (is_proxy) return ProxyOps.trapApply(target, Builtins.arg(args, 1), owned);
        return target.asCall().callWithReceiver(Builtins.arg(args, 1), owned);
    }

    fn construct(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(target)) {
                const new_target = if (args.len >= 3) args[2] else target;
                if (!target.asCol().data.proxy.?.is_constructible) {
                    return Flow.throwError("TypeError", "Reflect.construct target is not a constructor");
                }
                if (args.len >= 3 and !ProxyOps.isConstructibleTarget(new_target)) {
                    return Flow.throwError("TypeError", "Reflect.construct newTarget is not a constructor");
                }
                const owned = createListFromArrayLike(Builtins.arg(args, 1)) orelse return .undef;
                defer allocator.free(owned);
                return ProxyOps.trapConstruct(target, owned, new_target);
            }
        }
        if (!target.isCall() and (!target.isCol() or !target.asCol().is_class)) {
            return Flow.throwError("TypeError", "Reflect.construct requires a class constructor");
        }
        const owned = createListFromArrayLike(Builtins.arg(args, 1)) orelse return .undef;
        defer allocator.free(owned);
        return Class.invoke(.{ .kind = .construct, .slot = 0, .base = target.read(), .key = "" }, owned);
    }

    fn definePlain(target: V, key: V, existing: bool, val_slot: ?*V) V {
        const c = target.asCol();
        if (existing and val_slot == null) return boolean(!c.is_frozen);
        if (c.is_frozen or (!existing and !c.is_extensible)) return boolean(false);
        const v: V = if (val_slot) |s| s.read() else .undef;
        CollectionOps.define(target, key.read(), v);
        return boolean(pending == null);
    }

    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.defineProperty called on non-object");
        }
        const desc = Builtins.arg(args, 2);
        if (!desc.isCol() or desc.asCol().kind != .object) {
            return Flow.throwError("TypeError", "Property description must be an object");
        }
        if (!use_arc) fail("Reflect.defineProperty requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return boolean(false);
        const c = resolved.props;
        const key_v = Builtins.arg(args, 1);
        const val_slot = desc.asCol().lookup("value");
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                const sym_id = key_v.asCol().data.symbol.?.id;
                const exists = c.lookupSymbol(sym_id) != null;
                return definePlain(V.makeCol(c), key_v, exists, val_slot);
            }
        }
        const key = Objects.keyString(key_v);
        defer key.drop();
        const ok = ObjectExtra.applyDescriptor(c, resolved.owner, key, desc);
        if (pending != null) {
            Flow.caught().drop();
            return boolean(false);
        }

        return boolean(ok);
    }

    fn getOwnPropertyDescriptor(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            return Flow.throwError("TypeError", "Reflect.getOwnPropertyDescriptor called on non-object");
        }

        const key_v = Builtins.arg(args, 1);
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                const p = p_blk: {
                    if (target.isCall()) {
                        break :p_blk CallableProps.getProps(target.asCall()) orelse return .undef;
                    }
                    if (target.asCol().kind == .object) break :p_blk target.asCol();
                    return .undef;
                };
                const sym_id = key_v.asCol().data.symbol.?.id;
                const s = p.lookupSymbol(sym_id) orelse return .undef;
                return makeDesc(s.read(), !p.is_frozen, true, !p.is_sealed and !p.is_frozen);
            }
        }

        if (target.isCall()) {
            var buf: [64]u8 = undefined;
            return CallableProps.getCallableDesc(target.asCall(), Collection.property(key_v, &buf));
        }

        return ObjectExtra.getOwnPropertyDescriptor(&.{ target.read(), key_v.read() });
    }

    fn call(comptime name: []const u8, args: []const V) V {
        inline for (.{
            .{ "get", get },
            .{ "set", set },
            .{ "has", has },
            .{ "deleteProperty", deleteProperty },
            .{ "ownKeys", ownKeys },
            .{ "apply", apply },
            .{ "construct", construct },
            .{ "defineProperty", defineProperty },
            .{ "getOwnPropertyDescriptor", getOwnPropertyDescriptor },
        }) |e| {
            if (comptime eq(u8, name, e[0])) return e[1](args);
        }

        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            Builtins.release(args);
            return Flow.throwError("TypeError", "Reflect." ++ name ++ " called on non-object");
        }

        if (comptime eq(u8, name, "getPrototypeOf")) {
            if (comptime feat.proxy) {
                if (ProxyOps.isProxy(target)) {
                    defer Builtins.release(args);
                    return ProxyOps.trapGetPrototypeOf(target);
                }
            }

            return ObjectExtra.getPrototypeOf(args);
        }

        if (comptime eq(u8, name, "setPrototypeOf")) {
            const proto = Builtins.arg(args, 1);
            if (!proto.isNil() and !isObjectOrFn(proto)) {
                Builtins.release(args);
                return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
            }

            if (comptime feat.proxy) {
                if (ProxyOps.isProxy(target)) {
                    defer Builtins.release(args);
                    const ok = ProxyOps.trapSetPrototypeOf(target, proto);
                    if (pending != null) return .undef;
                    return boolean(ok);
                }
            }
            ObjectExtra.setPrototypeOf(args).drop();
            if (pending != null) {
                Flow.caught().drop();
                return boolean(false);
            }

            return boolean(true);
        }

        if (comptime eq(u8, name, "isExtensible") or eq(u8, name, "preventExtensions")) {
            defer Builtins.release(args);
            if (comptime eq(u8, name, "isExtensible")) {
                if (target.isCol()) return boolean(target.asCol().is_extensible);
                return boolean(true);
            }

            if (target.isCol()) target.asCol().is_extensible = false;
            return boolean(true);
        }
        fail("unsupported Reflect method");
    }
};
