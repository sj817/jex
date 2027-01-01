// Stage 11 node:fs additions: fchmod/fdatasync/chown/lchown/fchown/lutimes + async/callback wrappers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Flow = _zls.Flow;
const FsFdTable = _zls.FsFdTable;
const Microtasks = _zls.Microtasks;
const NodeFs = _zls.NodeFs;
const NodeFs37 = _zls.NodeFs37;
const NodeFsCb = _zls.NodeFsCb;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeFsHigh = _zls.NodeFsHigh;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFs39 = struct {
    const builtin = @import("builtin");

    const FILETIME = extern struct {
        dwLowDateTime: u32,
        dwHighDateTime: u32,
    };

    const WinFs39 = if (builtin.os.tag == .windows) struct {
        const FILE_WRITE_ATTRIBUTES: u32 = 0x00000100;
        const FILE_SHARE_ALL: u32 = 0x7;
        const OPEN_EXISTING: u32 = 3;
        const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x02000000;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x00200000;
        const INVALID_HANDLE: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));

        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn CreateFileW(
            lpFileName: [*:0]const u16,
            dwDesiredAccess: u32,
            dwShareMode: u32,
            lpSecurityAttributes: ?*anyopaque,
            dwCreationDisposition: u32,
            dwFlagsAndAttributes: u32,
            hTemplateFile: ?*anyopaque,
        ) callconv(.winapi) *anyopaque;
        extern "kernel32" fn SetFileTime(
            hFile: *anyopaque,
            lpCreationTime: ?*const FILETIME,
            lpLastAccessTime: ?*const FILETIME,
            lpLastWriteTime: ?*const FILETIME,
        ) callconv(.winapi) i32;
    } else struct {};

    fn parseId(v: V, comptime name: []const u8) ?u32 {
        const x = FsFdTable.checkInt(
            v,
            0.0,
            4_294_967_295.0,
            "The \"" ++ name ++ "\" argument must be of type number",
            "The value of \"" ++ name ++ "\" is out of range",
        ) orelse return null;
        return @intFromFloat(x);
    }

    fn secToFiletime(sec: f64) FILETIME {
        const fl = @floor(sec);
        const whole: i128 = @intFromFloat(fl);
        const frac_100ns: i128 = @intFromFloat(@round((sec - fl) * 10_000_000.0));
        const epoch_offset: i128 = 116_444_736_000_000_000;
        const ticks_i = whole * 10_000_000 + frac_100ns + epoch_offset;
        const ticks: u64 = if_blk_1: {
            if (ticks_i <= 0) {
                break :if_blk_1 0;
            }
            break :if_blk_1 @intCast(@min(ticks_i, std.math.maxInt(u64)));
        };
        return .{
            .dwLowDateTime = @truncate(ticks),
            .dwHighDateTime = @truncate(ticks >> 32),
        };
    }

    fn fchmodSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = FsFdTable.requireFd(Builtins.arg(args, 0), "fchmod") orelse return .undef;
        const mode = NodeFsExtra.parseMode(Builtins.arg(args, 1)) orelse return .undef;
        const ent = FsFdTable.getEntry(fd, "fchmod", false, false) orelse return .undef;
        if (comptime builtin.os.tag == .windows) {
            _ = .{ ent, mode };
            return .undef;
        } else {
            ent.file.setPermissions(
                global_io,
                std.Io.File.Permissions.fromMode(@intCast(mode & 0o7777)),
            ) catch |err|
                return NodeFs.throwFsError(err, "fchmod", "");
            return .undef;
        }
    }

    fn fdatasyncSync(args: []const V) V {
        return FsFdTable.fsyncSync(args);
    }

    fn chownCommon(args: []const V, comptime follow: bool) V {
        const op = if (follow) "chown" else "lchown";
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const uid = parseId(Builtins.arg(args, 1), "uid") orelse return .undef;
        const gid = parseId(Builtins.arg(args, 2), "gid") orelse return .undef;
        _ = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = follow }) catch |err|
            return NodeFs.throwFsError(err, op, path);
        if (comptime builtin.os.tag == .windows) {
            _ = .{ uid, gid };
            return .undef;
        } else {
            if (std.mem.indexOfScalar(u8, path, 0) != null) {
                return NodeFs.throwFsError(error.InvalidWtf8, op, path);
            }
            const cpath = allocator.dupeZ(u8, path) catch @panic("out of memory");
            defer allocator.free(cpath);
            if (comptime follow and @hasDecl(std.c, "chown")) {
                if (std.c.chown(cpath.ptr, @intCast(uid), @intCast(gid)) != 0) {
                    return NodeFs.throwFsError(error.AccessDenied, op, path);
                }
            } else if (comptime !follow and @hasDecl(std.c, "lchown")) {
                if (std.c.lchown(cpath.ptr, @intCast(uid), @intCast(gid)) != 0) {
                    return NodeFs.throwFsError(error.AccessDenied, op, path);
                }
            } else {
                _ = .{ cpath, uid, gid };
            }
            return .undef;
        }
    }

    fn chownSync(args: []const V) V {
        return chownCommon(args, true);
    }

    fn lchownSync(args: []const V) V {
        return chownCommon(args, false);
    }

    fn fchownSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = FsFdTable.requireFd(Builtins.arg(args, 0), "fchown") orelse return .undef;
        const uid = parseId(Builtins.arg(args, 1), "uid") orelse return .undef;
        const gid = parseId(Builtins.arg(args, 2), "gid") orelse return .undef;
        const ent = FsFdTable.getEntry(fd, "fchown", false, false) orelse return .undef;
        if (comptime builtin.os.tag == .windows) {
            _ = .{ ent, uid, gid };
            return .undef;
        } else {
            if (comptime @hasField(std.Io.File, "handle") and @hasDecl(std.c, "fchown")) {
                if (std.c.fchown(ent.file.handle, @intCast(uid), @intCast(gid)) != 0) {
                    return NodeFs.throwFsError(error.AccessDenied, "fchown", "");
                }
            } else {
                _ = .{ ent, uid, gid };
            }
            return .undef;
        }
    }

    fn lutimesWin(path: []const u8, atime_sec: f64, mtime_sec: f64) V {
        const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, path) catch
            return NodeFs.throwFsError(error.BadPathName, "lutime", path);
        defer allocator.free(wpath);
        const h = WinFs39.CreateFileW(
            wpath.ptr,
            WinFs39.FILE_WRITE_ATTRIBUTES,
            WinFs39.FILE_SHARE_ALL,
            null,
            WinFs39.OPEN_EXISTING,
            WinFs39.FILE_FLAG_BACKUP_SEMANTICS | WinFs39.FILE_FLAG_OPEN_REPARSE_POINT,
            null,
        );
        if (h == WinFs39.INVALID_HANDLE) {
            return NodeFs.throwFsError(NodeFsExtra.WinFs.mapWinErr(WinFs39.GetLastError()), "lutime", path);
        }
        defer _ = WinFs39.CloseHandle(h);
        const at_ft = secToFiletime(atime_sec);
        const mt_ft = secToFiletime(mtime_sec);
        if (WinFs39.SetFileTime(h, null, &at_ft, &mt_ft) == 0) {
            return NodeFs.throwFsError(NodeFsExtra.WinFs.mapWinErr(WinFs39.GetLastError()), "lutime", path);
        }
        return .undef;
    }

    fn lutimesSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const atime_sec = NodeFsExtra.parseTimeSec(Builtins.arg(args, 1)) orelse return .undef;
        const mtime_sec = NodeFsExtra.parseTimeSec(Builtins.arg(args, 2)) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = false }) catch |err|
            return NodeFs.throwFsError(err, "lutime", path);
        if (comptime builtin.os.tag == .windows) {
            return lutimesWin(path, atime_sec, mtime_sec);
        } else {
            if (st.kind == .sym_link) return .undef;
            const file = std.Io.Dir.cwd().openFile(
                global_io,
                path,
                .{ .mode = .read_write },
            ) catch |err| blk: {
                if (err == error.IsDir) {
                    break :blk std.Io.Dir.cwd().openFile(
                        global_io,
                        path,
                        .{ .mode = .read_only },
                    ) catch |e2|
                        return NodeFs.throwFsError(e2, "lutime", path);
                }
                return NodeFs.throwFsError(err, "lutime", path);
            };
            defer file.close(global_io);
            file.setTimestamps(global_io, .{
                .access_timestamp = .{ .new = NodeFsExtra.secToTimestamp(atime_sec) },
                .modify_timestamp = .{ .new = NodeFsExtra.secToTimestamp(mtime_sec) },
            }) catch |err| return NodeFs.throwFsError(err, "lutime", path);
            return .undef;
        }
    }

    fn fspChown(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("Promise and async require async runtime");
        } else return NodeFs.wrapAsync(chownSync(args));
    }

    fn fspLchown(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("Promise and async require async runtime");
        } else return NodeFs.wrapAsync(lchownSync(args));
    }

    fn fspLutimes(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("Promise and async require async runtime");
        } else return NodeFs.wrapAsync(lutimesSync(args));
    }

    fn runCbVoid(args: []const V, comptime sync_fn: *const fn ([]const V) V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("callback fs APIs require async runtime");
        } else return NodeFsCb.runVoid(args, sync_fn);
    }

    fn cbFchmod(args: []const V) V {
        return runCbVoid(args, fchmodSync);
    }

    fn cbFdatasync(args: []const V) V {
        return runCbVoid(args, fdatasyncSync);
    }

    fn cbChown(args: []const V) V {
        return runCbVoid(args, chownSync);
    }

    fn cbFchown(args: []const V) V {
        return runCbVoid(args, fchownSync);
    }

    fn cbLchown(args: []const V) V {
        return runCbVoid(args, lchownSync);
    }

    fn cbLutimes(args: []const V) V {
        return runCbVoid(args, lutimesSync);
    }

    fn runCbIoVec(args: []const V, comptime sync_fn: *const fn ([]const V) V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("callback fs APIs require async runtime");
        } else {
            if (!use_arc) fail("callback fs APIs require ARC");
            defer Builtins.release(args);
            const parts = NodeFsCb.extractCb(args) orelse return .undef;
            const bufs_v = Builtins.arg(parts.prefix, 1);
            const cloned = NodeFsCb.cloneSlice(parts.prefix);
            defer allocator.free(cloned);
            const res = sync_fn(cloned);
            if (pending != null) {
                const err_v = Flow.caught();
                res.drop();
                NodeFsCb.scheduleErr(parts.cb, err_v);
            } else {
                NodeFsCb.scheduleOk2(parts.cb, res, bufs_v.read());
            }
            return .undef;
        }
    }

    fn cbReadv(args: []const V) V {
        return runCbIoVec(args, NodeFs37.readvSync);
    }

    fn cbWritev(args: []const V) V {
        return runCbIoVec(args, NodeFs37.writevSync);
    }

    fn cbGlob(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("callback fs APIs require async runtime");
        } else return NodeFsCb.runSingle(args, NodeFsHigh.globSync);
    }

    fn cbExists(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("callback fs APIs require async runtime");
        } else {
            if (!use_arc) fail("callback fs APIs require ARC");
            defer Builtins.release(args);
            const parts = NodeFsCb.extractCb(args) orelse return .undef;
            const cloned = NodeFsCb.cloneSlice(parts.prefix);
            defer allocator.free(cloned);
            const exists_v = NodeFs.existsSync(cloned);
            Microtasks.enqueue(.{ .callback = Callable.make(
                NodeFsCb.cbThunk,
                0,
                0,
                &.{ parts.cb.read(), exists_v },
            ) });
            return .undef;
        }
    }
};
