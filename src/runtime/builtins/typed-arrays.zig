// Native ArrayBuffer, TypedArray (Int8..Float64), and DataView runtime views.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferTransfer = _zls.ArrayBufferTransfer;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BinaryViewsOps = _zls.BinaryViewsOps;
const BufferBuiltin = _zls.BufferBuiltin;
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
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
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
        if (self.byte_offset > self.storage.data.len or blen > self.storage.data.len - self.byte_offset) {
            return &.{};
        }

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
        if (use_arc) {
            return initObj(self.storage.retain(), self.byte_offset + start * es, log_off, count, self.elem_kind);
        }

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
        if (self.byte_offset > self.storage.data.len or self.byte_len > self.storage.data.len - self.byte_offset) {
            return &.{};
        }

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
        if (!v.isCol()) return null;
        return switch (v.asCol().kind) {
            .bytes => v.asCol().data.bytes.?.slice(),
            .typed_array => v.asCol().data.typed_array.?.byteSlice(),
            .data_view => v.asCol().data.data_view.?.slice(),
            .array_buffer => v.asCol().data.array_buffer.?.sliceBytes(),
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
        if (v.isUndef()) return 0;
        return parseNonNegInt(v, max_val, msg);
    }

    fn arrayBufferNew(args: []const V) V {
        return ArrayBufferTransfer.create(args);
    }

    fn isView(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isCol() and (v.asCol().kind == .bytes or v.asCol().kind == .typed_array or v.asCol().kind == .data_view));
    }

    fn abGetProperty(ab: *const ArrayBufferObj, name: []const u8) V {
        if (eq(u8, name, "byteLength")) {
            return Builtins.size(if (ab.detached) 0 else ab.storage.data.len);
        }

        if (eq(u8, name, "maxByteLength")) {
            return Builtins.size(if (ab.detached) 0 else if (ab.resizable) ab.max_byte_len else ab.storage.data.len);
        }

        if (eq(u8, name, "detached")) return boolean(ab.detached);
        if (eq(u8, name, "resizable")) return boolean(ab.resizable);
        if (eq(u8, name, "slice") or eq(u8, name, "resize") or eq(u8, name, "transfer") or eq(u8, name, "transferToFixedLength")) {
            fail("ArrayBuffer methods require direct calls");
        }

        return .undef;
    }

    fn abMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "slice")) {
            const ab = base.asCol().data.array_buffer.?;
            if (ab.detached) {
                return Flow.throwError("TypeError", "Cannot slice a detached ArrayBuffer");
            }

            const bytes = ab.sliceBytes();
            const start = Builtins.position(Builtins.arg(args, 0), bytes.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), bytes.len, bytes.len, true);
            const copy = allocator.dupe(u8, bytes[@min(start, end)..end]) catch @panic("out of memory");
            return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(copy)));
        }

        if (comptime eq(u8, name, "resize")) return ArrayBufferTransfer.resize(base, args);
        if (comptime eq(u8, name, "transfer")) {
            return ArrayBufferTransfer.transfer(base, args, false);
        }

        if (comptime eq(u8, name, "transferToFixedLength")) {
            return ArrayBufferTransfer.transfer(base, args, true);
        }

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
        if (byte_off % es != 0) {
            return Flow.throwError("RangeError", "Start offset must be a multiple of element size");
        }

        const rem = total - byte_off;
        const len_arg = Builtins.arg(args, 2);
        const elem_len = if (len_arg.isUndef()) blk: {
            if (rem % es != 0) {
                return Flow.throwError("RangeError", "Byte length must be a multiple of element size");
            }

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

        if (src.isCol() and src.asCol().kind == .typed_array) {
            const sta = src.asCol().data.typed_array.?;
            for (0..sta.len) |i| if (!pushMapped(&vals, num(sta.getElem(i)), i, map_fn)) return .undef;
        } else if (src.isCol() and src.asCol().kind == .bytes) {
            for (src.asCol().data.bytes.?.slice(), 0..) |b, i| if (!pushMapped(&vals, num(@floatFromInt(b)), i, map_fn)) return .undef;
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
        if (first.isUndef() or first.isNil()) {
            return Collection.makeTypedArray(TypedArrayObj.createZero(kind, 0));
        }

        if (first.isCol()) {
            if (first.asCol().kind == .array_buffer) {
                return typedFromBuffer(kind, first.asCol().data.array_buffer.?, args);
            }

            if (first.asCol().kind == .typed_array or first.asCol().kind == .bytes or Iterator.canIterate(first))
                return collectIntoTyped(kind, first, null);
        }

        const elem_len = parseNonNegInt(first, BufferBuiltin.max_bytes / TypedArrayObj.elemSize(kind), "Invalid typed array length") orelse return .undef;
        return Collection.makeTypedArray(TypedArrayObj.createZero(kind, elem_len));
    }

    fn typedFrom(comptime kind: TypedArrayObj.ElemKind, args: []const V) V {
        defer Builtins.release(args);

        const src = Builtins.arg(args, 0);
        if (src.isNil() or src.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }

        const ma = Builtins.arg(args, 1);
        const mf: ?Callable = if (ma.isUndef()) null else if (ma.isCall()) ma.asCall() else return Flow.throwError("TypeError", "TypedArray.from mapFn must be a function");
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
        if (eq(u8, name, "byteOffset")) {
            return Builtins.size(if (det) 0 else ta.logical_offset);
        }

        if (eq(u8, name, "BYTES_PER_ELEMENT")) {
            return Builtins.size(TypedArrayObj.elemSize(ta.elem_kind));
        }

        if (eq(u8, name, "buffer")) {
            return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(ta.storage));
        }

        if (Objects.arrayIndex(name)) |idx| {
            if (idx >= ta.len or ta.byteSlice().len == 0) return .undef;
            if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                return BigIntTypedArray.readElemV(ta, idx);
            }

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
        if (Objects.arrayIndex(name)) |idx| {
            if (idx < ta.len) {
                if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                    _ = BigIntTypedArray.writeElemV(ta, idx, value);
                } else ta.setElem(idx, value);
            }
        }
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

        return Collection.makeIterator(arr.asCol(), .values);
    }

    const compareNum = BinaryViewsOps.compareNum;
    const dataViewNew = BinaryViewsOps.dataViewNew;
    const dvGetProperty = BinaryViewsOps.dvGetProperty;
    const dvMethod = BinaryViewsOps.dvMethod;
    const mergeSortNums = BinaryViewsOps.mergeSortNums;
    const taIterate = BinaryViewsOps.taIterate;
    const taJoin = BinaryViewsOps.taJoin;
    const taMethod = BinaryViewsOps.taMethod;
    const taReduce = BinaryViewsOps.taReduce;
    const taReverse = BinaryViewsOps.taReverse;
    const taSearch = BinaryViewsOps.taSearch;
    const taSet = BinaryViewsOps.taSet;
    const taSort = BinaryViewsOps.taSort;
};
