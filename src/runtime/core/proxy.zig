// Native ES2015 Proxy and Proxy.revocable runtime with deterministic ARC cycle tracking.
// Revocable handles use an ID lookup registry so revoke() never forms an ARC cycle with proxy.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const globals = _zls.globals;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const ReflectOps = _zls.ReflectOps;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProxyObj = struct {
    target: V,
    handler: V,
    revoked: bool = false,
    is_callable: bool = false,
    is_constructible: bool = false,
    reg_id: u64 = 0,

    fn create(target: V, handler: V) *ProxyObj {
        const self = allocator.create(ProxyObj) catch @panic("out of memory");
        self.* = .{
            .target = target.read(),
            .handler = handler.read(),
            .is_callable = ProxyOps.isCallableTarget(target),
            .is_constructible = ProxyOps.isConstructibleTarget(target),
        };
        return self;
    }
    fn deinit(self: *ProxyObj) void {
        self.revoke();
        allocator.destroy(self);
    }
    fn revoke(self: *ProxyObj) void {
        if (self.revoked) return;
        self.revoked = true;
        if (self.reg_id != 0) {
            _ = ProxyOps.registry.remove(self.reg_id);
            self.reg_id = 0;
        }
        const t = self.target;
        const h = self.handler;
        self.target = .undef;
        self.handler = .undef;
        t.drop();
        h.drop();
    }
    fn reaches(self: *const ProxyObj, needle: *Collection) bool {
        if (self.revoked) return false;
        if (self.target.storage()) |node| if (node.reaches(needle)) return true;
        if (self.handler.storage()) |node| if (node.reaches(needle)) return true;
        return false;
    }
    fn checkRevoked(self: *const ProxyObj) bool {
        if (self.revoked) {
            _ = Flow.throwError("TypeError", "Cannot perform operation on a proxy that has been revoked");
            return false;
        }
        return true;
    }
};

