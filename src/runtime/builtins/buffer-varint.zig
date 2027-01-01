// Variable-width Buffer integer read/write, lowercase Uint aliases, and encoding slice/write shortcuts.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const BufferOps = _zls.BufferOps;
const Builtins = _zls.Builtins;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const BufferVarInt = struct {
    const eq = std.mem.eql;
    const pool_size: f64 = 65536.0;

    fn isEncoding(args: []const V) V {
        defer Builtins.release(args);

        return boolean(args.len > 0 and args[0].isStr() and BufferBuiltin.parseEncoding(args[0]) != null);
    }

    fn bufOf(args: []const V) V {
        defer Builtins.release(args);

        const out = allocator.alloc(u8, args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| out[i] = BufferBuiltin.toByte(v);
        return BufferBuiltin.makeFromRaw(out, true);
    }

    fn checkIntInRange(v: V, lo: i64, hi: i64, msg: []const u8) ?i64 {
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
            return null;
        }

        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < @as(
            f64,
            @floatFromInt(lo),
        ) or x > @as(f64, @floatFromInt(hi))) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", msg);
            return null;
        }

        return if (x == 0.0)
            0
        else
            @as(i64, @intFromFloat(x));
    }

    fn checkVarBounds(off_v: V, len_v: V, buf_len: usize) ?struct { off: usize, width: usize } {
        const width_i = checkIntInRange(
            len_v,
            1,
            6,
            "The value of \"byteLength\" is out of range",
        ) orelse return null;
        const width: usize = @intCast(width_i);
        if (!off_v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"offset\" argument must be of type number",
            );
            return null;
        }

        if (width > buf_len) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"offset\" is out of range",
            );
            return null;
        }

        const off_i = checkIntInRange(
            off_v,
            0,
            @intCast(buf_len - width),
            "The value of \"offset\" is out of range",
        ) orelse return null;
        return .{ .off = @intCast(off_i), .width = width };
    }

    fn readVarInt(comptime is_signed: bool, comptime is_be: bool, slice: []u8, args: []const V) V {
        const b = checkVarBounds(
            Builtins.arg(args, 0),
            Builtins.arg(args, 1),
            slice.len,
        ) orelse return .undef;
        var raw: u64 = 0;
        if (comptime is_be) {
            for (0..b.width) |i| raw = (raw << 8) | @as(u64, slice[b.off + i]);
        } else {
            for (0..b.width) |i| raw |= @as(u64, slice[b.off + i]) << @as(u6, @intCast(i * 8));
        }

        if (comptime is_signed) {
            const shift: u6 = @intCast(64 - b.width * 8);
            const signed_val: i64 = @as(i64, @bitCast(raw << shift)) >> shift;
            return num(@floatFromInt(signed_val));
        }

        return num(@floatFromInt(raw));
    }

    fn writeVarInt(comptime is_signed: bool, comptime is_be: bool, slice: []u8, args: []const V) V {
        if (!use_arc) fail("buffer mutation requires ARC");
        const b = checkVarBounds(
            Builtins.arg(args, 1),
            Builtins.arg(args, 2),
            slice.len,
        ) orelse return .undef;
        const bits: u6 = @intCast(b.width * 8);
        const lo: i64 = if (comptime is_signed) -(@as(i64, 1) << (bits - 1)) else 0;
        const hi: i64 = if (comptime is_signed)
            (@as(i64, 1) << (bits - 1)) - 1
        else
            (@as(i64, 1) << bits) - 1;
        const val = checkIntInRange(
            Builtins.arg(args, 0),
            lo,
            hi,
            "The value of \"value\" is out of range",
        ) orelse return .undef;
        const raw: u64 = @bitCast(val);
        if (comptime is_be) {
            for (0..b.width) |i| {
                const shift: u6 = @intCast((b.width - 1 - i) * 8);
                slice[b.off + i] = @truncate(raw >> shift);
            }
        } else {
            for (0..b.width) |i| {
                const shift: u6 = @intCast(i * 8);
                slice[b.off + i] = @truncate(raw >> shift);
            }
        }

        return Builtins.size(b.off + b.width);
    }

    fn sliceEncoded(slice: []u8, args: []const V, enc: BufferEncoding) V {
        const start = Builtins.position(Builtins.arg(args, 0), slice.len, 0, true);
        const end = Builtins.position(Builtins.arg(args, 1), slice.len, slice.len, true);
        return BufferBuiltin.decodeBytes(slice[@min(start, end)..end], enc);
    }

    fn method(comptime name: []const u8, slice: []u8, args: []const V) ?V {
        inline for (.{
            .{ "readUint8", "readUInt8" },
            .{ "readUint16BE", "readUInt16BE" },
            .{ "readUint16LE", "readUInt16LE" },
            .{ "readUint32BE", "readUInt32BE" },
            .{ "readUint32LE", "readUInt32LE" },
            .{ "writeUint8", "writeUInt8" },
            .{ "writeUint16BE", "writeUInt16BE" },
            .{ "writeUint16LE", "writeUInt16LE" },
            .{ "writeUint32BE", "writeUInt32BE" },
            .{ "writeUint32LE", "writeUInt32LE" },
        }) |pair| {
            if (comptime eq(u8, name, pair[0])) {
                return BufferOps.intMethod(pair[1], slice, args);
            }
        }

        if (comptime eq(u8, name, "readUIntLE") or eq(u8, name, "readUintLE")) {
            return readVarInt(false, false, slice, args);
        }

        if (comptime eq(u8, name, "readUIntBE") or eq(u8, name, "readUintBE")) {
            return readVarInt(false, true, slice, args);
        }

        if (comptime eq(u8, name, "readIntLE")) return readVarInt(true, false, slice, args);
        if (comptime eq(u8, name, "readIntBE")) return readVarInt(true, true, slice, args);
        if (comptime eq(u8, name, "writeUIntLE") or eq(u8, name, "writeUintLE")) {
            return writeVarInt(false, false, slice, args);
        }

        if (comptime eq(u8, name, "writeUIntBE") or eq(u8, name, "writeUintBE")) {
            return writeVarInt(false, true, slice, args);
        }

        if (comptime eq(u8, name, "writeIntLE")) return writeVarInt(true, false, slice, args);
        if (comptime eq(u8, name, "writeIntBE")) return writeVarInt(true, true, slice, args);
        inline for (.{
            .{ "utf8", BufferEncoding.utf8 },
            .{ "ascii", BufferEncoding.ascii },
            .{ "latin1", BufferEncoding.latin1 },
            .{ "hex", BufferEncoding.hex },
            .{ "base64", BufferEncoding.base64 },
            .{ "base64url", BufferEncoding.base64url },
            .{ "ucs2", BufferEncoding.utf16le },
        }) |spec| {
            if (comptime eq(u8, name, spec[0] ++ "Slice")) {
                return sliceEncoded(slice, args, spec[1]);
            }

            if (comptime eq(u8, name, spec[0] ++ "Write")) {
                return BufferOps.writeEncoded(slice, args, spec[1]);
            }
        }

        return null;
    }
};
