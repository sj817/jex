// Native ArrayBuffer, TypedArray (Int8..Float64), and DataView runtime views.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferTransfer = _zls.ArrayBufferTransfer;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEs2025 = _zls.BufferEs2025;
const BufferExtra = _zls.BufferExtra;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ArrayBufferObj = struct {
    storage: *ByteStorage,
    detached: bool = false,
    resizable: bool = false,
    max_byte_len: usize = 0,

    fn wrap(st: *ByteStorage) *ArrayBufferObj {
        const ab = allocator.create(ArrayBufferObj) catch @panic("out of memory");
        ab.* = .{ .storage = st };
        return ab;
    }
    fn create(len: usize) *ArrayBufferObj {
        return wrap(ByteStorage.alloc(len));
    }
    fn fromStorage(st: *ByteStorage) *ArrayBufferObj {
        const ab = wrap(st.retain());
        ab.detached = st.detached;
        return ab;
    }
    fn deinit(self: *ArrayBufferObj) void {
        self.storage.release();
        allocator.destroy(self);
    }
    fn clone(self: *const ArrayBufferObj) *ArrayBufferObj {
        const ab = wrap(ByteStorage.adopt(allocator.dupe(u8, self.storage.data) catch @panic("out of memory")));
        ab.detached = self.detached;
        ab.resizable = self.resizable;
        ab.max_byte_len = self.max_byte_len;
        return ab;
    }
    fn sliceBytes(self: *const ArrayBufferObj) []u8 {
        return if (self.detached) &.{} else self.storage.data;
    }
};

