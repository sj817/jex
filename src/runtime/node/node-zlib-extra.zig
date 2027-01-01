// Native node:zlib Zstandard codec and async callback wrappers (gated by feat.zlib).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IoPool = _zls.IoPool;
const NodeZlib = _zls.NodeZlib;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeZlibExtra = struct {
    const eq = std.mem.eql;
    const zstd = std.compress.zstd;
    const zstd_block_max: usize = 128 * 1024;

    const AsyncOp = enum {
        gzip_comp,
        gzip_decomp,
        zlib_comp,
        zlib_decomp,
        raw_comp,
        raw_decomp,
        unzip,
        zstd_comp,
        zstd_decomp,
    };

    const AsyncSpec = struct { []const u8, AsyncOp };

    const async_ops = [_]AsyncSpec{
        .{ "zlib_gzip", .gzip_comp },
        .{ "zlib_gunzip", .gzip_decomp },
        .{ "zlib_deflate", .zlib_comp },
        .{ "zlib_inflate", .zlib_decomp },
        .{ "zlib_deflateRaw", .raw_comp },
        .{ "zlib_inflateRaw", .raw_decomp },
        .{ "zlib_unzip", .unzip },
        .{ "zlib_zstdCompress", .zstd_comp },
        .{ "zlib_zstdDecompress", .zstd_decomp },
    };

    fn isUniformChunk(chunk: []const u8) bool {
        if (chunk.len < 4) return false;
        const first = chunk[0];
        for (chunk[1..]) |b| {
            if (b != first) return false;
        }

        return true;
    }

    fn appendBlockHeader(out: *std.ArrayList(u8), header: u24) void {
        const bytes = [3]u8{
            @truncate(header),
            @truncate(header >> 8),
            @truncate(header >> 16),
        };
        out.appendSlice(allocator, &bytes) catch @panic("out of memory");
    }

    fn writeFrameHeader(out: *std.ArrayList(u8), input_len: usize) void {
        out.appendSlice(allocator, &.{ 0x28, 0xB5, 0x2F, 0xFD }) catch @panic("out of memory");
        if (input_len <= 255) {
            out.append(allocator, 0x24) catch @panic("out of memory");
            out.append(allocator, @intCast(input_len)) catch @panic("out of memory");
        } else if (input_len <= 65535 + 256) {
            out.append(allocator, 0x64) catch @panic("out of memory");
            var fcs: [2]u8 = undefined;
            std.mem.writeInt(u16, &fcs, @intCast(input_len - 256), .little);
            out.appendSlice(allocator, &fcs) catch @panic("out of memory");
        } else {
            out.append(allocator, 0xA4) catch @panic("out of memory");
            var fcs: [4]u8 = undefined;
            std.mem.writeInt(u32, &fcs, @intCast(input_len), .little);
            out.appendSlice(allocator, &fcs) catch @panic("out of memory");
        }
    }

    fn zstdCompressSync(args: []const V) V {
        defer Builtins.release(args);
        const input = NodeZlib.extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const opt = Builtins.arg(args, 1);

        if (!opt.isUndef() and !opt.isNil() and (!opt.isCol() or opt.asCol().kind != .object)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        writeFrameHeader(&out, input.len);

        if (input.len == 0) {
            appendBlockHeader(&out, 1);
        } else {
            var off: usize = 0;
            while (off < input.len) {
                const end = @min(off + zstd_block_max, input.len);
                const chunk = input[off..end];
                const last_bit: u24 = if (end == input.len) 1 else 0;
                const size_bits: u24 = @as(u24, @intCast(chunk.len)) << 3;
                if (isUniformChunk(chunk)) {
                    appendBlockHeader(&out, size_bits | (1 << 1) | last_bit);
                    out.append(allocator, chunk[0]) catch @panic("out of memory");
                } else {
                    appendBlockHeader(&out, size_bits | last_bit);
                    out.appendSlice(allocator, chunk) catch @panic("out of memory");
                }
                off = end;
            }
        }
        const checksum: u32 = @truncate(std.hash.XxHash64.hash(0, input));
        var csum_bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &csum_bytes, checksum, .little);
        out.appendSlice(allocator, &csum_bytes) catch @panic("out of memory");
        const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn zstdDecompressSync(args: []const V) V {
        defer Builtins.release(args);
        const input = NodeZlib.extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const opt = Builtins.arg(args, 1);
        if (!opt.isUndef() and !opt.isNil() and (!opt.isCol() or opt.asCol().kind != .object)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        if (input.len < 4) {
            return NodeZlib.throwZlibError("Z_DATA_ERROR", "Invalid zstd input");
        }
        const win_len: u32 = zstd.default_window_len;
        const win_buf = allocator.alloc(u8, @as(usize, win_len) + zstd.block_size_max) catch
            @panic("out of memory");
        defer allocator.free(win_buf);
        const dec = allocator.create(zstd.Decompress) catch @panic("out of memory");
        defer allocator.destroy(dec);
        var in_reader: std.Io.Reader = .fixed(input);
        dec.* = zstd.Decompress.init(&in_reader, win_buf, .{ .window_len = win_len });
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > BufferBuiltin.max_bytes - out.items.len) {
                return NodeZlib.throwZlibError(
                    "Z_BUF_ERROR",
                    "Decompressed output exceeds maximum buffer size",
                );
            }
            out.appendSlice(allocator, chunk) catch @panic("out of memory");
            dec.reader.toss(chunk.len);
        } else |err| {
            switch (err) {
                error.EndOfStream => {},
                error.ReadFailed => return NodeZlib.throwZlibError(
                    "Z_DATA_ERROR",
                    "Zstd decompression failed",
                ),
            }
        }
        const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn cbThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = frame.env[0];
        const count = frame.env.len - 1;
        var call_args: [2]V = undefined;
        for (frame.env[1..], 0..) |v, i| call_args[i] = v.read();
        cb.asCall().call(call_args[0..count]).drop();
        return .undef;
    }

    fn runSyncOp(comptime op: AsyncOp, cloned: []const V) V {
        return switch (op) {
            .gzip_comp => NodeZlib.compressSync(cloned, .gzip),
            .gzip_decomp => NodeZlib.decompressSync(cloned, .gzip),
            .zlib_comp => NodeZlib.compressSync(cloned, .zlib),
            .zlib_decomp => NodeZlib.decompressSync(cloned, .zlib),
            .raw_comp => NodeZlib.compressSync(cloned, .raw),
            .raw_decomp => NodeZlib.decompressSync(cloned, .raw),
            .unzip => NodeZlib.decompressSync(cloned, null),
            .zstd_comp => zstdCompressSync(cloned),
            .zstd_decomp => zstdDecompressSync(cloned),
        };
    }

    const AsyncCtx = struct {
        cb: V,
    };

    fn toPoolOp(op: AsyncOp) IoPool.OpKind {
        return switch (op) {
            .gzip_comp => .zlib_gzip_comp,
            .gzip_decomp => .zlib_gzip_decomp,
            .zlib_comp => .zlib_deflate_comp,
            .zlib_decomp => .zlib_inflate_decomp,
            .raw_comp => .zlib_raw_comp,
            .raw_decomp => .zlib_raw_decomp,
            .unzip => .zlib_unzip,
            .zstd_comp => .zlib_zstd_comp,
            .zstd_decomp => .zlib_zstd_decomp,
        };
    }

    fn onAsyncDone(done: *IoPool.DoneJob) void {
        const ctx: *AsyncCtx = @ptrCast(@alignCast(done.ctx.?));
        const cb = ctx.cb;
        IoPool.work_alloc.destroy(ctx);
        defer cb.drop();
        if (done.zlib_err_code) |code| {
            _ = NodeZlib.throwZlibError(code, done.zlib_err_msg orelse "Zlib error");
            const err_v = Flow.caught();
            defer err_v.drop();
            cb.asCall().call(&.{err_v.read()}).drop();
            return;
        }
        const raw = done.bytes orelse &.{};
        const owned = allocator.dupe(u8, raw) catch @panic("out of memory");
        const buf = BufferBuiltin.makeFromRaw(owned, true);
        defer buf.drop();
        cb.asCall().call(&.{ V.nil, buf.read() }).drop();
    }

    fn runAsync(args: []const V, comptime op: AsyncOp) V {
        if (comptime !feat.async_rt) unreachable;
        if (!use_arc) fail("callback zlib APIs require ARC");
        defer Builtins.release(args);
        if (args.len == 0 or !args[args.len - 1].isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        const cb = args[args.len - 1];
        const prefix = args[0 .. args.len - 1];
        const input = NodeZlib.extractInput(Builtins.arg(prefix, 0)) orelse return .undef;
        var flate_opts: std.compress.flate.Compress.Options = .default;
        switch (op) {
            .gzip_comp, .zlib_comp, .raw_comp => {
                flate_opts = NodeZlib.parseCompressOptions(Builtins.arg(prefix, 1)) orelse return .undef;
            },
            .zstd_comp, .zstd_decomp => {
                const opt = Builtins.arg(prefix, 1);
                if (!opt.isUndef() and !opt.isNil() and (!opt.isCol() or opt.asCol().kind != .object)) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options\" argument must be of type object",
                    );
                }
            },
            else => {},
        }
        const ctx = IoPool.work_alloc.create(AsyncCtx) catch @panic("out of memory");
        ctx.* = .{ .cb = cb.read() };
        IoPool.submit(.{
            .kind = toPoolOp(op),
            .data = IoPool.dupeBytes(input),
            .flate_opts = flate_opts,
            .ctx = ctx,
            .on_done = onAsyncDone,
        });
        return .undef;
    }

    fn callAsync(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.async_rt) return null;
        inline for (async_ops) |spec| {
            if (comptime eq(u8, name, spec[0])) return runAsync(args, spec[1]);
        }
        return null;
    }
};
