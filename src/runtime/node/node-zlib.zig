// Native Node.js node:zlib compression, decompression, and CRC32 built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeZlib = struct {
    const flate = std.compress.flate;

    fn throwZlibError(code: []const u8, msg: []const u8) V {
        return RtHelpers.throwCodeError("Error", code, msg);
    }

    fn extractInput(v: V) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        if (BinaryViews.extractBytes(v)) |bytes| return bytes;
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"buffer\" argument must be of type string or an instance " ++
                "of Buffer, TypedArray, DataView, or ArrayBuffer",
        );

        return null;
    }

    fn parseCompressOptions(opts_arg: V) ?flate.Compress.Options {
        if (opts_arg.isUndef() or opts_arg.isNil()) return .default;
        if (!opts_arg.isCol() or opts_arg.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );

            return null;
        }
        const slot = opts_arg.asCol().lookup("level") orelse return .default;
        if (slot.*.isUndef()) return .default;

        if (!slot.*.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.level\" property must be of type number",
            );
            return null;
        }
        const lv = slot.asNum();
        if (!std.math.isFinite(lv) or @trunc(lv) != lv or lv < -1.0 or lv > 9.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Invalid compression level");
            return null;
        }
        const idx: i32 = @intFromFloat(lv);
        return switch (idx) {
            -1 => .default,
            0, 1 => .level_1,
            2 => .level_2,
            3 => .level_3,
            4 => .level_4,
            5 => .level_5,
            6 => .level_6,
            7 => .level_7,
            8 => .level_8,
            9 => .level_9,
            else => .default,
        };
    }

    fn isValidZlibHeader(cmf: u8, flg: u8) bool {
        if ((cmf & 0x0F) != 8) return false;
        if ((cmf >> 4) > 7) return false;
        if ((flg & 0x20) != 0) return false;
        return ((@as(u16, cmf) << 8) | flg) % 31 == 0;
    }

    fn verifyFooter(
        mode: flate.Container,
        hasher: flate.Container.Hasher,
        meta: flate.Container.Metadata,
    ) bool {
        return switch (mode) {
            .raw => true,
            .gzip => hasher.gzip.crc.final() == meta.gzip.crc and hasher.gzip.count == meta.gzip.count,
            .zlib => hasher.zlib.adler == meta.zlib.adler,
        };
    }

    fn compressSync(args: []const V, container: flate.Container) V {
        defer Builtins.release(args);
        const input = extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const opts = parseCompressOptions(Builtins.arg(args, 1)) orelse return .undef;
        var out = std.Io.Writer.Allocating.initCapacity(allocator, 64) catch @panic("out of memory");
        defer out.deinit();
        const comp_buf = allocator.alloc(u8, flate.max_window_len) catch @panic("out of memory");
        defer allocator.free(comp_buf);
        const comp = allocator.create(flate.Compress) catch @panic("out of memory");
        defer allocator.destroy(comp);
        comp.* = flate.Compress.init(&out.writer, comp_buf, container, opts) catch
            return throwZlibError("Z_DATA_ERROR", "Compression failed");
        comp.writer.writeAll(input) catch
            return throwZlibError("Z_DATA_ERROR", "Compression failed");
        comp.finish() catch
            return throwZlibError("Z_DATA_ERROR", "Compression failed");
        const bytes = out.toOwnedSlice() catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn decompressMember(
        in_reader: *std.Io.Reader,
        mode: flate.Container,
        win_buf: []u8,
        out: *std.ArrayList(u8),
    ) bool {
        const dec = allocator.create(flate.Decompress) catch @panic("out of memory");
        defer allocator.destroy(dec);
        dec.* = flate.Decompress.init(in_reader, mode, win_buf);
        var hasher: flate.Container.Hasher = .init(mode);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > BufferBuiltin.max_bytes - out.items.len) {
                _ = throwZlibError("Z_BUF_ERROR", "Decompressed output exceeds maximum buffer size");
                return false;
            }
            out.appendSlice(allocator, chunk) catch @panic("out of memory");
            hasher.update(chunk);
            dec.reader.toss(chunk.len);
        } else |err| switch (err) {
            error.EndOfStream => {},
            error.ReadFailed => {
                _ = throwZlibError("Z_DATA_ERROR", "Decompression failed");
                return false;
            },
        }
        if (!verifyFooter(mode, hasher, dec.container_metadata)) {
            _ = throwZlibError("Z_DATA_ERROR", "Incorrect data check");
            return false;
        }
        return true;
    }

    fn decompressSync(args: []const V, container: ?flate.Container) V {
        defer Builtins.release(args);
        const input = extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const mode: flate.Container = container orelse blk: {
            if (input.len >= 2 and input[0] == 0x1f and input[1] == 0x8b) break :blk .gzip;
            if (input.len >= 2 and isValidZlibHeader(input[0], input[1])) break :blk .zlib;
            return throwZlibError("Z_DATA_ERROR", "incorrect header check");
        };
        if (mode == .zlib and (input.len < 2 or !isValidZlibHeader(input[0], input[1])))
            return throwZlibError("Z_DATA_ERROR", "incorrect header check");
        const win_buf = allocator.alloc(u8, flate.max_window_len) catch @panic("out of memory");
        defer allocator.free(win_buf);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var in_reader: std.Io.Reader = .fixed(input);
        while (true) {
            if (!decompressMember(&in_reader, mode, win_buf, &out)) return .undef;
            if (mode == .gzip) {
                const rem = in_reader.buffered();
                if (rem.len >= 2 and rem[0] == 0x1f and rem[1] == 0x8b) continue;
            }
            break;
        }
        const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn crc32(args: []const V) V {
        defer Builtins.release(args);
        const input = extractInput(Builtins.arg(args, 0)) orelse return .undef;
        var init_val: u32 = 0;
        const val_arg = Builtins.arg(args, 1);
        if (!val_arg.isUndef()) {
            if (!val_arg.isNum())
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"value\" argument must be of type number",
                );
            const n = val_arg.asNum();
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 0.0 or n > 4294967295.0)
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"value\" is out of range",
                );
            init_val = @intFromFloat(n);
        }
        var hasher = std.hash.Crc32{ .crc = init_val ^ 0xFFFFFFFF };
        hasher.update(input);
        return num(@floatFromInt(hasher.final()));
    }
};