pub const TypedArrayObj = struct {
    const ElemKind = enum { int8, uint8_clamped, int16, uint16, int32, uint32, float16, float32, float64, bigint64, biguint64 };

    storage: *ByteStorage,
    byte_offset: usize,
    logical_offset: usize = 0,
    len: usize,
    elem_kind: ElemKind,

    fn elemSize(k: ElemKind) usize {
        return ([_]usize{ 1, 1, 2, 2, 4, 4, 2, 4, 8, 8, 8 })[@intFromEnum(k)];
    }
    fn initObj(st: *ByteStorage, byte_off: usize, logical_off: usize, count: usize, kind: ElemKind) *TypedArrayObj {
        const ta = allocator.create(TypedArrayObj) catch @panic("out of memory");
        ta.* = .{ .storage = st, .byte_offset = byte_off, .logical_offset = logical_off, .len = count, .elem_kind = kind };
        return ta;
    }
    fn createZero(kind: ElemKind, count: usize) *TypedArrayObj {
        return initObj(ByteStorage.alloc(count * elemSize(kind)), 0, 0, count, kind);
    }
    fn byteLen(self: *const TypedArrayObj) usize {
        return self.len * elemSize(self.elem_kind);
    }
    fn byteSlice(self: *const TypedArrayObj) []u8 {
        const blen = self.byteLen();
        if (self.byte_offset > self.storage.data.len or blen > self.storage.data.len - self.byte_offset) return &.{};
        return self.storage.data[self.byte_offset..][0..blen];
    }
    fn toUint8Clamp(x: f64) u8 {
        if (std.math.isNan(x) or x <= 0.0) return 0;
        if (x >= 255.0) return 255;
        const f = @floor(x);
        if (f + 0.5 < x) return @intFromFloat(f + 1.0);
        if (x < f + 0.5) return @intFromFloat(f);
        const fi: u8 = @intFromFloat(f);
        return if ((fi & 1) != 0) fi + 1 else fi;
    }
    fn readAt(kind: ElemKind, s: []const u8, off: usize, end: std.builtin.Endian) f64 {
        return switch (kind) {
            .int8 => @floatFromInt(@as(i8, @bitCast(s[off]))),
            .uint8_clamped => @floatFromInt(s[off]),
            .int16 => @floatFromInt(std.mem.readInt(i16, s[off..][0..2], end)),
            .uint16 => @floatFromInt(std.mem.readInt(u16, s[off..][0..2], end)),
            .int32 => @floatFromInt(std.mem.readInt(i32, s[off..][0..4], end)),
            .uint32 => @floatFromInt(std.mem.readInt(u32, s[off..][0..4], end)),
            .float16 => @as(f64, @as(f16, @bitCast(std.mem.readInt(u16, s[off..][0..2], end)))),
            .float32 => @as(f64, @as(f32, @bitCast(std.mem.readInt(u32, s[off..][0..4], end)))),
            .float64 => @bitCast(std.mem.readInt(u64, s[off..][0..8], end)),
            .bigint64, .biguint64 => unreachable,
        };
    }
    fn writeAt(kind: ElemKind, s: []u8, off: usize, x: f64, end: std.builtin.Endian) void {
        switch (kind) {
            .int8 => s[off] = @truncate(NumberBuiltin.toUint32(x)),
            .uint8_clamped => s[off] = toUint8Clamp(x),
            .int16, .uint16 => std.mem.writeInt(u16, s[off..][0..2], @truncate(NumberBuiltin.toUint32(x)), end),
            .int32, .uint32 => std.mem.writeInt(u32, s[off..][0..4], NumberBuiltin.toUint32(x), end),
            .float16 => std.mem.writeInt(u16, s[off..][0..2], @bitCast(@as(f16, @floatCast(x))), end),
            .float32 => std.mem.writeInt(u32, s[off..][0..4], @bitCast(@as(f32, @floatCast(x))), end),
            .float64 => std.mem.writeInt(u64, s[off..][0..8], @bitCast(x), end),
            .bigint64, .biguint64 => unreachable,
        }
    }
    fn getElem(self: *const TypedArrayObj, idx: usize) f64 {
        const s = self.byteSlice();
        const es = elemSize(self.elem_kind);
        return if (idx * es + es <= s.len) readAt(self.elem_kind, s, idx * es, .little) else std.math.nan(f64);
    }
    fn writeNumber(self: *TypedArrayObj, idx: usize, x: f64) void {
        const s = self.byteSlice();
        const es = elemSize(self.elem_kind);
        if (idx * es + es <= s.len) writeAt(self.elem_kind, s, idx * es, x, .little);
    }
    fn setElem(self: *TypedArrayObj, idx: usize, v: V) void {
        self.writeNumber(idx, NumberBuiltin.toNumber(v));
    }
    fn subview(self: *const TypedArrayObj, start: usize, end: usize) *TypedArrayObj {
        const count = end -| start;
        const es = elemSize(self.elem_kind);
        const log_off = self.logical_offset + start * es;
        if (use_arc) return initObj(self.storage.retain(), self.byte_offset + start * es, log_off, count, self.elem_kind);
        const raw = allocator.dupe(u8, self.byteSlice()[start * es ..][0 .. count * es]) catch @panic("out of memory");
        return initObj(ByteStorage.adopt(raw), 0, log_off, count, self.elem_kind);
    }
    fn deinit(self: *TypedArrayObj) void {
        self.storage.release();
        allocator.destroy(self);
    }
    fn clone(self: *const TypedArrayObj) *TypedArrayObj {
        const raw = allocator.dupe(u8, self.byteSlice()) catch @panic("out of memory");
        return initObj(ByteStorage.adopt(raw), 0, self.logical_offset, self.len, self.elem_kind);
    }
};

