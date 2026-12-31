// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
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
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeTestMock = _zls.NodeTestMock;
const NodeUtilMore = _zls.NodeUtilMore;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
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
        ShapeTable.cleanup();
    }
    fn getEnvProto(c: Callable) ?V {
        return if (c.env) |env| env_protos.get(.{ .code = @intFromPtr(c.code), .env_id = env.id }) else null;
    }
    fn getProps(c: Callable) ?*Collection {
        if (c.env) |env| return env.props;
        return if (c.named != 0) named_props.get(c.named) else null;
    }
    fn ensureProps(c: Callable) *Collection {
        if (getProps(c)) |p| return p;
        const p = Collection.make(false, &.{}).asCol();
        if (c.env) |env| env.props = p else named_props.put(allocator, c.named, p) catch @panic("out of memory");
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
        const tag: []const u8 = if (base.isCol()) @tagName(base.asCol().kind) else @tagName(base);
        var buf: [192]u8 = undefined;
        const prefix = "method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance";
        fail(std.fmt.bufPrint(&buf, "{s} (.{s} on {s})", .{ prefix, name, tag }) catch prefix);
    }
    fn nextProto(cur: *Collection) ?*Collection {
        if (!cur.has_proto) return null;
        const pslot = cur.lookup("\x00proto") orelse return null;
        if (pslot.*.isCol() and pslot.asCol().kind == .object) return pslot.asCol();
        if (pslot.*.isCall()) return getProps(pslot.asCall());
        return null;
    }
    fn lookupProtoSlot(obj: *Collection, key: []const u8) ?*V {
        if (key.len > 0 and key[0] == 0) return null;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if (p.lookup(key)) |sl| return sl;
            cur = nextProto(p);
        }
        return null;
    }
    fn lookupProtoSymbol(obj: *Collection, sym_id: u64) ?*V {
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if (p.lookupSymbol(sym_id)) |sl| return sl;
            cur = nextProto(p);
        }
        return null;
    }
    fn lookupProtoProp(receiver: V, obj: *Collection, key: []const u8) ?V {
        if (key.len > 0 and key[0] == 0) return null;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if (p.lookup(key)) |sl| return sl.read();
            if (comptime feat.obj_extra) if (p.has_weak and eq(u8, key, "constructor")) {
                if (Es2025Extra.lookupWeakCtor(p.id)) |wc| return wc;
            };
            if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| return CollectionOps.callGetter(receiver, g);
            if (LangOps.lookupAccessor(p, "\x00s:", key) != null) return .undef;
            cur = nextProto(p);
        }
        return null;
    }
    fn trySetProtoAccessor(receiver: V, obj: *Collection, key: []const u8, value: V) bool {
        if (key.len > 0 and key[0] == 0) return false;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return false;
            if (p.lookup(key) != null) return false;
            if (LangOps.lookupAccessor(p, "\x00s:", key)) |s| {
                CollectionOps.callSetter(receiver, s, value);
                return true;
            }
            if (LangOps.lookupAccessor(p, "\x00g:", key) != null) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
                return true;
            }
            cur = nextProto(p);
        }
        return false;
    }
    fn hasProtoProp(obj: *Collection, prop: []const u8) bool {
        if (prop.len > 0 and prop[0] == 0) return false;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return false;
            if (LangOps.hasOwnPublic(p, prop)) return true;
            cur = nextProto(p);
        }
        return false;
    }
    fn lookupCallableSlot(c: Callable, name: []const u8) ?*V {
        const p = getProps(c) orelse return null;
        if (p.lookup(name)) |sl| return sl;
        return lookupProtoSlot(p, name);
    }
    fn lookupExpandoProp(self: *Collection, key: []const u8) ?V {
        const p = self.props orelse return null;
        if (key.len > 0 and key[0] == 0) return null;
        const base = V.makeCol(self);
        if (p.lookup(key)) |sl| return rehydrateOwner(sl.*, base);
        if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| return callGetterVal(base, g);
        if (LangOps.lookupAccessor(p, "\x00s:", key) != null) return .undef;
        return lookupProtoProp(base, p, key);
    }
    fn lookupExpandoMethod(self: *Collection, name: []const u8) ?*V {
        const p = self.props orelse return null;
        if (p.lookup(name)) |sl| return sl;
        return lookupProtoSlot(p, name);
    }
    fn detachBoxedOwner(cell: *Collection, obj: *Collection) bool {
        if (cell.kind != .array or cell.items.len != 1 or !cell.items[0].isUndef() or obj.kind != .object) return false;
        var changed = false;
        const step: usize = if (obj.isDense()) 1 else 2;
        var i: usize = if (obj.isDense()) 0 else 1;
        while (i < obj.items.len) : (i += step) {
            const prop = obj.items[i];
            if (!prop.isCall()) continue;
            const env = prop.asCall().env orelse continue;
            if (env.refs != 1 or env.items.len == 0) continue;
            const lim = @min(env.items.len, 32);
            var mask: u64 = 0;
            for (env.items[0..lim], 0..) |it, j| {
                if (it.isCol() and it.asCol().id == cell.id) mask |= (@as(u64, 1) << @as(u6, @intCast(j + 32)));
            }
            if (mask == 0) continue;
            for (env.items[0..lim], 0..) |*slot, j| {
                if ((mask & (@as(u64, 1) << @as(u6, @intCast(j + 32)))) != 0) slot.replace(.undef);
            }
            env.owner_slots |= mask;
            changed = true;
        }
        if (!changed) return false;
        Collection.epoch += 1;
        return !obj.reaches(cell);
    }
    inline fn ownerMaskBit(i: usize) u64 {
        return if (i < 32) ((@as(u64, 1) << @as(u6, @intCast(i))) | (@as(u64, 1) << @as(u6, @intCast(i + 32)))) else 0;
    }
    fn detachClosureFor(owner: *Collection, value: V) ?V {
        if (!use_arc or !value.isCall()) return null;
        const env = value.asCall().env orelse return null;
        if (env.id == owner.id or env.items.len == 0 or (env.refs != 1 and owner.kind != .array)) return null;
        const lim = @min(env.items.len, 32);
        var mask: u64 = 0;
        for (env.items[0..lim], 0..) |it, i| if (it.storage()) |s| {
            if (s.id == owner.id) {
                mask |= (@as(u64, 1) << @as(u6, @intCast(i)));
            } else if (s.kind == .array and s.items.len == 1) if (s.items[0].storage()) |in| if (in.id == owner.id) {
                mask |= (@as(u64, 1) << @as(u6, @intCast(i + 32)));
            };
        };
        if (mask == 0) return null;
        for (env.items, 0..) |it, i| {
            if ((mask & ownerMaskBit(i)) != 0) continue;
            if (it.storage()) |n| {
                Collection.epoch += 1;
                if (n.reaches(owner)) return null;
            }
        }
        if (env.props) |p| {
            Collection.epoch += 1;
            if (p.reaches(owner)) return null;
        }
        if (env.refs == 1) {
            for (env.items[0..lim], 0..) |*slot, i| if ((mask & ownerMaskBit(i)) != 0) slot.replace(.undef);
            env.owner_slots |= mask;
            return value;
        }
        const copy = Collection.make(true, &.{});
        copy.asCol().allocItems(env.items.len);
        for (env.items, 0..) |it, i| copy.asCol().items[i] = if ((mask & ownerMaskBit(i)) != 0) .undef else it.read();
        if (env.props) |p| copy.asCol().props = p.read().asCol();
        copy.asCol().owner_slots = env.owner_slots | mask;
        const old = value.asCall();
        value.drop();
        return V.makeCall(.{ .code = old.code, .arity = old.arity, .named = 0, .env = copy.asCol(), .fn_kind = old.fn_kind });
    }
    fn detachOwnerClosure(self: *Collection, value: V) ?V {
        if (!use_arc) return null;
        if (self.kind == .array and self.items.len == 1 and value.isCol() and value.asCol().kind == .object)
            return if (detachBoxedOwner(self, value.asCol())) value else null;
        return if (self.kind == .object) detachClosureFor(self, value) else null;
    }
    fn rehydrateOwner(val: V, owner: V) V {
        if (val.isCall()) if (val.asCall().env) |env| if (env.owner_slots != 0) {
            const copy = Collection.make(true, &.{});
            copy.asCol().allocItems(env.items.len);
            for (env.items, 0..) |it, i| {
                const d_bit: u64 = if (i < 32) (@as(u64, 1) << @as(u6, @intCast(i))) else 0;
                const b_bit: u64 = if (i < 32) (@as(u64, 1) << @as(u6, @intCast(i + 32))) else 0;
                copy.asCol().items[i] = if ((env.owner_slots & d_bit) != 0) owner.read() else if ((env.owner_slots & b_bit) != 0) Collection.make(true, &.{owner.read()}) else it.read();
            }
            if (env.props) |p| copy.asCol().props = p.read().asCol();
            return V.makeCall(.{ .code = val.asCall().code, .arity = val.asCall().arity, .named = 0, .env = copy.asCol(), .fn_kind = val.asCall().fn_kind });
        };
        return val.read();
    }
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
        if (comptime feat.proxy) if (ProxyOps.isProxy(fn_val)) {
            defer base.drop();
            return ProxyOps.trapApply(fn_val, base, args);
        };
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
        if (obj.lookup(name)) |sl| return rehydrateOwner(sl.*, receiver);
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
        if (comptime feat.symbol) if (key.isCol() and key.asCol().kind == .symbol) {
            const p = getProps(c) orelse return .undef;
            const sid = key.asCol().data.symbol.?.id;
            if (p.lookupSymbol(sid)) |sl| return rehydrateOwner(sl.*, base);
            if (lookupProtoSymbol(p, sid)) |sl| return sl.read();
            return .undef;
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (comptime feat.test_rt) if (eq(u8, name, "mock")) {
            if (NodeTestMock.getMockProp(c)) |mv| return mv;
        };
        if (comptime feat.util_web) if (NodeUtilMore.getDebuglogProp(c, name)) |dv| return dv;
        if (name.len > 0 and name[0] == 0) return .undef;
        if (eq(u8, name, "prototype")) if (getEnvProto(c)) |pv| return pv.read();
        if (getProps(c)) |p| {
            if (p.lookup(name)) |sl| return rehydrateOwner(sl.*, base);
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
        if (comptime feat.symbol) if (key.isCol() and key.asCol().kind == .symbol) {
            if (owner) |o| {
                if (detachClosureFor(o, val)) |d| val = d;
                if (val.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(o)) @call(.never_inline, CollectionOps.failCycleFrom, .{ if (receiver.isCall()) "Function" else CollectionOps.kindLabel(o), "[symbol]", o, node });
                }
            }
            CollectionOps.define(V.makeCol(p), key.read(), val);
            return;
        };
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
            if (comptime feat.obj_extra) if (eq(u8, name, "prototype")) {
                _ = Es2025Extra.detachProtoCtor(o, val);
            };
            if (detachClosureFor(o, val)) |d| val = d;
            if (val.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(o)) @call(.never_inline, CollectionOps.failCycleFrom, .{ if (receiver.isCall()) "Function" else CollectionOps.kindLabel(o), name, o, node });
            }
        }
        CollectionOps.define(V.makeCol(p), key.read(), val);
    }
    fn setProp(base: V, key: V, value: V) void {
        const c = base.asCall();
        var buf: [64]u8 = undefined;
        if (c.env) |env| if (eq(u8, Collection.property(key, &buf), "prototype")) {
            if (value.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(env)) @call(.never_inline, CollectionOps.failCycleFrom, .{ "Function", "prototype", env, node });
            }
            const k = ProtoKey{ .code = @intFromPtr(c.code), .env_id = env.id };
            if (env_protos.getPtr(k)) |sl| sl.replace(value) else env_protos.put(allocator, k, value) catch @panic("out of memory");
            return key.drop();
        };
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
        if ((proto.isCol() and proto.asCol().kind == .object) or proto.isCall()) appendRaw(receiver.asCol(), str("\x00proto"), proto.read());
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
        if (comptime feat.obj_extra) if (c.code == Es2025Extra.objCtor) return Es2025Extra.isObjectInstance(value);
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
        if (comptime feat.obj_extra) if (Objects.proto_sentinels[0]) |op| if (target_proto == op.id) return Es2025Extra.isObjectInstance(value);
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
    fn hasCallableProp(c: Callable, prop: []const u8) bool {
        if (getProps(c)) |p| {
            if (LangOps.hasOwnPublic(p, prop) or hasProtoProp(p, prop)) return true;
        }
        return eq(u8, prop, "prototype") or eq(u8, prop, "length") or eq(u8, prop, "name") or
            eq(u8, prop, "call") or eq(u8, prop, "apply") or eq(u8, prop, "bind") or eq(u8, prop, "toString");
    }
    fn appendProtoKeys(obj: *Collection, out: *std.ArrayList(V)) void {
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return;
            const keys = Objects.ownVisibleKeys(p, p.is_error);
            defer allocator.free(keys);
            for (keys) |kv| {
                var dup = false;
                for (out.items) |ex| if (ex.isStr() and eq(u8, ex.asStr().bytes, kv.asStr().bytes)) {
                    dup = true;
                    break;
                };
                if (dup) kv.drop() else out.append(allocator, kv) catch @panic("out of memory");
            }
            cur = nextProto(p);
        }
    }
    fn resolveMetaTarget(obj: V, create_if_missing: bool) ?struct { props: *Collection, owner: ?*Collection } {
        if (obj.isCall()) return .{ .props = (if (create_if_missing) ensureProps(obj.asCall()) else (getProps(obj.asCall()) orelse return null)), .owner = obj.asCall().env };
        if (obj.isCol()) {
            if (obj.asCol().kind == .object) return .{ .props = obj.asCol(), .owner = obj.asCol() };
            if (canHaveExpando(obj.asCol().kind)) {
                const p = if (create_if_missing) ensureExpando(obj.asCol()) else (obj.asCol().props orelse return null);
                return .{ .props = p, .owner = obj.asCol() };
            }
        }
        return null;
    }
    fn getCallableOwnNames(c: Callable, include_symbols: bool, pack: *Pack) void {
        var has_len = false;
        var has_name = false;
        if (getProps(c)) |p| {
            const keys = Objects.ownVisibleKeys(p, false);
            defer allocator.free(keys);
            for (keys) |kv| {
                if (eq(u8, kv.asStr().bytes, "length")) has_len = true;
                if (eq(u8, kv.asStr().bytes, "name")) has_name = true;
                pack.add(kv);
            }
            if (include_symbols and !p.isDense() and (comptime feat.symbol)) {
                var si: usize = 0;
                while (si < p.items.len) : (si += 2) {
                    if (p.items[si].isCol() and p.items[si].asCol().kind == .symbol) pack.add(p.items[si].read());
                }
            }
        }
        if (!has_len) pack.add(str("length"));
        if (!has_name) pack.add(str("name"));
    }
    fn httpListenThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.http_node) unreachable;
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .http_server) return Flow.throwError("TypeError", "Server.listen called on incompatible receiver");
        return NodeHttpServer.serverListen(frame.receiver, frame.args);
    }
    fn arraySliceThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver.isCol()) {
            const k = frame.receiver.asCol().kind;
            if (k == .array) return Builtins.array("slice", frame.receiver, frame.receiver.asCol(), frame.args);
            if (comptime feat.binary) if (k == .typed_array or k == .bytes) {
                const arr = Objects.arrayFrom(&.{frame.receiver.read()});
                defer arr.drop();
                return Builtins.array("slice", arr, arr.asCol(), frame.args);
            };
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
        if (comptime feat.symbol) if (key.isCol() and key.asCol().kind == .symbol and key.asCol().data.symbol.?.id == SymbolRuntime.ITERATOR_ID) {
            const is_builtin_iter = base.isStr() or (base.isCol() and switch (base.asCol().kind) {
                .array, .map, .set, .iterator, .bytes, .typed_array, .search_params, .headers, .form_data, .mime_params => true,
                else => false,
            });
            if (is_builtin_iter) {
                Builtins.release(rest);
                return CollectionOps.makeForOf(base);
            }
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (comptime feat.http_web) if (base.isCol()) {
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
        };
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
                    if (Class.find(id, kind, name)) |m| return Callable.make(m.code, 64, 0, &.{});
                }
            }
            if (comptime feat.http_node) if (c.kind == .http_server and eq(u8, name, "listen")) {
                return Callable.make(httpListenThunk, 64, 0, &.{});
            };
            if (c.kind == .object and eq(u8, name, "slice")) {
                if (Objects.proto_sentinels[1]) |ap| if (c.id == ap.id) {
                    return Callable.make(arraySliceThunk, 2, 0, &.{});
                };
            }
        }
        return CollectionOps.getBorrowed(base, key.read());
    }
    fn getCallableDesc(c: Callable, key: []const u8) V {
        if (getProps(c)) |p| {
            if (key.len > 0 and key[0] == 0) return .undef;
            const wr = !p.is_frozen;
            const cfg = !p.is_sealed and !p.is_frozen;
            if (p.lookup(key)) |sl| {
                const is_enum = !eq(u8, key, "prototype");
                return Collection.make(false, &.{ str("value"), rehydrateOwner(sl.*, V.makeCall(c)), str("writable"), boolean(wr), str("enumerable"), boolean(is_enum), str("configurable"), boolean(cfg) });
            }
            const g = LangOps.lookupAccessor(p, "\x00g:", key);
            const s = LangOps.lookupAccessor(p, "\x00s:", key);
            if (g != null or s != null) {
                return Collection.make(false, &.{
                    str("get"),          if (g) |gv| rehydrateOwner(gv.*, V.makeCall(c)) else .undef,
                    str("set"),          if (s) |sv| rehydrateOwner(sv.*, V.makeCall(c)) else .undef,
                    str("enumerable"),   boolean(true),
                    str("configurable"), boolean(cfg),
                });
            }
        }
        if (eq(u8, key, "length")) return Collection.make(false, &.{ str("value"), Builtins.size(c.arity), str("writable"), boolean(false), str("enumerable"), boolean(false), str("configurable"), boolean(true) });
        if (eq(u8, key, "name")) return Collection.make(false, &.{ str("value"), str(""), str("writable"), boolean(false), str("enumerable"), boolean(false), str("configurable"), boolean(true) });
        if (eq(u8, key, "prototype")) return Collection.make(false, &.{ str("value"), ensurePrototype(c), str("writable"), boolean(true), str("enumerable"), boolean(false), str("configurable"), boolean(false) });
        return .undef;
    }
};
