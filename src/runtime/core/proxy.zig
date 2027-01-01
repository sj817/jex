// Native ES2015 Proxy and Proxy.revocable runtime with deterministic ARC cycle tracking.
// Revocable handles use an ID lookup registry so revoke() never forms an ARC cycle with proxy.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const ObjectExtra = _zls.ObjectExtra;
const ProxyInvariants = _zls.ProxyInvariants;
const ReflectOps = _zls.ReflectOps;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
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
        if (self.target.storage()) |node| {
            if (node.reaches(needle)) return true;
        }
        if (self.handler.storage()) |node| {
            if (node.reaches(needle)) return true;
        }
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
            const p = proxy_v.asCol().data.proxy.?;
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
        return v.isCol() and v.asCol().kind == .proxy;
    }

    const isObjectLike = ProxyInvariants.isObjectLike;
    const isCallableTarget = ProxyInvariants.isCallableTarget;
    const isConstructibleTarget = ProxyInvariants.isConstructibleTarget;
    const normalizeKey = ProxyInvariants.normalizeKey;
    const keyEqual = ProxyInvariants.keyEqual;
    const hasKeyInList = ProxyInvariants.hasKeyInList;
    const ownDataSlot = ProxyInvariants.ownDataSlot;
    const targetHasOwn = ProxyInvariants.targetHasOwn;
    const isLockedOwn = ProxyInvariants.isLockedOwn;
    const isFrozenDiff = ProxyInvariants.isFrozenDiff;
    const protoBlocked = ProxyInvariants.protoBlocked;
    const collectTargetOwnKeys = ProxyInvariants.collectTargetOwnKeys;
    const appendCheckedKey = ProxyInvariants.appendCheckedKey;
    const extractKeyList = ProxyInvariants.extractKeyList;
    const validateOwnKeysInvariants = ProxyInvariants.validateOwnKeysInvariants;

    fn isArray(proxy_v: V) V {
        const p = proxy_v.asCol().data.proxy.?;
        if (!p.checkRevoked()) return .undef;
        const target = p.target.read();
        defer target.drop();
        if (isProxy(target)) {
            return isArray(target);
        }
        return boolean(target.isCol() and target.asCol().kind == .array);
    }

    fn cleanup() void {
        registry.deinit(allocator);
        registry = .empty;
        next_reg_id = 0;
    }

    fn revokeThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0 or !frame.env[0].isNum()) return .undef;
        const raw = frame.env[0].asNum();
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

    const readHandlerProp = ProxyInvariants.readHandlerProp;
    const getTrapFrom = ProxyInvariants.getTrapFrom;

    fn getTrap(p: *ProxyObj, trap_name: []const u8) ?V {
        if (!p.checkRevoked()) return null;
        const handler = p.handler.read();
        defer handler.drop();
        return getTrapFrom(handler, trap_name);
    }

    fn callTrap(trap_v: V, this_v: V, args: []const V) V {
        if (trap_v.isCall()) return trap_v.asCall().callWithReceiver(this_v, args);
        if (isProxy(trap_v)) return trapApply(trap_v, this_v, args);
        return releaseAndThrow(args, "Class constructor cannot be invoked without 'new'");
    }

    fn trapGet(proxy_v: V, key_v: V, receiver_v: V) V {
        const ctx = TrapCtx.open(proxy_v, "get") orelse return .undef;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(
                tv,
                &.{ ctx.target.read(), normalizeKey(key_v), receiver_v.read() },
            ) orelse return .undef;
            if (isFrozenDiff(ctx.target, key_v, res)) {
                return dropTypeErr(
                    res,
                    "'get' on proxy: property is read-only and non-configurable " ++
                        "but proxy did not return its actual value",
                );
            }
            return res;
        }
        if (isProxy(ctx.target)) return trapGet(ctx.target, key_v, receiver_v);
        if (comptime feat.obj_extra) {
            return ReflectOps.get(&.{ ctx.target.read(), key_v.read(), receiver_v.read() });
        }
        if (ctx.target.isCall()) {
            if ((comptime feat.symbol) and key_v.isCol() and key_v.asCol().kind == .symbol) {
                return .undef;
            }
            var buf: [64]u8 = undefined;
            const k = Collection.property(key_v, &buf);
            if (eq(u8, k, "length")) {
                return Builtins.size(ctx.target.asCall().arity);
            }
            if (eq(u8, k, "name")) {
                return str("");
            }
            return .undef;
        }
        return CollectionOps.getBorrowed(ctx.target, key_v.read());
    }
    // Borrows proxy_v, key_v, val_v, receiver_v; returns bool (false + pending on throw).
    fn trapSet(proxy_v: V, key_v: V, val_v: V, receiver_v: V) bool {
        const ctx = TrapCtx.open(proxy_v, "set") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(
                tv,
                &.{ ctx.target.read(), normalizeKey(key_v), val_v.read(), receiver_v.read() },
            ) orelse return false;
            if (!res.truth()) return false;
            if (isFrozenDiff(ctx.target, key_v, val_v)) {
                return failType(
                    "'set' on proxy: trap returned truish for read-only " ++
                        "non-configurable property with different value",
                );
            }
            return true;
        }
        if (isProxy(ctx.target)) return trapSet(ctx.target, key_v, val_v, receiver_v);
        if (!ctx.target.isCol()) return false;
        const c = ctx.target.asCol();
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (val_v.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(c)) fail("cyclic reference");
            }
        }
        if (comptime feat.obj_extra) {
            return consumeBool(ReflectOps.set(&.{
                ctx.target.read(),
                key_v.read(),
                val_v.read(),
                receiver_v.read(),
            }));
        }
        if (c.is_frozen or (c.kind == .object and !c.is_extensible and !targetHasOwn(c, key_v))) {
            return false;
        }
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
            if (!found and isLockedOwn(ctx.target, key_v)) {
                return failType(
                    "'has' on proxy: trap returned falsish for non-configurable " ++
                        "or non-extensible target property",
                );
            }
            return found;
        }
        if (isProxy(ctx.target)) return trapHas(ctx.target, key_v);
        if (comptime feat.lang_ops) {
            return consumeBool(LangOps.hasProp(key_v.read(), ctx.target.read()));
        }
        return ctx.target.isCol() and targetHasOwn(ctx.target.asCol(), key_v);
    }
    // Borrows proxy_v, key_v; returns boolean success (false with pending != null on throw).
    fn trapDeleteProperty(proxy_v: V, key_v: V) bool {
        const ctx = TrapCtx.open(proxy_v, "deleteProperty") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), normalizeKey(key_v) }) orelse return false;
            if (!res.truth()) return false;
            if (isLockedOwn(ctx.target, key_v)) {
                return failType(
                    "'deleteProperty' on proxy: trap returned truish for non-configurable " ++
                        "or non-extensible target property",
                );
            }
            return true;
        }
        if (isProxy(ctx.target)) return trapDeleteProperty(ctx.target, key_v);
        if (comptime feat.lang_ops) {
            return catchAsFalse(LangOps.deleteProp(ctx.target.read(), key_v.read()), true);
        }
        return !ctx.target.isCol() or (!ctx.target.asCol().is_frozen and !ctx.target.asCol().is_sealed);
    }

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
        if (isProxy(ctx.target)) {
            return trapOwnKeys(ctx.target);
        }
        return collectTargetOwnKeys(ctx.target);
    }

    // Borrows proxy_v and this_v; CONSUMES elements of args; returns owned V.
    fn trapApply(proxy_v: V, this_v: V, args: []const V) V {
        if (!proxy_v.asCol().data.proxy.?.is_callable) {
            return releaseAndThrow(args, "Proxy target is not callable");
        }
        const ctx = TrapCtx.open(proxy_v, "apply") orelse {
            Builtins.release(args);
            return .undef;
        };
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            return callTrap(
                tv,
                ctx.handler,
                &.{ ctx.target.read(), this_v.read(), Collection.make(true, args) },
            );
        }
        if (isProxy(ctx.target)) return trapApply(ctx.target, this_v, args);
        if (ctx.target.isCall()) return ctx.target.asCall().callWithReceiver(this_v, args);
        return releaseAndThrow(args, "Class constructor cannot be invoked without 'new'");
    }
    // Borrows proxy_v and new_target; CONSUMES elements of args; returns owned V.
    fn trapConstruct(proxy_v: V, args: []const V, new_target: V) V {
        if (!proxy_v.asCol().data.proxy.?.is_constructible) {
            return releaseAndThrow(args, "Proxy target is not a constructor");
        }
        const ctx = TrapCtx.open(proxy_v, "construct") orelse {
            Builtins.release(args);
            return .undef;
        };
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(
                tv,
                &.{ ctx.target.read(), Collection.make(true, args), new_target.read() },
            ) orelse return .undef;
            if (isObjectLike(res)) {
                return res;
            }
            return dropTypeErr(res, "'construct' on proxy: trap returned non-object");
        }
        if (isProxy(ctx.target)) return trapConstruct(ctx.target, args, new_target);
        if (ctx.target.isCol() and ctx.target.asCol().is_class) {
            return Class.invoke(
                .{ .kind = .construct, .slot = 0, .base = ctx.target.read(), .key = "" },
                args,
            );
        }
        if (ctx.target.isCall() and ctx.target.asCall().fn_kind == .normal) {
            const inst = Collection.make(false, &.{});
            const res = ctx.target.asCall().callWithReceiver(inst, args);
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
            if (!res.isNil() and !isObjectLike(res)) {
                return dropTypeErr(res, "'getPrototypeOf' on proxy: trap returned neither object nor null");
            }
            if (protoBlocked(ctx.target, res)) {
                return dropTypeErr(
                    res,
                    "'getPrototypeOf' on proxy: proxy target is non-extensible " ++
                        "but trap did not return its actual prototype",
                );
            }
            return res;
        }
        if (isProxy(ctx.target)) return trapGetPrototypeOf(ctx.target);
        if (comptime feat.obj_extra) return ObjectExtra.getPrototypeOf(&.{ctx.target.read()});
        if (ctx.target.isCol() and ctx.target.asCol().kind == .object) {
            if (ctx.target.asCol().lookup("\x00proto")) |sl| return sl.read();
        }
        return Collection.make(false, &.{});
    }
    // Borrows proxy_v and proto_v; returns boolean success (false with pending != null on throw).
    fn trapSetPrototypeOf(proxy_v: V, proto_v: V) bool {
        if (!proto_v.isNil() and !isObjectLike(proto_v)) {
            return failType("Object prototype may only be an Object or null");
        }
        const ctx = TrapCtx.open(proxy_v, "setPrototypeOf") orelse return false;
        defer ctx.deinit();
        if (ctx.trap) |tv| {
            const res = ctx.invoke(tv, &.{ ctx.target.read(), proto_v.read() }) orelse return false;
            if (!res.truth()) return false;
            if (protoBlocked(ctx.target, proto_v)) {
                return failType(
                    "'setPrototypeOf' on proxy: trap returned truish for setting " ++
                        "a new prototype on non-extensible target",
                );
            }
            return true;
        }
        if (isProxy(ctx.target)) return trapSetPrototypeOf(ctx.target, proto_v);
        if (comptime feat.obj_extra) {
            return catchAsFalse(ObjectExtra.setPrototypeOf(&.{ ctx.target.read(), proto_v.read() }), false);
        }
        return false;
    }
};
