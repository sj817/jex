// DataView constructor, property getters, and read/write methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BufferExtra = _zls.BufferExtra;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DataViewObj = _zls.DataViewObj;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
// @jex-zls:end
pub const DataViewOps = struct {
    const viewStorage = BinaryViews.viewStorage;
    const parseNonNegInt = BinaryViews.parseNonNegInt;
    const dv_kinds = BinaryViews.dv_kinds;
    const eq = std.mem.eql;
    const parseOptInt = BinaryViews.parseOptInt;
    const dv_suffixes = BinaryViews.dv_suffixes;
    fn dataViewNew(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (!first.isCol() or first.asCol().kind != .array_buffer)
            return Flow.throwError(
                "TypeError",
                "First argument to DataView constructor must be an ArrayBuffer",
            );
        const ab = first.asCol().data.array_buffer.?;
        const total = ab.storage.data.len;
        const byte_off = parseOptInt(
            Builtins.arg(args, 1),
            total,
            "Start offset is outside the bounds of the buffer",
        ) orelse
            return .undef;
        const len_arg = Builtins.arg(args, 2);
        const byte_len =
            if (len_arg.isUndef())
                total - byte_off
            else
                parseNonNegInt(len_arg, total - byte_off, "Invalid DataView length") orelse return .undef;
        const vs = viewStorage(ab, byte_off, byte_len);
        return Collection.makeDataView(DataViewObj.initObj(vs.st, vs.off, byte_off, byte_len));
    }

    fn dvGetProperty(dv: *const DataViewObj, name: []const u8) V {
        const det = dv.storage.detached;
        if (eq(u8, name, "buffer")) {
            return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(dv.storage));
        }

        if (eq(u8, name, "byteLength")) {
            return Builtins.size(if (det) 0 else dv.byte_len);
        }
        if (eq(u8, name, "byteOffset")) {
            return Builtins.size(if (det) 0 else dv.logical_offset);
        }

        if (name.len > 3 and (eq(u8, name[0..3], "get") or eq(u8, name[0..3], "set"))) {
            for (dv_suffixes) |suf| if (eq(u8, name[3..], suf)) fail("DataView methods require direct calls");
            if (eq(u8, name[3..], "BigInt64") or eq(u8, name[3..], "BigUint64")) {
                fail("DataView methods require direct calls");
            }
        }

        return .undef;
    }

    fn dvMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (BufferExtra.dvBigIntMethod(name, base, args)) |res| return res;
        inline for (dv_suffixes, dv_kinds) |suf, kind| {
            if (comptime eq(u8, name, "get" ++ suf) or eq(u8, name, "set" ++ suf)) {
                const s = base.asCol().data.data_view.?.slice();
                const width = TypedArrayObj.elemSize(kind);
                if (s.len < width) {
                    return Flow.throwError("RangeError", "Offset is outside the bounds of the DataView");
                }

                const off = parseOptInt(
                    Builtins.arg(args, 0),
                    s.len - width,
                    "Offset is outside the bounds of the DataView",
                ) orelse
                    return .undef;
                if (comptime name[0] == 'g') {
                    const end: std.builtin.Endian =
                        if (width > 1 and Builtins.arg(args, 1).truthy())
                            .little
                        else
                            .big;
                    return num(TypedArrayObj.readAt(kind, s, off, end));
                }

                if (!use_arc) fail("DataView mutation requires ARC");
                const wkind: TypedArrayObj.ElemKind =
                    if (kind == .uint8_clamped)
                        .int8
                    else
                        kind;
                const end: std.builtin.Endian =
                    if (width > 1 and Builtins.arg(args, 2).truthy())
                        .little
                    else
                        .big;
                TypedArrayObj.writeAt(wkind, s, off, NumberBuiltin.toNumber(Builtins.arg(args, 1)), end);
                return .undef;
            }
        }

        fail("unsupported DataView method");
    }
};
