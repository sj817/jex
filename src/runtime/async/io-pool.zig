// Lazy fixed-size OS worker thread pool for real async fs and zlib I/O.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const EventLoop = _zls.EventLoop;
const V = _zls.V;
var global_io: std.Io = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const IoPool = struct {
    const work_alloc = std.heap.smp_allocator;
    const worker_count: usize = 4;
    const ring_cap: usize = 256;
    const ring_mask: usize = ring_cap - 1;
    const max_file_bytes: usize = 64 * 1024 * 1024;
    const flate = std.compress.flate;
    const zstd = std.compress.zstd;

    const OpKind = enum {
        fs_read_file,
        fs_write_file,
        fs_append_file,
        fs_stat,
        fs_lstat,
        zlib_gzip_comp,
        zlib_gzip_decomp,
        zlib_deflate_comp,
        zlib_inflate_decomp,
        zlib_raw_comp,
        zlib_raw_decomp,
        zlib_unzip,
        zlib_zstd_comp,
        zlib_zstd_decomp,
    };

    const OnDoneFn = *const fn (*DoneJob) void;

    const Job = struct {
        kind: OpKind,
        path: ?[]u8 = null,
        data: ?[]u8 = null,
        flag_excl: bool = false,
        flag_trunc: bool = true,
        flag_append: bool = false,
        flate_opts: flate.Compress.Options = .default,
        ctx: ?*anyopaque = null,
        on_done: OnDoneFn,
    };

    const DoneJob = struct {
        kind: OpKind,
        ctx: ?*anyopaque,
        on_done: OnDoneFn,
        bytes: ?[]u8 = null,
        stat: ?std.Io.File.Stat = null,
        fs_err: ?anyerror = null,
        err_op: []const u8 = "",
        err_path: ?[]u8 = null,
        zlib_err_code: ?[]const u8 = null,
        zlib_err_msg: ?[]const u8 = null,

        fn deinit(self: *DoneJob) void {
            if (self.bytes) |b| work_alloc.free(b);
            if (self.err_path) |p| work_alloc.free(p);
            self.bytes = null;
            self.err_path = null;
        }
    };

    var mutex: std.Io.Mutex = .init;
    var cond: std.Io.Condition = .init;
    var workers: [worker_count]?std.Thread = .{null} ** worker_count;
    var started_count: usize = 0;
    var shutting_down: bool = false;
    var in_flight: std.atomic.Value(usize) = .init(0);

    var job_ring: [ring_cap]Job = undefined;
    var job_head: usize = 0;
    var job_tail: usize = 0;
    var job_overflow: std.ArrayList(Job) = .empty;
    var done_queue: std.ArrayList(DoneJob) = .empty;

    fn dupeBytes(src: []const u8) []u8 {
        return work_alloc.dupe(u8, src) catch @panic("out of memory");
    }

    fn ensureWorkersLocked() void {
        if (started_count > 0 or shutting_down) return;
        for (0..worker_count) |i| {
            workers[i] = std.Thread.spawn(.{}, workerMain, .{}) catch break;
            started_count += 1;
        }
    }

    fn pushJobLocked(job: Job) void {
        if (job_tail - job_head < ring_cap and job_overflow.items.len == 0) {
            job_ring[job_tail & ring_mask] = job;
            job_tail += 1;
        } else {
            job_overflow.append(work_alloc, job) catch @panic("out of memory");
        }
    }

    fn popJobLocked() ?Job {
        if (job_tail != job_head) {
            const job = job_ring[job_head & ring_mask];
            job_head += 1;
            if (job_head == job_tail) {
                job_head = 0;
                job_tail = 0;
            }

            return job;
        }

        if (job_overflow.items.len > 0) return job_overflow.orderedRemove(0);
        return null;
    }

    fn pushDone(done_in: DoneJob) void {
        var done = done_in;
        mutex.lockUncancelable(global_io);
        done_queue.append(work_alloc, done) catch {
            done.deinit();
            _ = in_flight.fetchSub(1, .seq_cst);
        };
        mutex.unlock(global_io);
        EventLoop.wake();
    }

    fn submit(job: Job) void {
        _ = in_flight.fetchAdd(1, .seq_cst);
        mutex.lockUncancelable(global_io);
        ensureWorkersLocked();
        const has_worker = started_count > 0;
        if (has_worker and !shutting_down) {
            pushJobLocked(job);
            cond.signal(global_io);
            mutex.unlock(global_io);
            return;
        }

        mutex.unlock(global_io);
        pushDone(executeJob(job));
    }

    fn hasActive() bool {
        return in_flight.load(.acquire) > 0;
    }

    fn poll() bool {
        if (in_flight.load(.acquire) == 0) return false;
        var batch: std.ArrayList(DoneJob) = .empty;
        mutex.lockUncancelable(global_io);
        if (done_queue.items.len > 0) {
            batch = done_queue;
            done_queue = .empty;
        }

        mutex.unlock(global_io);
        if (batch.items.len == 0) return false;
        defer batch.deinit(work_alloc);
        var did = false;
        for (batch.items, 0..) |*done, idx| {
            _ = in_flight.fetchSub(1, .seq_cst);
            done.on_done(done);
            done.deinit();
            did = true;
            if (process_exiting or pending != null) {
                const rest = batch.items[idx + 1 ..];
                if (rest.len > 0) {
                    if (process_exiting) {
                        for (rest) |*rem| {
                            _ = in_flight.fetchSub(1, .seq_cst);
                            rem.deinit();
                        }
                    } else {
                        mutex.lockUncancelable(global_io);
                        done_queue.insertSlice(work_alloc, 0, rest) catch @panic("out of memory");
                        mutex.unlock(global_io);
                    }
                }

                break;
            }
        }

        return did;
    }

    fn workerMain() void {
        while (true) {
            mutex.lockUncancelable(global_io);
            while (job_tail == job_head and job_overflow.items.len == 0 and !shutting_down) {
                cond.waitUncancelable(global_io, &mutex);
            }

            if (shutting_down and job_tail == job_head and job_overflow.items.len == 0) {
                mutex.unlock(global_io);
                return;
            }

            const job = popJobLocked() orelse {
                mutex.unlock(global_io);
                continue;
            };
            mutex.unlock(global_io);
            pushDone(executeJob(job));
        }
    }

    fn freeJobInputs(job: Job) void {
        if (job.path) |p| work_alloc.free(p);
        if (job.data) |d| work_alloc.free(d);
    }

    fn failFs(done: *DoneJob, err: anyerror, op: []const u8, path: []const u8) void {
        done.fs_err = err;
        done.err_op = op;
        done.err_path = dupeBytes(path);
    }

    fn failZlib(done: *DoneJob, code: []const u8, msg: []const u8) void {
        done.zlib_err_code = code;
        done.zlib_err_msg = msg;
    }

    fn executeFsRead(job: Job, done: *DoneJob) void {
        const path = job.path orelse return;
        const file = std.Io.Dir.cwd().openFile(global_io, path, .{}) catch |err| return failFs(done, err, "open", path);
        defer file.close(global_io);
        const st = file.stat(global_io) catch |err| return failFs(done, err, "fstat", path);
        if (st.kind == .directory) return failFs(done, error.IsDir, "read", path);
        if (st.size > max_file_bytes) return failFs(done, error.StreamTooLong, "read", path);
        const size: usize = @intCast(st.size);
        const buf = work_alloc.alloc(u8, size) catch @panic("out of memory");
        const n = file.readPositionalAll(global_io, buf, 0) catch |err| {
            work_alloc.free(buf);
            return failFs(done, err, "read", path);
        };
        done.bytes = if (n == size) buf else work_alloc.realloc(buf, n) catch blk: {
            const shrunk = work_alloc.dupe(u8, buf[0..n]) catch @panic("out of memory");
            work_alloc.free(buf);
            break :blk shrunk;
        };
    }

    fn executeFsWrite(job: Job, done: *DoneJob) void {
        const path = job.path orelse return;
        const data = job.data orelse &.{};
        if (job.flag_excl) {
            const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .exclusive = true, .truncate = job.flag_trunc }) catch |err|
                return failFs(done, err, "open", path);
            defer file.close(global_io);
            file.writePositionalAll(global_io, data, 0) catch |err| failFs(done, err, "write", path);
            return;
        }

        if (job.flag_append) {
            const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .read = true, .truncate = false }) catch |err|
                return failFs(done, err, "open", path);
            defer file.close(global_io);
            const len = file.length(global_io) catch |err| return failFs(done, err, "stat", path);
            file.writePositionalAll(global_io, data, len) catch |err| failFs(done, err, "write", path);
            return;
        }

        std.Io.Dir.cwd().writeFile(global_io, .{ .sub_path = path, .data = data }) catch |err| failFs(done, err, "open", path);
    }

    fn executeFsStat(job: Job, done: *DoneJob, follow: bool) void {
        const path = job.path orelse return;
        done.stat = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = follow }) catch |err|
            return failFs(done, err, if (follow) "stat" else "lstat", path);
    }

    fn isValidZlibHdr(cmf: u8, flg: u8) bool {
        return (cmf & 0x0F) == 8 and (cmf >> 4) <= 7 and (flg & 0x20) == 0 and (((@as(u16, cmf) << 8) | flg) % 31 == 0);
    }

    fn verifyFlateFooter(mode: flate.Container, hasher: flate.Container.Hasher, meta: flate.Container.Metadata) bool {
        return switch (mode) {
            .raw => true,
            .gzip => hasher.gzip.crc.final() == meta.gzip.crc and hasher.gzip.count == meta.gzip.count,
            .zlib => hasher.zlib.adler == meta.zlib.adler,
        };
    }

    fn executeFlateComp(job: Job, done: *DoneJob, container: flate.Container) void {
        const input = job.data orelse &.{};
        var out = std.Io.Writer.Allocating.initCapacity(work_alloc, 64) catch @panic("out of memory");
        defer out.deinit();
        const comp_buf = work_alloc.alloc(u8, flate.max_window_len) catch @panic("out of memory");
        defer work_alloc.free(comp_buf);
        const comp = work_alloc.create(flate.Compress) catch @panic("out of memory");
        defer work_alloc.destroy(comp);
        comp.* = flate.Compress.init(&out.writer, comp_buf, container, job.flate_opts) catch
            return failZlib(done, "Z_DATA_ERROR", "Compression failed");
        comp.writer.writeAll(input) catch return failZlib(done, "Z_DATA_ERROR", "Compression failed");
        comp.finish() catch return failZlib(done, "Z_DATA_ERROR", "Compression failed");
        done.bytes = out.toOwnedSlice() catch @panic("out of memory");
    }

    fn decompressFlateMember(in_reader: *std.Io.Reader, mode: flate.Container, win_buf: []u8, out: *std.ArrayList(u8), done: *DoneJob) bool {
        const dec = work_alloc.create(flate.Decompress) catch @panic("out of memory");
        defer work_alloc.destroy(dec);
        dec.* = flate.Decompress.init(in_reader, mode, win_buf);
        var hasher: flate.Container.Hasher = .init(mode);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > max_file_bytes -| out.items.len) {
                failZlib(done, "Z_BUF_ERROR", "Decompressed output exceeds maximum buffer size");
                return false;
            }

            out.appendSlice(work_alloc, chunk) catch @panic("out of memory");
            hasher.update(chunk);
            dec.reader.toss(chunk.len);
        } else |err| switch (err) {
            error.EndOfStream => {},
            error.ReadFailed => {
                failZlib(done, "Z_DATA_ERROR", "Decompression failed");
                return false;
            },
        }

        if (!verifyFlateFooter(mode, hasher, dec.container_metadata)) {
            failZlib(done, "Z_DATA_ERROR", "Incorrect data check");
            return false;
        }

        return true;
    }

    fn executeFlateDecomp(job: Job, done: *DoneJob, container: ?flate.Container) void {
        const input = job.data orelse &.{};
        const mode: flate.Container = container orelse blk: {
            if (input.len >= 2 and input[0] == 0x1f and input[1] == 0x8b) {
                break :blk .gzip;
            }

            if (input.len >= 2 and isValidZlibHdr(input[0], input[1])) {
                break :blk .zlib;
            }

            return failZlib(done, "Z_DATA_ERROR", "incorrect header check");
        };
        if (mode == .zlib and (input.len < 2 or !isValidZlibHdr(input[0], input[1])))
            return failZlib(done, "Z_DATA_ERROR", "incorrect header check");
        const win_buf = work_alloc.alloc(u8, flate.max_window_len) catch @panic("out of memory");
        defer work_alloc.free(win_buf);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(work_alloc);
        var in_reader: std.Io.Reader = .fixed(input);
        while (true) {
            if (!decompressFlateMember(&in_reader, mode, win_buf, &out, done)) return;
            if (mode == .gzip) {
                const rem = in_reader.buffered();
                if (rem.len >= 2 and rem[0] == 0x1f and rem[1] == 0x8b) continue;
            }

            break;
        }

        done.bytes = out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }

    fn executeZstdComp(job: Job, done: *DoneJob) void {
        const input = job.data orelse &.{};
        const zstd_block_max: usize = 128 * 1024;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(work_alloc);
        out.appendSlice(work_alloc, &.{ 0x28, 0xB5, 0x2F, 0xFD }) catch @panic("out of memory");
        if (input.len <= 255) {
            out.appendSlice(work_alloc, &.{ 0x24, @intCast(input.len) }) catch @panic("out of memory");
        } else if (input.len <= 65535 + 256) {
            var fcs: [2]u8 = undefined;
            std.mem.writeInt(u16, &fcs, @intCast(input.len - 256), .little);
            out.appendSlice(work_alloc, &.{ 0x64, fcs[0], fcs[1] }) catch @panic("out of memory");
        } else {
            var fcs: [4]u8 = undefined;
            std.mem.writeInt(u32, &fcs, @intCast(input.len), .little);
            out.appendSlice(work_alloc, &.{ 0xA4, fcs[0], fcs[1], fcs[2], fcs[3] }) catch @panic("out of memory");
        }

        if (input.len == 0) {
            out.appendSlice(work_alloc, &.{ 1, 0, 0 }) catch @panic("out of memory");
        } else {
            var off: usize = 0;
            while (off < input.len) {
                const end = @min(off + zstd_block_max, input.len);
                const chunk = input[off..end];
                const last_bit: u24 = if (end == input.len) 1 else 0;
                const size_bits: u24 = @as(u24, @intCast(chunk.len)) << 3;
                var uniform = chunk.len >= 4;
                if (uniform) for (chunk[1..]) |b| if (b != chunk[0]) {
                    uniform = false;
                    break;
                };
                const hdr: u24 = if (uniform) size_bits | (1 << 1) | last_bit else size_bits | last_bit;
                out.appendSlice(work_alloc, &.{ @truncate(hdr), @truncate(hdr >> 8), @truncate(hdr >> 16) }) catch @panic("out of memory");
                if (uniform) {
                    out.append(work_alloc, chunk[0]) catch @panic("out of memory");
                } else {
                    out.appendSlice(work_alloc, chunk) catch @panic("out of memory");
                }

                off = end;
            }
        }

        var csum: [4]u8 = undefined;
        std.mem.writeInt(u32, &csum, @truncate(std.hash.XxHash64.hash(0, input)), .little);
        out.appendSlice(work_alloc, &csum) catch @panic("out of memory");
        done.bytes = out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }

    fn executeZstdDecomp(job: Job, done: *DoneJob) void {
        const input = job.data orelse &.{};
        if (input.len < 4) return failZlib(done, "Z_DATA_ERROR", "Invalid zstd input");
        const win_len: u32 = zstd.default_window_len;
        const win_buf = work_alloc.alloc(u8, @as(usize, win_len) + zstd.block_size_max) catch @panic("out of memory");
        defer work_alloc.free(win_buf);
        const dec = work_alloc.create(zstd.Decompress) catch @panic("out of memory");
        defer work_alloc.destroy(dec);
        var in_reader: std.Io.Reader = .fixed(input);
        dec.* = zstd.Decompress.init(&in_reader, win_buf, .{ .window_len = win_len });
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(work_alloc);
        while (dec.reader.peekGreedy(1)) |chunk| {
            if (chunk.len > max_file_bytes -| out.items.len) {
                return failZlib(done, "Z_BUF_ERROR", "Decompressed output exceeds maximum buffer size");
            }

            out.appendSlice(work_alloc, chunk) catch @panic("out of memory");
            dec.reader.toss(chunk.len);
        } else |err| switch (err) {
            error.EndOfStream => {},
            error.ReadFailed => return failZlib(done, "Z_DATA_ERROR", "Zstd decompression failed"),
        }

        done.bytes = out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }

    fn executeJob(job: Job) DoneJob {
        defer freeJobInputs(job);
        var done: DoneJob = .{ .kind = job.kind, .ctx = job.ctx, .on_done = job.on_done };
        switch (job.kind) {
            .fs_read_file => executeFsRead(job, &done),
            .fs_write_file, .fs_append_file => executeFsWrite(job, &done),
            .fs_stat => executeFsStat(job, &done, true),
            .fs_lstat => executeFsStat(job, &done, false),
            .zlib_gzip_comp => executeFlateComp(job, &done, .gzip),
            .zlib_gzip_decomp => executeFlateDecomp(job, &done, .gzip),
            .zlib_deflate_comp => executeFlateComp(job, &done, .zlib),
            .zlib_inflate_decomp => executeFlateDecomp(job, &done, .zlib),
            .zlib_raw_comp => executeFlateComp(job, &done, .raw),
            .zlib_raw_decomp => executeFlateDecomp(job, &done, .raw),
            .zlib_unzip => executeFlateDecomp(job, &done, null),
            .zlib_zstd_comp => executeZstdComp(job, &done),
            .zlib_zstd_decomp => executeZstdDecomp(job, &done),
        }

        return done;
    }

    fn cleanup() void {
        mutex.lockUncancelable(global_io);
        shutting_down = true;
        cond.broadcast(global_io);
        const count = started_count;
        const joined: [worker_count]?std.Thread = workers;
        workers = .{null} ** worker_count;
        started_count = 0;
        mutex.unlock(global_io);
        for (0..count) |i| if (joined[i]) |t| t.join();
        mutex.lockUncancelable(global_io);
        while (popJobLocked()) |job| freeJobInputs(job);
        job_overflow.deinit(work_alloc);
        job_overflow = .empty;
        for (done_queue.items) |*d| d.deinit();
        done_queue.deinit(work_alloc);
        done_queue = .empty;
        shutting_down = false;
        in_flight.store(0, .seq_cst);
        mutex.unlock(global_io);
    }
};
