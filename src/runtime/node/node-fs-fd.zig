// Native node:fs file descriptor operations, fs.Dir, and fs/promises FileHandle.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const FsDirHandleMod = _zls.FsDirHandleMod;
const NodeFs = _zls.NodeFs;
const NodeFsExtra = _zls.NodeFsExtra;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

const FsFdEntry = struct {
    file: std.Io.File,
    pos: u64 = 0,
    append: bool = false,
    readable: bool = true,
    writable: bool = false,
};

pub const FsFdTable = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const max_safe_int: f64 = 9_007_199_254_740_991.0;

    const OpenSpec = struct { readable: bool = false, writable: bool = false, create: bool = false, truncate: bool = false, exclusive: bool = false, append: bool = false };

    var next_fd: i32 = 3;
    var table: std.AutoHashMapUnmanaged(i32, FsFdEntry) = .empty;

    fn cleanup() void {
        var it = table.valueIterator();
        while (it.next()) |ent| ent.file.close(global_io);
        table.deinit(allocator);
        table = .empty;
        next_fd = 3;
    }

    fn throwEbadf(op: []const u8) V {
        const msg = std.fmt.allocPrint(allocator, "EBADF: bad file descriptor, {s}", .{op}) catch @panic("out of memory");
        const value = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("EBADF") });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    fn checkInt(v: V, lo: f64, hi: f64, type_msg: []const u8, range_msg: []const u8) ?f64 {
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", type_msg);
            return null;
        }
        if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < lo or v.asNum() > hi) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", range_msg);
            return null;
        }
        return v.asNum();
    }

    fn getEntry(fd: i32, op: []const u8, need_r: bool, need_w: bool) ?*FsFdEntry {
        const ent = table.getPtr(fd) orelse {
            _ = throwEbadf(op);
            return null;
        };
        if ((need_r and !ent.readable) or (need_w and !ent.writable)) {
            _ = throwEbadf(op);
            return null;
        }
        return ent;
    }

    fn requireFd(v: V, op: []const u8) ?i32 {
        const x = checkInt(v, -max_safe_int, max_safe_int, "The \"fd\" argument must be of type number", "The value of \"fd\" is out of range") orelse return null;
        if (x < 0.0 or x > 2_147_483_647.0) {
            _ = throwEbadf(op);
            return null;
        }
        return @intFromFloat(x);
    }

    fn parseStringFlags(s: []const u8) ?OpenSpec {
        if (eq(u8, s, "r") or eq(u8, s, "rs") or eq(u8, s, "sr")) return .{ .readable = true };
        if (eq(u8, s, "r+") or eq(u8, s, "rs+") or eq(u8, s, "sr+")) {
            return .{ .readable = true, .writable = true };
        }
        if (eq(u8, s, "w")) return .{ .writable = true, .create = true, .truncate = true };
        if (eq(u8, s, "wx") or eq(u8, s, "xw")) {
            return .{ .writable = true, .create = true, .truncate = true, .exclusive = true };
        }

        if (eq(u8, s, "w+")) {
            return .{ .readable = true, .writable = true, .create = true, .truncate = true };
        }
        if (eq(u8, s, "wx+") or eq(u8, s, "xw+")) {
            return .{ .readable = true, .writable = true, .create = true, .truncate = true, .exclusive = true };
        }
        if (eq(u8, s, "a")) return .{ .writable = true, .create = true, .append = true };
        if (eq(u8, s, "ax") or eq(u8, s, "xa")) {
            return .{ .writable = true, .create = true, .append = true, .exclusive = true };
        }

        if (eq(u8, s, "a+")) {
            return .{ .readable = true, .writable = true, .create = true, .append = true };
        }
        if (eq(u8, s, "ax+") or eq(u8, s, "xa+")) {
            return .{ .readable = true, .writable = true, .create = true, .append = true, .exclusive = true };
        }
        return null;
    }

    fn parseFlags(flags_v: V) ?OpenSpec {
        if (flags_v.isUndef() or flags_v.isNil()) return .{ .readable = true };
        if (flags_v.isStr()) {
            return parseStringFlags(flags_v.asStr().bytes) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid file open flags");
                return null;
            };
        }
        const x = checkInt(flags_v, 0.0, 4_294_967_295.0, "The \"flags\" argument must be of type string or number", "Invalid numeric flags") orelse return null;
        const raw: u32 = @intFromFloat(x);
        const acc = raw & 3;
        const is_win = builtin.os.tag == .windows;
        return .{
            .readable = acc == 0 or acc == 2,
            .writable = acc == 1 or acc == 2,
            .create = if (is_win) (raw & 0x100) != 0 or (raw & 0x40) != 0 else (raw & 0x40) != 0,
            .exclusive = if (is_win) (raw & 0x400) != 0 or (raw & 0x80) != 0 else (raw & 0x80) != 0,
            .truncate = (raw & 0x200) != 0,
            .append = if (is_win) (raw & 0x8) != 0 else (raw & 0x400) != 0,
        };
    }

    fn openFileForSpec(path: []const u8, spec: OpenSpec) ?std.Io.File {
        if (spec.create) {
            const want_read = spec.readable or spec.append;
            return std.Io.Dir.cwd().createFile(global_io, path, .{ .read = want_read, .truncate = spec.truncate, .exclusive = spec.exclusive }) catch |err| {
                if (want_read and !spec.readable and (err == error.AccessDenied or err == error.PermissionDenied)) {
                    return std.Io.Dir.cwd().createFile(global_io, path, .{ .read = false, .truncate = spec.truncate, .exclusive = spec.exclusive }) catch |e2| {
                        _ = NodeFs.throwFsError(e2, "open", path);
                        return null;
                    };
                }
                _ = NodeFs.throwFsError(err, "open", path);
                return null;
            };
        }
        const mode: std.Io.File.OpenMode = if (spec.readable and spec.writable) .read_write else if (spec.writable) .write_only else .read_only;
        const opened = std.Io.Dir.cwd().openFile(global_io, path, .{ .mode = mode }) catch |err| {
            _ = NodeFs.throwFsError(err, "open", path);
            return null;
        };

        if (spec.truncate) {
            opened.setLength(global_io, 0) catch |err| {
                opened.close(global_io);
                _ = NodeFs.throwFsError(err, "open", path);
                return null;
            };
        }
        return opened;
    }

    fn openInternal(path: []const u8, flags_v: V) ?i32 {
        const spec = parseFlags(flags_v) orelse return null;
        const file = openFileForSpec(path, spec) orelse return null;
        const init_pos: u64 = if (spec.append) (file.length(global_io) catch 0) else 0;
        const fd = next_fd;
        next_fd += 1;
        table.put(allocator, fd, .{ .file = file, .pos = init_pos, .append = spec.append, .readable = spec.readable, .writable = spec.writable }) catch @panic("out of memory");
        return fd;
    }

    fn closeFd(fd: i32) bool {
        if (table.fetchRemove(fd)) |kv| {
            kv.value.file.close(global_io);
            return true;
        }
        return false;
    }

    fn extractWritableBytes(v: V) ?[]u8 {
        if (comptime feat.binary) {
            if (v.isCol()) {
                return switch (v.asCol().kind) {
                    .bytes => v.asCol().data.bytes.?.slice(),
                    .typed_array => v.asCol().data.typed_array.?.byteSlice(),
                    .data_view => v.asCol().data.data_view.?.slice(),
                    else => null,
                };
            }
        }
        return null;
    }

    fn parseOptIndex(v: V, fallback: usize, max_val: usize) ?usize {
        if (v.isUndef() or v.isNil()) return fallback;
        const x = checkInt(v, 0.0, @floatFromInt(max_val), "Offset/length must be of type number", "Offset/length is out of range") orelse return null;
        return @intFromFloat(x);
    }

    fn parsePosition(v: V) ?(?u64) {
        if (v.isUndef() or v.isNil()) return @as(?u64, null);
        if (v.isNum() and v.asNum() == -1.0) return @as(?u64, null);
        const x = checkInt(v, 0.0, max_safe_int, "The \"position\" argument must be of type number", "The value of \"position\" is out of range") orelse return null;
        return @as(?u64, @intFromFloat(x));
    }

    fn unpackBufArgs(a2: V, a3: V, a4: V) struct { off: V, len: V, pos: V } {
        if (a2.isCol() and a2.asCol().kind == .object) {
            const obj = a2.asCol();
            return .{ .off = if (obj.lookup("offset")) |s| s.* else .undef, .len = if (obj.lookup("length")) |s| s.* else .undef, .pos = if (obj.lookup("position")) |s| s.* else .undef };
        }
        return .{ .off = a2, .len = a3, .pos = a4 };
    }

    fn readFd(fd: i32, buf_v: V, a2: V, a3: V, a4: V) ?usize {
        const ent = getEntry(fd, "read", true, false) orelse return null;
        const dst = extractWritableBytes(buf_v) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"buffer\" argument must be an instance of Buffer, TypedArray, or DataView");
            return null;
        };
        const u = unpackBufArgs(a2, a3, a4);
        const offset = parseOptIndex(u.off, 0, dst.len) orelse return null;
        const length = parseOptIndex(u.len, dst.len - offset, dst.len - offset) orelse return null;
        const pos_opt = parsePosition(u.pos) orelse return null;
        if (length == 0) return 0;
        const n = ent.file.readPositionalAll(global_io, dst[offset..][0..length], pos_opt orelse ent.pos) catch |err| {
            _ = NodeFs.throwFsError(err, "read", "");
            return null;
        };
        if (pos_opt == null) ent.pos += @as(u64, @intCast(n));
        return n;
    }

    fn writeBytesAt(ent: *FsFdEntry, bytes: []const u8, pos_opt: ?u64) ?usize {
        const write_off: u64 = if (ent.append)
            (ent.file.length(global_io) catch |err| {
                _ = NodeFs.throwFsError(err, "write", "");
                return null;
            })
        else
            (pos_opt orelse ent.pos);
        if (bytes.len > 0) {
            ent.file.writePositionalAll(global_io, bytes, write_off) catch |err| {
                _ = NodeFs.throwFsError(err, "write", "");
                return null;
            };
        }
        if (ent.append) ent.pos = write_off + @as(u64, @intCast(bytes.len)) else if (pos_opt == null) ent.pos += @as(u64, @intCast(bytes.len));
        return bytes.len;
    }

    fn parseOptEnc(opt: V, ok: *bool) ?BufferEncoding {
        ok.* = true;
        if (comptime !feat.binary) return null;
        const has_enc = opt.isStr() or (opt.isCol() and opt.asCol().kind == .object and blk: {
            const slot = opt.asCol().lookup("encoding") orelse break :blk false;
            break :blk !slot.*.isUndef() and !slot.*.isNil();
        });
        const enc = NodeFs.optEncoding(opt);
        if (has_enc and enc == null) {
            _ = Flow.throwError("TypeError", "Unknown encoding");
            ok.* = false;
        }
        return enc;
    }

    fn writeStringAt(ent: *FsFdEntry, text: []const u8, opt: V, pos_opt: ?u64) ?usize {
        var ok = true;
        const enc = parseOptEnc(opt, &ok);
        if (!ok) return null;
        if (comptime feat.binary) {
            if (enc) |e| {
                if (e != .utf8) {
                    const encoded = BufferBuiltin.encodeString(text, e);
                    defer allocator.free(encoded);
                    return writeBytesAt(ent, encoded, pos_opt);
                }
            }
        }
        return writeBytesAt(ent, text, pos_opt);
    }

    fn writeFd(fd: i32, data_v: V, a2: V, a3: V, a4: V) ?usize {
        const ent = getEntry(fd, "write", false, true) orelse return null;
        if (extractWritableBytes(data_v)) |src| {
            const u = unpackBufArgs(a2, a3, a4);
            const offset = parseOptIndex(u.off, 0, src.len) orelse return null;
            const length = parseOptIndex(u.len, src.len - offset, src.len - offset) orelse return null;
            const pos_opt = parsePosition(u.pos) orelse return null;
            return writeBytesAt(ent, src[offset..][0..length], pos_opt);
        }
        if (data_v.isStr()) {
            const enc_only = a2.isStr() and a3.isUndef();
            const pos_opt = parsePosition(if (enc_only) .undef else a2) orelse return null;
            return writeStringAt(ent, data_v.asStr().bytes, if (enc_only) a2 else a3, pos_opt);
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"buffer\" argument must be a string, Buffer, TypedArray, or DataView");
        return null;
    }

    fn fstatFd(fd: i32, opt_v: V) V {
        const opts = NodeFs.parseStatOpts(opt_v) orelse return .undef;
        const ent = getEntry(fd, "fstat", false, false) orelse return .undef;
        const st = ent.file.stat(global_io) catch |err| return NodeFs.throwFsError(err, "fstat", "");
        return NodeFs.buildStats(st, opts.want_bigint);
    }

    fn fsyncFd(fd: i32) V {
        const ent = getEntry(fd, "fsync", false, false) orelse return .undef;
        ent.file.sync(global_io) catch |err| return NodeFs.throwFsError(err, "fsync", "");
        return .undef;
    }

    fn ftruncateFd(fd: i32, len_v: V) V {
        const ent = getEntry(fd, "ftruncate", false, false) orelse return .undef;
        var target_len: u64 = 0;
        if (!len_v.isUndef() and !len_v.isNil()) {
            if (!len_v.isNum()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"len\" argument must be of type number");
            }
            if (!std.math.isFinite(len_v.asNum()) or len_v.asNum() > max_safe_int) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"len\" is out of range");
            }
            target_len = if (len_v.asNum() <= 0.0) 0 else @intFromFloat(@trunc(len_v.asNum()));
        }
        ent.file.setLength(global_io, target_len) catch |err| return NodeFs.throwFsError(err, "ftruncate", "");
        return .undef;
    }

    fn futimesFd(fd: i32, atime_v: V, mtime_v: V) V {
        const ent = getEntry(fd, "futime", false, false) orelse return .undef;
        const atime_sec = NodeFsExtra.parseTimeSec(atime_v) orelse return .undef;
        const mtime_sec = NodeFsExtra.parseTimeSec(mtime_v) orelse return .undef;
        ent.file.setTimestamps(global_io, .{ .access_timestamp = .{ .new = NodeFsExtra.secToTimestamp(atime_sec) }, .modify_timestamp = .{ .new = NodeFsExtra.secToTimestamp(mtime_sec) } }) catch |err| return NodeFs.throwFsError(err, "futime", "");
        return .undef;
    }

    fn openSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        return if (openInternal(path, Builtins.arg(args, 1))) |fd| num(@floatFromInt(fd)) else .undef;
    }

    fn closeSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "close") orelse return .undef;
        return if (closeFd(fd)) .undef else throwEbadf("close");
    }

    fn readSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "read") orelse return .undef;
        return if (readFd(fd, Builtins.arg(args, 1), Builtins.arg(args, 2), Builtins.arg(args, 3), Builtins.arg(args, 4))) |n| num(@floatFromInt(n)) else .undef;
    }

    fn writeSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "write") orelse return .undef;
        return if (writeFd(fd, Builtins.arg(args, 1), Builtins.arg(args, 2), Builtins.arg(args, 3), Builtins.arg(args, 4))) |n| num(@floatFromInt(n)) else .undef;
    }

    fn fstatSync(args: []const V) V {
        defer Builtins.release(args);
        return if (requireFd(Builtins.arg(args, 0), "fstat")) |fd| fstatFd(fd, Builtins.arg(args, 1)) else .undef;
    }

    fn fsyncSync(args: []const V) V {
        defer Builtins.release(args);
        return if (requireFd(Builtins.arg(args, 0), "fsync")) |fd| fsyncFd(fd) else .undef;
    }

    fn ftruncateSync(args: []const V) V {
        defer Builtins.release(args);
        return if (requireFd(Builtins.arg(args, 0), "ftruncate")) |fd| ftruncateFd(fd, Builtins.arg(args, 1)) else .undef;
    }

    fn futimesSync(args: []const V) V {
        defer Builtins.release(args);
        return if (requireFd(Builtins.arg(args, 0), "futime")) |fd| futimesFd(fd, Builtins.arg(args, 1), Builtins.arg(args, 2)) else .undef;
    }
};

pub const FsDirObj = FsDirHandleMod.FsDirObjImpl;
pub const FsFileHandleObj = FsDirHandleMod.FsFileHandleObjImpl;
