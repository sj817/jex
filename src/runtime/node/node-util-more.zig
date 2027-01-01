// Extended native node:util APIs: system error messages/map, formatWithOptions, toUSVString,
// parseEnv, MIMEType, and MIMEParams.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeUtil = _zls.NodeUtil;
const NodeUtilExtra = _zls.NodeUtilExtra;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeUtilMore = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    const DescRow = struct { name: []const u8, desc: []const u8 };

    const err_descs = [_]DescRow{
        .{ .name = "E2BIG", .desc = "argument list too long" },
        .{ .name = "EACCES", .desc = "permission denied" },
        .{ .name = "EADDRINUSE", .desc = "address already in use" },
        .{ .name = "EADDRNOTAVAIL", .desc = "address not available" },
        .{ .name = "EAFNOSUPPORT", .desc = "address family not supported" },
        .{ .name = "EAGAIN", .desc = "resource temporarily unavailable" },
        .{ .name = "EALREADY", .desc = "connection already in progress" },
        .{ .name = "EBADF", .desc = "bad file descriptor" },
        .{ .name = "EBUSY", .desc = "resource busy or locked" },
        .{ .name = "ECANCELED", .desc = "operation canceled" },
        .{ .name = "ECHILD", .desc = "no child processes" },
        .{ .name = "ECONNABORTED", .desc = "software caused connection abort" },
        .{ .name = "ECONNREFUSED", .desc = "connection refused" },
        .{ .name = "ECONNRESET", .desc = "connection reset by peer" },
        .{ .name = "EDESTADDRREQ", .desc = "destination address required" },
        .{ .name = "EEXIST", .desc = "file already exists" },
        .{ .name = "EFAULT", .desc = "bad address in system call argument" },
        .{ .name = "EFBIG", .desc = "file too large" },
        .{ .name = "EHOSTUNREACH", .desc = "host is unreachable" },
        .{ .name = "EILSEQ", .desc = "illegal byte sequence" },
        .{ .name = "EINTR", .desc = "interrupted system call" },
        .{ .name = "EINVAL", .desc = "invalid argument" },
        .{ .name = "EIO", .desc = "i/o error" },
        .{ .name = "EISCONN", .desc = "socket is already connected" },
        .{ .name = "EISDIR", .desc = "illegal operation on a directory" },
        .{ .name = "ELOOP", .desc = "too many symbolic links encountered" },
        .{ .name = "EMFILE", .desc = "too many open files" },
        .{ .name = "EMLINK", .desc = "too many links" },
        .{ .name = "EMSGSIZE", .desc = "message too long" },
        .{ .name = "ENAMETOOLONG", .desc = "name too long" },
        .{ .name = "ENETDOWN", .desc = "network is down" },
        .{ .name = "ENETUNREACH", .desc = "network is unreachable" },
        .{ .name = "ENFILE", .desc = "file table overflow" },
        .{ .name = "ENOBUFS", .desc = "no buffer space available" },
        .{ .name = "ENODEV", .desc = "no such device" },
        .{ .name = "ENOENT", .desc = "no such file or directory" },
        .{ .name = "ENOEXEC", .desc = "exec format error" },
        .{ .name = "ENOMEM", .desc = "not enough memory" },
        .{ .name = "ENOPROTOOPT", .desc = "protocol not available" },
        .{ .name = "ENOSPC", .desc = "no space left on device" },
        .{ .name = "ENOSYS", .desc = "function not implemented" },
        .{ .name = "ENOTCONN", .desc = "socket is not connected" },
        .{ .name = "ENOTDIR", .desc = "not a directory" },
        .{ .name = "ENOTEMPTY", .desc = "directory not empty" },
        .{ .name = "ENOTSOCK", .desc = "socket operation on non-socket" },
        .{ .name = "ENOTTY", .desc = "inappropriate ioctl for device" },
        .{ .name = "ENXIO", .desc = "no such device or address" },
        .{ .name = "EOVERFLOW", .desc = "value too large for defined data type" },
        .{ .name = "EPERM", .desc = "operation not permitted" },
        .{ .name = "EPIPE", .desc = "broken pipe" },
        .{ .name = "EPROTO", .desc = "protocol error" },
        .{ .name = "EPROTONOSUPPORT", .desc = "protocol not supported" },
        .{ .name = "EPROTOTYPE", .desc = "protocol wrong type for socket" },
        .{ .name = "ERANGE", .desc = "result too large" },
        .{ .name = "EROFS", .desc = "read-only file system" },
        .{ .name = "ESPIPE", .desc = "invalid seek" },
        .{ .name = "ESRCH", .desc = "no such process" },
        .{ .name = "ETIMEDOUT", .desc = "connection timed out" },
        .{ .name = "EXDEV", .desc = "cross-device link not permitted" },
    };

    fn descForName(name: []const u8) []const u8 {
        for (err_descs) |row| {
            if (eq(u8, row.name, name)) return row.desc;
        }

        return "unknown error";
    }

    fn getSystemErrorMessage(args: []const V) V {
        defer Builtins.release(args);
        const err_v = Builtins.arg(args, 0);

        if (!err_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"err\" argument must be of type number",
            );
        }
        const x = err_v.asNum();

        if (!std.math.isFinite(x) or @trunc(x) != x or x >= 0.0 or x < -9_007_199_254_740_991.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"err\" is out of range. It must be a negative integer.",
            );
        }
        const err_i: i64 = @intFromFloat(x);
        const rows: []const NodeUtilExtra.ErrRow =
            if (builtin.os.tag == .windows)
                &NodeUtilExtra.win_errors
            else
                &NodeUtilExtra.posix_errors;

        for (rows) |row| {
            if (row.code == err_i) return str(descForName(row.name));
        }
        const msg = std.fmt.allocPrint(allocator, "Unknown system error {d}", .{err_i}) catch
            @panic("out of memory");

        return String.adopt(msg);
    }

    fn getSystemErrorMap(args: []const V) V {
        defer Builtins.release(args);
        const map_v = Collection.makeTable(.map);
        const tbl = map_v.asCol().data.table.?;
        const rows: []const NodeUtilExtra.ErrRow =
            if (builtin.os.tag == .windows)
                &NodeUtilExtra.win_errors
            else
                &NodeUtilExtra.posix_errors;

        for (rows) |row| {
            const pair = Collection.make(true, &.{ str(row.name), str(descForName(row.name)) });
            defer pair.drop();
            tbl.set(map_v.asCol(), num(@floatFromInt(row.code)), pair, false);
        }

        return map_v;
    }

    fn formatWithOptions(args: []const V) V {
        const opts = Builtins.arg(args, 0);
        if (!opts.isCol() or opts.asCol().kind != .object) {
            Builtins.release(args);
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"inspectOptions\" argument must be of type object",
            );
        }
        args[0].drop();
        return NodeUtil.format(args[1..]);
    }

    fn decodeWtf8Surrogate(bytes: []const u8, pos: usize) ?u16 {
        if (pos + 2 >= bytes.len or bytes[pos] != 0xED) return null;
        const b1 = bytes[pos + 1];
        const b2 = bytes[pos + 2];
        if (b1 < 0xA0 or b1 > 0xBF or b2 < 0x80 or b2 > 0xBF) return null;
        return (@as(u16, 0x0D) << 12) | (@as(u16, b1 & 0x3F) << 6) | @as(u16, b2 & 0x3F);
    }

    fn toUSVString(args: []const V) V {
        defer Builtins.release(args);
        const owned = WebGlobals.toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(owned);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < owned.len) {
            if (decodeWtf8Surrogate(owned, i)) |s1| {
                if (s1 >= 0xD800 and s1 <= 0xDBFF) {
                    if (decodeWtf8Surrogate(owned, i + 3)) |s2| {
                        if (s2 >= 0xDC00 and s2 <= 0xDFFF) {
                            const cp: u21 = 0x10000 + (@as(u21, s1 - 0xD800) << 10) + @as(u21, s2 - 0xDC00);
                            var tmp: [4]u8 = undefined;
                            const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                            out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                            i += 6;
                            continue;
                        }
                    }
                }
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 3;
                continue;
            }
            const seq_len = std.unicode.utf8ByteSequenceLength(owned[i]) catch {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
                continue;
            };
            if (i + seq_len <= owned.len and std.unicode.utf8ValidateSlice(owned[i..][0..seq_len])) {
                out.appendSlice(allocator, owned[i..][0..seq_len]) catch @panic("out of memory");
                i += seq_len;
            } else {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn parseQuotedEnvValue(s: []const u8, pos: *usize, quote: u8) ?[]u8 {
        var idx = pos.* + 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        while (idx < s.len) {
            if (quote == '"' and s[idx] == '\\' and idx + 1 < s.len) {
                const next = s[idx + 1];
                const esc: ?u8 =
                    if (next == 'n')
                        '\n'
                    else if (next == 'r')
                        '\r'
                    else if (next == 't')
                        '\t'
                    else if (next == '"' or next == '\\')
                        next
                    else
                        null;
                if (esc) |ch| {
                    out.append(allocator, ch) catch @panic("out of memory");
                } else {
                    out.appendSlice(allocator, &.{ '\\', next }) catch @panic("out of memory");
                }
                idx += 2;
                continue;
            }
            if (s[idx] == quote) {
                idx += 1;
                while (idx < s.len and s[idx] != '\n') idx += 1;
                if (idx < s.len and s[idx] == '\n') idx += 1;
                pos.* = idx;
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            }
            out.append(allocator, s[idx]) catch @panic("out of memory");
            idx += 1;
        }
        return null;
    }

    fn parseUnquotedEnvValue(s: []const u8, pos: *usize) []u8 {
        const start = pos.*;
        var line_end = start;
        while (line_end < s.len and s[line_end] != '\n') line_end += 1;
        var raw = s[start..line_end];
        if (raw.len > 0 and raw[raw.len - 1] == '\r') raw = raw[0 .. raw.len - 1];
        if (std.mem.indexOfScalar(u8, raw, '#')) |hash_pos| raw = raw[0..hash_pos];
        pos.* = if (line_end < s.len) line_end + 1 else s.len;
        return allocator.dupe(u8, std.mem.trim(u8, raw, " \t\r")) catch @panic("out of memory");
    }

    fn parseEnv(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"content\" argument must be of type string",
            );
        }
        const s = v.asStr().bytes;
        var pack: Pack = .{};
        defer pack.free();
        var i: usize = 0;
        while (i < s.len) {
            while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n')) {
                i += 1;
            }
            if (i >= s.len) break;
            if (s[i] == '#') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            if (std.mem.startsWith(u8, s[i..], "export") and
                i + 6 < s.len and
                (s[i + 6] == ' ' or s[i + 6] == '\t'))
            {
                i += 6;
                while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
            }
            const key_start = i;
            while (i < s.len and s[i] != '=' and s[i] != '\n' and s[i] != '\r') i += 1;
            if (i >= s.len or s[i] != '=') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            const key = std.mem.trim(u8, s[key_start..i], " \t");
            i += 1;
            while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
            if (key.len == 0) {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            const val_bytes: []u8 = if (i < s.len and (s[i] == '"' or s[i] == '\'' or s[i] == '`'))
                (parseQuotedEnvValue(s, &i, s[i]) orelse parseUnquotedEnvValue(s, &i))
            else
                parseUnquotedEnvValue(s, &i);
            pack.field(RtHelpers.makeStr(key), String.adopt(val_bytes));
        }
        return Collection.make(false, pack.values.items);
    }

    fn debugMatchPattern(pat: []const u8, sec: []const u8) bool {
        if (pat.len == 0) return false;
        var pi: usize = 0;
        var si: usize = 0;
        var star_p: ?usize = null;
        var star_s: usize = 0;
        while (si < sec.len) {
            if (pi < pat.len and pat[pi] == '*') {
                star_p = pi;
                pi += 1;
                star_s = si;
            } else if (pi < pat.len and std.ascii.toUpper(pat[pi]) == std.ascii.toUpper(sec[si])) {
                pi += 1;
                si += 1;
            } else if (star_p) |sp| {
                pi = sp + 1;
                star_s += 1;
                si = star_s;
            } else return false;
        }
        while (pi < pat.len and pat[pi] == '*') pi += 1;
        return pi == pat.len;
    }

    fn isDebugEnabled(sec: []const u8) bool {
        const raw = ProcessBuiltin.envMap().get("NODE_DEBUG") orelse return false;
        if (raw.len == 0) return false;
        var it = std.mem.splitScalar(u8, raw, ',');
        while (it.next()) |pat| {
            if (debugMatchPattern(pat, sec)) return true;
        }
        return false;
    }

    fn upperStr(s: []const u8) V {
        if (s.len == 0) return str("");
        const out = allocator.alloc(u8, s.len) catch @panic("out of memory");
        for (s, 0..) |c, i| out[i] = std.ascii.toUpper(c);
        return String.adopt(out);
    }

    fn debuglogEnabledFn(frame: Frame) V {
        if (frame.env.len > 1) {
            const box = frame.env[1].asCol();
            if (box.items[0].isCall()) {
                const cb = box.items[0];
                box.items[0] = .undef;
                defer cb.drop();
                cb.asCall().call(&.{Callable.make(debuglogEnabledFn, 64, 0, &.{frame.env[0].read()})}).drop();
                if (pending != null) {
                    Builtins.release(frame.args);
                    return .undef;
                }
            }
        }
        const msg = NodeUtil.format(frame.args);
        defer msg.drop();
        const pid: u64 = @intFromFloat(ProcessBuiltin.getPid().asNum());
        const line = std.fmt.allocPrint(
            allocator,
            "{s} {d}: {s}",
            .{ frame.env[0].asStr().bytes, pid, msg.asStr().bytes },
        ) catch
            @panic("out of memory");
        defer allocator.free(line);
        WebGlobals.writeLine(line, true);
        return .undef;
    }

    fn debuglogNoopFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len > 0) {
            const box = frame.env[0].asCol();
            if (box.items[0].isCall()) {
                const cb = box.items[0];
                box.items[0] = .undef;
                defer cb.drop();
                cb.asCall().call(&.{Callable.make(debuglogNoopFn, 64, 0, &.{})}).drop();
            }
        }
        return .undef;
    }

    fn debuglog(args: []const V) V {
        defer Builtins.release(args);
        const sec_v = Builtins.arg(args, 0);
        if (!sec_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"section\" argument must be of type string",
            );
        }
        const cb_v = Builtins.arg(args, 1);
        if (!cb_v.isUndef() and !cb_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"cb\" argument must be of type function",
            );
        }
        if (isDebugEnabled(sec_v.asStr().bytes)) {
            const up = upperStr(sec_v.asStr().bytes);
            if (cb_v.isCall()) {
                return Callable.make(
                    debuglogEnabledFn,
                    64,
                    0,
                    &.{ up, Collection.make(true, &.{cb_v.read()}) },
                );
            }
            return Callable.make(debuglogEnabledFn, 64, 0, &.{up});
        }
        if (cb_v.isCall()) {
            return Callable.make(debuglogNoopFn, 64, 0, &.{Collection.make(true, &.{cb_v.read()})});
        }
        return Callable.make(debuglogNoopFn, 64, 0, &.{});
    }

    fn getDebuglogProp(cb: Callable, name: []const u8) ?V {
        if (!eq(u8, name, "enabled")) return null;
        if (cb.code == &debuglogEnabledFn) return boolean(true);
        if (cb.code == &debuglogNoopFn) return boolean(false);
        return null;
    }
};
// @jex-rt:end
