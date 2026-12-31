// Extended Buffer/DataView numeric & BigInt operations and BigInt64Array/BigUint64Array runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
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
pub const BufferExtra = struct {
    const eq = std.mem.eql;

    fn isAscii(args: []const V) V {
        defer Builtins.release(args);
        const raw = BinaryViews.extractBytes(Builtins.arg(args, 0)) orelse
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"input\" argument must be an instance of ArrayBuffer or ArrayBufferView");
        return boolean(BufferBuiltin.isAscii64(raw));
    }
    fn isUtf8(args: []const V) V {
        defer Builtins.release(args);
        const raw = BinaryViews.extractBytes(Builtins.arg(args, 0)) orelse
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"input\" argument must be an instance of ArrayBuffer or ArrayBufferView");
        return boolean(std.unicode.utf8ValidateSlice(raw));
    }
    fn swapMethod(comptime width: usize, base: V, slice: []u8) V {
        if (!use_arc) fail("buffer mutation requires ARC");
        if (slice.len % width != 0)
            return RtHelpers.throwCodeError("RangeError", "ERR_INVALID_BUFFER_SIZE", "Buffer size must be a multiple of element width");
        var pos: usize = 0;
        while (pos < slice.len) : (pos += width) {
            for (0..width / 2) |k| {
                const tmp = slice[pos + k];
                slice[pos + k] = slice[pos + width - 1 - k];
                slice[pos + width - 1 - k] = tmp;
            }
        }
        return base.read();
    }
    fn lastIndexOf(hay: []const u8, args: []const V) V {
        const needle_v = Builtins.arg(args, 0);
        const has_str_enc = args.len >= 2 and args[1].isStr();
        const off_arg: V = if (has_str_enc) .undef else Builtins.arg(args, 1);
        const enc_arg: V = if (has_str_enc) args[1] else Builtins.arg(args, 2);
        var single: [1]u8 = undefined;
        var owned_pat: ?[]u8 = null;
        defer if (owned_pat) |p| allocator.free(p);
        const pat: []const u8 = if (needle_v.isNum()) blk: {
            single[0] = BufferBuiltin.toByte(needle_v);
            break :blk &single;
        } else if (needle_v.isStr()) blk: {
            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse return Flow.throwError("TypeError", "Unknown encoding");
            owned_pat = BufferBuiltin.encodeString(needle_v.asStr().bytes, enc);
            break :blk owned_pat.?;
        } else if (needle_v.isCol() and needle_v.asCol().kind == .bytes)
            needle_v.asCol().data.bytes.?.slice()
        else
            return Flow.throwError("TypeError", "lastIndexOf value must be string, number or Buffer");
        var off_f: f64 = @floatFromInt(hay.len);
        if (!off_arg.isUndef()) {
            const raw = NumberBuiltin.toNumber(off_arg);
            if (!std.math.isNan(raw)) off_f = if (std.math.isInf(raw)) raw else @trunc(raw);
        }
        if (off_f < 0) off_f += @as(f64, @floatFromInt(hay.len));
        if (off_f < 0) return num(-1);
        const off: usize = if (off_f >= @as(f64, @floatFromInt(hay.len))) hay.len else @intFromFloat(off_f);
        if (pat.len == 0) return Builtins.size(@min(off, hay.len));
        if (pat.len > hay.len) return num(-1);
        var idx: usize = @min(off, hay.len - pat.len);
        while (true) {
            if (eq(u8, hay[idx..][0..pat.len], pat)) return Builtins.size(idx);
            if (idx == 0) return num(-1);
            idx -= 1;
        }
    }
    fn checkOffset(raw_off: V, width: usize, len: usize) ?usize {
        if (raw_off.isUndef()) {
            if (width <= len) return 0;
            _ = Flow.throwError("RangeError", "Index out of range");
            return null;
        }
        const raw = NumberBuiltin.toNumber(raw_off);
        const off_f = if (std.math.isNan(raw)) raw else @trunc(raw);
        if (!std.math.isFinite(off_f) or off_f < 0 or off_f + @as(f64, @floatFromInt(width)) > @as(f64, @floatFromInt(len))) {
            _ = Flow.throwError("RangeError", "Index out of range");
            return null;
        }
        return @intFromFloat(off_f);
    }
    fn checkSignedInt(comptime T: type, v: V) ?T {
        const raw = NumberBuiltin.toNumber(v);
        const lo: f64 = @floatFromInt(std.math.minInt(T));
        const hi: f64 = @floatFromInt(std.math.maxInt(T));
        if (!std.math.isFinite(raw) or @trunc(raw) != raw or raw < lo or raw > hi) {
            _ = Flow.throwError("RangeError", "The value is out of range");
            return null;
        }
        return @intFromFloat(if (raw == 0) 0.0 else raw);
    }
    fn readNum(comptime name: []const u8, slice: []u8, args: []const V) ?V {
        const width: usize = if (comptime eq(u8, name, "readInt16BE") or eq(u8, name, "readInt16LE")) 2 else if (comptime eq(u8, name, "readFloatBE") or eq(u8, name, "readFloatLE")) 4 else if (comptime eq(u8, name, "readDoubleBE") or eq(u8, name, "readDoubleLE")) 8 else return null;
        const off = checkOffset(Builtins.arg(args, 0), width, slice.len) orelse return .undef;
        const end: std.builtin.Endian = if (comptime std.mem.endsWith(u8, name, "BE")) .big else .little;
        if (comptime width == 2) return num(@floatFromInt(std.mem.readInt(i16, slice[off..][0..2], end)));
        if (comptime width == 4) return num(@as(f64, @as(f32, @bitCast(std.mem.readInt(u32, slice[off..][0..4], end)))));
        return num(@bitCast(std.mem.readInt(u64, slice[off..][0..8], end)));
    }
    fn writeNum(comptime name: []const u8, slice: []u8, args: []const V) ?V {
        const is_i8 = comptime eq(u8, name, "writeInt8");
        const is_i16 = comptime eq(u8, name, "writeInt16BE") or eq(u8, name, "writeInt16LE");
        const is_i32 = comptime eq(u8, name, "writeInt32BE") or eq(u8, name, "writeInt32LE");
        const is_f32 = comptime eq(u8, name, "writeFloatBE") or eq(u8, name, "writeFloatLE");
        const is_f64 = comptime eq(u8, name, "writeDoubleBE") or eq(u8, name, "writeDoubleLE");
        const width: usize = if (is_i8) 1 else if (is_i16) 2 else if (is_i32 or is_f32) 4 else if (is_f64) 8 else return null;
        if (!use_arc) fail("buffer mutation requires ARC");
        const off = checkOffset(Builtins.arg(args, 1), width, slice.len) orelse return .undef;
        const val_v = Builtins.arg(args, 0);
        if (comptime is_i8) {
            slice[off] = @bitCast(checkSignedInt(i8, val_v) orelse return .undef);
        } else {
            const end: std.builtin.Endian = if (comptime std.mem.endsWith(u8, name, "BE")) .big else .little;
            if (comptime is_i16) {
                std.mem.writeInt(i16, slice[off..][0..2], checkSignedInt(i16, val_v) orelse return .undef, end);
            } else if (comptime is_i32) {
                std.mem.writeInt(i32, slice[off..][0..4], checkSignedInt(i32, val_v) orelse return .undef, end);
            } else if (comptime is_f32) {
                std.mem.writeInt(u32, slice[off..][0..4], @bitCast(@as(f32, @floatCast(NumberBuiltin.toNumber(val_v)))), end);
            } else {
                std.mem.writeInt(u64, slice[off..][0..8], @bitCast(NumberBuiltin.toNumber(val_v)), end);
            }
        }
        return Builtins.size(off + width);
    }
    fn readBigInt(comptime is_signed: bool, comptime endian: std.builtin.Endian, slice: []u8, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        const off = checkOffset(Builtins.arg(args, 0), 8, slice.len) orelse return .undef;
        if (comptime is_signed) return BigIntBuiltin.fromI64V(std.mem.readInt(i64, slice[off..][0..8], endian));
        return BigIntBuiltin.fromU64V(std.mem.readInt(u64, slice[off..][0..8], endian));
    }
    fn writeBigInt(comptime is_signed: bool, comptime endian: std.builtin.Endian, slice: []u8, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        if (!use_arc) fail("buffer mutation requires ARC");
        const val_v = Builtins.arg(args, 0);
        if (!val_v.isCol() or val_v.asCol().kind != .bigint)
            return Flow.throwError("TypeError", "The \"value\" argument must be of type bigint");
        const off = checkOffset(Builtins.arg(args, 1), 8, slice.len) orelse return .undef;
        const obj = val_v.asCol().data.bigint.?;
        if (comptime is_signed) {
            const val = obj.toI64Exact() orelse return Flow.throwError("RangeError", "The value is out of range for BigInt64");
            std.mem.writeInt(i64, slice[off..][0..8], val, endian);
        } else {
            const val = obj.toU64Exact() orelse return Flow.throwError("RangeError", "The value is out of range for BigUInt64");
            std.mem.writeInt(u64, slice[off..][0..8], val, endian);
        }
        return Builtins.size(off + 8);
    }
    fn extraMethod(comptime name: []const u8, base: V, slice: []u8, args: []const V) ?V {
        if (comptime eq(u8, name, "swap16")) return swapMethod(2, base, slice);
        if (comptime eq(u8, name, "swap32")) return swapMethod(4, base, slice);
        if (comptime eq(u8, name, "swap64")) return swapMethod(8, base, slice);
        if (comptime eq(u8, name, "lastIndexOf")) return lastIndexOf(slice, args);
        if (readNum(name, slice, args)) |res| return res;
        if (writeNum(name, slice, args)) |res| return res;
        if (comptime eq(u8, name, "readBigInt64BE")) return readBigInt(true, .big, slice, args);
        if (comptime eq(u8, name, "readBigInt64LE")) return readBigInt(true, .little, slice, args);
        if (comptime eq(u8, name, "readBigUInt64BE") or eq(u8, name, "readBigUint64BE")) return readBigInt(false, .big, slice, args);
        if (comptime eq(u8, name, "readBigUInt64LE") or eq(u8, name, "readBigUint64LE")) return readBigInt(false, .little, slice, args);
        if (comptime eq(u8, name, "writeBigInt64BE")) return writeBigInt(true, .big, slice, args);
        if (comptime eq(u8, name, "writeBigInt64LE")) return writeBigInt(true, .little, slice, args);
        if (comptime eq(u8, name, "writeBigUInt64BE") or eq(u8, name, "writeBigUint64BE")) return writeBigInt(false, .big, slice, args);
        if (comptime eq(u8, name, "writeBigUInt64LE") or eq(u8, name, "writeBigUint64LE")) return writeBigInt(false, .little, slice, args);
        return null;
    }
    fn dvBigIntMethod(comptime name: []const u8, base: V, args: []const V) ?V {
        const is_get_i = comptime eq(u8, name, "getBigInt64");
        const is_get_u = comptime eq(u8, name, "getBigUint64");
        const is_set_i = comptime eq(u8, name, "setBigInt64");
        const is_set_u = comptime eq(u8, name, "setBigUint64");
        if (comptime !(is_get_i or is_get_u or is_set_i or is_set_u)) return null;
        if (comptime !feat.bigint) unreachable;
        const s = base.asCol().data.data_view.?.slice();
        if (s.len < 8) return Flow.throwError("RangeError", "Offset is outside the bounds of the DataView");
        const off = BinaryViews.parseOptInt(Builtins.arg(args, 0), s.len - 8, "Offset is outside the bounds of the DataView") orelse return .undef;
        if (comptime is_get_i or is_get_u) {
            const end: std.builtin.Endian = if (Builtins.arg(args, 1).truthy()) .little else .big;
            if (comptime is_get_i) return BigIntBuiltin.fromI64V(std.mem.readInt(i64, s[off..][0..8], end));
            return BigIntBuiltin.fromU64V(std.mem.readInt(u64, s[off..][0..8], end));
        }
        if (!use_arc) fail("DataView mutation requires ARC");
        const val_v = Builtins.arg(args, 1);
        if (!val_v.isCol() or val_v.asCol().kind != .bigint)
            return Flow.throwError("TypeError", "Cannot convert value to a BigInt");
        const end: std.builtin.Endian = if (Builtins.arg(args, 2).truthy()) .little else .big;
        const obj = val_v.asCol().data.bigint.?;
        if (comptime is_set_i) std.mem.writeInt(i64, s[off..][0..8], obj.toI64Wrap(), end) else std.mem.writeInt(u64, s[off..][0..8], obj.toU64Wrap(), end);
        return .undef;
    }
};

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
        return if (kind == .bigint64) BigIntBuiltin.fromI64V(@bitCast(raw)) else BigIntBuiltin.fromU64V(raw);
    }
    fn vToRaw(kind: TypedArrayObj.ElemKind, v: V) ?u64 {
        if (comptime !feat.bigint) unreachable;
        if (!v.isCol() or v.asCol().kind != .bigint) {
            _ = Flow.throwError("TypeError", "Cannot convert value to a BigInt");
            return null;
        }
        const obj = v.asCol().data.bigint.?;
        return if (kind == .bigint64) @as(u64, @bitCast(obj.toI64Wrap())) else obj.toU64Wrap();
    }
    fn readElemV(ta: *const TypedArrayObj, idx: usize) V {
        return rawToV(ta.elem_kind, readRaw(ta, idx));
    }
    fn writeElemV(ta: *TypedArrayObj, idx: usize, v: V) bool {
        const raw = vToRaw(ta.elem_kind, v) orelse return false;
        writeRaw(ta, idx, raw);
        return true;
    }
    fn pushMapped(vals: *std.ArrayList(u64), kind: TypedArrayObj.ElemKind, item: V, idx: usize, map_fn: ?Callable) bool {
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
            } else for (0..sta.len) |i| if (!pushMapped(&vals, kind, num(sta.getElem(i)), i, map_fn)) return .undef;
        } else if (src.isCol() and src.asCol().kind == .bytes) {
            for (src.asCol().data.bytes.?.slice(), 0..) |b, i| if (!pushMapped(&vals, kind, num(@floatFromInt(b)), i, map_fn)) return .undef;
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
            const raw_len = if (len_v.isUndef()) 0.0 else NumberBuiltin.toNumber(len_v);
            const len: usize = if (raw_len <= 0 or !std.math.isFinite(raw_len)) 0 else @intFromFloat(@min(@trunc(raw_len), 4294967295.0));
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
        if (first.isUndef() or first.isNil()) return Collection.makeTypedArray(TypedArrayObj.createZero(kind, 0));
        if (first.isCol()) {
            const k = first.asCol().kind;
            if (k == .array_buffer) return BinaryViews.typedFromBuffer(kind, first.asCol().data.array_buffer.?, args);
            if (k == .bigint) return Flow.throwError("TypeError", "Cannot convert a BigInt value to a number");
            if (k == .bytes or (k == .typed_array and !isBigIntKind(first.asCol().data.typed_array.?.elem_kind)))
                return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
            if (k == .typed_array or k == .object or Iterator.canIterate(first)) return collectFromSource(kind, first, null);
        }
        const elem_len = BinaryViews.parseNonNegInt(first, BufferBuiltin.max_bytes / 8, "Invalid typed array length") orelse return .undef;
        return Collection.makeTypedArray(TypedArrayObj.createZero(kind, elem_len));
    }
    fn fromIter(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src.isNil() or src.isUndef()) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const ma = Builtins.arg(args, 1);
        const mf: ?Callable = if (ma.isUndef()) null else if (ma.isCall()) ma.asCall() else return Flow.throwError("TypeError", "TypedArray.from mapFn must be a function");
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
        const owned: ?[]u8 = if (sep_arg.isUndef()) null else if (comptime feat.bigint)
            (if (sep_arg.isCol() and sep_arg.asCol().kind == .bigint) sep_arg.asCol().data.bigint.?.toDecimalAlloc() else RtHelpers.toWebString(sep_arg))
        else
            RtHelpers.toWebString(sep_arg);
        defer if (owned) |s| allocator.free(s);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (0..ta.len) |i| {
            if (i > 0) out.appendSlice(allocator, owned orelse ",") catch @panic("out of memory");
            var nbuf: [32]u8 = undefined;
            const raw = readRaw(ta, i);
            const txt = if (ta.elem_kind == .bigint64) std.fmt.bufPrint(&nbuf, "{d}", .{@as(i64, @bitCast(raw))}) catch unreachable else std.fmt.bufPrint(&nbuf, "{d}", .{raw}) catch unreachable;
            out.appendSlice(allocator, txt) catch @panic("out of memory");
        }
        return if (out.items.len == 0) str("") else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn taSearch(comptime name: []const u8, ta: *const TypedArrayObj, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        const needle = Builtins.arg(args, 0);
        const is_inc = comptime eq(u8, name, "includes");
        if (ta.len == 0 or !needle.isCol() or needle.asCol().kind != .bigint)
            return if (is_inc) boolean(false) else num(-1);
        const obj = needle.asCol().data.bigint.?;
        const target: u64 = if (ta.elem_kind == .bigint64)
            @as(u64, @bitCast(obj.toI64Exact() orelse return if (is_inc) boolean(false) else num(-1)))
        else
            obj.toU64Exact() orelse return if (is_inc) boolean(false) else num(-1);
        if (comptime eq(u8, name, "lastIndexOf")) {
            const lim: f64 = @floatFromInt(ta.len);
            const raw_pos = if (args.len < 2) lim - 1.0 else NumberBuiltin.toNumber(args[1]);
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
            if (readRaw(ta, i) == target) return if (is_inc) boolean(true) else Builtins.size(i);
        }
        return if (is_inc) boolean(false) else num(-1);
    }
    fn taSet(ta: *TypedArrayObj, args: []const V) V {
        if (!use_arc) fail("TypedArray mutation requires ARC");
        const src = Builtins.arg(args, 0);
        const off = BinaryViews.parseOptInt(Builtins.arg(args, 1), ta.len, "Offset is out of bounds") orelse return .undef;
        if (!src.isCol()) return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        const c = src.asCol();
        const cap = ta.len - off;
        if (c.kind == .typed_array) {
            const sta = c.data.typed_array.?;
            if (!isBigIntKind(sta.elem_kind)) return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
            if (sta.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
            const dst = ta.byteSlice()[off * 8 ..][0 .. sta.len * 8];
            if (sta.storage == ta.storage) {
                const tmp = allocator.dupe(u8, sta.byteSlice()) catch @panic("out of memory");
                defer allocator.free(tmp);
                @memcpy(dst, tmp);
            } else @memcpy(dst, sta.byteSlice());
            return .undef;
        }
        if (c.kind == .bytes) return Flow.throwError("TypeError", "Cannot mix BigInt and other types");
        if (c.kind != .array) return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        if (c.items.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
        for (c.items, 0..) |item, i| if (!writeElemV(ta, off + i, item)) return .undef;
        return .undef;
    }
    fn taReduce(base: V, ta: *const TypedArrayObj, args: []const V) V {
        const cb_v = Builtins.arg(args, 0);
        if (!cb_v.isCall()) return Flow.throwError("TypeError", "TypedArray callback must be a function");
        var start: usize = 0;
        var acc: V = .undef;
        if (args.len > 1) acc = args[1].read() else {
            if (ta.len == 0) return Flow.throwError("TypeError", "Reduce of empty typed array with no initial value");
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
        if (!cb_v.isCall()) return Flow.throwError("TypeError", "TypedArray callback must be a function");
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
            if (comptime eq(u8, name, "forEach")) res.drop() else if (comptime eq(u8, name, "map")) {
                defer res.drop();
                kept.append(allocator, vToRaw(ta.elem_kind, res) orelse return .undef) catch @panic("out of memory");
            } else {
                defer res.drop();
                if (comptime eq(u8, name, "filter")) {
                    if (res.truth()) kept.append(allocator, raw) catch @panic("out of memory");
                } else if (comptime eq(u8, name, "every")) {
                    if (!res.truth()) return boolean(false);
                } else if (res.truth()) return if (comptime eq(u8, name, "some")) boolean(true) else if (comptime eq(u8, name, "find")) elem.read() else Builtins.size(i);
            }
        }
        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) {
            const out = TypedArrayObj.createZero(ta.elem_kind, kept.items.len);
            for (kept.items, 0..) |raw, i| writeRaw(out, i, raw);
            return Collection.makeTypedArray(out);
        }
        return if (comptime eq(u8, name, "some")) boolean(false) else if (comptime eq(u8, name, "every")) boolean(true) else if (comptime eq(u8, name, "findIndex")) num(-1) else .undef;
    }
    fn compareRaw(kind: TypedArrayObj.ElemKind, x: u64, y: u64, cmp: ?Callable) ?i8 {
        if (comptime !feat.bigint) unreachable;
        if (cmp) |cb| {
            const vx = rawToV(kind, x);
            defer vx.drop();
            const vy = rawToV(kind, y);
            defer vy.drop();
            const res = cb.callback(&.{ vx, vy });
            defer res.drop();
            if (pending != null) return null;
            if (res.isCol() and res.asCol().kind == .bigint) {
                const zero = BigIntBuiltin.fromI64V(0);
                defer zero.drop();
                return switch (res.asCol().data.bigint.?.order(zero.asCol().data.bigint.?)) {
                    .lt => -1,
                    .gt => 1,
                    .eq => 0,
                };
            }
            const n = NumberBuiltin.toNumber(res);
            return if (n < 0) -1 else if (n > 0) 1 else 0;
        }
        if (kind == .bigint64) {
            const a: i64 = @bitCast(x);
            const b: i64 = @bitCast(y);
            return if (a < b) -1 else if (a > b) 1 else 0;
        }
        return if (x < y) -1 else if (x > y) 1 else 0;
    }
    fn mergeSortRaw(kind: TypedArrayObj.ElemKind, items: []u64, tmp: []u64, cmp: ?Callable) bool {
        if (items.len <= 1) return true;
        const mid = items.len / 2;
        if (!mergeSortRaw(kind, items[0..mid], tmp[0..mid], cmp) or !mergeSortRaw(kind, items[mid..], tmp[mid..], cmp)) return false;
        var l: usize = 0;
        var r: usize = mid;
        var out: usize = 0;
        while (l < mid and r < items.len) : (out += 1) {
            const ord = compareRaw(kind, items[l], items[r], cmp) orelse return false;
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
        const cmp: ?Callable = if (cmp_arg.isUndef()) null else if (cmp_arg.isCall()) cmp_arg.asCall() else return Flow.throwError("TypeError", "The comparison function must be either a function or undefined");
        const buf = allocator.alloc(u64, ta.len * 2) catch @panic("out of memory");
        defer allocator.free(buf);
        const vals = buf[0..ta.len];
        for (0..ta.len) |i| vals[i] = readRaw(ta, i);
        if (!mergeSortRaw(ta.elem_kind, vals, buf[ta.len..], cmp)) return .undef;
        const dst = if (in_place) ta else TypedArrayObj.createZero(ta.elem_kind, ta.len);
        for (vals, 0..) |raw, i| writeRaw(dst, i, raw);
        return if (in_place) base.read() else Collection.makeTypedArray(dst);
    }
    fn method(comptime name: []const u8, base: V, ta: *TypedArrayObj, args: []const V) V {
        if (comptime !feat.bigint) unreachable;
        if (comptime eq(u8, name, "at")) return if (Builtins.at(Builtins.arg(args, 0), ta.len)) |idx| readElemV(ta, idx) else .undef;
        if (comptime eq(u8, name, "subarray") or eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), ta.len, 0, true);
            const end_idx = Builtins.position(Builtins.arg(args, 1), ta.len, ta.len, true);
            if (comptime eq(u8, name, "subarray")) return Collection.makeTypedArray(ta.subview(start, end_idx));
            const count = end_idx -| start;
            const raw = allocator.dupe(u8, ta.byteSlice()[start * 8 ..][0 .. count * 8]) catch @panic("out of memory");
            return Collection.makeTypedArray(TypedArrayObj.initObj(ByteStorage.adopt(raw), 0, 0, count, ta.elem_kind));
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
        if (comptime eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf")) return taSearch(name, ta, args);
        if (comptime eq(u8, name, "join") or eq(u8, name, "toString")) return taJoin(ta, if (comptime eq(u8, name, "join")) Builtins.arg(args, 0) else .undef);
        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries"))
            return taMakeIter(ta, if (comptime eq(u8, name, "keys")) .keys else if (comptime eq(u8, name, "values")) .values else .entries);
        if (comptime eq(u8, name, "reverse") or eq(u8, name, "toReversed")) return BinaryViews.taReverse(base, ta, comptime eq(u8, name, "reverse"));
        if (comptime eq(u8, name, "sort") or eq(u8, name, "toSorted")) return taSort(base, ta, args, comptime eq(u8, name, "sort"));
        if (comptime eq(u8, name, "reduce")) return taReduce(base, ta, args);
        inline for (.{ "forEach", "map", "filter", "some", "every", "find", "findIndex" }) |m| if (comptime eq(u8, name, m)) return taIterate(name, base, ta, args);
        fail("unsupported TypedArray method");
    }
};
