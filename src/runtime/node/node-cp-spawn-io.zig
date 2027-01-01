// Native node:child_process extra-fd IO and env helpers (CpSpawnIo).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CpSpawnExtra = _zls.CpSpawnExtra;
const Objects = _zls.Objects;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const CpSpawnIo = struct {
    const Win = CpSpawnExtra.Win;
    const is_posix = CpSpawnExtra.is_posix;
    const is_windows = CpSpawnExtra.is_windows;
    pub fn readExtra(h: CpSpawnExtra.ExtraHandle, buf: []u8) ?usize {
        if (comptime is_windows) {
            const fh = h orelse return null;
            const ev = Win.CreateEventW(null, 1, 0, null) orelse return null;
            defer Win.W.CloseHandle(ev);
            var ov = Win.OV{ .hEvent = ev };
            var n: u32 = 0;
            const ok = Win.ReadFile(fh, buf.ptr, @intCast(buf.len), &n, &ov) != 0;
            const done = ok or
                (Win.GetLastError() == 997 and
                    Win.GetOverlappedResult(fh, &ov, &n, 1) != 0);
            if (!done) {
                return null;
            }
            if (n == 0) return null;
            return @intCast(n);
        } else if (comptime is_posix) {
            const fd = h orelse return null;
            while (true) {
                const rc = std.posix.system.read(fd, buf.ptr, buf.len);
                if (std.posix.errno(rc) == .INTR) continue;
                if (std.posix.errno(rc) == .SUCCESS and rc > 0) {
                    return @intCast(rc);
                }
                return null;
            }
        } else return null;
    }

    pub fn writeExtra(h: CpSpawnExtra.ExtraHandle, bytes: []const u8) void {
        if (bytes.len == 0) return;
        if (comptime is_windows) {
            const fh = h orelse return;
            const ev = Win.CreateEventW(null, 1, 0, null) orelse return;
            defer Win.W.CloseHandle(ev);
            var off: usize = 0;
            while (off < bytes.len) {
                var ov = Win.OV{ .hEvent = ev };
                var n: u32 = 0;
                const chunk: u32 = @intCast(@min(bytes.len - off, @as(usize, 0x7fff_0000)));
                const ok = Win.WriteFile(fh, bytes[off..].ptr, chunk, &n, &ov) != 0;
                const done = ok or
                    (Win.GetLastError() == 997 and
                        Win.GetOverlappedResult(fh, &ov, &n, 1) != 0);
                if (!done) {
                    return;
                }
                if (n == 0) return;
                off += n;
            }
        } else if (comptime is_posix) {
            const fd = h orelse return;
            var off: usize = 0;
            while (off < bytes.len) {
                const rc = std.posix.system.write(fd, bytes[off..].ptr, bytes.len - off);
                if (std.posix.errno(rc) == .INTR) continue;
                if (std.posix.errno(rc) != .SUCCESS or rc <= 0) return;
                off += @intCast(rc);
            }
        }
    }

    pub fn endExtra(h: CpSpawnExtra.ExtraHandle) void {
        if (comptime is_posix)
            if (h) |fd| {
                _ = std.posix.system.shutdown(fd, std.posix.SHUT.WR);
            };
    }

    pub fn closeExtra(h: CpSpawnExtra.ExtraHandle) void {
        if (comptime is_windows) {
            if (h) |fh| {
                _ = Win.CancelIoEx(fh, null);
                Win.W.CloseHandle(fh);
            }
        } else if (comptime is_posix)
            if (h) |fd| {
                _ = std.posix.system.close(fd);
            };
    }

    pub fn mapErrCode(err: anyerror) []const u8 {
        return switch (err) {
            error.FileNotFound, error.NotDir, error.InvalidName => "ENOENT",
            error.AccessDenied, error.PermissionDenied, error.InvalidExe, error.IsDir => "EACCES",
            error.SystemResources, error.OutOfMemory => "ENOMEM",
            error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded => "EMFILE",
            error.SymLinkLoop => "ELOOP",
            else => "EINVAL",
        };
    }

    pub fn parseEnvMap(col: *Collection) std.process.Environ.Map {
        var env_map = std.process.Environ.Map.init(allocator);
        var buf: [64]u8 = undefined;
        if (col.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(col.shape_id, kbuf[0..col.items.len]);
            for (0..n) |i| {
                const key = kbuf[i].asStr().bytes;
                const ev = col.items[i];
                const valid_val = !ev.isUndef() and !ev.isCol() and !ev.isCall();
                if (valid_val and std.process.Environ.Map.validateKeyForPut(key)) {
                    env_map.put(key, Builtins.asText(ev, &buf)) catch @panic("out of memory");
                }
            }
            return env_map;
        }

        const order = Objects.ownIndices(col.items);
        defer allocator.free(order);
        for (order) |pos| {
            const key = col.items[pos].asStr().bytes;
            const ev = col.items[pos + 1];
            const valid_val = !ev.isUndef() and !ev.isCol() and !ev.isCall();
            if (valid_val and std.process.Environ.Map.validateKeyForPut(key)) {
                env_map.put(key, Builtins.asText(ev, &buf)) catch @panic("out of memory");
            }
        }

        return env_map;
    }

    pub fn writeStdinWorker(file: std.Io.File, bytes: []const u8) void {
        defer file.close(global_io);
        file.writeStreamingAll(global_io, bytes) catch {};
    }

    pub fn formatOutput(bytes: []const u8, enc: ?BufferEncoding) V {
        if (enc) |e| {
            return BufferBuiltin.decodeBytes(bytes, e);
        }

        const dup = allocator.dupe(u8, bytes) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(dup, true);
    }
};
