// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeHttpServer = _zls.NodeHttpServer;
const Objects = _zls.Objects;
const ProtoSlackIC = _zls.ProtoSlackIC;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
// @jex-zls:end

pub const CallablePropsMeta = struct {
    const eq = std.mem.eql;
    const getEnvProto = CallableProps.getEnvProto;
    const getProps = CallableProps.getProps;

    const ensurePropsFor = CallableProps.ensurePropsFor;
    const canHaveExpando = CallableProps.canHaveExpando;
    const ensureExpando = CallableProps.ensureExpando;

    const nextProto = CallableProps.nextProto;

    const invokeVal = CallableProps.invokeVal;
    const invokeSlot = CallableProps.invokeSlot;
    const rehydrateOwner = CallableProps.rehydrateOwner;
    const InstIcEntry = struct {
        start_proto_id: u64 = 0,
        target_proto_id: u64 = 0,
        epoch: u32 = 0,
        hit: bool = false,
        valid: bool = false,
    };
    const inst_ic_size: usize = 1024;
    var inst_ic: [inst_ic_size]InstIcEntry = @splat(.{});

    inline fn instIcIdx(start_id: u64, target_id: u64) usize {
        const h = (start_id *% 0x9e3779b97f4a7c15) ^ (target_id *% 0xbf58476d1ce4e5b9);
        return @as(usize, @truncate(h ^ (h >> 32))) & (inst_ic_size - 1);
    }

    fn isInstanceOf(value: V, c: Callable) bool {
        if (comptime feat.obj_extra) {
            if (c.code == Es2025Extra.objCtor) return Es2025Extra.isObjectInstance(value);
        }

        const target_proto = blk: {
            const pv = getEnvProto(c) orelse prop_blk: {
                const p = getProps(c) orelse return false;
                const sl = p.lookup("prototype") orelse return false;
                break :prop_blk sl.*;
            };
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

        const start: ?*Collection = blk: {
            if (value.isCall()) break :blk getProps(value.asCall());
            if (value.isCol()) {
                if (value.asCol().kind == .object) break :blk value.asCol();
                break :blk value.asCol().props;
            }
            return false;
        };
        const fp = (if (start) |st| nextProto(st) else null) orelse return false;
        if (fp.id == target_proto) return true;

        const ep = ProtoSlackIC.epoch();
        const idx = instIcIdx(fp.id, target_proto);
        const ent = inst_ic[idx];
        const ic_hit = ent.valid and ent.epoch == ep and
            ent.start_proto_id == fp.id and ent.target_proto_id == target_proto;
        if (ic_hit) return ent.hit;

        var cur = nextProto(fp);
        var depth: usize = 1;
        var found = false;
        while (cur) |proto| : (depth += 1) {
            if (depth >= 32) break;
            if (proto.id == target_proto) {
                found = true;
                break;
            }
            cur = nextProto(proto);
        }
        inst_ic[idx] = .{
            .start_proto_id = fp.id,
            .target_proto_id = target_proto,
            .epoch = ep,
            .hit = found,
            .valid = true,
        };
        return found;
    }

    const MetaTarget = struct { props: *Collection, owner: ?*Collection };

    fn resolveMetaTarget(obj: V, create_if_missing: bool) ?MetaTarget {
        if (obj.isCall()) {
            const cp = if (create_if_missing)
                ensurePropsFor(obj)
            else
                (getProps(obj.asCall()) orelse return null);
            return .{ .props = cp, .owner = obj.asCall().env };
        }
        if (obj.isCol()) {
            if (obj.asCol().kind == .object) {
                return .{ .props = obj.asCol(), .owner = obj.asCol() };
            }
            if (canHaveExpando(obj.asCol().kind)) {
                const p = if (create_if_missing)
                    ensureExpando(obj.asCol())
                else
                    (obj.asCol().props orelse return null);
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
            if (key.isCol() and key.asCol().kind == .symbol and
                key.asCol().data.symbol.?.id == SymbolRuntime.ITERATOR_ID)
            {
                const is_builtin_iter = base.isStr() or (base.isCol() and switch (base.asCol().kind) {
                    .array,
                    .map,
                    .set,
                    .iterator,
                    .bytes,
                    .typed_array,
                    .search_params,
                    .headers,
                    .form_data,
                    .mime_params,
                    => true,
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
                    const bm = .{ "text", "json", "bytes", "arrayBuffer", "blob", "formData", "clone" };
                    inline for (bm) |m| {
                        if (eq(u8, name, m)) return RequestBuiltin.method(m, base, rest);
                    }
                } else if (base.asCol().kind == .http_response) {
                    defer base.drop();
                    defer Builtins.release(rest);
                    const bm = .{ "text", "json", "bytes", "arrayBuffer", "blob", "formData", "clone" };
                    inline for (bm) |m| {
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
