// Object enumeration and assign helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const ObjectsEnum = _zls.ObjectsEnum;
const Pack = _zls.Pack;
const ProxyHooks = _zls.ProxyHooks;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectsEnumAssign = struct {
    const eq = std.mem.eql;
    const assignTargetProp = ObjectsEnum.assignTargetProp;
    const ownVisibleKeys = ObjectsEnum.ownVisibleKeys;
    const freeKeys = ObjectsEnum.freeKeys;
    const indexKey = ObjectsEnum.indexKey;
    const isPureShapeNoIndex = ObjectsEnum.isPureShapeNoIndex;
    const keyString = ObjectsEnum.keyString;

    const AssignCtx = struct { target: V, dst: *Collection, dst_owner: ?*Collection, expando_kind: u8 };

    fn objectFromEntries(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(src)) {
            if (pending != null) return .undef;
            return Flow.throwError("TypeError", "Object.fromEntries input is not iterable");
        }
        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();
            const is_valid_pair = pair.isCol() and
                (pair.asCol().kind == .array or pair.asCol().kind == .object or
                    ((comptime feat.proxy) and pair.asCol().kind == .proxy));
            if (!is_valid_pair) {
                Builtins.release(pack.values.items);
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }
            const raw_key = Collection.getBorrowed(pair, num(0));
            defer raw_key.drop();
            if (pending != null) {
                Builtins.release(pack.values.items);
                return .undef;
            }
            const val = Collection.getBorrowed(pair, num(1));
            if (pending != null) {
                val.drop();
                Builtins.release(pack.values.items);
                return .undef;
            }
            pack.field(keyString(raw_key), val);
        }
        if (pending != null) {
            Builtins.release(pack.values.items);
            return .undef;
        }
        return Collection.make(false, pack.values.items);
    }

    fn assignFromCallable(ctx: AssignCtx, src: V) bool {
        const sc = CallableProps.getProps(src.asCall()) orelse return true;
        if (sc.id == ctx.dst.id) return true;
        const keys = ownVisibleKeys(sc, false);
        defer freeKeys(keys);
        for (keys) |kv| {
            if (eq(u8, kv.asStr().bytes, "prototype")) continue;
            const val = LangOps.readOwnProp(V.makeCol(sc), kv.asStr().bytes) orelse V.undef;
            if (pending != null) {
                val.drop();
                return false;
            }
            if (!assignTargetProp(
                ctx.target,
                ctx.dst,
                ctx.dst_owner,
                ctx.expando_kind,
                kv.read(),
                val,
            )) return false;
        }

        return true;
    }

    fn assignFromStr(ctx: AssignCtx, src: V) bool {
        const s = Builtins.units(src.asStr().bytes);
        defer allocator.free(s);
        for (0..s.len) |i| {
            if (!assignTargetProp(
                ctx.target,
                ctx.dst,
                ctx.dst_owner,
                ctx.expando_kind,
                indexKey(i),
                Builtins.fromUnits(s[i..][0..1]),
            )) return false;
        }
        return true;
    }

    fn assignFromArray(ctx: AssignCtx, sc: *Collection) bool {
        for (sc.items, 0..) |item, i| {
            if (!assignTargetProp(
                ctx.target,
                ctx.dst,
                ctx.dst_owner,
                ctx.expando_kind,
                indexKey(i),
                item.read(),
            )) return false;
        }
        if (sc.arrayExtras()) |ex| {
            if (ex.match_index) |idx| {
                if (!assignTargetProp(
                    ctx.target,
                    ctx.dst,
                    ctx.dst_owner,
                    ctx.expando_kind,
                    str("index"),
                    num(@floatFromInt(idx)),
                )) return false;
                const inp_v: V = if (ex.match_input) |iv| iv.read() else .undef;
                if (!assignTargetProp(
                    ctx.target,
                    ctx.dst,
                    ctx.dst_owner,
                    ctx.expando_kind,
                    str("input"),
                    inp_v,
                )) return false;
                const grp_v: V = if (ex.match_groups) |gv| gv.read() else .undef;
                if (!assignTargetProp(
                    ctx.target,
                    ctx.dst,
                    ctx.dst_owner,
                    ctx.expando_kind,
                    str("groups"),
                    grp_v,
                )) return false;
            }
        }
        return true;
    }

    fn assignObjectSymbols(ctx: AssignCtx, sc: *Collection) bool {
        if (comptime !feat.symbol) return true;
        const sym_c: ?*Collection = if (sc.isDense() or (sc.items.len == 0 and sc.props != null))
            sc.props
        else
            sc;
        if (sym_c) |smc| {
            var si: usize = 0;
            while (si < smc.items.len) : (si += 2) {
                if (smc.items[si].isCol() and smc.items[si].asCol().kind == .symbol) {
                    if (!assignTargetProp(
                        ctx.target,
                        ctx.dst,
                        ctx.dst_owner,
                        ctx.expando_kind,
                        smc.items[si].read(),
                        smc.items[si + 1].read(),
                    )) return false;
                }
            }
        }
        return true;
    }

    fn assignFromObject(ctx: AssignCtx, src: V, sc: *Collection) bool {
        if (sc.id == ctx.dst.id) return true;
        const pure_dst = ctx.dst.kind == .object and !ctx.dst.has_accessor and !ctx.dst.has_proto;
        const empty_dst = pure_dst and ctx.expando_kind == 0 and ctx.dst.items.len == 0 and
            ctx.dst.shape_id == ShapeTable.empty_obj_shape and ctx.dst.props == null and
            !ctx.dst.is_frozen and ctx.dst.is_extensible;
        const pure_dense_src = sc.isDense() and sc.shape_id != 0 and !sc.is_error and
            !sc.has_accessor and !sc.has_proto and sc.props == null;
        if (empty_dst and pure_dense_src) {
            const n = sc.items.len;
            if (n > 0) {
                ctx.dst.reserveItems(n);
                ctx.dst.items = ctx.dst.items.ptr[0..n];
                for (ctx.dst.items, sc.items) |*d, s| d.* = s.read();
            }
            ctx.dst.shape_id = sc.shape_id;
            ctx.dst.setDense(true);
            return true;
        }
        if (pure_dst and isPureShapeNoIndex(sc)) {
            if (sc.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                _ = ShapeTable.fillKeys(sc.shape_id, kbuf[0..sc.items.len]);
                for (sc.items, 0..) |val, k| {
                    if (!assignTargetProp(
                        ctx.target,
                        ctx.dst,
                        ctx.dst_owner,
                        ctx.expando_kind,
                        kbuf[k].read(),
                        val.read(),
                    )) return false;
                }
            } else {
                var i: usize = 0;
                while (i < sc.items.len) : (i += 2) {
                    if (!assignTargetProp(
                        ctx.target,
                        ctx.dst,
                        ctx.dst_owner,
                        ctx.expando_kind,
                        sc.items[i].read(),
                        sc.items[i + 1].read(),
                    )) return false;
                }
            }
            return true;
        }
        const keys = ownVisibleKeys(sc, sc.is_error);
        defer freeKeys(keys);
        for (keys) |kv| {
            const val = LangOps.readOwnProp(src, kv.asStr().bytes) orelse V.undef;
            if (pending != null) {
                val.drop();
                return false;
            }
            if (!assignTargetProp(
                ctx.target,
                ctx.dst,
                ctx.dst_owner,
                ctx.expando_kind,
                kv.read(),
                val,
            )) return false;
        }

        return assignObjectSymbols(ctx, sc);
    }

    fn assignFromSource(ctx: AssignCtx, src: V) bool {
        if (src.isNil() or src.isUndef()) return true;
        if (src.isCall()) return assignFromCallable(ctx, src);
        if (src.isStr()) return assignFromStr(ctx, src);
        if (!src.isCol()) return true;
        const sc = src.asCol();

        return switch (sc.kind) {
            .array => assignFromArray(ctx, sc),
            .object => assignFromObject(ctx, src, sc),
            .bytes => if (comptime feat.binary) blk: {
                for (sc.data.bytes.?.slice(), 0..) |b, i| {
                    if (!assignTargetProp(
                        ctx.target,
                        ctx.dst,
                        ctx.dst_owner,
                        ctx.expando_kind,
                        indexKey(i),
                        num(@floatFromInt(b)),
                    )) break :blk false;
                }
                break :blk true;
            } else true,
            .typed_array => if (comptime feat.binary) blk: {
                const ta = sc.data.typed_array.?;

                for (0..ta.len) |i| {
                    const elem = if (BigIntTypedArray.isBigIntKind(ta.elem_kind))
                        BigIntTypedArray.readElemV(ta, i)
                    else
                        num(ta.getElem(i));

                    if (!assignTargetProp(
                        ctx.target,
                        ctx.dst,
                        ctx.dst_owner,
                        ctx.expando_kind,
                        indexKey(i),
                        elem,
                    )) break :blk false;
                }
                break :blk true;
            } else true,
            .proxy => blk: {
                if (comptime feat.proxy) break :blk ProxyHooks.assignFromProxy(ctx.dst, src);
                break :blk true;
            },
            else => true,
        };
    }

    fn objectAssign(args: []const V) V {
        defer Builtins.release(args);

        const target = Builtins.arg(args, 0);

        if (target.isNil() or target.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");

        const is_col_expando = target.isCol() and target.asCol().kind != .object and
            (!(comptime feat.proxy) or target.asCol().kind != .proxy);

        const expando_kind: u8 = if (!is_col_expando)
            0
        else if (target.asCol().kind == .array)
            1
        else if ((comptime feat.regex) and target.asCol().kind == .regexp)
            2
        else
            3;

        const dst: *Collection = if (target.isCall())
            CallableProps.ensurePropsFor(target)
        else if (target.isCol())
            if (is_col_expando)
                CallableProps.ensureExpando(target.asCol())
            else
                target.asCol()
        else
            fail("Object.assign target must be a plain object or instance");

        const ctx: AssignCtx = .{
            .target = target,
            .dst = dst,
            .dst_owner = if (target.isCall())
                target.asCall().env
            else
                target.asCol(),
            .expando_kind = expando_kind,
        };

        for (args[1..]) |src| {
            if (!assignFromSource(ctx, src)) return .undef;
        }

        return target.read();
    }
};
