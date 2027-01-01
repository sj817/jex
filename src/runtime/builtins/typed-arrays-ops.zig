// TypedArray search, set, reduce, iterate, sort, reverse, and DataView methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BinaryViews = _zls.BinaryViews;
const BufferEs2025 = _zls.BufferEs2025;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const DataViewOps = _zls.DataViewOps;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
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
pub const BinaryViewsOps = struct {
    const dv_kinds = BinaryViews.dv_kinds;
    const dv_suffixes = BinaryViews.dv_suffixes;
    const eq = BinaryViews.eq;
    const parseNonNegInt = BinaryViews.parseNonNegInt;
    const parseOptInt = BinaryViews.parseOptInt;
    const taMakeIter = BinaryViews.taMakeIter;
    const viewStorage = BinaryViews.viewStorage;

    fn taJoin(ta: *const TypedArrayObj, sep_arg: V) V {
        const owned: ?[]u8 =
            if (sep_arg.isUndef())
                null
            else
                RtHelpers.toWebString(sep_arg);
        defer if (owned) |s| allocator.free(s);

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        for (0..ta.len) |i| {
            if (i > 0) {
                out.appendSlice(allocator, owned orelse ",") catch @panic("out of memory");
            }

            var nbuf: [64]u8 = undefined;
            out.appendSlice(allocator, Builtins.asText(num(ta.getElem(i)), &nbuf)) catch
                @panic("out of memory");
        }

        if (out.items.len == 0) {
            return str("");
        } else {
            return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
        }
    }

    fn taSearch(comptime name: []const u8, ta: *const TypedArrayObj, args: []const V) V {
        const needle = Builtins.arg(args, 0);
        const is_inc = comptime eq(u8, name, "includes");
        if (!needle.isNum() or ta.len == 0) {
            if (is_inc) {
                return boolean(false);
            } else {
                return num(-1);
            }
        }

        const target = needle.asNum();
        if (comptime eq(u8, name, "lastIndexOf")) {
            if (std.math.isNan(target)) return num(-1);
            const lim: f64 = @floatFromInt(ta.len);
            const raw =
                if (args.len < 2)
                    lim - 1.0
                else
                    NumberBuiltin.toNumber(args[1]);
            var from = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
            if (from < 0) from += lim;
            if (from < 0) return num(-1);
            var i: usize = if (from >= lim) ta.len - 1 else @intFromFloat(from);
            while (true) : (i -= 1) {
                if (ta.getElem(i) == target) return Builtins.size(i);
                if (i == 0) return num(-1);
            }
        }

        const target_nan = std.math.isNan(target);
        if (target_nan and !is_inc) return num(-1);
        for (Builtins.position(Builtins.arg(args, 1), ta.len, 0, true)..ta.len) |i| {
            const x = ta.getElem(i);
            const matched = if (target_nan) std.math.isNan(x) else x == target;
            if (matched) {
                if (is_inc) {
                    return boolean(true);
                } else {
                    return Builtins.size(i);
                }
            }
        }

        if (is_inc) {
            return boolean(false);
        } else {
            return num(-1);
        }
    }

    fn taSet(ta: *TypedArrayObj, args: []const V) V {
        if (!use_arc) fail("TypedArray mutation requires ARC");
        const src = Builtins.arg(args, 0);
        const off = parseOptInt(Builtins.arg(args, 1), ta.len, "Offset is out of bounds") orelse
            return .undef;
        if (!src.isCol()) {
            return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        }

        const c = src.asCol();
        const cap = ta.len - off;
        if (c.kind == .typed_array) {
            const sta = c.data.typed_array.?;
            if (sta.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
            if (sta.storage == ta.storage) {
                const tmp = allocator.alloc(f64, sta.len) catch @panic("out of memory");
                defer allocator.free(tmp);

                for (0..sta.len) |i| tmp[i] = sta.getElem(i);
                for (tmp, 0..) |x, i| ta.writeNumber(off + i, x);
            } else for (0..sta.len) |i| ta.writeNumber(off + i, sta.getElem(i));
            return .undef;
        }

        if (c.kind == .bytes) {
            const sb = c.data.bytes.?.slice();
            if (sb.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
            const tmp: ?[]u8 =
                if (c.data.bytes.?.storage == ta.storage)
                    allocator.dupe(u8, sb) catch @panic("out of memory")
                else
                    null;
            defer if (tmp) |buf| allocator.free(buf);

            for (tmp orelse sb, 0..) |b, i| ta.writeNumber(off + i, @floatFromInt(b));
            return .undef;
        }

        if (c.kind != .array) {
            return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        }

        if (c.items.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
        for (c.items, 0..) |item, i| ta.setElem(off + i, item);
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

            acc = num(ta.getElem(0));
            start = 1;
        }

        for (start..ta.len) |i| {
            acc.replace(cb_v.asCall().callback(&.{ acc, num(ta.getElem(i)), Builtins.size(i), base }));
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

        var kept: std.ArrayList(f64) = .empty;
        defer kept.deinit(allocator);

        for (0..ta.len) |i| {
            const x = ta.getElem(i);
            const res = cb_v.asCall().callback(&.{ num(x), Builtins.size(i), base });
            if (pending != null) {
                res.drop();
                return .undef;
            }

            if (comptime eq(u8, name, "forEach")) {
                res.drop();
            } else if (comptime eq(u8, name, "map")) {
                defer res.drop();

                kept.append(allocator, NumberBuiltin.toNumber(res)) catch @panic("out of memory");
            } else {
                defer res.drop();

                if (comptime eq(u8, name, "filter")) {
                    if (res.truthy()) kept.append(allocator, x) catch @panic("out of memory");
                } else if (comptime eq(u8, name, "every")) {
                    if (!res.truthy()) return boolean(false);
                } else if (res.truthy()) {
                    if (comptime eq(u8, name, "some")) return boolean(true);
                    if (comptime eq(u8, name, "find")) return num(x);
                    return Builtins.size(i);
                }
            }
        }

        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) {
            const out = TypedArrayObj.createZero(ta.elem_kind, kept.items.len);
            for (kept.items, 0..) |x, i| out.writeNumber(i, x);
            return Collection.makeTypedArray(out);
        }

        if (comptime eq(u8, name, "some")) return boolean(false);
        if (comptime eq(u8, name, "every")) return boolean(true);
        if (comptime eq(u8, name, "findIndex")) return num(-1);
        return .undef;
    }

    fn compareNum(x: f64, y: f64, cmp: ?Callable) ?i8 {
        if (cmp) |cb| {
            const res = cb.callback(&.{ num(x), num(y) });
            defer res.drop();

            if (pending != null) return null;
            const n = NumberBuiltin.toNumber(res);
            if (n < 0) return -1;
            if (n > 0) return 1;
            return 0;
        }

        const xn = std.math.isNan(x);
        const yn = std.math.isNan(y);
        if (xn or yn) {
            if (xn and yn) return 0;
            if (xn) return 1;
            return -1;
        }
        if (x != y) {
            return if (x < y) -1 else 1;
        }

        if (x == 0 and std.math.signbit(x) != std.math.signbit(y)) {
            return (if (std.math.signbit(x)) -1 else 1);
        } else {
            return 0;
        }
    }

    fn mergeSortNums(items: []f64, tmp: []f64, cmp: ?Callable) bool {
        if (items.len <= 1) return true;
        const mid = items.len / 2;
        if (!mergeSortNums(items[0..mid], tmp[0..mid], cmp) or
            !mergeSortNums(items[mid..], tmp[mid..], cmp))
        {
            return false;
        }

        var l: usize = 0;
        var r: usize = mid;
        var out: usize = 0;
        while (l < mid and r < items.len) : (out += 1) {
            const ord = compareNum(items[l], items[r], cmp) orelse return false;
            const take_l = ord <= 0;
            tmp[out] = if (take_l) items[l] else items[r];
            l += @intFromBool(take_l);
            r += @intFromBool(!take_l);
        }

        @memcpy(tmp[out .. out + (mid - l)], items[l..mid]);
        @memcpy(tmp[out + (mid - l) .. items.len], items[r..]);
        @memcpy(items, tmp[0..items.len]);
        return true;
    }

    fn taSort(base: V, ta: *TypedArrayObj, args: []const V, in_place: bool) V {
        if (in_place and !use_arc) fail("TypedArray mutation requires ARC");
        const cmp_arg = Builtins.arg(args, 0);
        const cmp: ?Callable =
            if (cmp_arg.isUndef())
                null
            else if (cmp_arg.isCall())
                cmp_arg.asCall()
            else
                return Flow.throwError(
                    "TypeError",
                    "The comparison function must be either a function or undefined",
                );
        const buf = allocator.alloc(f64, ta.len * 2) catch @panic("out of memory");
        defer allocator.free(buf);

        const vals = buf[0..ta.len];
        for (0..ta.len) |i| vals[i] = ta.getElem(i);
        if (!mergeSortNums(vals, buf[ta.len..], cmp)) return .undef;
        const dst =
            if (in_place)
                ta
            else
                TypedArrayObj.createZero(ta.elem_kind, ta.len);
        for (vals, 0..) |x, i| dst.writeNumber(i, x);
        if (in_place) {
            return base.read();
        } else {
            return Collection.makeTypedArray(dst);
        }
    }

    fn taReverse(base: V, ta: *TypedArrayObj, in_place: bool) V {
        if (in_place and !use_arc) fail("TypedArray mutation requires ARC");
        const dst = if (in_place) ta else ta.clone();
        if (!in_place) dst.logical_offset = 0;
        const es = TypedArrayObj.elemSize(dst.elem_kind);
        const s = dst.byteSlice();
        const half = if (s.len == dst.byteLen()) dst.len / 2 else 0;
        for (0..half) |i| {
            const j = dst.len - 1 - i;
            var tmp: [8]u8 = undefined;
            @memcpy(tmp[0..es], s[i * es ..][0..es]);
            @memcpy(s[i * es ..][0..es], s[j * es ..][0..es]);
            @memcpy(s[j * es ..][0..es], tmp[0..es]);
        }

        if (in_place) {
            return base.read();
        } else {
            return Collection.makeTypedArray(dst);
        }
    }

    fn taMethod(comptime name: []const u8, base: V, args: []const V) V {
        const ta = base.asCol().data.typed_array.?;
        if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
            return BigIntTypedArray.method(name, base, ta, args);
        }

        if (comptime eq(u8, name, "at")) {
            if (Builtins.at(Builtins.arg(args, 0), ta.len)) |idx| {
                return num(ta.getElem(idx));
            } else {
                return .undef;
            }
        }

        if (comptime eq(u8, name, "subarray") or eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), ta.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), ta.len, ta.len, true);
            if (comptime eq(u8, name, "subarray")) {
                return Collection.makeTypedArray(ta.subview(start, end));
            }

            const count = end -| start;
            const es = TypedArrayObj.elemSize(ta.elem_kind);
            const bs = ta.byteSlice();
            const raw =
                if (bs.len >= (start + count) * es)
                    allocator.dupe(u8, bs[start * es ..][0 .. count * es]) catch @panic("out of memory")
                else
                    allocator.alloc(u8, 0) catch @panic("out of memory");
            const st = ByteStorage.adopt(raw);
            return Collection.makeTypedArray(TypedArrayObj.initObj(st, 0, 0, raw.len / es, ta.elem_kind));
        }

        if (comptime eq(u8, name, "set")) return taSet(ta, args);
        if (comptime eq(u8, name, "copyWithin")) {
            return BufferEs2025.taCopyWithin(base, ta, args);
        }

        if (comptime eq(u8, name, "fill")) {
            if (!use_arc) fail("TypedArray mutation requires ARC");
            const val = NumberBuiltin.toNumber(Builtins.arg(args, 0));
            const start = Builtins.position(Builtins.arg(args, 1), ta.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 2), ta.len, ta.len, true);
            for (start..@max(start, end)) |i| ta.writeNumber(i, val);
            return base.read();
        }

        if (comptime eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf")) {
            return taSearch(name, ta, args);
        }

        if (comptime eq(u8, name, "join") or eq(u8, name, "toString")) {
            const sep: V = if (comptime eq(u8, name, "join"))
                Builtins.arg(args, 0)
            else
                .undef;
            return taJoin(ta, sep);
        }

        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries"))
            return taMakeIter(
                ta,
                if (comptime eq(u8, name, "keys"))
                    .keys
                else if (comptime eq(u8, name, "values"))
                    .values
                else
                    .entries,
            );
        if (comptime eq(u8, name, "reverse") or eq(u8, name, "toReversed")) {
            return taReverse(base, ta, comptime eq(u8, name, "reverse"));
        }

        if (comptime eq(u8, name, "sort") or eq(u8, name, "toSorted")) {
            return taSort(base, ta, args, comptime eq(u8, name, "sort"));
        }

        if (comptime eq(u8, name, "reduce")) return taReduce(base, ta, args);
        inline for (.{ "forEach", "map", "filter", "some", "every", "find", "findIndex" }) |m| {
            if (comptime eq(u8, name, m)) return taIterate(name, base, ta, args);
        }
        fail("unsupported TypedArray method");
    }

    const dataViewNew = DataViewOps.dataViewNew;
    const dvGetProperty = DataViewOps.dvGetProperty;
    const dvMethod = DataViewOps.dvMethod;
};
