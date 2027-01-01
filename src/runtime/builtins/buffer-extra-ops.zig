// BigInt TypedArray iteration, join, search, set, and reduce.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BigIntTypedArraySort = _zls.BigIntTypedArraySort;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BigIntTypedArrayOps = struct {
    const writeRaw = BigIntTypedArray.writeRaw;
    const writeElemV = BigIntTypedArray.writeElemV;
    const rawToV = BigIntTypedArray.rawToV;
    const vToRaw = BigIntTypedArray.vToRaw;
    const eq = std.mem.eql;
    const isBigIntKind = BigIntTypedArray.isBigIntKind;
    const readRaw = BigIntTypedArray.readRaw;
    const readElemV = BigIntTypedArray.readElemV;
    fn taMakeIter(ta: *const TypedArrayObj, mode: IterMode) V {
        var pack: Pack = .{};
        defer pack.free();

        for (0..ta.len) |i| pack.add(switch (mode) {
            .keys => Builtins.size(i),
            .values => readElemV(ta, i),
            .entries => Collection.make(true, &.{ Builtins.size(i), readElemV(ta, i) }),
        });
        const arr = Collection.make(true, pack.values.items);
        defer arr.drop();

        return Collection.makeIterator(arr.asCol(), .values);
    }

    fn taJoin(ta: *const TypedArrayObj, sep_arg: V) V {
        const owned: ?[]u8 = if (sep_arg.isUndef())
            null
        else if (comptime feat.bigint)
            (if (sep_arg.isCol() and sep_arg.asCol().kind == .bigint)
                sep_arg.asCol().data.bigint.?.toDecimalAlloc()
            else
                RtHelpers.toWebString(sep_arg))
        else
            RtHelpers.toWebString(sep_arg);
        defer if (owned) |s| allocator.free(s);

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        for (0..ta.len) |i| {
            if (i > 0) {
                out.appendSlice(allocator, owned orelse ",") catch @panic("out of memory");
            }

            var nbuf: [32]u8 = undefined;
            const raw = readRaw(ta, i);
            const txt = if (ta.elem_kind == .bigint64)
                std.fmt.bufPrint(&nbuf, "{d}", .{@as(i64, @bitCast(raw))}) catch unreachable
            else
                std.fmt.bufPrint(&nbuf, "{d}", .{raw}) catch unreachable;
            out.appendSlice(allocator, txt) catch @panic("out of memory");
        }

        return if (out.items.len == 0)
            str("")
        else
            String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn taSearch(comptime name: []const u8, ta: *const TypedArrayObj, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        const needle = Builtins.arg(args, 0);
        const is_inc = comptime eq(u8, name, "includes");
        if (ta.len == 0 or !needle.isCol() or needle.asCol().kind != .bigint)
            return if (is_inc)
                boolean(false)
            else
                num(-1);
        const obj = needle.asCol().data.bigint.?;
        const target: u64 = if (ta.elem_kind == .bigint64)
            @as(u64, @bitCast(obj.toI64Exact() orelse return if (is_inc)
                boolean(false)
            else
                num(-1)))
        else
            obj.toU64Exact() orelse return if (is_inc)
                boolean(false)
            else
                num(-1);
        if (comptime eq(u8, name, "lastIndexOf")) {
            const lim: f64 = @floatFromInt(ta.len);
            const raw_pos = if (args.len < 2)
                lim - 1.0
            else
                NumberBuiltin.toNumber(args[1]);
            var from = if (std.math.isNan(raw_pos)) 0.0 else @trunc(raw_pos);
            if (from < 0) from += lim;
            if (from < 0) return num(-1);
            var i: usize = if (from >= lim) ta.len - 1 else @intFromFloat(from);
            while (true) : (i -= 1) {
                if (readRaw(ta, i) == target) return Builtins.size(i);
                if (i == 0) return num(-1);
            }
        }

        for (Builtins.position(Builtins.arg(args, 1), ta.len, 0, true)..ta.len) |i| {
            if (readRaw(ta, i) == target) {
                return if (is_inc)
                    boolean(true)
                else
                    Builtins.size(i);
            }
        }

        return if (is_inc)
            boolean(false)
        else
            num(-1);
    }

    fn taSet(ta: *TypedArrayObj, args: []const V) V {
        if (!use_arc) fail("TypedArray mutation requires ARC");
        const src = Builtins.arg(args, 0);
        const off = BinaryViews.parseOptInt(
            Builtins.arg(args, 1),
            ta.len,
            "Offset is out of bounds",
        ) orelse return .undef;
        if (!src.isCol()) {
            return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        }

        const c = src.asCol();
        const cap = ta.len - off;
        if (c.kind == .typed_array) {
            const sta = c.data.typed_array.?;
            if (!isBigIntKind(sta.elem_kind)) {
                return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
            }

            if (sta.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
            const dst = ta.byteSlice()[off * 8 ..][0 .. sta.len * 8];
            if (sta.storage == ta.storage) {
                const tmp = allocator.dupe(u8, sta.byteSlice()) catch @panic("out of memory");
                defer allocator.free(tmp);

                @memcpy(dst, tmp);
            } else @memcpy(dst, sta.byteSlice());
            return .undef;
        }

        if (c.kind == .bytes) {
            return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
        }

        if (c.kind != .array) {
            return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        }

        if (c.items.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
        for (c.items, 0..) |item, i| if (!writeElemV(ta, off + i, item)) return .undef;
        return .undef;
    }

    fn taReduce(base: V, ta: *const TypedArrayObj, args: []const V) V {
        const cb_v = Builtins.arg(args, 0);
        if (!cb_v.isCall()) {
            return Flow.throwError("TypeError", "TypedArray callback must be a function");
        }

        var start: usize = 0;
        var acc: V = .undef;
        if (args.len > 1) acc = args[1].read() else {
            if (ta.len == 0) {
                return Flow.throwError("TypeError", "Reduce of empty typed array with no initial value");
            }

            acc = readElemV(ta, 0);
            start = 1;
        }

        for (start..ta.len) |i| {
            const item = readElemV(ta, i);
            defer item.drop();

            acc.replace(cb_v.asCall().callback(&.{ acc, item, Builtins.size(i), base }));
            if (pending != null) {
                acc.drop();
                return .undef;
            }
        }

        return acc;
    }

    fn taIterate(comptime name: []const u8, base: V, ta: *const TypedArrayObj, args: []const V) V {
        const cb_v = Builtins.arg(args, 0);
        if (!cb_v.isCall()) {
            return Flow.throwError("TypeError", "TypedArray callback must be a function");
        }

        var kept: std.ArrayList(u64) = .empty;
        defer kept.deinit(allocator);

        for (0..ta.len) |i| {
            const raw = readRaw(ta, i);
            const elem = rawToV(ta.elem_kind, raw);
            defer elem.drop();

            const res = cb_v.asCall().callback(&.{ elem, Builtins.size(i), base });
            if (pending != null) {
                res.drop();
                return .undef;
            }

            if (comptime eq(u8, name, "forEach"))
                res.drop()
            else if (comptime eq(u8, name, "map")) {
                defer res.drop();

                kept.append(
                    allocator,
                    vToRaw(ta.elem_kind, res) orelse return .undef,
                ) catch @panic("out of memory");
            } else {
                defer res.drop();

                if (comptime eq(u8, name, "filter")) {
                    if (res.truthy()) kept.append(allocator, raw) catch @panic("out of memory");
                } else if (comptime eq(u8, name, "every")) {
                    if (!res.truthy()) return boolean(false);
                } else if (res.truthy())
                    return if (comptime eq(u8, name, "some"))
                        boolean(true)
                    else if (comptime eq(u8, name, "find"))
                        elem.read()
                    else
                        Builtins.size(i);
            }
        }

        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) {
            const out = TypedArrayObj.createZero(ta.elem_kind, kept.items.len);
            for (kept.items, 0..) |raw, i| writeRaw(out, i, raw);
            return Collection.makeTypedArray(out);
        }

        return if (comptime eq(u8, name, "some"))
            boolean(false)
        else if (comptime eq(u8, name, "every"))
            boolean(true)
        else if (comptime eq(u8, name, "findIndex"))
            num(-1)
        else
            .undef;
    }

    fn method(comptime name: []const u8, base: V, ta: *TypedArrayObj, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        if (comptime eq(u8, name, "at")) {
            return if (Builtins.at(Builtins.arg(args, 0), ta.len)) |idx|
                readElemV(ta, idx)
            else
                .undef;
        }

        if (comptime eq(u8, name, "subarray") or eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), ta.len, 0, true);
            const end_idx = Builtins.position(Builtins.arg(args, 1), ta.len, ta.len, true);
            if (comptime eq(u8, name, "subarray")) {
                return Collection.makeTypedArray(ta.subview(start, end_idx));
            }

            const count = end_idx -| start;
            const raw = allocator.dupe(
                u8,
                ta.byteSlice()[start * 8 ..][0 .. count * 8],
            ) catch @panic("out of memory");
            return Collection.makeTypedArray(TypedArrayObj.initObj(
                ByteStorage.adopt(raw),
                0,
                0,
                count,
                ta.elem_kind,
            ));
        }

        if (comptime eq(u8, name, "set")) return taSet(ta, args);
        if (comptime eq(u8, name, "fill")) {
            if (!use_arc) fail("TypedArray mutation requires ARC");
            const raw = vToRaw(ta.elem_kind, Builtins.arg(args, 0)) orelse return .undef;
            const start = Builtins.position(Builtins.arg(args, 1), ta.len, 0, true);
            const end_idx = Builtins.position(Builtins.arg(args, 2), ta.len, ta.len, true);
            for (start..@max(start, end_idx)) |i| writeRaw(ta, i, raw);
            return base.read();
        }

        if (comptime eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf")) {
            return taSearch(name, ta, args);
        }

        if (comptime eq(u8, name, "join") or eq(u8, name, "toString")) {
            return taJoin(ta, if (comptime eq(u8, name, "join"))
                Builtins.arg(args, 0)
            else
                .undef);
        }

        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries"))
            return taMakeIter(ta, if (comptime eq(u8, name, "keys"))
                .keys
            else if (comptime eq(u8, name, "values"))
                .values
            else
                .entries);
        if (comptime eq(u8, name, "reverse") or eq(u8, name, "toReversed")) {
            return BinaryViews.taReverse(base, ta, comptime eq(u8, name, "reverse"));
        }

        if (comptime eq(u8, name, "sort") or eq(u8, name, "toSorted")) {
            return taSort(base, ta, args, comptime eq(u8, name, "sort"));
        }

        if (comptime eq(u8, name, "reduce")) return taReduce(base, ta, args);
        inline for (.{
            "forEach", "map", "filter", "some", "every", "find", "findIndex",
        }) |m| if (comptime eq(u8, name, m)) return taIterate(name, base, ta, args);
        fail("unsupported TypedArray method");
    }
    const compareRaw = BigIntTypedArraySort.compareRaw;
    const mergeSortRaw = BigIntTypedArraySort.mergeSortRaw;
    const taSort = BigIntTypedArraySort.taSort;
};
