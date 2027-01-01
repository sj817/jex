// Native node:fs fd read/write/sync/stat/truncate operations (FsFdTableRw).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const FsFdEntry = _zls.FsFdEntry;
const FsFdTable = _zls.FsFdTable;
const NodeFs = _zls.NodeFs;
const NodeFsExtra = _zls.NodeFsExtra;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const FsFdTableRw = struct {
    const parsePosition = FsFdTable.parsePosition;
    const parseOptIndex = FsFdTable.parseOptIndex;
    const unpackBufArgs = FsFdTable.unpackBufArgs;
    const throwEbadf = FsFdTable.throwEbadf;
    const max_safe_int = FsFdTable.max_safe_int;
    const closeFd = FsFdTable.closeFd;
    const extractWritableBytes = FsFdTable.extractWritableBytes;
    const readFd = FsFdTable.readFd;
    const writeBytesAt = FsFdTable.writeBytesAt;
    const getEntry = FsFdTable.getEntry;
    const requireFd = FsFdTable.requireFd;
    const openInternal = FsFdTable.openInternal;
    const parseOptEnc = FsFdTable.parseOptEnc;
    const eq = std.mem.eql;

    pub fn writeStringAt(ent: *FsFdEntry, text: []const u8, opt: V, pos_opt: ?u64) ?usize {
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

    pub fn writeFd(fd: i32, data_v: V, a2: V, a3: V, a4: V) ?usize {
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
            const pos_arg: V = if (enc_only) .undef else a2;
            const pos_opt = parsePosition(pos_arg) orelse return null;
            const enc_arg = if (enc_only) a2 else a3;
            return writeStringAt(ent, data_v.asStr().bytes, enc_arg, pos_opt);
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"buffer\" argument must be a string, Buffer, TypedArray, or DataView",
        );
        return null;
    }

    pub fn fstatFd(fd: i32, opt_v: V) V {
        const opts = NodeFs.parseStatOpts(opt_v) orelse return .undef;
        const ent = getEntry(fd, "fstat", false, false) orelse return .undef;
        const st = ent.file.stat(global_io) catch |err| return NodeFs.throwFsError(err, "fstat", "");
        return NodeFs.buildStats(st, opts.want_bigint);
    }

    pub fn fsyncFd(fd: i32) V {
        const ent = getEntry(fd, "fsync", false, false) orelse return .undef;
        ent.file.sync(global_io) catch |err| return NodeFs.throwFsError(err, "fsync", "");
        return .undef;
    }

    pub fn ftruncateFd(fd: i32, len_v: V) V {
        const ent = getEntry(fd, "ftruncate", false, false) orelse return .undef;
        var target_len: u64 = 0;
        if (!len_v.isUndef() and !len_v.isNil()) {
            if (!len_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"len\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(len_v.asNum()) or len_v.asNum() > max_safe_int) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"len\" is out of range",
                );
            }
            if (len_v.asNum() <= 0.0) {
                target_len = 0;
            } else {
                target_len = @intFromFloat(@trunc(len_v.asNum()));
            }
        }
        ent.file.setLength(
            global_io,
            target_len,
        ) catch |err| return NodeFs.throwFsError(err, "ftruncate", "");
        return .undef;
    }

    pub fn futimesFd(fd: i32, atime_v: V, mtime_v: V) V {
        const ent = getEntry(fd, "futime", false, false) orelse return .undef;
        const atime_sec = NodeFsExtra.parseTimeSec(atime_v) orelse return .undef;
        const mtime_sec = NodeFsExtra.parseTimeSec(mtime_v) orelse return .undef;
        ent.file.setTimestamps(
            global_io,
            .{
                .access_timestamp = .{ .new = NodeFsExtra.secToTimestamp(atime_sec) },
                .modify_timestamp = .{ .new = NodeFsExtra.secToTimestamp(mtime_sec) },
            },
        ) catch |err| return NodeFs.throwFsError(err, "futime", "");
        return .undef;
    }

    pub fn openSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        if (openInternal(path, Builtins.arg(args, 1))) |fd| {
            return num(@floatFromInt(fd));
        }
        return .undef;
    }

    pub fn closeSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "close") orelse return .undef;
        if (closeFd(fd)) {
            return .undef;
        }
        return throwEbadf("close");
    }

    pub fn readSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "read") orelse return .undef;
        const rn = readFd(
            fd,
            Builtins.arg(args, 1),
            Builtins.arg(args, 2),
            Builtins.arg(args, 3),
            Builtins.arg(args, 4),
        );
        if (rn) |n| {
            return num(@floatFromInt(n));
        }
        return .undef;
    }

    pub fn writeSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = requireFd(Builtins.arg(args, 0), "write") orelse return .undef;
        const wn = writeFd(
            fd,
            Builtins.arg(args, 1),
            Builtins.arg(args, 2),
            Builtins.arg(args, 3),
            Builtins.arg(args, 4),
        );
        if (wn) |n| {
            return num(@floatFromInt(n));
        }
        return .undef;
    }

    pub fn fstatSync(args: []const V) V {
        defer Builtins.release(args);
        if (requireFd(Builtins.arg(args, 0), "fstat")) |fd| {
            return fstatFd(fd, Builtins.arg(args, 1));
        }
        return .undef;
    }

    pub fn fsyncSync(args: []const V) V {
        defer Builtins.release(args);
        if (requireFd(Builtins.arg(args, 0), "fsync")) |fd| {
            return fsyncFd(fd);
        }
        return .undef;
    }

    pub fn ftruncateSync(args: []const V) V {
        defer Builtins.release(args);
        if (requireFd(Builtins.arg(args, 0), "ftruncate")) |fd| {
            return ftruncateFd(fd, Builtins.arg(args, 1));
        }
        return .undef;
    }

    pub fn futimesSync(args: []const V) V {
        defer Builtins.release(args);
        if (requireFd(Builtins.arg(args, 0), "futime")) |fd| {
            return futimesFd(fd, Builtins.arg(args, 1), Builtins.arg(args, 2));
        }
        return .undef;
    }
};
