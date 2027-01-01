// Extended Buffer/DataView numeric & BigInt operations and BigInt64Array/BigUint64Array runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntTypedArrayOps = _zls.BigIntTypedArrayOps;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BigIntTypedArray = struct {
    const eq = std.mem.eql;

    fn isBigIntKind(k: TypedArrayObj.ElemKind) bool {
        return k == .bigint64 or k == .biguint64;
    }

    fn readRaw(ta: *const TypedArrayObj, idx: usize) u64 {
        return std.mem.readInt(u64, ta.byteSlice()[idx * 8 ..][0..8], .little);
    }

    fn writeRaw(ta: *TypedArrayObj, idx: usize, raw: u64) void {
        std.mem.writeInt(u64, ta.byteSlice()[idx * 8 ..][0..8], raw, .little);
    }

    fn rawToV(kind: TypedArrayObj.ElemKind, raw: u64) V {
        if (comptime !feat.bigint) unreachable;
        return if (kind == .bigint64)
            BigIntBuiltin.fromI64V(@bitCast(raw))
        else
            BigIntBuiltin.fromU64V(raw);
    }

    fn vToRaw(kind: TypedArrayObj.ElemKind, v: V) ?u64 {
        if (comptime !feat.bigint) unreachable;
        if (!v.isCol() or v.asCol().kind != .bigint) {
            _ = Flow.throwError("TypeError", "Cannot convert value to a BigInt");
            return null;
        }

        const obj = v.asCol().data.bigint.?;
        return if (kind == .bigint64)
            @as(u64, @bitCast(obj.toI64Wrap()))
        else
            obj.toU64Wrap();
    }

    fn readElemV(ta: *const TypedArrayObj, idx: usize) V {
        return rawToV(ta.elem_kind, readRaw(ta, idx));
    }

    fn writeElemV(ta: *TypedArrayObj, idx: usize, v: V) bool {
        const raw = vToRaw(ta.elem_kind, v) orelse return false;
        writeRaw(ta, idx, raw);
        return true;
    }

    fn pushMapped(
        vals: *std.ArrayList(u64),
        kind: TypedArrayObj.ElemKind,
        item: V,
        idx: usize,
        map_fn: ?Callable,
    ) bool {
        if (map_fn) |cb| {
            const mapped = cb.callback(&.{ item, Builtins.size(idx) });
            defer mapped.drop();

            if (pending != null) return false;
            vals.append(allocator, vToRaw(kind, mapped) orelse return false) catch @panic("out of memory");
        } else vals.append(allocator, vToRaw(kind, item) orelse return false) catch @panic("out of memory");
        return true;
    }

    fn collectFromSource(kind: TypedArrayObj.ElemKind, src: V, map_fn: ?Callable) V {
        if (comptime !feat.bigint) unreachable;
        var vals: std.ArrayList(u64) = .empty;
        defer vals.deinit(allocator);

        if (src.isCol() and src.asCol().kind == .typed_array) {
            const sta = src.asCol().data.typed_array.?;
            if (isBigIntKind(sta.elem_kind)) {
                for (0..sta.len) |i| {
                    if (map_fn == null) {
                        vals.append(allocator, readRaw(sta, i)) catch @panic("out of memory");
                    } else {
                        const elem = readElemV(sta, i);
                        defer elem.drop();

                        if (!pushMapped(&vals, kind, elem, i, map_fn)) return .undef;
                    }
                }
            } else for (0..sta.len) |i| if (!pushMapped(
                &vals,
                kind,
                num(sta.getElem(i)),
                i,
                map_fn,
            )) return .undef;
        } else if (src.isCol() and src.asCol().kind == .bytes) {
            for (src.asCol().data.bytes.?.slice(), 0..) |b, i| if (!pushMapped(
                &vals,
                kind,
                num(@floatFromInt(b)),
                i,
                map_fn,
            )) return .undef;
        } else if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();

            var idx: usize = 0;
            while (iter.next()) |item| : (idx += 1) {
                defer item.drop();

                if (!pushMapped(&vals, kind, item, idx, map_fn)) return .undef;
            }
        } else if (src.isCol() and src.asCol().kind == .object) {
            const len_v = Collection.getBorrowed(src, str("length"));
            defer len_v.drop();

            const raw_len = if (len_v.isUndef())
                0.0
            else
                NumberBuiltin.toNumber(len_v);
            const len: usize = if (raw_len <= 0 or !std.math.isFinite(raw_len))
                0
            else
                @intFromFloat(@min(@trunc(raw_len), 4294967295.0));
            for (0..len) |i| {
                const item = Collection.getBorrowed(src, Builtins.size(i));
                defer item.drop();

                if (!pushMapped(&vals, kind, item, i, map_fn)) return .undef;
            }
        }

        const ta = TypedArrayObj.createZero(kind, vals.items.len);
        for (vals.items, 0..) |raw, i| writeRaw(ta, i, raw);
        return Collection.makeTypedArray(ta);
    }

    fn createNew(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (first.isUndef() or first.isNil()) {
            return Collection.makeTypedArray(TypedArrayObj.createZero(kind, 0));
        }

        if (first.isCol()) {
            const k = first.asCol().kind;
            if (k == .array_buffer) {
                return BinaryViews.typedFromBuffer(kind, first.asCol().data.array_buffer.?, args);
            }

            if (k == .bigint) {
                return Flow.throwError("TypeError", "Cannot convert a BigInt value to a number");
            }

            const is_non_bi_ta = k == .typed_array and
                !isBigIntKind(first.asCol().data.typed_array.?.elem_kind);
            if (k == .bytes or is_non_bi_ta)
                return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
            if (k == .typed_array or k == .object or Iterator.canIterate(first)) {
                return collectFromSource(kind, first, null);
            }
        }

        const elem_len = BinaryViews.parseNonNegInt(
            first,
            BufferBuiltin.max_bytes / 8,
            "Invalid typed array length",
        ) orelse return .undef;
        return Collection.makeTypedArray(TypedArrayObj.createZero(kind, elem_len));
    }

    fn fromIter(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        defer Builtins.release(args);

        const src = Builtins.arg(args, 0);
        if (src.isNil() or src.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }

        const ma = Builtins.arg(args, 1);
        const mf: ?Callable = if (ma.isUndef())
            null
        else if (ma.isCall())
            ma.asCall()
        else
            return Flow.throwError("TypeError", "TypedArray.from mapFn must be a function");
        return collectFromSource(kind, src, mf);
    }

    fn ofArgs(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        defer Builtins.release(args);

        const ta = TypedArrayObj.createZero(kind, args.len);
        for (args, 0..) |v, i| if (!writeElemV(ta, i, v)) {
            ta.deinit();
            return .undef;
        };
        return Collection.makeTypedArray(ta);
    }

    const taMakeIter = BigIntTypedArrayOps.taMakeIter;
    const taJoin = BigIntTypedArrayOps.taJoin;
    const taSearch = BigIntTypedArrayOps.taSearch;
    const taSet = BigIntTypedArrayOps.taSet;
    const taReduce = BigIntTypedArrayOps.taReduce;
    const taIterate = BigIntTypedArrayOps.taIterate;
    const method = BigIntTypedArrayOps.method;
};
