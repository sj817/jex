// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const globals = _zls.globals;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const V = _zls.V;
const globalSlot = _zls.globalSlot;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProxyInvariants = struct {
    const eq = std.mem.eql;
    const isProxy = ProxyOps.isProxy;
    const abortKeyList = ProxyOps.abortKeyList;
    const trapGet = ProxyOps.trapGet;
    const failType = ProxyOps.failType;

    fn isObjectLike(v: V) bool {
        if (v.isCall()) return true;
        if (!v.isCol()) return false;
        if ((comptime feat.bigint) and v.asCol().kind == .bigint) return false;
        return !((comptime feat.symbol) and v.asCol().kind == .symbol);
    }

    fn isCallableTarget(v: V) bool {
        return v.isCall() or
            (v.isCol() and v.asCol().is_class) or
            (isProxy(v) and v.asCol().data.proxy.?.is_callable);
    }

    fn isConstructibleTarget(v: V) bool {
        return (v.isCol() and v.asCol().is_class) or
            (v.isCall() and v.asCall().fn_kind == .normal) or
            (isProxy(v) and v.asCol().data.proxy.?.is_constructible);
    }

    fn normalizeKey(key_v: V) V {
        if (key_v.isStr()) return key_v.read();
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) return key_v.read();
        }
        return Objects.keyString(key_v);
    }

    fn keyEqual(a: V, b: V) bool {
        if (a.isStr() and b.isStr()) return eq(u8, a.asStr().bytes, b.asStr().bytes);
        if (comptime feat.symbol)
            if (a.isCol() and b.isCol() and a.asCol().kind == .symbol and b.asCol().kind == .symbol)
                return a.asCol().data.symbol.?.id == b.asCol().data.symbol.?.id;
        return false;
    }

    fn hasKeyInList(list: []const V, key_v: V) bool {
        for (list) |item| if (keyEqual(item, key_v)) return true;
        return false;
    }

    fn ownDataSlot(c: *Collection, key_v: V) ?*V {
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                if (c.kind == .object) {
                    return c.lookupSymbol(key_v.asCol().data.symbol.?.id);
                }
                return null;
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key_v, &buf);
        if (name.len > 0 and name[0] == 0) {
            return null;
        }
        return c.lookup(name);
    }

    fn targetHasOwn(c: *Collection, key_v: V) bool {
        if (ownDataSlot(c, key_v) != null) return true;
        if ((comptime feat.symbol) and key_v.isCol() and key_v.asCol().kind == .symbol) {
            return false;
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key_v, &buf);
        return switch (c.kind) {
            .object => LangOps.hasOwnPublic(c, name),
            .array => eq(u8, name, "length"),
            .regexp => eq(u8, name, "lastIndex"),
            else => false,
        };
    }

    fn isLockedOwn(target: V, key_v: V) bool {
        if (!target.isCol() or isProxy(target)) return false;
        const c = target.asCol();
        return (c.is_sealed or c.is_frozen or !c.is_extensible) and targetHasOwn(c, key_v);
    }

    fn isFrozenDiff(target: V, key_v: V, val_v: V) bool {
        if (!target.isCol() or isProxy(target) or !target.asCol().is_frozen) return false;
        if (ownDataSlot(target.asCol(), key_v)) |slot| {
            return !val_v.sameValue(slot.*);
        }
        return false;
    }

    fn protoBlocked(target: V, proto_v: V) bool {
        if (!target.isCol() or isProxy(target) or target.asCol().is_extensible) return false;
        const c = target.asCol();
        if (c.kind != .object) return proto_v.isNil();
        if (c.lookup("\x00proto")) |sl| return !proto_v.same(sl.*);

        if (c.class_id) |cid| {
            const tid: ?usize = if (c.is_class) Class.table[cid].parent else cid;
            if (comptime @hasDecl(@import("root"), "jex_rt_standalone")) {
                const g_sa = struct {
                    extern var jex_globals_ptr: ?*anyopaque;
                    extern var jex_globals_len: usize;
                };
                if (g_sa.jex_globals_len > 0) {
                    if (tid) |gid| {
                        if (gid < g_sa.jex_globals_len) {
                            const slots: [*]?V = @ptrCast(@alignCast(g_sa.jex_globals_ptr.?));
                            if (slots[gid]) |gv| return !proto_v.same(gv);
                        }
                    }
                }
            } else if (comptime globals.len > 0) {
                if (tid) |gid| {
                    if (gid < globals.len) {
                        if (globals[gid]) |gv| return !proto_v.same(gv);
                    }
                }
            }
        }
        return proto_v.isNil();
    }

    // Borrows proxy_v, key_v, receiver_v; returns owned V.

    fn collectTargetOwnKeys(target: V) ?[]V {
        if (comptime feat.obj_extra) {
            const arr = ReflectOps.ownKeys(&.{target.read()});
            if (pending != null) {
                arr.drop();
                return null;
            }
            defer arr.drop();
            const out = allocator.alloc(V, arr.asCol().items.len) catch @panic("out of memory");
            for (arr.asCol().items, 0..) |item, i| out[i] = item.read();
            return out;
        }
        if (target.isCol() and target.asCol().kind == .object) {
            return Objects.ownVisibleKeys(target.asCol(), false);
        }
        var out: std.ArrayList(V) = .empty;
        if (target.isCol() and target.asCol().kind == .array) {
            for (0..target.asCol().items.len) |i| {
                out.append(allocator, Objects.indexKey(i)) catch @panic("out of memory");
            }
            out.append(allocator, str("length")) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn appendCheckedKey(out: *std.ArrayList(V), elem: V) bool {
        if (pending != null) {
            elem.drop();
            return false;
        }
        const is_sym = (comptime feat.symbol) and elem.isCol() and elem.asCol().kind == .symbol;
        if (!elem.isStr() and !is_sym) {
            elem.drop();
            return failType("Type of element in ownKeys trap result is neither String nor Symbol");
        }
        if (hasKeyInList(out.items, elem)) {
            elem.drop();
            return failType("'ownKeys' on proxy: trap returned duplicate entries");
        }
        out.append(allocator, elem) catch @panic("out of memory");
        return true;
    }

    fn extractKeyList(list_v: V) ?[]V {
        if (!isObjectLike(list_v)) {
            _ = Flow.throwError("TypeError", "CreateListFromArrayLike called on non-object");
            return null;
        }
        var out: std.ArrayList(V) = .empty;
        if (list_v.isCol() and list_v.asCol().kind == .array) {
            for (list_v.asCol().items) |item| {
                if (!appendCheckedKey(&out, item.read())) return abortKeyList(&out);
            }
            return out.toOwnedSlice(allocator) catch @panic("out of memory");
        }
        if (isProxy(list_v) or (list_v.isCol() and list_v.asCol().kind == .object)) {
            const len_v = if (isProxy(list_v))
                trapGet(list_v, str("length"), list_v)
            else
                CollectionOps.getBorrowed(list_v, str("length"));
            defer len_v.drop();
            if (pending != null) return abortKeyList(&out);
            if (len_v.isCol() and !isObjectLike(len_v)) {
                _ = Flow.throwError("TypeError", "Cannot convert a Symbol or BigInt value to a number");
                return abortKeyList(&out);
            }
            if (!(len_v.isUndef() and Iterator.canIterate(list_v))) {
                const raw: f64 = if (len_v.isNum() or len_v.isBool() or len_v.isStr())
                    NumberBuiltin.toNumber(len_v)
                else
                    0.0;
                const len: usize = if (raw <= 0 or !std.math.isFinite(raw))
                    0
                else
                    @intFromFloat(@min(@trunc(raw), 65536.0));
                for (0..len) |i| {
                    const elem = if (isProxy(list_v))
                        trapGet(list_v, Builtins.size(i), list_v)
                    else
                        CollectionOps.getBorrowed(list_v, Builtins.size(i));
                    if (!appendCheckedKey(&out, elem)) return abortKeyList(&out);
                }
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            }
        }
        if (Iterator.canIterate(list_v)) {
            var iter = Iterator.initBorrowed(list_v);
            defer iter.deinit();
            while (iter.next()) |item| if (!appendCheckedKey(&out, item)) return abortKeyList(&out);
            if (pending != null) return abortKeyList(&out);
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn validateOwnKeysInvariants(target: V, keys: []const V) bool {
        if (!target.isCol() or isProxy(target)) return true;
        const c = target.asCol();
        if (c.kind == .array and !hasKeyInList(keys, str("length"))) {
            return failType("'ownKeys' on proxy: trap result did not include 'length'");
        }
        if (c.is_extensible and !c.is_sealed and !c.is_frozen) return true;
        const target_keys = collectTargetOwnKeys(target) orelse return false;
        defer {
            Builtins.release(target_keys);
            allocator.free(target_keys);
        }
        for (target_keys) |tk| {
            if (!hasKeyInList(keys, tk)) {
                return failType(
                    "'ownKeys' on proxy: trap result did not include " ++
                        "non-configurable or non-extensible target key",
                );
            }
        }
        if (!c.is_extensible) {
            for (keys) |kv| {
                if (!hasKeyInList(target_keys, kv)) {
                    return failType(
                        "'ownKeys' on proxy: trap returned extra keys but " ++
                            "proxy target is non-extensible",
                    );
                }
            }
        }
        return true;
    }
    // Borrows proxy_v; returns owned slice of keys (caller frees) or null on throw.

    fn readHandlerProp(cur: V, recv: V, trap_name: []const u8, depth: u8) V {
        if (depth >= 32) {
            return Flow.throwError("RangeError", "Maximum call stack size exceeded");
        }
        if (isProxy(cur)) return trapGet(cur, str(trap_name), recv);

        if (!cur.isCol() or cur.asCol().kind != .object) return .undef;

        const c = cur.asCol();
        if (c.lookup(trap_name)) |slot| return slot.read();
        if (LangOps.lookupAccessor(c, "\x00g:", trap_name)) |g| {
            if (g.isCall()) {
                return g.asCall().callWithReceiver(recv, &.{});
            }
            return .undef;
        }
        if (LangOps.lookupAccessor(c, "\x00s:", trap_name) != null) return .undef;
        if (c.class_id) |cid| {
            var cursor: ?usize = cid;
            while (cursor) |id| : (cursor = Class.table[id].parent) {
                if (c.is_class and id != cid) {
                    const has_g = if (comptime @hasDecl(@import("root"), "jex_rt_standalone"))
                        struct {
                            extern var jex_globals_len: usize;
                        }.jex_globals_len > 0
                    else
                        globals.len > 0;
                    if (has_g) {
                        if (globalSlot(id).asCol().lookup(trap_name)) |slot| {
                            return slot.read();
                        }
                    }
                }
                const gkind: Class.Kind =
                    if (c.is_class) .static_getter else .getter;
                if (Class.find(id, gkind, trap_name)) |m| {
                    return m.code(.{ .receiver = recv, .args = &.{} });
                }
                const skind: Class.Kind =
                    if (c.is_class) .static_setter else .setter;
                if (Class.find(id, skind, trap_name) != null) {
                    return .undef;
                }
                const mkind: Class.Kind =
                    if (c.is_class) .static_method else .method;
                if (Class.find(id, mkind, trap_name)) |m| {
                    return Callable.make(m.code, 0, @intFromPtr(m.code), &.{});
                }
            }
        }
        if (c.lookup("\x00proto")) |ps| {
            return readHandlerProp(ps.*, recv, trap_name, depth + 1);
        }
        return .undef;
    }

    fn getTrapFrom(handler: V, trap_name: []const u8) ?V {
        const trap_v = readHandlerProp(handler, handler, trap_name, 0);
        if (pending != null) {
            trap_v.drop();
            return null;
        }
        if (trap_v.isUndef() or trap_v.isNil()) return null;
        if (isCallableTarget(trap_v)) return trap_v;
        trap_v.drop();
        _ = Flow.throwError("TypeError", "Proxy trap is not a function");
        return null;
    }
};
