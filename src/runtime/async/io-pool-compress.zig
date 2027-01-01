// Worker-thread flate/zlib/gzip and zstd compression helpers for IoPool.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const IoPool = _zls.IoPool;
// @jex-zls:end
pub const IoPoolCompress = struct {
    fn isValidZlibHdr(cmf: u8, flg: u8) bool {
        if ((cmf & 0x0F) != 8 or (cmf >> 4) > 7 or (flg & 0x20) != 0) return false;
        return ((@as(u16, cmf) << 8) | flg) % 31 == 0;
    }

    fn verifyFlateFooter(
        mode: IoPool.flate.Container,
        hasher: IoPool.flate.Container.Hasher,
        meta: IoPool.flate.Container.Metadata,
    ) bool {
        return switch (mode) {
            .raw => true,
            .gzip => hasher.gzip.crc.final() == meta.gzip.crc and hasher.gzip.count == meta.gzip.count,
            .zlib => hasher.zlib.adler == meta.zlib.adler,
        };
    }

    fn executeFlateComp(job: IoPool.Job, done: *IoPool.DoneJob, container: IoPool.flate.Container) void {
        const input = job.data orelse &.{};
        var out = std.Io.Writer.Allocating.initCapacity(IoPool.work_alloc, 64) catch @panic("out of memory");
        defer out.deinit();
        const comp_buf = IoPool.work_alloc.alloc(
            u8,
            IoPool.flate.max_window_len,
        ) catch @panic("out of memory");
        defer IoPool.work_alloc.free(comp_buf);
        const comp = IoPool.work_alloc.create(IoPool.flate.Compress) catch @panic("out of memory");
        defer IoPool.work_alloc.destroy(comp);
        comp.* = IoPool.flate.Compress.init(&out.writer, comp_buf, container, job.flate_opts) catch
            return IoPool.failZlib(done, "Z_DATA_ERROR", "Compression failed");
        comp.writer.writeAll(input) catch return IoPool.failZlib(done, "Z_DATA_ERROR", "Compression failed");
        comp.finish() catch return IoPool.failZlib(done, "Z_DATA_ERROR", "Compression failed");
        done.bytes = out.toOwnedSlice() catch @panic("out of memory");
    }

    fn decompressFlateMember(
        in_reader: *std.Io.Reader,
        mode: IoPool.flate.Container,
        win_buf: []u8,
        out: *std.ArrayList(u8),
        done: *IoPool.DoneJob,
    ) bool {
        const dec = IoPool.work_alloc.create(IoPool.flate.Decompress) catch @panic("out of memory");
        defer IoPool.work_alloc.destroy(dec);
        dec.* = IoPool.flate.Decompress.init(in_reader, mode, win_buf);
        var hasher: IoPool.flate.Container.Hasher = .init(mode);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > IoPool.max_file_bytes -| out.items.len) {
                IoPool.failZlib(done, "Z_BUF_ERROR", "Decompressed output exceeds maximum buffer size");
                return false;
            }

            out.appendSlice(IoPool.work_alloc, chunk) catch @panic("out of memory");
            hasher.update(chunk);
            dec.reader.toss(chunk.len);
        } else |err| switch (err) {
            error.EndOfStream => {},
            error.ReadFailed => {
                IoPool.failZlib(done, "Z_DATA_ERROR", "Decompression failed");
                return false;
            },
        }

        if (!verifyFlateFooter(mode, hasher, dec.container_metadata)) {
            IoPool.failZlib(done, "Z_DATA_ERROR", "Incorrect data check");
            return false;
        }

        return true;
    }

    fn executeFlateDecomp(job: IoPool.Job, done: *IoPool.DoneJob, container: ?IoPool.flate.Container) void {
        const input = job.data orelse &.{};
        const mode: IoPool.flate.Container = container orelse blk: {
            if (input.len >= 2 and input[0] == 0x1f and input[1] == 0x8b) {
                break :blk .gzip;
            }

            if (input.len >= 2 and isValidZlibHdr(input[0], input[1])) {
                break :blk .zlib;
            }

            return IoPool.failZlib(done, "Z_DATA_ERROR", "incorrect header check");
        };
        if (mode == .zlib and (input.len < 2 or !isValidZlibHdr(input[0], input[1])))
            return IoPool.failZlib(done, "Z_DATA_ERROR", "incorrect header check");
        const win_buf = IoPool.work_alloc.alloc(
            u8,
            IoPool.flate.max_window_len,
        ) catch @panic("out of memory");
        defer IoPool.work_alloc.free(win_buf);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(IoPool.work_alloc);
        var in_reader: std.Io.Reader = .fixed(input);
        while (true) {
            if (!decompressFlateMember(&in_reader, mode, win_buf, &out, done)) return;
            if (mode == .gzip) {
                const rem = in_reader.buffered();
                if (rem.len >= 2 and rem[0] == 0x1f and rem[1] == 0x8b) continue;
            }

            break;
        }

        done.bytes = out.toOwnedSlice(IoPool.work_alloc) catch @panic("out of memory");
    }

    fn executeZstdComp(job: IoPool.Job, done: *IoPool.DoneJob) void {
        const input = job.data orelse &.{};
        const zstd_block_max: usize = 128 * 1024;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(IoPool.work_alloc);
        out.appendSlice(IoPool.work_alloc, &.{ 0x28, 0xB5, 0x2F, 0xFD }) catch @panic("out of memory");
        if (input.len <= 255) {
            out.appendSlice(IoPool.work_alloc, &.{ 0x24, @intCast(input.len) }) catch @panic("out of memory");
        } else if (input.len <= 65535 + 256) {
            var fcs: [2]u8 = undefined;
            std.mem.writeInt(u16, &fcs, @intCast(input.len - 256), .little);
            out.appendSlice(IoPool.work_alloc, &.{ 0x64, fcs[0], fcs[1] }) catch @panic("out of memory");
        } else {
            var fcs: [4]u8 = undefined;
            std.mem.writeInt(u32, &fcs, @intCast(input.len), .little);
            const hdr_bytes = [_]u8{ 0xA4, fcs[0], fcs[1], fcs[2], fcs[3] };
            out.appendSlice(IoPool.work_alloc, &hdr_bytes) catch @panic("out of memory");
        }

        if (input.len == 0) {
            out.appendSlice(IoPool.work_alloc, &.{ 1, 0, 0 }) catch @panic("out of memory");
        } else {
            var off: usize = 0;
            while (off < input.len) {
                const end = @min(off + zstd_block_max, input.len);
                const chunk = input[off..end];
                const last_bit: u24 = if (end == input.len) 1 else 0;
                const size_bits: u24 = @as(u24, @intCast(chunk.len)) << 3;
                var uniform = chunk.len >= 4;
                if (uniform) {
                    for (chunk[1..]) |b| {
                        if (b != chunk[0]) {
                            uniform = false;
                            break;
                        }
                    }
                }
                const hdr: u24 = if (uniform)
                    size_bits | (1 << 1) | last_bit
                else
                    size_bits | last_bit;
                const bhdr = [_]u8{ @truncate(hdr), @truncate(hdr >> 8), @truncate(hdr >> 16) };
                out.appendSlice(IoPool.work_alloc, &bhdr) catch @panic("out of memory");
                if (uniform) {
                    out.append(IoPool.work_alloc, chunk[0]) catch @panic("out of memory");
                } else {
                    out.appendSlice(IoPool.work_alloc, chunk) catch @panic("out of memory");
                }

                off = end;
            }
        }

        var csum: [4]u8 = undefined;
        std.mem.writeInt(u32, &csum, @truncate(std.hash.XxHash64.hash(0, input)), .little);
        out.appendSlice(IoPool.work_alloc, &csum) catch @panic("out of memory");
        done.bytes = out.toOwnedSlice(IoPool.work_alloc) catch @panic("out of memory");
    }

    fn executeZstdDecomp(job: IoPool.Job, done: *IoPool.DoneJob) void {
        const input = job.data orelse &.{};
        if (input.len < 4) return IoPool.failZlib(done, "Z_DATA_ERROR", "Invalid IoPool.zstd input");
        const win_len: u32 = IoPool.zstd.default_window_len;
        const win_sz = @as(usize, win_len) + IoPool.zstd.block_size_max;
        const win_buf = IoPool.work_alloc.alloc(u8, win_sz) catch @panic("out of memory");
        defer IoPool.work_alloc.free(win_buf);
        const dec = IoPool.work_alloc.create(IoPool.zstd.Decompress) catch @panic("out of memory");
        defer IoPool.work_alloc.destroy(dec);
        var in_reader: std.Io.Reader = .fixed(input);
        dec.* = IoPool.zstd.Decompress.init(&in_reader, win_buf, .{ .window_len = win_len });
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(IoPool.work_alloc);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > IoPool.max_file_bytes -| out.items.len) {
                const msg = "Decompressed output exceeds maximum buffer size";
                return IoPool.failZlib(done, "Z_BUF_ERROR", msg);
            }

            out.appendSlice(IoPool.work_alloc, chunk) catch @panic("out of memory");
            dec.reader.toss(chunk.len);
        } else |err| switch (err) {
            error.EndOfStream => {},
            error.ReadFailed => return IoPool.failZlib(done, "Z_DATA_ERROR", "Zstd decompression failed"),
        }

        done.bytes = out.toOwnedSlice(IoPool.work_alloc) catch @panic("out of memory");
    }
};