pub const DataViewObj = struct {
    storage: *ByteStorage,
    byte_offset: usize,
    logical_offset: usize = 0,
    byte_len: usize,

    fn initObj(st: *ByteStorage, byte_off: usize, logical_off: usize, byte_len: usize) *DataViewObj {
        const dv = allocator.create(DataViewObj) catch @panic("out of memory");
        dv.* = .{ .storage = st, .byte_offset = byte_off, .logical_offset = logical_off, .byte_len = byte_len };
        return dv;
    }
    fn slice(self: *const DataViewObj) []u8 {
        if (self.byte_offset > self.storage.data.len or self.byte_len > self.storage.data.len - self.byte_offset) return &.{};
        return self.storage.data[self.byte_offset..][0..self.byte_len];
    }
    fn deinit(self: *DataViewObj) void {
        self.storage.release();
        allocator.destroy(self);
    }
    fn clone(self: *const DataViewObj) *DataViewObj {
        const raw = allocator.dupe(u8, self.slice()) catch @panic("out of memory");
        return initObj(ByteStorage.adopt(raw), 0, self.logical_offset, raw.len);
    }
};

pub const BinaryViews = struct {
    const eq = std.mem.eql;
    const dv_suffixes = [_][]const u8{ "Int8", "Uint8", "Int16", "Uint16", "Int32", "Uint32", "Float16", "Float32", "Float64" };
    const dv_kinds = [_]TypedArrayObj.ElemKind{ .int8, .uint8_clamped, .int16, .uint16, .int32, .uint32, .float16, .float32, .float64 };

    fn extractBytes(v: V) ?[]const u8 {
        if (v != .collection) return null;
        return switch (v.collection.kind) {
            .bytes => v.collection.data.bytes.?.slice(),
            .typed_array => v.collection.data.typed_array.?.byteSlice(),
            .data_view => v.collection.data.data_view.?.slice(),
            .array_buffer => v.collection.data.array_buffer.?.sliceBytes(),
            else => null,
        };
    }
    fn parseNonNegInt(v: V, max_val: usize, msg: []const u8) ?usize {
        const raw = NumberBuiltin.toNumber(v);
        const n = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
        if (!std.math.isFinite(n) or n < 0 or n > @as(f64, @floatFromInt(max_val))) {
            _ = Flow.throwError("RangeError", msg);
            return null;
        }
        return @intFromFloat(n);
    }
    fn parseOptInt(v: V, max_val: usize, msg: []const u8) ?usize {
        if (v == .undef) return 0;
        return parseNonNegInt(v, max_val, msg);
    }
    fn arrayBufferNew(args: []const V) V {
        return ArrayBufferTransfer.create(args);
    }
    fn isView(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .collection and (v.collection.kind == .bytes or v.collection.kind == .typed_array or v.collection.kind == .data_view));
    }
    fn abGetProperty(ab: *const ArrayBufferObj, name: []const u8) V {
        if (eq(u8, name, "byteLength")) return Builtins.size(if (ab.detached) 0 else ab.storage.data.len);
        if (eq(u8, name, "maxByteLength")) return Builtins.size(if (ab.detached) 0 else if (ab.resizable) ab.max_byte_len else ab.storage.data.len);
        if (eq(u8, name, "detached")) return boolean(ab.detached);
        if (eq(u8, name, "resizable")) return boolean(ab.resizable);
        if (eq(u8, name, "slice") or eq(u8, name, "resize") or eq(u8, name, "transfer") or eq(u8, name, "transferToFixedLength")) fail("ArrayBuffer methods require direct calls");
        return .undef;
    }
    fn abMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "slice")) {
            const ab = base.collection.data.array_buffer.?;
            if (ab.detached) return Flow.throwError("TypeError", "Cannot slice a detached ArrayBuffer");
            const bytes = ab.sliceBytes();
            const start = Builtins.position(Builtins.arg(args, 0), bytes.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), bytes.len, bytes.len, true);
            const copy = allocator.dupe(u8, bytes[@min(start, end)..end]) catch @panic("out of memory");
            return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(copy)));
        }
        if (comptime eq(u8, name, "resize")) return ArrayBufferTransfer.resize(base, args);
        if (comptime eq(u8, name, "transfer")) return ArrayBufferTransfer.transfer(base, args, false);
        if (comptime eq(u8, name, "transferToFixedLength")) return ArrayBufferTransfer.transfer(base, args, true);
        fail("unsupported ArrayBuffer method");
    }
    fn viewStorage(ab: *ArrayBufferObj, byte_off: usize, byte_len: usize) struct { st: *ByteStorage, off: usize } {
        if (use_arc) return .{ .st = ab.storage.retain(), .off = byte_off };
        return .{ .st = ByteStorage.adopt(allocator.dupe(u8, ab.storage.data[byte_off..][0..byte_len]) catch @panic("out of memory")), .off = 0 };
    }
    fn typedFromBuffer(kind: TypedArrayObj.ElemKind, ab: *ArrayBufferObj, args: []const V) V {
        const es = TypedArrayObj.elemSize(kind);
        const total = ab.storage.data.len;
        const byte_off = parseOptInt(Builtins.arg(args, 1), total, "Start offset is outside the bounds of the buffer") orelse return .undef;
        if (byte_off % es != 0) return Flow.throwError("RangeError", "Start offset must be a multiple of element size");
        const rem = total - byte_off;
        const len_arg = Builtins.arg(args, 2);
        const elem_len = if (len_arg == .undef) blk: {
            if (rem % es != 0) return Flow.throwError("RangeError", "Byte length must be a multiple of element size");
            break :blk rem / es;
        } else parseNonNegInt(len_arg, rem / es, "Invalid typed array length") orelse return .undef;
        const vs = viewStorage(ab, byte_off, elem_len * es);
        return Collection.makeTypedArray(TypedArrayObj.initObj(vs.st, vs.off, byte_off, elem_len, kind));
    }
    fn pushMapped(vals: *std.ArrayList(f64), item: V, idx: usize, map_fn: ?Callable) bool {
        if (map_fn) |cb| {
            const mapped = cb.callback(&.{ item, Builtins.size(idx) });
            defer mapped.drop();
            if (pending != null) return false;
            vals.append(allocator, NumberBuiltin.toNumber(mapped)) catch @panic("out of memory");
        } else vals.append(allocator, NumberBuiltin.toNumber(item)) catch @panic("out of memory");
        return true;
    }
    fn collectIntoTyped(kind: TypedArrayObj.ElemKind, src: V, map_fn: ?Callable) V {
        var vals: std.ArrayList(f64) = .empty;
        defer vals.deinit(allocator);
        if (src == .collection and src.collection.kind == .typed_array) {
            const sta = src.collection.data.typed_array.?;
            for (0..sta.len) |i| if (!pushMapped(&vals, num(sta.getElem(i)), i, map_fn)) return .undef;
        } else if (src == .collection and src.collection.kind == .bytes) {
            for (src.collection.data.bytes.?.slice(), 0..) |b, i| if (!pushMapped(&vals, num(@floatFromInt(b)), i, map_fn)) return .undef;
        } else if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            var idx: usize = 0;
            while (iter.next()) |item| : (idx += 1) {
                defer item.drop();
                if (!pushMapped(&vals, item, idx, map_fn)) return .undef;
            }
        }
        const ta = TypedArrayObj.createZero(kind, vals.items.len);
        for (vals.items, 0..) |x, i| ta.writeNumber(i, x);
        return Collection.makeTypedArray(ta);
    }
    fn typedNew(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first == .undef or first == .nil) return Collection.makeTypedArray(TypedArrayObj.createZero(kind, 0));
        if (first == .collection) {
            if (first.collection.kind == .array_buffer) return typedFromBuffer(kind, first.collection.data.array_buffer.?, args);
            if (first.collection.kind == .typed_array or first.collection.kind == .bytes or Iterator.canIterate(first))
                return collectIntoTyped(kind, first, null);
        }
        const elem_len = parseNonNegInt(first, BufferBuiltin.max_bytes / TypedArrayObj.elemSize(kind), "Invalid typed array length") orelse return .undef;
        return Collection.makeTypedArray(TypedArrayObj.createZero(kind, elem_len));
    }
    fn typedFrom(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src == .nil or src == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const ma = Builtins.arg(args, 1);
        const mf: ?Callable = if (ma == .undef) null else if (ma == .callable) ma.callable else return Flow.throwError("TypeError", "TypedArray.from mapFn must be a function");
        return collectIntoTyped(kind, src, mf);
    }
    fn typedOf(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        defer Builtins.release(args);
        const ta = TypedArrayObj.createZero(kind, args.len);
        for (args, 0..) |v, i| ta.setElem(i, v);
        return Collection.makeTypedArray(ta);
    }
    fn taGetProperty(ta: *const TypedArrayObj, name: []const u8) V {
        const det = ta.storage.detached;
        if (eq(u8, name, "length")) return Builtins.size(if (det) 0 else ta.len);
        if (eq(u8, name, "byteLength")) return Builtins.size(if (det) 0 else ta.byteLen());
        if (eq(u8, name, "byteOffset")) return Builtins.size(if (det) 0 else ta.logical_offset);
        if (eq(u8, name, "BYTES_PER_ELEMENT")) return Builtins.size(TypedArrayObj.elemSize(ta.elem_kind));
        if (eq(u8, name, "buffer")) return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(ta.storage));
        if (Objects.arrayIndex(name)) |idx| {
            if (idx >= ta.len or ta.byteSlice().len == 0) return .undef;
            if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) return BigIntTypedArray.readElemV(ta, idx);
            return num(ta.getElem(idx));
        }
        const members = [_][]const u8{
            "at",       "subarray",    "slice",     "set",      "fill",       "includes",
            "indexOf",  "lastIndexOf", "join",      "toString", "keys",       "values",
            "entries",  "forEach",     "map",       "filter",   "reduce",     "some",
            "every",    "find",        "findIndex", "reverse",  "toReversed", "sort",
            "toSorted", "copyWithin",
        };
        for (members) |m| if (eq(u8, name, m)) fail("TypedArray methods require direct calls");
        return .undef;
    }
    fn taSetProperty(ta: *TypedArrayObj, name: []const u8, value: V) void {
        if (Objects.arrayIndex(name)) |idx| if (idx < ta.len) {
            if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                _ = BigIntTypedArray.writeElemV(ta, idx, value);
            } else ta.setElem(idx, value);
        };
    }
    fn taMakeIter(ta: *const TypedArrayObj, mode: IterMode) V {
        var pack: Pack = .{};
        defer pack.free();
        for (0..ta.len) |i| pack.add(switch (mode) {
            .keys => Builtins.size(i),
            .values => num(ta.getElem(i)),
            .entries => Collection.make(true, &.{ Builtins.size(i), num(ta.getElem(i)) }),
        });
        const arr = Collection.make(true, pack.values.items);
        defer arr.drop();
        return Collection.makeIterator(arr.collection, .values);
    }
    fn taJoin(ta: *const TypedArrayObj, sep_arg: V) V {
        const owned: ?[]u8 = if (sep_arg == .undef) null else RtHelpers.toWebString(sep_arg);
        defer if (owned) |s| allocator.free(s);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (0..ta.len) |i| {
            if (i > 0) out.appendSlice(allocator, owned orelse ",") catch @panic("out of memory");
            var nbuf: [64]u8 = undefined;
            out.appendSlice(allocator, Builtins.asText(num(ta.getElem(i)), &nbuf)) catch @panic("out of memory");
        }
        return if (out.items.len == 0) str("") else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn taSearch(comptime name: []const u8, ta: *const TypedArrayObj, args: []const V) V {
        const needle = Builtins.arg(args, 0);
        const is_inc = comptime eq(u8, name, "includes");
        if (needle != .num or ta.len == 0) return if (is_inc) boolean(false) else num(-1);
        const target = needle.num;
        if (comptime eq(u8, name, "lastIndexOf")) {
            if (std.math.isNan(target)) return num(-1);
            const lim: f64 = @floatFromInt(ta.len);
            const raw = if (args.len < 2) lim - 1.0 else NumberBuiltin.toNumber(args[1]);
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
            if (if (target_nan) std.math.isNan(x) else x == target) return if (is_inc) boolean(true) else Builtins.size(i);
        }
        return if (is_inc) boolean(false) else num(-1);
    }
    fn taSet(ta: *TypedArrayObj, args: []const V) V {
        if (!use_arc) fail("TypedArray mutation requires ARC");
        const src = Builtins.arg(args, 0);
        const off = parseOptInt(Builtins.arg(args, 1), ta.len, "Offset is out of bounds") orelse return .undef;
        if (src != .collection) return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        const c = src.collection;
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
            const tmp: ?[]u8 = if (c.data.bytes.?.storage == ta.storage) allocator.dupe(u8, sb) catch @panic("out of memory") else null;
            defer if (tmp) |buf| allocator.free(buf);
            for (tmp orelse sb, 0..) |b, i| ta.writeNumber(off + i, @floatFromInt(b));
            return .undef;
        }
        if (c.kind != .array) return Flow.throwError("TypeError", "set source must be an array or TypedArray");
        if (c.items.len > cap) return Flow.throwError("RangeError", "Offset is out of bounds");
        for (c.items, 0..) |item, i| ta.setElem(off + i, item);
        return .undef;
    }
    fn taReduce(base: V, ta: *const TypedArrayObj, args: []const V) V {
        const cb_v = Builtins.arg(args, 0);
        if (cb_v != .callable) return Flow.throwError("TypeError", "TypedArray callback must be a function");
        var start: usize = 0;
        var acc: V = .undef;
        if (args.len > 1) acc = args[1].read() else {
            if (ta.len == 0) return Flow.throwError("TypeError", "Reduce of empty typed array with no initial value");
            acc = num(ta.getElem(0));
            start = 1;
        }
        for (start..ta.len) |i| {
            acc.replace(cb_v.callable.callback(&.{ acc, num(ta.getElem(i)), Builtins.size(i), base }));
            if (pending != null) {
                acc.drop();
                return .undef;
            }
        }
        return acc;
    }
    fn taIterate(comptime name: []const u8, base: V, ta: *const TypedArrayObj, args: []const V) V {
        const cb_v = Builtins.arg(args, 0);
        if (cb_v != .callable) return Flow.throwError("TypeError", "TypedArray callback must be a function");
        var kept: std.ArrayList(f64) = .empty;
        defer kept.deinit(allocator);
        for (0..ta.len) |i| {
            const x = ta.getElem(i);
            const res = cb_v.callable.callback(&.{ num(x), Builtins.size(i), base });
            if (pending != null) {
                res.drop();
                return .undef;
            }
            if (comptime eq(u8, name, "forEach")) res.drop() else if (comptime eq(u8, name, "map")) {
                defer res.drop();
                kept.append(allocator, NumberBuiltin.toNumber(res)) catch @panic("out of memory");
            } else if (comptime eq(u8, name, "filter")) {
                if (res.truth()) kept.append(allocator, x) catch @panic("out of memory");
            } else if (comptime eq(u8, name, "every")) {
                if (!res.truth()) return boolean(false);
            } else if (res.truth()) return if (comptime eq(u8, name, "some")) boolean(true) else if (comptime eq(u8, name, "find")) num(x) else Builtins.size(i);
        }
        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) {
            const out = TypedArrayObj.createZero(ta.elem_kind, kept.items.len);
            for (kept.items, 0..) |x, i| out.writeNumber(i, x);
            return Collection.makeTypedArray(out);
        }
        return if (comptime eq(u8, name, "some")) boolean(false) else if (comptime eq(u8, name, "every")) boolean(true) else if (comptime eq(u8, name, "findIndex")) num(-1) else .undef;
    }
    fn compareNum(x: f64, y: f64, cmp: ?Callable) ?i8 {
        if (cmp) |cb| {
            const res = cb.callback(&.{ num(x), num(y) });
            defer res.drop();
            if (pending != null) return null;
            const n = NumberBuiltin.toNumber(res);
            return if (n < 0) -1 else if (n > 0) 1 else 0;
        }
        const xn = std.math.isNan(x);
        const yn = std.math.isNan(y);
        if (xn or yn) return if (xn and yn) 0 else if (xn) 1 else -1;
        if (x != y) return if (x < y) -1 else 1;
        return if (x == 0 and std.math.signbit(x) != std.math.signbit(y)) (if (std.math.signbit(x)) -1 else 1) else 0;
    }
    fn mergeSortNums(items: []f64, tmp: []f64, cmp: ?Callable) bool {
        if (items.len <= 1) return true;
        const mid = items.len / 2;
        if (!mergeSortNums(items[0..mid], tmp[0..mid], cmp) or !mergeSortNums(items[mid..], tmp[mid..], cmp)) return false;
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
        const cmp: ?Callable = if (cmp_arg == .undef) null else if (cmp_arg == .callable) cmp_arg.callable else return Flow.throwError("TypeError", "The comparison function must be either a function or undefined");
        const buf = allocator.alloc(f64, ta.len * 2) catch @panic("out of memory");
        defer allocator.free(buf);
        const vals = buf[0..ta.len];
        for (0..ta.len) |i| vals[i] = ta.getElem(i);
        if (!mergeSortNums(vals, buf[ta.len..], cmp)) return .undef;
        const dst = if (in_place) ta else TypedArrayObj.createZero(ta.elem_kind, ta.len);
        for (vals, 0..) |x, i| dst.writeNumber(i, x);
        return if (in_place) base.read() else Collection.makeTypedArray(dst);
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
        return if (in_place) base.read() else Collection.makeTypedArray(dst);
    }
    fn taMethod(comptime name: []const u8, base: V, args: []const V) V {
        const ta = base.collection.data.typed_array.?;
        if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) return BigIntTypedArray.method(name, base, ta, args);
        if (comptime eq(u8, name, "at")) return if (Builtins.at(Builtins.arg(args, 0), ta.len)) |idx| num(ta.getElem(idx)) else .undef;
        if (comptime eq(u8, name, "subarray") or eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), ta.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), ta.len, ta.len, true);
            if (comptime eq(u8, name, "subarray")) return Collection.makeTypedArray(ta.subview(start, end));
            const count = end -| start;
            const es = TypedArrayObj.elemSize(ta.elem_kind);
            const bs = ta.byteSlice();
            const raw = if (bs.len >= (start + count) * es) allocator.dupe(u8, bs[start * es ..][0 .. count * es]) catch @panic("out of memory") else allocator.alloc(u8, 0) catch @panic("out of memory");
            return Collection.makeTypedArray(TypedArrayObj.initObj(ByteStorage.adopt(raw), 0, 0, raw.len / es, ta.elem_kind));
        }
        if (comptime eq(u8, name, "set")) return taSet(ta, args);
        if (comptime eq(u8, name, "copyWithin")) return BufferEs2025.taCopyWithin(base, ta, args);
        if (comptime eq(u8, name, "fill")) {
            if (!use_arc) fail("TypedArray mutation requires ARC");
            const val = NumberBuiltin.toNumber(Builtins.arg(args, 0));
            const start = Builtins.position(Builtins.arg(args, 1), ta.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 2), ta.len, ta.len, true);
            for (start..@max(start, end)) |i| ta.writeNumber(i, val);
            return base.read();
        }
        if (comptime eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf")) return taSearch(name, ta, args);
        if (comptime eq(u8, name, "join") or eq(u8, name, "toString")) return taJoin(ta, if (comptime eq(u8, name, "join")) Builtins.arg(args, 0) else .undef);
        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries"))
            return taMakeIter(ta, if (comptime eq(u8, name, "keys")) .keys else if (comptime eq(u8, name, "values")) .values else .entries);
        if (comptime eq(u8, name, "reverse") or eq(u8, name, "toReversed")) return taReverse(base, ta, comptime eq(u8, name, "reverse"));
        if (comptime eq(u8, name, "sort") or eq(u8, name, "toSorted")) return taSort(base, ta, args, comptime eq(u8, name, "sort"));
        if (comptime eq(u8, name, "reduce")) return taReduce(base, ta, args);
        inline for (.{ "forEach", "map", "filter", "some", "every", "find", "findIndex" }) |m| if (comptime eq(u8, name, m)) return taIterate(name, base, ta, args);
        fail("unsupported TypedArray method");
    }
    fn dataViewNew(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first != .collection or first.collection.kind != .array_buffer)
            return Flow.throwError("TypeError", "First argument to DataView constructor must be an ArrayBuffer");
        const ab = first.collection.data.array_buffer.?;
        const total = ab.storage.data.len;
        const byte_off = parseOptInt(Builtins.arg(args, 1), total, "Start offset is outside the bounds of the buffer") orelse return .undef;
        const len_arg = Builtins.arg(args, 2);
        const byte_len = if (len_arg == .undef) total - byte_off else parseNonNegInt(len_arg, total - byte_off, "Invalid DataView length") orelse return .undef;
        const vs = viewStorage(ab, byte_off, byte_len);
        return Collection.makeDataView(DataViewObj.initObj(vs.st, vs.off, byte_off, byte_len));
    }
    fn dvGetProperty(dv: *const DataViewObj, name: []const u8) V {
        const det = dv.storage.detached;
        if (eq(u8, name, "buffer")) return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(dv.storage));
        if (eq(u8, name, "byteLength")) return Builtins.size(if (det) 0 else dv.byte_len);
        if (eq(u8, name, "byteOffset")) return Builtins.size(if (det) 0 else dv.logical_offset);
        if (name.len > 3 and (eq(u8, name[0..3], "get") or eq(u8, name[0..3], "set"))) {
            for (dv_suffixes) |suf| if (eq(u8, name[3..], suf)) fail("DataView methods require direct calls");
            if (eq(u8, name[3..], "BigInt64") or eq(u8, name[3..], "BigUint64")) fail("DataView methods require direct calls");
        }
        return .undef;
    }
    fn dvMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (BufferExtra.dvBigIntMethod(name, base, args)) |res| return res;
        inline for (dv_suffixes, dv_kinds) |suf, kind| {
            if (comptime eq(u8, name, "get" ++ suf) or eq(u8, name, "set" ++ suf)) {
                const s = base.collection.data.data_view.?.slice();
                const width = TypedArrayObj.elemSize(kind);
                if (s.len < width) return Flow.throwError("RangeError", "Offset is outside the bounds of the DataView");
                const off = parseOptInt(Builtins.arg(args, 0), s.len - width, "Offset is outside the bounds of the DataView") orelse return .undef;
                if (comptime name[0] == 'g') {
                    const end: std.builtin.Endian = if (width > 1 and Builtins.arg(args, 1).truthy()) .little else .big;
                    return num(TypedArrayObj.readAt(kind, s, off, end));
                }
                if (!use_arc) fail("DataView mutation requires ARC");
                const wkind: TypedArrayObj.ElemKind = if (kind == .uint8_clamped) .int8 else kind;
                const end: std.builtin.Endian = if (width > 1 and Builtins.arg(args, 2).truthy()) .little else .big;
                TypedArrayObj.writeAt(wkind, s, off, NumberBuiltin.toNumber(Builtins.arg(args, 1)), end);
                return .undef;
            }
        }
        fail("unsupported DataView method");
    }
};
