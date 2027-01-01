// Extended native node:fs synchronous operations
// (lstat, mkdtemp, symlink, readlink, truncate, chmod, utimes).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeFs = _zls.NodeFs;
const NodePath = _zls.NodePath;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeFsExtra = struct {
    const builtin = @import("builtin");

    const OutEnc = union(enum) { buffer, text: BufferEncoding };

    const WinFs = if (builtin.os.tag == .windows) struct {
        const FILE_ATTRIBUTE_READONLY: u32 = 0x00000001;
        const INVALID_FILE_ATTRIBUTES: u32 = 0xFFFFFFFF;
        const SYMBOLIC_LINK_FLAG_DIRECTORY: u32 = 0x1;
        const SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE: u32 = 0x2;
        const OPEN_EXISTING: u32 = 3;
        const FILE_SHARE_ALL: u32 = 0x7;
        const FILE_READ_ATTRIBUTES: u32 = 0x00000080;
        const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x02000000;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x00200000;
        const FSCTL_GET_REPARSE_POINT: u32 = 0x000900A8;
        const IO_REPARSE_TAG_SYMLINK: u32 = 0xA000000C;
        const IO_REPARSE_TAG_MOUNT_POINT: u32 = 0xA0000003;
        const INVALID_HANDLE: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));

        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetFileAttributesW(lpFileName: [*:0]const u16) callconv(.winapi) u32;
        extern "kernel32" fn SetFileAttributesW(
            lpFileName: [*:0]const u16,
            dwFileAttributes: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn CreateSymbolicLinkW(
            lpSymlinkFileName: [*:0]const u16,
            lpTargetFileName: [*:0]const u16,
            dwFlags: u32,
        ) callconv(.winapi) u8;
        extern "kernel32" fn CreateFileW(
            lpFileName: [*:0]const u16,
            dwDesiredAccess: u32,
            dwShareMode: u32,
            lpSecurityAttributes: ?*anyopaque,
            dwCreationDisposition: u32,
            dwFlagsAndAttributes: u32,
            hTemplateFile: ?*anyopaque,
        ) callconv(.winapi) *anyopaque;
        extern "kernel32" fn DeviceIoControl(
            hDevice: *anyopaque,
            dwIoControlCode: u32,
            lpInBuffer: ?*const anyopaque,
            nInBufferSize: u32,
            lpOutBuffer: ?*anyopaque,
            nOutBufferSize: u32,
            lpBytesReturned: ?*u32,
            lpOverlapped: ?*anyopaque,
        ) callconv(.winapi) i32;

        fn mapWinErr(code: u32) anyerror {
            return switch (code) {
                2, 3 => error.FileNotFound,
                5, 1314 => error.AccessDenied,
                80, 183 => error.PathAlreadyExists,
                else => error.Unexpected,
            };
        }
    } else struct {};

    fn parseOutEncoding(opt: V) ?OutEnc {
        if (opt.isUndef() or opt.isNil()) return .{ .text = .utf8 };
        var raw_enc: V = .undef;

        if (opt.isStr()) {
            raw_enc = opt;
        } else if (opt.isCol() and opt.asCol().kind == .object) {
            const slot = opt.asCol().lookup("encoding") orelse return .{ .text = .utf8 };

            if (slot.*.isUndef() or slot.*.isNil()) return .{ .text = .utf8 };
            raw_enc = slot.*;
        } else {
            _ = Flow.throwError(
                "TypeError",
                "The \"options\" argument must be of type string or an object",
            );

            return null;
        }

        if (raw_enc.isStr() and std.ascii.eqlIgnoreCase(raw_enc.asStr().bytes, "buffer")) {
            return .buffer;
        }

        if (BufferBuiltin.parseEncoding(raw_enc)) |enc| return .{ .text = enc };
        _ = Flow.throwError("TypeError", "Unknown encoding");

        return null;
    }

    fn decodeOut(owned_bytes: []u8, enc: OutEnc) V {
        switch (enc) {
            .buffer => return BufferBuiltin.makeFromRaw(owned_bytes, true),
            .text => |e| {
                if (e == .utf8 and std.unicode.utf8ValidateSlice(owned_bytes)) {
                    return String.adopt(owned_bytes);
                }
                defer allocator.free(owned_bytes);

                return BufferBuiltin.decodeBytes(owned_bytes, e);
            },
        }
    }

    fn lstatSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = false }) catch |err|
            return NodeFs.throwFsError(err, "lstat", path);
        const m = NodeFs.makeKindMethods(st.kind);
        const mtime_ms: f64 = @floatFromInt(st.mtime.toMilliseconds());
        const ctime_ms: f64 = @floatFromInt(st.ctime.toMilliseconds());
        const atime_ms: f64 = if (st.atime) |at|
            @floatFromInt(at.toMilliseconds())
        else
            mtime_ms;
        return Collection.make(false, &.{
            str("\x00tag"),        str("FsStats"),
            str("size"),           num(@floatFromInt(st.size)),
            str("mtimeMs"),        num(mtime_ms),
            str("atimeMs"),        num(atime_ms),
            str("ctimeMs"),        num(ctime_ms),
            str("isFile"),         m.is_file,
            str("isDirectory"),    m.is_dir,
            str("isSymbolicLink"), m.is_link,
        });
    }

    fn mkdtempSync(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) {
            return Flow.throwError("TypeError", "The \"prefix\" argument must be of type string");
        }
        const enc = parseOutEncoding(Builtins.arg(args, 1)) orelse return .undef;
        const prefix = v.asStr().bytes;
        const chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
        const cand = allocator.alloc(u8, prefix.len + 6) catch @panic("out of memory");
        @memcpy(cand[0..prefix.len], prefix);

        for (0..128) |_| {
            var rand_bytes: [6]u8 = undefined;
            global_io.random(&rand_bytes);
            for (rand_bytes, 0..) |b, i| cand[prefix.len + i] = chars[b % chars.len];
            std.Io.Dir.cwd().createDir(global_io, cand, .default_dir) catch |err| {
                if (err == error.PathAlreadyExists) continue;
                const res = NodeFs.throwFsError(err, "mkdtemp", cand);
                allocator.free(cand);
                return res;
            };
            return decodeOut(cand, enc);
        }
        const res = NodeFs.throwFsError(error.PathAlreadyExists, "mkdtemp", cand);
        allocator.free(cand);

        return res;
    }

    fn detectTargetIsDir(target: []const u8, link_path: []const u8) bool {
        if (NodePath.isAbsSlice(target, true)) {
            const st = std.Io.Dir.cwd().statFile(global_io, target, .{}) catch return false;
            return st.kind == .directory;
        }
        const dir = NodePath.parseParts(link_path, true).dir;
        const probe = if (dir.len > 0)
            std.mem.concat(allocator, u8, &.{ dir, "\\", target }) catch @panic("out of memory")
        else
            allocator.dupe(u8, target) catch @panic("out of memory");
        defer allocator.free(probe);
        const st = std.Io.Dir.cwd().statFile(global_io, probe, .{}) catch return false;
        return st.kind == .directory;
    }

    fn symlinkSync(args: []const V) V {
        defer Builtins.release(args);
        const target_v = Builtins.arg(args, 0);
        if (!target_v.isStr()) {
            return Flow.throwError("TypeError", "The \"target\" argument must be of type string");
        }
        const path_v = Builtins.arg(args, 1);
        if (!path_v.isStr()) {
            return Flow.throwError("TypeError", "The \"path\" argument must be of type string");
        }
        const target = target_v.asStr().bytes;
        const path = path_v.asStr().bytes;
        const type_v = Builtins.arg(args, 2);
        var is_dir = false;

        if (type_v.isUndef() or type_v.isNil()) {
            if (builtin.os.tag == .windows) is_dir = detectTargetIsDir(target, path);
        } else if (type_v.isStr()) {
            const t = type_v.asStr().bytes;
            if (std.mem.eql(u8, t, "dir") or std.mem.eql(u8, t, "junction")) {
                is_dir = true;
            } else if (std.mem.eql(u8, t, "file")) {
                is_dir = false;
            } else {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'type' must be one of 'dir', 'file', or 'junction'",
                );
            }
        } else {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"type\" argument must be of type string",
            );
        }

        if (builtin.os.tag == .windows) {
            const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, path) catch
                return NodeFs.throwFsError(error.BadPathName, "symlink", path);
            defer allocator.free(wpath);
            const wtarget = std.unicode.wtf8ToWtf16LeAllocZ(allocator, target) catch
                return NodeFs.throwFsError(error.BadPathName, "symlink", path);
            defer allocator.free(wtarget);
            for (wtarget) |*ch| if (ch.* == '/') {
                ch.* = '\\';
            };
            var flags: u32 = WinFs.SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE;
            if (is_dir) flags |= WinFs.SYMBOLIC_LINK_FLAG_DIRECTORY;
            if (WinFs.CreateSymbolicLinkW(wpath.ptr, wtarget.ptr, flags) == 0) {
                const err_code = WinFs.GetLastError();
                if (err_code == 87) { // Retry without unprivileged flag on older Windows
                    const fallback: u32 = if (is_dir)
                        WinFs.SYMBOLIC_LINK_FLAG_DIRECTORY
                    else
                        0;
                    if (WinFs.CreateSymbolicLinkW(wpath.ptr, wtarget.ptr, fallback) != 0) {
                        return .undef;
                    }
                    return NodeFs.throwFsError(WinFs.mapWinErr(WinFs.GetLastError()), "symlink", path);
                }
                return NodeFs.throwFsError(WinFs.mapWinErr(err_code), "symlink", path);
            }
            return .undef;
        }
        std.Io.Dir.cwd().symLink(global_io, target, path, .{ .is_directory = is_dir }) catch |err|
            return NodeFs.throwFsError(err, "symlink", path);

        return .undef;
    }

    fn stripNtPrefix(raw: []const u8) []u8 {
        if (std.mem.startsWith(u8, raw, "\\??\\UNC\\")) {
            return std.mem.concat(allocator, u8, &.{ "\\\\", raw[8..] }) catch @panic("out of memory");
        }
        if (std.mem.startsWith(u8, raw, "\\??\\")) {
            return allocator.dupe(u8, raw[4..]) catch @panic("out of memory");
        }
        return allocator.dupe(u8, raw) catch @panic("out of memory");
    }

    fn readlinkWin(path: []const u8, enc: OutEnc) V {
        const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, path) catch
            return NodeFs.throwFsError(error.BadPathName, "readlink", path);
        defer allocator.free(wpath);
        const h = WinFs.CreateFileW(
            wpath.ptr,
            WinFs.FILE_READ_ATTRIBUTES,
            WinFs.FILE_SHARE_ALL,
            null,
            WinFs.OPEN_EXISTING,
            WinFs.FILE_FLAG_BACKUP_SEMANTICS | WinFs.FILE_FLAG_OPEN_REPARSE_POINT,
            null,
        );

        if (h == WinFs.INVALID_HANDLE) {
            return NodeFs.throwFsError(WinFs.mapWinErr(WinFs.GetLastError()), "readlink", path);
        }
        defer _ = WinFs.CloseHandle(h);
        var buf: [16384]u8 align(4) = undefined;
        var ret_len: u32 = 0;
        const io_ok = WinFs.DeviceIoControl(
            h,
            WinFs.FSCTL_GET_REPARSE_POINT,
            null,
            0,
            &buf,
            buf.len,
            &ret_len,
            null,
        );
        if (io_ok == 0) {
            return NodeFs.throwFsError(WinFs.mapWinErr(WinFs.GetLastError()), "readlink", path);
        }

        if (ret_len < 20) return NodeFs.throwFsError(error.Unexpected, "readlink", path);
        const tag = std.mem.readInt(u32, buf[0..4], .little);
        const sub_off = std.mem.readInt(u16, buf[8..10], .little);
        const sub_len = std.mem.readInt(u16, buf[10..12], .little);
        const base: usize = if_blk_1: {
            if (tag == WinFs.IO_REPARSE_TAG_SYMLINK) {
                break :if_blk_1 20;
            }
            if (tag == WinFs.IO_REPARSE_TAG_MOUNT_POINT) {
                break :if_blk_1 16;
            }
            return NodeFs.throwFsError(error.Unexpected, "readlink", path);
        };
        const start = base + sub_off;
        if (start + sub_len > ret_len or (sub_len & 1) != 0) {
            return NodeFs.throwFsError(error.Unexpected, "readlink", path);
        }
        const wcount = sub_len / 2;
        const wslice = allocator.alloc(u16, wcount) catch @panic("out of memory");

        defer allocator.free(wslice);
        for (0..wcount) |i| wslice[i] = std.mem.readInt(u16, buf[start + i * 2 ..][0..2], .little);
        const utf8 = std.unicode.wtf16LeToWtf8Alloc(allocator, wslice) catch
            return NodeFs.throwFsError(error.Unexpected, "readlink", path);
        defer allocator.free(utf8);
        return decodeOut(stripNtPrefix(utf8), enc);
    }

    fn readlinkSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const enc = parseOutEncoding(Builtins.arg(args, 1)) orelse return .undef;
        if (builtin.os.tag == .windows) return readlinkWin(path, enc);
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.Io.Dir.cwd().readLink(global_io, path, &buf) catch |err|
            return NodeFs.throwFsError(err, "readlink", path);
        const owned = allocator.dupe(u8, buf[0..n]) catch @panic("out of memory");
        return decodeOut(owned, enc);
    }

    fn truncateSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const len_v = Builtins.arg(args, 1);
        var len: u64 = 0;
        if (!len_v.isUndef() and !len_v.isNil()) {
            if (!len_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"len\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(len_v.asNum()) or len_v.asNum() > 9_007_199_254_740_991.0) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"len\" is out of range",
                );
            }
            if (len_v.asNum() <= 0) {
                len = 0;
            } else {
                len = @intFromFloat(@trunc(len_v.asNum()));
            }
        }
        const file = std.Io.Dir.cwd().openFile(global_io, path, .{ .mode = .read_write }) catch |err|
            return NodeFs.throwFsError(err, "open", path);
        defer file.close(global_io);
        file.setLength(global_io, len) catch |err|
            return NodeFs.throwFsError(err, "ftruncate", path);
        return .undef;
    }

    fn parseMode(v: V) ?u32 {
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or
                v.asNum() < 0 or v.asNum() > 4_294_967_295.0)
            {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"mode\" is out of range",
                );
                return null;
            }
            return @intFromFloat(v.asNum());
        }
        if (v.isStr()) {
            const trimmed = NumberBuiltin.trimUtf8(v.asStr().bytes);
            if (trimmed.len > 0) {
                const parsed: ?u32 = if (trimmed.len > 2 and trimmed[0] == '0' and
                    (trimmed[1] == 'o' or trimmed[1] == 'O'))
                    std.fmt.parseInt(u32, trimmed[2..], 8) catch null
                else if (trimmed.len > 2 and trimmed[0] == '0' and (trimmed[1] == 'x' or trimmed[1] == 'X'))
                    std.fmt.parseInt(u32, trimmed[2..], 16) catch null
                else
                    std.fmt.parseInt(u32, trimmed, 8) catch null;
                if (parsed) |m| return m;
            }
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'mode' is invalid",
            );
            return null;
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"mode\" argument must be of type integer or string",
        );
        return null;
    }

    fn chmodSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const mode = parseMode(Builtins.arg(args, 1)) orelse return .undef;
        if (builtin.os.tag == .windows) {
            const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, path) catch
                return NodeFs.throwFsError(error.BadPathName, "chmod", path);
            defer allocator.free(wpath);
            const attrs = WinFs.GetFileAttributesW(wpath.ptr);
            if (attrs == WinFs.INVALID_FILE_ATTRIBUTES) {
                return NodeFs.throwFsError(error.FileNotFound, "chmod", path);
            }
            const next = if ((mode & 0o200) == 0)
                attrs | WinFs.FILE_ATTRIBUTE_READONLY
            else
                attrs & ~WinFs.FILE_ATTRIBUTE_READONLY;
            if (WinFs.SetFileAttributesW(wpath.ptr, next) == 0) {
                return NodeFs.throwFsError(error.AccessDenied, "chmod", path);
            }
            return .undef;
        } else {
            const file = std.Io.Dir.cwd().openFile(global_io, path, .{ .mode = .read_only }) catch |err|
                return NodeFs.throwFsError(err, "chmod", path);
            defer file.close(global_io);
            file.setPermissions(
                global_io,
                std.Io.File.Permissions.fromMode(@intCast(mode & 0o7777)),
            ) catch |err|
                return NodeFs.throwFsError(err, "chmod", path);
            return .undef;
        }
    }

    fn parseTimeSec(v: V) ?f64 {
        const sec: f64 = if (v.isCol() and v.asCol().kind == .date)
            v.asCol().data.time_ms / 1000.0
        else if (v.isNum())
            v.asNum()
        else if (v.isStr()) blk: {
            const trimmed = NumberBuiltin.trimUtf8(v.asStr().bytes);
            if (trimmed.len == 0) break :blk std.math.nan(f64);
            break :blk NumberBuiltin.stringToNumber(trimmed);
        } else {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The time argument must be of type number, string, or Date",
            );
            return null;
        };
        if (!std.math.isFinite(sec) or @abs(sec) > 8.64e12) {
            _ = Flow.throwError("TypeError", "Invalid time value");
            return null;
        }
        return sec;
    }

    fn secToTimestamp(sec: f64) std.Io.Timestamp {
        const fl = @floor(sec);
        const whole: i64 = @intFromFloat(fl);
        const frac_ns: i64 = @intFromFloat(@round((sec - fl) * 1_000_000_000.0));
        return std.Io.Timestamp.fromNanoseconds(@as(i96, whole) * std.time.ns_per_s + @as(i96, frac_ns));
    }

    fn utimesSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const atime_sec = parseTimeSec(Builtins.arg(args, 1)) orelse return .undef;
        const mtime_sec = parseTimeSec(Builtins.arg(args, 2)) orelse return .undef;
        const file = std.Io.Dir.cwd().openFile(global_io, path, .{ .mode = .read_write }) catch |err| blk: {
            if (builtin.os.tag != .windows and err == error.IsDir) {
                break :blk std.Io.Dir.cwd().openFile(global_io, path, .{ .mode = .read_only }) catch |e2|
                    return NodeFs.throwFsError(e2, "utime", path);
            }
            return NodeFs.throwFsError(err, "utime", path);
        };
        defer file.close(global_io);
        file.setTimestamps(global_io, .{
            .access_timestamp = .{ .new = secToTimestamp(atime_sec) },
            .modify_timestamp = .{ .new = secToTimestamp(mtime_sec) },
        }) catch |err| return NodeFs.throwFsError(err, "utime", path);
        return .undef;
    }
};
