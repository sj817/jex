// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableObj = _zls.CallableObj;
const CallablePropsMeta = _zls.CallablePropsMeta;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const CycleDiag = _zls.CycleDiag;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const FnOwnerDetach = _zls.FnOwnerDetach;
const FnProtoLookup = _zls.FnProtoLookup;
const LangOps = _zls.LangOps;
const NodeTestMock = _zls.NodeTestMock;
const NodeUtilMore = _zls.NodeUtilMore;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const CallableProps = struct {
    const eq = std.mem.eql;
    const ProtoKey = struct { code: usize, env_id: u64 };
    var named_props: std.AutoHashMapUnmanaged(usize, *Collection) = .empty;
    var env_protos: std.AutoHashMapUnmanaged(ProtoKey, V) = .empty;
    const StaticEnv = struct { owner: *CallableObj, env: *Collection };
    var static_envs: std.ArrayListUnmanaged(StaticEnv) = .empty;

    fn cleanup() void {
        var local_named = named_props;
        var local_protos = env_protos;
        var local_envs = static_envs;
        named_props = .empty;
        env_protos = .empty;
        static_envs = .empty;
        defer local_named.deinit(allocator);
        defer local_protos.deinit(allocator);
        defer local_envs.deinit(allocator);
        for (local_envs.items) |se| se.owner.c.env = null;
        var it = local_named.valueIterator();
        while (it.next()) |ptr| {
            if (comptime use_arc) {
                if (ptr.*.refs > 0) ptr.*.drop();
            } else {
                ptr.*.drop();
            }
        }
        var pit = local_protos.valueIterator();
        while (pit.next()) |vp| vp.drop();
        for (local_envs.items) |se| {
            if (comptime use_arc) {
                if (se.env.refs > 0) se.env.drop();
            } else {
                se.env.drop();
            }
        }
        ClassCache.cleanupParentCalls();
        FnOwnerDetach.cleanupWeakFnProps();
        ShapeTable.cleanup();
    }

    pub fn getEnvProto(c: Callable) ?V {
        const env_id: u64 = blk: {
            if (c.env) |env| break :blk env.id;
            if (c.named == 0) break :blk 0;
            return null;
        };
        return env_protos.get(.{ .code = @intFromPtr(c.code), .env_id = env_id });
    }

    fn getProps(c: Callable) ?*Collection {
        if (c.env) |env| return env.props;
        if (c.named == 0) return null;
        return named_props.get(c.named);
    }

    fn ensureEnv(base: V) ?*Collection {
        const o: *CallableObj = @ptrFromInt(base.ptrInt());
        if (o.c.env) |env| return env;
        if (o.c.named != 0) return null;
        const env = Collection.make(true, &.{}).asCol();
        o.c.env = env;
        if (o.refs == std.math.maxInt(u32)) {
            static_envs.append(allocator, .{ .owner = o, .env = env }) catch @panic("out of memory");
        }
        return env;
    }

    fn ensureProps(c: Callable) *Collection {
        if (getProps(c)) |p| return p;
        const p = Collection.make(false, &.{}).asCol();
        if (c.env) |env| {
            env.props = p;
        } else {
            named_props.put(allocator, c.named, p) catch @panic("out of memory");
        }
        return p;
    }

    fn ensurePropsFor(base: V) *Collection {
        if (ensureEnv(base)) |env| {
            if (env.props) |p| return p;
            const p = Collection.make(false, &.{}).asCol();
            env.props = p;
            return p;
        }
        return ensureProps(base.asCall());
    }

    fn canHaveExpando(k: Collection.Kind) bool {
        return k == .http_incoming or k == .http_server_res or k == .http_server or
            k == .event_emitter or k == .regexp or k == .array;
    }

    fn ensureExpando(self: *Collection) *Collection {
        if (self.props) |p| return p;
        const p = Collection.make(false, &.{}).asCol();
        self.props = p;
        return p;
    }

    fn appendRaw(c: *Collection, key: V, val: V) void {
        c.appendPair(key, val);
    }

    fn ensurePrototype(c: Callable) V {
        if (c.env != null or c.named == 0) {
            if (c.env) |env| {
                if (env.props) |ep| {
                    if (ep.lookup("prototype")) |slot| return slot.read();
                }
            }
            const env_id: u64 = if (c.env) |env| env.id else 0;
            const k = ProtoKey{ .code = @intFromPtr(c.code), .env_id = env_id };
            if (env_protos.get(k)) |v| return v.read();
            const proto = Collection.make(false, &.{});
            env_protos.put(allocator, k, proto.read()) catch @panic("out of memory");
            return proto;
        }
        const p = ensureProps(c);
        if (p.lookup("prototype")) |slot| return slot.read();
        const proto = Collection.make(false, &.{});
        appendRaw(p, str("prototype"), proto.read());
        return proto;
    }

    fn failMethod(name: []const u8, base: V) noreturn {
        const tag: []const u8 = if (base.isCol())
            @tagName(base.asCol().kind)
        else
            @tagName(base.view());
        var buf: [192]u8 = undefined;
        const prefix = "method requires string, array, Map, Set, Date, " ++
            "RegExp, Promise, Buffer or class instance";
        fail(std.fmt.bufPrint(&buf, "{s} (.{s} on {s})", .{ prefix, name, tag }) catch prefix);
    }

    const nextProto = FnProtoLookup.nextProto;
    const lookupProtoSlot = FnProtoLookup.lookupProtoSlot;
    const lookupProtoSymbol = FnProtoLookup.lookupProtoSymbol;
    const lookupProtoProp = FnProtoLookup.lookupProtoProp;
    const trySetProtoAccessor = FnProtoLookup.trySetProtoAccessor;
    const hasProtoProp = FnProtoLookup.hasProtoProp;
    const lookupCallableSlot = FnProtoLookup.lookupCallableSlot;
    const lookupExpandoProp = FnProtoLookup.lookupExpandoProp;
    const lookupExpandoMethod = FnProtoLookup.lookupExpandoMethod;
    const hasCallableProp = FnProtoLookup.hasCallableProp;
    const appendProtoKeys = FnProtoLookup.appendProtoKeys;
    const getCallableOwnNames = FnProtoLookup.getCallableOwnNames;
    const getCallableDesc = FnProtoLookup.getCallableDesc;
    const detachBoxedOwner = FnOwnerDetach.detachBoxedOwner;
    const detachClosureFor = FnOwnerDetach.detachClosureFor;
    const detachOwnerClosure = FnOwnerDetach.detachOwnerClosure;
    const rehydrateOwner = FnOwnerDetach.rehydrateOwner;

    fn invokeVal(fn_val: V, base: V, args: []const V) V {
        defer fn_val.drop();
        if (pending != null) {
            base.drop();
            Builtins.release(args);
            return .undef;
        }
        if (fn_val.isCall()) {
            defer base.drop();
            return fn_val.asCall().callWithReceiver(base, args);
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(fn_val)) {
                defer base.drop();
                return ProxyOps.trapApply(fn_val, base, args);
            }
        }
        defer base.drop();
        defer Builtins.release(args);
        return Flow.throwError("TypeError", "Property is not a function");
    }

    fn callGetterVal(base: V, g: *const V) V {
        const gf = rehydrateOwner(g.*, base);
        defer gf.drop();
        if (gf.isCall()) return gf.asCall().callWithReceiver(base, &.{});
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(gf)) return ProxyOps.trapApply(gf, base, &.{});
        }
        return .undef;
    }

    fn lookupMethodVal(receiver: V, obj: *Collection, name: []const u8) ?V {
        if (obj.lookup(name)) |sl| {
            if (!sl.isUndef() or !obj.has_weak) return rehydrateOwner(sl.*, receiver);
        }
        if (obj.has_weak) {
            if (FnOwnerDetach.lookupWeakFnProp(obj.id, name)) |wf| return wf;
        }
        if (LangOps.lookupAccessor(obj, "\x00g:", name)) |g| return callGetterVal(receiver, g);
        return lookupProtoProp(receiver, obj, name);
    }

    fn lookupCallableMethodVal(base: V, name: []const u8) ?V {
        const p = getProps(base.asCall()) orelse return null;
        return lookupMethodVal(base, p, name);
    }

    fn invokeSlot(slot: *V, base: V, args: []const V) V {
        return invokeVal(rehydrateOwner(slot.*, base), base, args);
    }

    fn getProp(base: V, key: V) V {
        const c = base.asCall();
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                const p = getProps(c) orelse return .undef;
                const sid = key.asCol().data.symbol.?.id;
                if (p.lookupSymbol(sid)) |sl| return rehydrateOwner(sl.*, base);
                if (lookupProtoSymbol(p, sid)) |sl| return sl.read();
                return .undef;
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (comptime feat.test_rt) {
            if (eq(u8, name, "mock")) {
                if (NodeTestMock.getMockProp(c)) |mv| return mv;
            }
        }
        if (comptime feat.util_web) {
            if (NodeUtilMore.getDebuglogProp(c, name)) |dv| return dv;
        }
        if (name.len > 0 and name[0] == 0) return .undef;
        if (eq(u8, name, "prototype")) {
            if (getEnvProto(c)) |pv| return pv.read();
        }
        if (getProps(c)) |p| {
            if (p.lookup(name)) |sl| return rehydrateOwner(sl.*, base);
            if (p.has_weak) {
                if (FnOwnerDetach.lookupWeakFnProp(p.id, name)) |wf| return wf;
            }
            if (LangOps.lookupAccessor(p, "\x00g:", name)) |g| return callGetterVal(base, g);
            if (LangOps.lookupAccessor(p, "\x00s:", name) != null) return .undef;
            if (lookupProtoProp(base, p, name)) |pv| return pv;
        }
        if (eq(u8, name, "prototype")) {
            _ = ensureEnv(base);
            return ensurePrototype(base.asCall());
        }
        if (eq(u8, name, "length")) return Builtins.size(c.arity);
        if (eq(u8, name, "name")) return str("");
        return .undef;
    }

    fn defineOnProps(receiver: V, p: *Collection, owner: ?*Collection, key: V, value: V) void {
        var val = value;
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                if (owner) |o| {
                    if (detachClosureFor(o, val)) |d| val = d;
                    if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                        if (val.storage()) |node| {
                            Collection.epoch += 1;
                            if (node.reaches(o)) {
                                const lbl = if (receiver.isCall())
                                    "Function"
                                else
                                    CycleDiag.kindLabel(o);
                                @call(.never_inline, CycleDiag.failCycleFrom, .{ lbl, "[symbol]", o, node });
                            }
                        }
                    }
                }
                CollectionOps.define(V.makeCol(p), key.read(), val);
                return;
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (name.len >= 3 and name[0] == 0 and name[1] == 's' and name[2] == ':') {
            if ((p.inline_bucket & ProtoSlackIC.PROTO_OBJ_BIT) != 0) {
                ProtoSlackIC.markProtoSetter();
            }
        }
        if (p.lookup(name) == null) {
            if (LangOps.lookupAccessor(p, "\x00s:", name)) |s| {
                const sf = rehydrateOwner(s.*, receiver);
                defer sf.drop();
                CollectionOps.callSetter(receiver, &sf, val);
                return;
            }
            if (CollectionOps.trySetAccessor(receiver, p, name, val)) return;
            if (trySetProtoAccessor(receiver, p, name, val)) return;
        }
        if (owner) |o| {
            if (comptime feat.obj_extra) {
                if (eq(u8, name, "prototype")) {
                    _ = Es2025Extra.detachProtoCtor(o, val);
                }
            }

            if (receiver.isCall() and val.isCall()) {
                if (val.asCall().env) |te| {
                    const is_wk = FnOwnerDetach.isWeakParentKey(name) or
                        ((comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) and te.refs > 1 and blk: {
                            Collection.epoch += 1;
                            break :blk te.reaches(o);
                        });
                    if (is_wk and FnOwnerDetach.registerWeakFnProp(p, name, val.asCall())) {
                        if (p.lookup(name)) |dest| dest.replace(.undef);
                        val.drop();
                        return key.drop();
                    }
                }
            }
            if (detachClosureFor(o, val)) |d| val = d;
            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                if (val.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(o)) {
                        const lbl = if (receiver.isCall())
                            "Function"
                        else
                            CycleDiag.kindLabel(o);
                        @call(.never_inline, CycleDiag.failCycleFrom, .{ lbl, name, o, node });
                    }
                }
            }
        }
        CollectionOps.define(V.makeCol(p), key.read(), val);
    }

    fn setProp(base: V, key: V, value: V) void {
        const c = base.asCall();
        var buf: [64]u8 = undefined;
        const env_opt = ensureEnv(base);
        if (env_opt) |env| {
            if (eq(u8, Collection.property(key, &buf), "prototype")) {
                if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                    if (value.storage()) |node| {
                        Collection.epoch += 1;
                        if (node.reaches(env)) {
                            @call(.never_inline, CycleDiag.failCycleFrom, .{ "Function", "prototype", env, node });
                        }
                    }
                }
                const k = ProtoKey{ .code = @intFromPtr(c.code), .env_id = env.id };
                if (env_protos.getPtr(k)) |sl| {
                    sl.replace(value);
                } else {
                    env_protos.put(allocator, k, value) catch @panic("out of memory");
                }
                ProtoSlackIC.bumpProtoEpoch();
                return key.drop();
            }
        }
        defineOnProps(base, ensurePropsFor(base), env_opt, key, value);
    }

    fn defineExpando(self: *Collection, key: V, value: V) void {
        const p = ensureExpando(self);
        defineOnProps(V.makeCol(self), p, self, key, value);
    }

    fn finishConstruct(c: Callable, receiver: V, args: []const V) V {
        const ret = c.callWithReceiver(receiver, args);
        if (pending != null) {
            ret.drop();
            receiver.drop();
            return .undef;
        }
        const is_obj = ret.isCall() or (ret.isCol() and
            (!((comptime feat.bigint) and ret.asCol().kind == .bigint)) and
            (!((comptime feat.symbol) and ret.asCol().kind == .symbol)));
        if (is_obj) {
            receiver.drop();
            return ret;
        }
        ret.drop();
        ProtoSlackIC.recordCtorObj(c, receiver);
        return receiver;
    }

    fn construct(c: Callable, args: []const V) V {
        if (c.env != null or c.named == 0) {
            if (ProtoSlackIC.constructCached(c)) |receiver| {
                return finishConstruct(c, receiver, args);
            }
        }
        const proto = ensurePrototype(c);
        defer proto.drop();
        const receiver = ProtoSlackIC.constructObj(c, proto);
        return finishConstruct(c, receiver, args);
    }

    const isInstanceOf = CallablePropsMeta.isInstanceOf;
    const resolveMetaTarget = CallablePropsMeta.resolveMetaTarget;
    const httpListenThunk = CallablePropsMeta.httpListenThunk;
    const arraySliceThunk = CallablePropsMeta.arraySliceThunk;
    const callComputed = CallablePropsMeta.callComputed;
    const getCallableMember = CallablePropsMeta.getCallableMember;
};