pub const ProxyOps = struct {
    const eq = std.mem.eql;

    const TrapCtx = struct {
        target: V,
        handler: V,
        trap: ?V,

        fn open(proxy_v: V, trap_name: []const u8) ?TrapCtx {
            const p = proxy_v.collection.data.proxy.?;
            if (!p.checkRevoked()) return null;
            const target = p.target.read();
            const handler = p.handler.read();
            const trap = getTrapFrom(handler, trap_name);
            if (pending != null) {
                if (trap) |tv| tv.drop();
                handler.drop();
                target.drop();
                return null;
            }
            return .{ .target = target, .handler = handler, .trap = trap };
        }
        fn invoke(self: TrapCtx, tv: V, args: []const V) ?V {
            const res = callTrap(tv, self.handler, args);
            if (pending != null) {
                res.drop();
                return null;
            }
            return res;
        }
        fn deinit(self: TrapCtx) void {
            if (self.trap) |tv| tv.drop();
            self.handler.drop();
            self.target.drop();
        }
    };

    var next_reg_id: u64 = 0;
    var registry: std.AutoHashMapUnmanaged(u64, *ProxyObj) = .empty;

    fn failType(msg: []const u8) bool {
        _ = Flow.throwError("TypeError", msg);
        return false;
    }
    fn dropTypeErr(v: V, msg: []const u8) V {
        v.drop();
        return Flow.throwError("TypeError", msg);
    }
    fn releaseAndThrow(args: []const V, msg: []const u8) V {
        Builtins.release(args);
        return Flow.throwError("TypeError", msg);
    }
    fn consumeBool(v: V) bool {
        if (pending == null) return v.truth();
        v.drop();
        return false;
    }
    fn catchAsFalse(v: V, comptime use_truth: bool) bool {
        if (pending != null) {
            v.drop();
            Flow.caught().drop();
            return false;
        }
        if (use_truth) return v.truth();
        v.drop();
        return true;
    }
    fn abortKeyList(out: *std.ArrayList(V)) ?[]V {
        Builtins.release(out.items);
        out.deinit(allocator);
        return null;
    }
    fn isProxy(v: V) bool {
        return v == .collection and v.collection.kind == .proxy;
    }
    fn isObjectLike(v: V) bool {
        if (v == .callable) return true;
        if (v != .collection) return false;
        if ((comptime feat.bigint) and v.collection.kind == .bigint) return false;
        return !((comptime feat.symbol) and v.collection.kind == .symbol);
    }
    fn isCallableTarget(v: V) bool {
        return v == .callable or (v == .collection and v.collection.is_class) or (isProxy(v) and v.collection.data.proxy.?.is_callable);
    }
    fn isConstructibleTarget(v: V) bool {
        return (v == .collection and v.collection.is_class) or (v == .callable and v.callable.fn_kind == .normal) or (isProxy(v) and v.collection.data.proxy.?.is_constructible);
    }
    fn isArray(proxy_v: V) V {
        const p = proxy_v.collection.data.proxy.?;
        if (!p.checkRevoked()) return .undef;
        const target = p.target.read();
        defer target.drop();
        return if (isProxy(target)) isArray(target) else boolean(target == .collection and target.collection.kind == .array);
    }
    fn cleanup() void {
        registry.deinit(allocator);
        registry = .empty;
        next_reg_id = 0;
    }

    fn revokeThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0 or frame.env[0] != .num) return .undef;
        const raw = frame.env[0].num;
        if (raw <= 0 or !std.math.isFinite(raw)) return .undef;
        const id: u64 = @intFromFloat(raw);
        if (registry.fetchRemove(id)) |kv| {
            kv.value.reg_id = 0;
            kv.value.revoke();
        }
        return .undef;
    }
    fn createFromArgs(args: []const V) ?*ProxyObj {
        const target = Builtins.arg(args, 0);
        const handler = Builtins.arg(args, 1);
        if (!isObjectLike(target) or !isObjectLike(handler)) {
            _ = Flow.throwError("TypeError", "Cannot create proxy with a non-object as target or handler");
            return null;
        }
        return ProxyObj.create(target, handler);
    }
    fn newProxy(args: []const V) V {
        if (!use_arc) fail("Proxy requires ARC");
        defer Builtins.release(args);
        const p = createFromArgs(args) orelse return .undef;
        return Collection.makeProxy(p);
    }
    fn revocable(args: []const V) V {
        if (!use_arc) fail("Proxy requires ARC");
        defer Builtins.release(args);
        const p = createFromArgs(args) orelse return .undef;
        next_reg_id += 1;
        p.reg_id = next_reg_id;
        registry.put(allocator, next_reg_id, p) catch @panic("out of memory");
        const proxy_v = Collection.makeProxy(p);
        const revoke_fn = Callable.make(revokeThunk, 0, 0, &.{num(@floatFromInt(next_reg_id))});
        return Collection.make(false, &.{ str("proxy"), proxy_v, str("revoke"), revoke_fn });
    }

    fn normalizeKey(key_v: V) V {
        if (key_v == .str) return key_v.read();
        if (comptime feat.symbol) if (key_v == .collection and key_v.collection.kind == .symbol) return key_v.read();
        return Objects.keyString(key_v);
    }
    fn keyEqual(a: V, b: V) bool {
        if (a == .str and b == .str) return eq(u8, a.str.bytes, b.str.bytes);
        if (comptime feat.symbol) if (a == .collection and b == .collection and a.collection.kind == .symbol and b.collection.kind == .symbol)
            return a.collection.data.symbol.?.id == b.collection.data.symbol.?.id;
        return false;
    }
    fn hasKeyInList(list: []const V, key_v: V) bool {
        for (list) |item| if (keyEqual(item, key_v)) return true;
        return false;
    }

    fn readHandlerProp(cur: V, recv: V, trap_name: []const u8, depth: u8) V {
        if (depth >= 32) return Flow.throwError("RangeError", "Maximum call stack size exceeded");
        if (isProxy(cur)) return trapGet(cur, str(trap_name), recv);
        if (cur != .collection or cur.collection.kind != .object) return .undef;
        const c = cur.collection;
        if (c.lookup(trap_name)) |slot| return slot.read();
        if (LangOps.lookupAccessor(c, "\x00g:", trap_name)) |g| return if (g.* == .callable) g.callable.callWithReceiver(recv, &.{}) else .undef;
        if (LangOps.lookupAccessor(c, "\x00s:", trap_name) != null) return .undef;
        if (c.class_id) |cid| {
            var cursor: ?usize = cid;
            while (cursor) |id| : (cursor = Class.table[id].parent) {
                if (c.is_class and id != cid) if (comptime globals.len > 0) if (globalSlot(id).collection.lookup(trap_name)) |slot| return slot.read();
                if (Class.find(id, if (c.is_class) .static_getter else .getter, trap_name)) |m| return m.code(.{ .receiver = recv, .args = &.{} });
                if (Class.find(id, if (c.is_class) .static_setter else .setter, trap_name) != null) return .undef;
                if (Class.find(id, if (c.is_class) .static_method else .method, trap_name)) |m| return Callable.make(m.code, 0, @intFromPtr(m.code), &.{});
            }
        }
        return if (c.lookup("\x00proto")) |ps| readHandlerProp(ps.*, recv, trap_name, depth + 1) else .undef;
    }
    fn getTrapFrom(handler: V, trap_name: []const u8) ?V {
        const trap_v = readHandlerProp(handler, handler, trap_name, 0);
        if (pending != null) {
            trap_v.drop();
            return null;
        }
        if (trap_v == .undef or trap_v == .nil) return null;
        if (isCallableTarget(trap_v)) return trap_v;
        trap_v.drop();
        _ = Flow.throwError("TypeError", "Proxy trap is not a function");
        return null;
    }
    fn getTrap(p: *ProxyObj, trap_name: []const u8) ?V {
        if (!p.checkRevoked()) return null;
        const handler = p.handler.read();
        defer handler.drop();
        return getTrapFrom(handler, trap_name);
    }
    fn callTrap(trap_v: V, this_v: V, args: []const V) V {
        if (trap_v == .callable) return trap_v.callable.callWithReceiver(this_v, args);
        if (isProxy(trap_v)) return trapApply(trap_v, this_v, args);
        return releaseAndThrow(args, "Class constructor cannot be invoked without 'new'");
    }

    fn ownDataSlot(c: *Collection, key_v: V) ?*V {
        if (comptime feat.symbol) if (key_v == .collection and key_v.collection.kind == .symbol) {
            return if (c.kind == .object) c.lookupSymbol(key_v.collection.data.symbol.?.id) else null;
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(key_v, &buf);
        return if (name.len > 0 and name[0] == 0) null else c.lookup(name);
    }
    fn targetHasOwn(c: *Collection, key_v: V) bool {
        if (ownDataSlot(c, key_v) != null) return true;
        if ((comptime feat.symbol) and key_v == .collection and key_v.collection.kind == .symbol) return false;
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
        if (target != .collection or isProxy(target)) return false;
        const c = target.collection;
        return (c.is_sealed or c.is_frozen or !c.is_extensible) and targetHasOwn(c, key_v);
    }
    fn isFrozenDiff(target: V, key_v: V, val_v: V) bool {
        if (target != .collection or isProxy(target) or !target.collection.is_frozen) return false;
        return if (ownDataSlot(target.collection, key_v)) |slot| !val_v.sameValue(slot.*) else false;
    }
    fn protoBlocked(target: V, proto_v: V) bool {
        if (target != .collection or isProxy(target) or target.collection.is_extensible) return false;
        const c = target.collection;
        if (c.kind != .object) return proto_v == .nil;
        if (c.lookup("\x00proto")) |sl| return !proto_v.same(sl.*);
        if (c.class_id) |cid| {
            const tid: ?usize = if (c.is_class) Class.table[cid].parent else cid;
            if (comptime globals.len > 0) if (tid) |gid| if (gid < globals.len) if (globals[gid]) |gv| return !proto_v.same(gv);
        }
        return proto_v == .nil;
    }

    // Borrows proxy_v, key_v, receiver_v; returns owned V.
    fn trapGet(proxy_v: V, key_v: V, receiver_v: V) V {
        const ctx = TrapCtx.open(proxy_v, "get") orelse return .undef;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), normalizeKey(key_v), receiver_v.read() }) orelse return .undef;
            if (isFrozenDiff(ctx.target, key_v, res)) return dropTypeErr(res, "'get' on proxy: property is read-only and non-configurable but proxy did not return its actual value");
            return res;
        }
        if (isProxy(ctx.target)) return trapGet(ctx.target, key_v, receiver_v);
        if (comptime feat.obj_extra) return ReflectOps.get(&.{ ctx.target.read(), key_v.read(), receiver_v.read() });
        if (ctx.target == .callable) {
            if ((comptime feat.symbol) and key_v == .collection and key_v.collection.kind == .symbol) return .undef;
            var buf: [64]u8 = undefined;
            const k = Collection.property(key_v, &buf);
            return if (eq(u8, k, "length")) Builtins.size(ctx.target.callable.arity) else if (eq(u8, k, "name")) str("") else .undef;
        }
        return CollectionOps.getBorrowed(ctx.target, key_v.read());
    }
    // Borrows proxy_v, key_v, val_v, receiver_v; returns boolean success (false with pending != null on throw).
    fn trapSet(proxy_v: V, key_v: V, val_v: V, receiver_v: V) bool {
        const ctx = TrapCtx.open(proxy_v, "set") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), normalizeKey(key_v), val_v.read(), receiver_v.read() }) orelse return false;
            if (!res.truth()) return false;
            return if (isFrozenDiff(ctx.target, key_v, val_v)) failType("'set' on proxy: trap returned truish for read-only non-configurable property with different value") else true;
        }
        if (isProxy(ctx.target)) return trapSet(ctx.target, key_v, val_v, receiver_v);
        if (ctx.target != .collection) return false;
        const c = ctx.target.collection;
        if (val_v.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(c)) fail("cyclic reference");
        }
        if (comptime feat.obj_extra) return consumeBool(ReflectOps.set(&.{ ctx.target.read(), key_v.read(), val_v.read(), receiver_v.read() }));
        if (c.is_frozen or (c.kind == .object and !c.is_extensible and !targetHasOwn(c, key_v))) return false;
        CollectionOps.define(ctx.target, key_v.read(), val_v.read());
        return pending == null;
    }
    // Borrows proxy_v, key_v; returns boolean result (false with pending != null on throw).
    fn trapHas(proxy_v: V, key_v: V) bool {
        const ctx = TrapCtx.open(proxy_v, "has") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), normalizeKey(key_v) }) orelse return false;
            const found = res.truth();
            if (!found and isLockedOwn(ctx.target, key_v)) return failType("'has' on proxy: trap returned falsish for non-configurable or non-extensible target property");
            return found;
        }
        if (isProxy(ctx.target)) return trapHas(ctx.target, key_v);
        if (comptime feat.lang_ops) return consumeBool(LangOps.hasProp(key_v.read(), ctx.target.read()));
        return ctx.target == .collection and targetHasOwn(ctx.target.collection, key_v);
    }
    // Borrows proxy_v, key_v; returns boolean success (false with pending != null on throw).
    fn trapDeleteProperty(proxy_v: V, key_v: V) bool {
        const ctx = TrapCtx.open(proxy_v, "deleteProperty") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), normalizeKey(key_v) }) orelse return false;
            if (!res.truth()) return false;
            if (isLockedOwn(ctx.target, key_v)) return failType("'deleteProperty' on proxy: trap returned truish for non-configurable or non-extensible target property");
            return true;
        }
        if (isProxy(ctx.target)) return trapDeleteProperty(ctx.target, key_v);
        if (comptime feat.lang_ops) return catchAsFalse(LangOps.deleteProp(ctx.target.read(), key_v.read()), true);
        return ctx.target != .collection or (!ctx.target.collection.is_frozen and !ctx.target.collection.is_sealed);
    }

    fn collectTargetOwnKeys(target: V) ?[]V {
        if (comptime feat.obj_extra) {
            const arr = ReflectOps.ownKeys(&.{target.read()});
            if (pending != null) {
                arr.drop();
                return null;
            }
            defer arr.drop();
            const out = allocator.alloc(V, arr.collection.items.len) catch @panic("out of memory");
            for (arr.collection.items, 0..) |item, i| out[i] = item.read();
            return out;
        }
        if (target == .collection and target.collection.kind == .object) return Objects.ownVisibleKeys(target.collection, false);
        var out: std.ArrayList(V) = .empty;
        if (target == .collection and target.collection.kind == .array) {
            for (0..target.collection.items.len) |i| out.append(allocator, Objects.indexKey(i)) catch @panic("out of memory");
            out.append(allocator, str("length")) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn appendCheckedKey(out: *std.ArrayList(V), elem: V) bool {
        if (pending != null) {
            elem.drop();
            return false;
        }
        const is_sym = (comptime feat.symbol) and elem == .collection and elem.collection.kind == .symbol;
        if (elem != .str and !is_sym) {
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
        if (list_v == .collection and list_v.collection.kind == .array) {
            for (list_v.collection.items) |item| if (!appendCheckedKey(&out, item.read())) return abortKeyList(&out);
            return out.toOwnedSlice(allocator) catch @panic("out of memory");
        }
        if (isProxy(list_v) or (list_v == .collection and list_v.collection.kind == .object)) {
            const len_v = if (isProxy(list_v)) trapGet(list_v, str("length"), list_v) else CollectionOps.getBorrowed(list_v, str("length"));
            defer len_v.drop();
            if (pending != null) return abortKeyList(&out);
            if (len_v == .collection and !isObjectLike(len_v)) {
                _ = Flow.throwError("TypeError", "Cannot convert a Symbol or BigInt value to a number");
                return abortKeyList(&out);
            }
            if (!(len_v == .undef and Iterator.canIterate(list_v))) {
                const raw: f64 = if (len_v == .num or len_v == .boolean or len_v == .str) NumberBuiltin.toNumber(len_v) else 0.0;
                const len: usize = if (raw <= 0 or !std.math.isFinite(raw)) 0 else @intFromFloat(@min(@trunc(raw), 65536.0));
                for (0..len) |i| {
                    const elem = if (isProxy(list_v)) trapGet(list_v, Builtins.size(i), list_v) else CollectionOps.getBorrowed(list_v, Builtins.size(i));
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
        if (target != .collection or isProxy(target)) return true;
        const c = target.collection;
        if (c.kind == .array and !hasKeyInList(keys, str("length"))) return failType("'ownKeys' on proxy: trap result did not include 'length'");
        if (c.is_extensible and !c.is_sealed and !c.is_frozen) return true;
        const target_keys = collectTargetOwnKeys(target) orelse return false;
        defer {
            Builtins.release(target_keys);
            allocator.free(target_keys);
        }
        for (target_keys) |tk| if (!hasKeyInList(keys, tk)) return failType("'ownKeys' on proxy: trap result did not include non-configurable or non-extensible target key");
        if (!c.is_extensible) for (keys) |kv| if (!hasKeyInList(target_keys, kv)) return failType("'ownKeys' on proxy: trap returned extra keys but proxy target is non-extensible");
        return true;
    }
    // Borrows proxy_v; returns owned slice of owned keys (caller releases elements and frees slice) or null on throw.
    fn trapOwnKeys(proxy_v: V) ?[]V {
        const ctx = TrapCtx.open(proxy_v, "ownKeys") orelse return null;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ctx.target.read()}) orelse return null;
            defer res.drop();
            const keys = extractKeyList(res) orelse return null;
            if (!validateOwnKeysInvariants(ctx.target, keys)) {
                Builtins.release(keys);
                allocator.free(keys);
                return null;
            }
            return keys;
        }
        return if (isProxy(ctx.target)) trapOwnKeys(ctx.target) else collectTargetOwnKeys(ctx.target);
    }

    // Borrows proxy_v and this_v; CONSUMES elements of args; returns owned V.
    fn trapApply(proxy_v: V, this_v: V, args: []const V) V {
        if (!proxy_v.collection.data.proxy.?.is_callable) return releaseAndThrow(args, "Proxy target is not callable");
        const ctx = TrapCtx.open(proxy_v, "apply") orelse {
            Builtins.release(args);
            return .undef;
        };
        defer ctx.deinit();
        if (ctx.trap) |tv| return callTrap(tv, ctx.handler, &.{ ctx.target.read(), this_v.read(), Collection.make(true, args) });
        if (isProxy(ctx.target)) return trapApply(ctx.target, this_v, args);
        if (ctx.target == .callable) return ctx.target.callable.callWithReceiver(this_v, args);
        return releaseAndThrow(args, "Class constructor cannot be invoked without 'new'");
    }
    // Borrows proxy_v and new_target; CONSUMES elements of args; returns owned V.
    fn trapConstruct(proxy_v: V, args: []const V, new_target: V) V {
        if (!proxy_v.collection.data.proxy.?.is_constructible) return releaseAndThrow(args, "Proxy target is not a constructor");
        const ctx = TrapCtx.open(proxy_v, "construct") orelse {
            Builtins.release(args);
            return .undef;
        };
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), Collection.make(true, args), new_target.read() }) orelse return .undef;
            return if (isObjectLike(res)) res else dropTypeErr(res, "'construct' on proxy: trap returned non-object");
        }
        if (isProxy(ctx.target)) return trapConstruct(ctx.target, args, new_target);
        if (ctx.target == .collection and ctx.target.collection.is_class) return Class.invoke(.{ .kind = .construct, .slot = 0, .base = ctx.target.read(), .key = "" }, args);
        if (ctx.target == .callable and ctx.target.callable.fn_kind == .normal) {
            const inst = Collection.make(false, &.{});
            const res = ctx.target.callable.callWithReceiver(inst, args);
            if (pending != null) {
                res.drop();
                inst.drop();
                return .undef;
            }
            if (isObjectLike(res)) {
                inst.drop();
                return res;
            }
            res.drop();
            return inst;
        }
        return releaseAndThrow(args, "Proxy target is not a constructor");
    }

    // Borrows proxy_v; returns owned prototype V (object or null) or .undef on throw.
    fn trapGetPrototypeOf(proxy_v: V) V {
        const ctx = TrapCtx.open(proxy_v, "getPrototypeOf") orelse return .undef;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ctx.target.read()}) orelse return .undef;
            if (res != .nil and !isObjectLike(res)) return dropTypeErr(res, "'getPrototypeOf' on proxy: trap returned neither object nor null");
            if (protoBlocked(ctx.target, res)) return dropTypeErr(res, "'getPrototypeOf' on proxy: proxy target is non-extensible but trap did not return its actual prototype");
            return res;
        }
        if (isProxy(ctx.target)) return trapGetPrototypeOf(ctx.target);
        if (comptime feat.obj_extra) return ObjectExtra.getPrototypeOf(&.{ctx.target.read()});
        if (ctx.target == .collection and ctx.target.collection.kind == .object) if (ctx.target.collection.lookup("\x00proto")) |sl| return sl.read();
        return Collection.make(false, &.{});
    }
    // Borrows proxy_v and proto_v; returns boolean success (false with pending != null on throw).
    fn trapSetPrototypeOf(proxy_v: V, proto_v: V) bool {
        if (proto_v != .nil and !isObjectLike(proto_v)) return failType("Object prototype may only be an Object or null");
        const ctx = TrapCtx.open(proxy_v, "setPrototypeOf") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), proto_v.read() }) orelse return false;
            if (!res.truth()) return false;
            return if (protoBlocked(ctx.target, proto_v)) failType("'setPrototypeOf' on proxy: trap returned truish for setting a new prototype on non-extensible target") else true;
        }
        if (isProxy(ctx.target)) return trapSetPrototypeOf(ctx.target, proto_v);
        if (comptime feat.obj_extra) return catchAsFalse(ObjectExtra.setPrototypeOf(&.{ ctx.target.read(), proto_v.read() }), false);
        return false;
    }
};
