// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const MapTable = _zls.MapTable;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const SetExtra = _zls.SetExtra;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectExtraMeta = struct {
    const eq = std.mem.eql;
    const isCyclic = ObjectExtra.isCyclic;

    fn setIntegrity(args: []const V, comptime frz: bool, comptime sl: bool) V {
        defer Builtins.release(args);
        const out = Builtins.arg(args, 0).read();
        const target_c: ?*Collection = tc_blk: {
            if (out.isCol()) break :tc_blk out.asCol();
            if (out.isCall()) break :tc_blk CallableProps.ensurePropsFor(out);
            break :tc_blk null;
        };
        if (target_c) |c| {
            if (frz) {
                c.is_frozen = true;
                c.ensurePairs();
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
        const p: ?*Collection = p_blk: {
            if (v.isCol()) break :p_blk v.asCol();
            if (v.isCall()) break :p_blk CallableProps.getProps(v.asCall());
            break :p_blk null;
        };
        if (p) |c| {
            if (kind == .frozen) return boolean(c.is_frozen);
            if (kind == .sealed) return boolean(c.is_sealed);
            return boolean(c.is_extensible);
        }
        return boolean(if (v.isCall()) kind == .extensible else kind != .extensible);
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
        if (!Iterator.canIterate(src)) {
            const msg = if (as_map)
                "Map.groupBy items is not iterable"
            else
                "Object.groupBy items is not iterable";
            return Flow.throwError("TypeError", msg);
        }
        const cb = Builtins.arg(args, 1);
        if (!cb.isCall()) {
            const msg = if (as_map)
                "Map.groupBy callback must be a function"
            else
                "Object.groupBy callback must be a function";
            return Flow.throwError("TypeError", msg);
        }
        const res = if (as_map)
            Collection.makeTable(.map)
        else
            Collection.make(false, &.{});
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        var idx: usize = 0;
        while (iter.next()) |item| : (idx += 1) {
            defer item.drop();
            const raw_key = cb.asCall().callback(&.{ item, Builtins.size(idx) });
            defer raw_key.drop();
            if (pending != null) return SetExtra.abortSet(res);
            if (as_map) {
                const table = res.asCol().data.table.?;
                const nk = MapTable.normalizeKey(raw_key);
                if (table.index.get(nk)) |pos| {
                    table.entries.items[pos].value.asCol().pushItem(item.read());
                } else {
                    const arr = Collection.make(true, &.{item.read()});
                    defer arr.drop();
                    table.set(res.asCol(), nk, arr, false);
                }
            } else {
                const key = Objects.keyString(raw_key);
                defer key.drop();
                if (res.asCol().lookup(key.asStr().bytes)) |slot| {
                    slot.asCol().pushItem(item.read());
                } else {
                    res.asCol().appendPair(key.read(), Collection.make(true, &.{item.read()}));
                }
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
        if (v.isNil() or v.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(v)) return ProxyOps.trapGetPrototypeOf(v);
        }
        if (CallableProps.resolveMetaTarget(v, false)) |t| {
            if (t.props.lookup("\x00proto")) |sl| return sl.read();
            if (t.props.has_proto) {
                if (ProtoSlackIC.getProto(t.props)) |pr| return V.makeCol(pr).read();
            }
        }
        if (v.isCol() and v.asCol().kind == .object) {
            if (Objects.proto_sentinels[0]) |op| {
                if (v.asCol().id == op.id) return .nil;
            }
            if (comptime @hasDecl(Class, "protoOf")) {
                if (Class.protoOf(v.asCol())) |pv| return pv;
            }
        }
        if (comptime feat.obj_extra) {
            if (v.isCall()) return Objects.protoSentinel(4, &.{});
            if (v.isStr()) return Objects.protoSentinel(2, &.{});
            if (v.isNum()) return Objects.protoSentinel(3, &.{});
            if (v.isCol()) {
                inline for (.{
                    .{ .array, 1 },
                    .{ .regexp, 6 },
                    .{ .date, 7 },
                    .{ .map, 8 },
                    .{ .set, 9 },
                    .{ .weak_map, 10 },
                    .{ .weak_set, 11 },
                }) |m| {
                    if (v.asCol().kind == m[0]) return Objects.protoSentinel(m[1], &.{});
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
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Object.setPrototypeOf called on null or undefined");
        }

        if (!proto.isNil() and !ReflectOps.isObjectOrFn(proto)) {
            return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        }

        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                if (ProxyOps.trapSetPrototypeOf(obj, proto)) return obj.read();
                if (pending != null) return .undef;
                return Flow.throwError("TypeError", "'setPrototypeOf' on proxy: trap returned falsish");
            }
        }

        const t = CallableProps.resolveMetaTarget(obj, true) orelse return obj.read();
        if (!t.props.is_extensible) {
            if (t.props.lookup("\x00proto")) |sl| {
                if (sl.same(proto)) return obj.read();
            }

            return Flow.throwError("TypeError", "Object is not extensible");
        }

        if (isCyclic(proto, t.props) or (t.owner != null and isCyclic(proto, t.owner.?))) {
            return Flow.throwError("TypeError", "Cyclic __proto__ value");
        }

        if (t.props.lookup("\x00proto")) |sl| {
            sl.replace(proto.read());
        } else {
            t.props.appendPair(str("\x00proto"), proto.read());
        }
        t.props.ensurePairs();
        t.props.shape_id = 0;
        ProtoSlackIC.bumpProtoEpoch();
        return obj.read();
    }
};
