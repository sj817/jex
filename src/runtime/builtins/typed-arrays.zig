// Native ArrayBuffer, TypedArray (Int8..Float64), and DataView runtime views.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ByteStorage = _zls.ByteStorage;
const NumberBuiltin = _zls.NumberBuiltin;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ArrayBufferObj = struct {
    storage: *ByteStorage,
    detached: bool = false,
    resizable: bool = false,
    is_shared: bool = false,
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
        const copy = allocator.dupe(u8, self.storage.data) catch @panic("out of memory");
        const ab = wrap(ByteStorage.adopt(copy));
        ab.detached = self.detached;
        ab.resizable = self.resizable;
        ab.is_shared = self.is_shared;
        ab.max_byte_len = self.max_byte_len;
        return ab;
    }

    fn sliceBytes(self: *const ArrayBufferObj) []u8 {
        return if (self.detached) &.{} else self.storage.data;
    }
};

pub const TypedArrayObj = struct {
    const ElemKind = enum {
        int8,
        uint8_clamped,
        int16,
        uint16,
        int32,
        uint32,
        float16,
        float32,
        float64,
        bigint64,
        biguint64,
    };

    storage: *ByteStorage,
    byte_offset: usize,
    logical_offset: usize = 0,
    len: usize,
    elem_kind: ElemKind,

    fn elemSize(k: ElemKind) usize {
        return ([_]usize{ 1, 1, 2, 2, 4, 4, 2, 4, 8, 8, 8 })[@intFromEnum(k)];
    }

    fn initObj(
        st: *ByteStorage,
        byte_off: usize,
        logical_off: usize,
        count: usize,
        kind: ElemKind,
    ) *TypedArrayObj {
        const ta = allocator.create(TypedArrayObj) catch @panic("out of memory");
        ta.* = .{
            .storage = st,
            .byte_offset = byte_off,
            .logical_offset = logical_off,
            .len = count,
            .elem_kind = kind,
        };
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
        if ((fi & 1) != 0) {
            return fi + 1;
        } else {
            return fi;
        }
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
            .int16, .uint16 => std.mem.writeInt(
                u16,
                s[off..][0..2],
                @truncate(NumberBuiltin.toUint32(x)),
                end,
            ),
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
        if (idx * es + es <= s.len) {
            return readAt(self.elem_kind, s, idx * es, .little);
        } else {
            return std.math.nan(f64);
        }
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
            return initObj(
                self.storage.retain(),
                self.byte_offset + start * es,
                log_off,
                count,
                self.elem_kind,
            );
        }

        const raw = allocator.dupe(u8, self.byteSlice()[start * es ..][0 .. count * es]) catch
            @panic("out of memory");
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
        dv.* = .{
            .storage = st,
            .byte_offset = byte_off,
            .logical_offset = logical_off,
            .byte_len = byte_len,
        };
        return dv;
    }

    fn slice(self: *const DataViewObj) []u8 {
        if (self.byte_offset > self.storage.data.len or
            self.byte_len > self.storage.data.len - self.byte_offset)
        {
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
