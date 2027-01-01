// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const CycleDiag = _zls.CycleDiag;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const FnOwnerDetach = _zls.FnOwnerDetach;
const FnProtoLookup = _zls.FnProtoLookup;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeTestMock = _zls.NodeTestMock;
const NodeUtilMore = _zls.NodeUtilMore;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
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

    fn cleanup() void {
        var it = named_props.valueIterator();
        while (it.next()) |ptr| ptr.*.drop();
        var pit = env_protos.valueIterator();
        while (pit.next()) |vp| vp.drop();
        named_props.deinit(allocator);
        env_protos.deinit(allocator);
        named_props = .empty;
        env_protos = .empty;
        ClassCache.cleanupParentCalls();
        FnOwnerDetach.cleanupWeakFnProps();
        ShapeTable.cleanup();
    }

    pub fn getEnvProto(c: Callable) ?V {
        return if (c.env) |env| env_protos.get(.{ .code = @intFromPtr(c.code), .env_id = env.id }) else null;
    }

    fn getProps(c: Callable) ?*Collection {
        if (c.env) |env| return env.props;
        return if (c.named != 0) named_props.get(c.named) else null;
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

    fn canHaveExpando(k: Collection.Kind) bool {
        return k == .http_incoming or k == .http_server_res or k == .http_server or k == .event_emitter or k == .regexp;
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
        if (c.env) |env| {
            const k = ProtoKey{ .code = @intFromPtr(c.code), .env_id = env.id };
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
        const tag: []const u8 = if (base.isCol()) @tagName(base.asCol().kind) else @tagName(base.view());
        var buf: [192]u8 = undefined;
        const prefix = "method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance";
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
        return if (gf.isCall()) gf.asCall().callWithReceiver(base, &.{}) else .undef;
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
        if (eq(u8, name, "prototype")) return ensurePrototype(c);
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
                    if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) if (val.storage()) |node| {
                        Collection.epoch += 1;
                        if (node.reaches(o)) @call(.never_inline, CycleDiag.failCycleFrom, .{ if (receiver.isCall()) "Function" else CycleDiag.kindLabel(o), "[symbol]", o, node });
                    };
                }
                CollectionOps.define(V.makeCol(p), key.read(), val);
                return;
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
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
            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) if (val.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(o)) @call(.never_inline, CycleDiag.failCycleFrom, .{ if (receiver.isCall()) "Function" else CycleDiag.kindLabel(o), name, o, node });
            };
        }
        CollectionOps.define(V.makeCol(p), key.read(), val);
    }

    fn setProp(base: V, key: V, value: V) void {
        const c = base.asCall();
        var buf: [64]u8 = undefined;
        if (c.env) |env| {
            if (eq(u8, Collection.property(key, &buf), "prototype")) {
                if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) if (value.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(env)) @call(.never_inline, CycleDiag.failCycleFrom, .{ "Function", "prototype", env, node });
                };
                const k = ProtoKey{ .code = @intFromPtr(c.code), .env_id = env.id };
                if (env_protos.getPtr(k)) |sl| {
                    sl.replace(value);
                } else {
                    env_protos.put(allocator, k, value) catch @panic("out of memory");
                }
                return key.drop();
            }
        }
        defineOnProps(base, ensureProps(c), c.env, key, value);
    }

    fn defineExpando(self: *Collection, key: V, value: V) void {
        const p = ensureExpando(self);
        defineOnProps(V.makeCol(self), p, self, key, value);
    }

    fn construct(c: Callable, args: []const V) V {
        const receiver = Collection.make(false, &.{});
        const proto = ensurePrototype(c);
        defer proto.drop();
        if ((proto.isCol() and proto.asCol().kind == .object) or proto.isCall()) {
            appendRaw(receiver.asCol(), str("\x00proto"), proto.read());
        }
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
        return receiver;
    }

    fn isInstanceOf(value: V, c: Callable) bool {
        if (comptime feat.obj_extra) {
            if (c.code == Es2025Extra.objCtor) return Es2025Extra.isObjectInstance(value);
        }
        const target_proto = blk: {
            const pv = getEnvProto(c) orelse (if (getProps(c)) |p| (if (p.lookup("prototype")) |sl| sl.* else null) else null) orelse return false;
            const sl = &pv;
            if (sl.*.isCol() and sl.asCol().kind == .object) break :blk sl.asCol().id;
            if (sl.*.isCall()) {
                const cp = getProps(sl.asCall()) orelse return false;
                break :blk cp.id;
            }
            return false;
        };
        if (comptime feat.obj_extra) {
            if (Objects.proto_sentinels[0]) |op| {
                if (target_proto == op.id) return Es2025Extra.isObjectInstance(value);
            }
        }
        if (value.isCol() and value.asCol().kind == .object) {
            var cc = value.asCol().class_id;
            while (cc) |cid| : (cc = Class.table[cid].parent) {
                if (Class.table[cid].parent_proto_id == target_proto) return true;
            }
        }

        const start: ?*Collection = if (value.isCall()) getProps(value.asCall()) else if (value.isCol()) (if (value.asCol().kind == .object) value.asCol() else value.asCol().props) else return false;
        var cur = if (start) |s| nextProto(s) else null;
        var depth: usize = 0;
        while (cur) |proto| : (depth += 1) {
            if (depth >= 32) return false;
            if (proto.id == target_proto) return true;
            cur = nextProto(proto);
        }
        return false;
    }

    fn resolveMetaTarget(obj: V, create_if_missing: bool) ?struct { props: *Collection, owner: ?*Collection } {
        if (obj.isCall()) {
            return .{ .props = (if (create_if_missing) ensureProps(obj.asCall()) else (getProps(obj.asCall()) orelse return null)), .owner = obj.asCall().env };
        }
        if (obj.isCol()) {
            if (obj.asCol().kind == .object) {
                return .{ .props = obj.asCol(), .owner = obj.asCol() };
            }
            if (canHaveExpando(obj.asCol().kind)) {
                const p = if (create_if_missing) ensureExpando(obj.asCol()) else (obj.asCol().props orelse return null);
                return .{ .props = p, .owner = obj.asCol() };
            }
        }
        return null;
    }

    fn httpListenThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.http_node) unreachable;
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .http_server) {
            return Flow.throwError("TypeError", "Server.listen called on incompatible receiver");
        }
        return NodeHttpServer.serverListen(frame.receiver, frame.args);
    }

    fn arraySliceThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver.isCol()) {
            const k = frame.receiver.asCol().kind;
            if (k == .array) {
                return Builtins.array("slice", frame.receiver, frame.receiver.asCol(), frame.args);
            }
            if (comptime feat.binary) {
                if (k == .typed_array or k == .bytes) {
                    const arr = Objects.arrayFrom(&.{frame.receiver.read()});
                    defer arr.drop();
                    return Builtins.array("slice", arr, arr.asCol(), frame.args);
                }
            }
        }
        return Flow.throwError("TypeError", "Array.prototype.slice called on non-array");
    }

    fn callComputed(args: []const V) V {
        if (args.len < 2) {
            Builtins.release(args);
            return Flow.throwError("TypeError", "Computed call requires target and key");
        }
        const base = args[0];
        const key = args[1];
        const rest = args[2..];
        defer key.drop();
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol and key.asCol().data.symbol.?.id == SymbolRuntime.ITERATOR_ID) {
                const is_builtin_iter = base.isStr() or (base.isCol() and switch (base.asCol().kind) {
                    .array, .map, .set, .iterator, .bytes, .typed_array, .search_params, .headers, .form_data, .mime_params => true,
                    else => false,
                });
                if (is_builtin_iter) {
                    Builtins.release(rest);
                    return CollectionOps.makeForOf(base);
                }
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (comptime feat.http_web) {
            if (base.isCol()) {
                if (base.asCol().kind == .http_request) {
                    defer base.drop();
                    defer Builtins.release(rest);
                    inline for (.{ "text", "json", "bytes", "arrayBuffer", "blob", "formData", "clone" }) |m| {
                        if (eq(u8, name, m)) return RequestBuiltin.method(m, base, rest);
                    }
                } else if (base.asCol().kind == .http_response) {
                    defer base.drop();
                    defer Builtins.release(rest);
                    inline for (.{ "text", "json", "bytes", "arrayBuffer", "blob", "formData", "clone" }) |m| {
                        if (eq(u8, name, m)) return ResponseBuiltin.method(m, base, rest);
                    }
                }
            }
        }
        if (base.isCol() and base.asCol().kind == .object and base.asCol().class_id != null) {
            const c = base.asCol();
            if (c.lookup(name)) |sl| return invokeSlot(sl, base, rest);
            const kind: Class.Kind = if (c.is_class) .static_method else .method;
            var cur = c.class_id;
            while (cur) |id| : (cur = Class.table[id].parent) {
                if (Class.find(id, kind, name)) |m| {
                    defer base.drop();
                    return m.code(.{ .receiver = base, .args = rest });
                }
            }
        }
        const fv = CollectionOps.getBorrowed(base, key.read());
        return invokeVal(fv, base, rest);
    }

    fn getCallableMember(args: []const V) V {
        defer Builtins.release(args);
        const base = Builtins.arg(args, 0);
        const key = Builtins.arg(args, 1);
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .object and c.class_id != null) {
                if (c.lookup(name)) |sl| return rehydrateOwner(sl.*, base);
                const kind: Class.Kind = if (c.is_class) .static_method else .method;
                var cur = c.class_id;
                while (cur) |id| : (cur = Class.table[id].parent) {
                    if (Class.find(id, kind, name)) |m| {
                        return Callable.make(m.code, 64, 0, &.{});
                    }
                }
            }
            if (comptime feat.http_node) {
                if (c.kind == .http_server and eq(u8, name, "listen")) {
                    return Callable.make(httpListenThunk, 64, 0, &.{});
                }
            }

            if (c.kind == .object and eq(u8, name, "slice")) {
                if (Objects.proto_sentinels[1]) |ap| {
                    if (c.id == ap.id) {
                        return Callable.make(arraySliceThunk, 2, 0, &.{});
                    }
                }
            }
        }

        return CollectionOps.getBorrowed(base, key.read());
    }
};
