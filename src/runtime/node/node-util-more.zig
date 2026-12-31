// Extended native node:util APIs: system error messages/map, formatWithOptions, toUSVString, parseEnv, MIMEType, and MIMEParams.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const IterMode = _zls.IterMode;
const NodeUtil = _zls.NodeUtil;
const NodeUtilExtra = _zls.NodeUtilExtra;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeUtilMore = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const DescRow = struct { name: []const u8, desc: []const u8 };

    const err_descs = [_]DescRow{
        .{ .name = "E2BIG", .desc = "argument list too long" },               .{ .name = "EACCES", .desc = "permission denied" },
        .{ .name = "EADDRINUSE", .desc = "address already in use" },          .{ .name = "EADDRNOTAVAIL", .desc = "address not available" },
        .{ .name = "EAFNOSUPPORT", .desc = "address family not supported" },  .{ .name = "EAGAIN", .desc = "resource temporarily unavailable" },
        .{ .name = "EALREADY", .desc = "connection already in progress" },    .{ .name = "EBADF", .desc = "bad file descriptor" },
        .{ .name = "EBUSY", .desc = "resource busy or locked" },              .{ .name = "ECANCELED", .desc = "operation canceled" },
        .{ .name = "ECHILD", .desc = "no child processes" },                  .{ .name = "ECONNABORTED", .desc = "software caused connection abort" },
        .{ .name = "ECONNREFUSED", .desc = "connection refused" },            .{ .name = "ECONNRESET", .desc = "connection reset by peer" },
        .{ .name = "EDESTADDRREQ", .desc = "destination address required" },  .{ .name = "EEXIST", .desc = "file already exists" },
        .{ .name = "EFAULT", .desc = "bad address in system call argument" }, .{ .name = "EFBIG", .desc = "file too large" },
        .{ .name = "EHOSTUNREACH", .desc = "host is unreachable" },           .{ .name = "EILSEQ", .desc = "illegal byte sequence" },
        .{ .name = "EINTR", .desc = "interrupted system call" },              .{ .name = "EINVAL", .desc = "invalid argument" },
        .{ .name = "EIO", .desc = "i/o error" },                              .{ .name = "EISCONN", .desc = "socket is already connected" },
        .{ .name = "EISDIR", .desc = "illegal operation on a directory" },    .{ .name = "ELOOP", .desc = "too many symbolic links encountered" },
        .{ .name = "EMFILE", .desc = "too many open files" },                 .{ .name = "EMLINK", .desc = "too many links" },
        .{ .name = "EMSGSIZE", .desc = "message too long" },                  .{ .name = "ENAMETOOLONG", .desc = "name too long" },
        .{ .name = "ENETDOWN", .desc = "network is down" },                   .{ .name = "ENETUNREACH", .desc = "network is unreachable" },
        .{ .name = "ENFILE", .desc = "file table overflow" },                 .{ .name = "ENOBUFS", .desc = "no buffer space available" },
        .{ .name = "ENODEV", .desc = "no such device" },                      .{ .name = "ENOENT", .desc = "no such file or directory" },
        .{ .name = "ENOEXEC", .desc = "exec format error" },                  .{ .name = "ENOMEM", .desc = "not enough memory" },
        .{ .name = "ENOPROTOOPT", .desc = "protocol not available" },         .{ .name = "ENOSPC", .desc = "no space left on device" },
        .{ .name = "ENOSYS", .desc = "function not implemented" },            .{ .name = "ENOTCONN", .desc = "socket is not connected" },
        .{ .name = "ENOTDIR", .desc = "not a directory" },                    .{ .name = "ENOTEMPTY", .desc = "directory not empty" },
        .{ .name = "ENOTSOCK", .desc = "socket operation on non-socket" },    .{ .name = "ENOTTY", .desc = "inappropriate ioctl for device" },
        .{ .name = "ENXIO", .desc = "no such device or address" },            .{ .name = "EOVERFLOW", .desc = "value too large for defined data type" },
        .{ .name = "EPERM", .desc = "operation not permitted" },              .{ .name = "EPIPE", .desc = "broken pipe" },
        .{ .name = "EPROTO", .desc = "protocol error" },                      .{ .name = "EPROTONOSUPPORT", .desc = "protocol not supported" },
        .{ .name = "EPROTOTYPE", .desc = "protocol wrong type for socket" },  .{ .name = "ERANGE", .desc = "result too large" },
        .{ .name = "EROFS", .desc = "read-only file system" },                .{ .name = "ESPIPE", .desc = "invalid seek" },
        .{ .name = "ESRCH", .desc = "no such process" },                      .{ .name = "ETIMEDOUT", .desc = "connection timed out" },
        .{ .name = "EXDEV", .desc = "cross-device link not permitted" },
    };

    fn descForName(name: []const u8) []const u8 {
        for (err_descs) |row| if (eq(u8, row.name, name)) return row.desc;
        return "unknown error";
    }
    fn getSystemErrorMessage(args: []const V) V {
        defer Builtins.release(args);
        const err_v = Builtins.arg(args, 0);
        if (!err_v.isNum()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"err\" argument must be of type number");
        const x = err_v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x >= 0.0 or x < -9_007_199_254_740_991.0) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"err\" is out of range. It must be a negative integer.");
        }
        const err_i: i64 = @intFromFloat(x);
        const rows: []const NodeUtilExtra.ErrRow = if (builtin.os.tag == .windows) &NodeUtilExtra.win_errors else &NodeUtilExtra.posix_errors;
        for (rows) |row| if (row.code == err_i) return str(descForName(row.name));
        return String.adopt(std.fmt.allocPrint(allocator, "Unknown system error {d}", .{err_i}) catch @panic("out of memory"));
    }
    fn getSystemErrorMap(args: []const V) V {
        defer Builtins.release(args);
        const map_v = Collection.makeTable(.map);
        const tbl = map_v.asCol().data.table.?;
        const rows: []const NodeUtilExtra.ErrRow = if (builtin.os.tag == .windows) &NodeUtilExtra.win_errors else &NodeUtilExtra.posix_errors;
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
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"inspectOptions\" argument must be of type object");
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
                    if (decodeWtf8Surrogate(owned, i + 3)) |s2| if (s2 >= 0xDC00 and s2 <= 0xDFFF) {
                        const cp: u21 = 0x10000 + (@as(u21, s1 - 0xD800) << 10) + @as(u21, s2 - 0xDC00);
                        var tmp: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                        out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                        i += 6;
                        continue;
                    };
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
                const esc: ?u8 = if (next == 'n') '\n' else if (next == 'r') '\r' else if (next == 't') '\t' else if (next == '"' or next == '\\') next else null;
                if (esc) |ch| out.append(allocator, ch) catch @panic("out of memory") else out.appendSlice(allocator, &.{ '\\', next }) catch @panic("out of memory");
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
        if (!v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"content\" argument must be of type string");
        const s = v.asStr().bytes;
        var pack: Pack = .{};
        defer pack.free();
        var i: usize = 0;
        while (i < s.len) {
            while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n')) i += 1;
            if (i >= s.len) break;
            if (s[i] == '#') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            if (std.mem.startsWith(u8, s[i..], "export") and i + 6 < s.len and (s[i + 6] == ' ' or s[i + 6] == '\t')) {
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
        while (it.next()) |pat| if (debugMatchPattern(pat, sec)) return true;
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
        const line = std.fmt.allocPrint(allocator, "{s} {d}: {s}", .{ frame.env[0].asStr().bytes, pid, msg.asStr().bytes }) catch @panic("out of memory");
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
        if (!sec_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"section\" argument must be of type string");
        const cb_v = Builtins.arg(args, 1);
        if (!cb_v.isUndef() and !cb_v.isCall()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"cb\" argument must be of type function");
        if (isDebugEnabled(sec_v.asStr().bytes)) {
            const up = upperStr(sec_v.asStr().bytes);
            if (cb_v.isCall()) return Callable.make(debuglogEnabledFn, 64, 0, &.{ up, Collection.make(true, &.{cb_v.read()}) });
            return Callable.make(debuglogEnabledFn, 64, 0, &.{up});
        }
        if (cb_v.isCall()) return Callable.make(debuglogNoopFn, 64, 0, &.{Collection.make(true, &.{cb_v.read()})});
        return Callable.make(debuglogNoopFn, 64, 0, &.{});
    }
    fn getDebuglogProp(cb: Callable, name: []const u8) ?V {
        if (!eq(u8, name, "enabled")) return null;
        if (cb.code == &debuglogEnabledFn) return boolean(true);
        if (cb.code == &debuglogNoopFn) return boolean(false);
        return null;
    }
};

const MimeParamEntry = struct {
    key: []u8,
    value: []u8,
};

pub const MimeParamsObj = struct {
    const eq = std.mem.eql;

    entries: std.ArrayList(MimeParamEntry) = .empty,

    fn create() *MimeParamsObj {
        const obj = allocator.create(MimeParamsObj) catch @panic("out of memory");
        obj.* = .{};
        return obj;
    }
    fn deinit(self: *MimeParamsObj) void {
        for (self.entries.items) |row| {
            RtHelpers.freeBytes(allocator, row.key);
            RtHelpers.freeBytes(allocator, row.value);
        }
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }
    fn clone(self: *const MimeParamsObj) *MimeParamsObj {
        const copy = create();
        for (self.entries.items) |row| {
            copy.entries.append(allocator, .{ .key = RtHelpers.dupeBytes(allocator, row.key), .value = RtHelpers.dupeBytes(allocator, row.value) }) catch @panic("out of memory");
        }
        return copy;
    }
    fn isHttpToken(s: []const u8) bool {
        if (s.len == 0) return false;
        for (s) |c| {
            const ok = (c >= '0' and c <= '9') or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
                std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
            if (!ok) return false;
        }
        return true;
    }
    fn isHttpQuotedStringToken(s: []const u8) bool {
        for (s) |c| if (c != '\t' and (c < 0x20 or c == 0x7F)) return false;
        return true;
    }
    fn lowerDupe(s: []const u8) []u8 {
        if (s.len == 0) return &.{};
        const out = allocator.alloc(u8, s.len) catch @panic("out of memory");
        for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }
    fn hasKey(self: *const MimeParamsObj, key: []const u8) bool {
        for (self.entries.items) |row| if (std.ascii.eqlIgnoreCase(row.key, key)) return true;
        return false;
    }
    fn serialize(self: *const MimeParamsObj) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (self.entries.items, 0..) |row, idx| {
            if (idx > 0) out.append(allocator, ';') catch @panic("out of memory");
            out.appendSlice(allocator, row.key) catch @panic("out of memory");
            out.append(allocator, '=') catch @panic("out of memory");
            if (isHttpToken(row.value)) {
                out.appendSlice(allocator, row.value) catch @panic("out of memory");
            } else {
                out.append(allocator, '"') catch @panic("out of memory");
                for (row.value) |c| {
                    if (c == '"' or c == '\\') out.append(allocator, '\\') catch @panic("out of memory");
                    out.append(allocator, c) catch @panic("out of memory");
                }
                out.append(allocator, '"') catch @panic("out of memory");
            }
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn getProperty(self: *const MimeParamsObj, name: []const u8) V {
        _ = self;
        for ([_][]const u8{ "get", "set", "has", "delete", "keys", "values", "entries", "toString" }) |m| if (eq(u8, name, m)) fail("MIMEParams methods require direct calls");
        return .undef;
    }
    fn setParam(self: *MimeParamsObj, key_raw: []const u8, val_raw: []const u8) V {
        if (!isHttpToken(key_raw) or !isHttpQuotedStringToken(val_raw)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid MIME parameter name or value");
        }
        const key_low = lowerDupe(key_raw);
        for (self.entries.items) |*row| {
            if (eq(u8, row.key, key_low)) {
                RtHelpers.freeBytes(allocator, key_low);
                RtHelpers.replaceStr(&row.value, val_raw);
                return .undef;
            }
        }
        self.entries.append(allocator, .{ .key = key_low, .value = RtHelpers.dupeBytes(allocator, val_raw) }) catch @panic("out of memory");
        return .undef;
    }
    fn makeIter(self: *const MimeParamsObj, mode: IterMode) V {
        var pack: Pack = .{};
        defer pack.free();
        for (self.entries.items) |row| {
            pack.add(switch (mode) {
                .keys => RtHelpers.makeStr(row.key),
                .values => RtHelpers.makeStr(row.value),
                .entries => Collection.make(true, &.{ RtHelpers.makeStr(row.key), RtHelpers.makeStr(row.value) }),
            });
        }
        const arr = Collection.make(true, pack.values.items);
        defer arr.drop();
        return Collection.makeIterator(arr.asCol(), .values);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.mime_params.?;
        if (comptime eq(u8, name, "toString")) return String.adopt(self.serialize());
        if (comptime eq(u8, name, "keys")) return self.makeIter(.keys);
        if (comptime eq(u8, name, "values")) return self.makeIter(.values);
        if (comptime eq(u8, name, "entries")) return self.makeIter(.entries);
        if (comptime eq(u8, name, "get") or eq(u8, name, "has") or eq(u8, name, "delete")) {
            if (args.len < 1) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" argument must be specified");
            const key = WebGlobals.toStringOwned(args[0]);
            defer allocator.free(key);
            if (comptime eq(u8, name, "has")) return boolean(self.hasKey(key));
            if (comptime eq(u8, name, "get")) {
                for (self.entries.items) |row| if (std.ascii.eqlIgnoreCase(row.key, key)) return RtHelpers.makeStr(row.value);
                return V.nil;
            }
            if (!use_arc) fail("MIMEParams mutation requires ARC");
            for (self.entries.items, 0..) |row, idx| {
                if (std.ascii.eqlIgnoreCase(row.key, key)) {
                    RtHelpers.freeBytes(allocator, row.key);
                    RtHelpers.freeBytes(allocator, row.value);
                    _ = self.entries.orderedRemove(idx);
                    break;
                }
            }
            return .undef;
        }
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("MIMEParams mutation requires ARC");
            if (args.len < 2) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" and \"value\" arguments must be specified");
            const k = WebGlobals.toStringOwned(args[0]);
            defer allocator.free(k);
            const v = WebGlobals.toStringOwned(args[1]);
            defer allocator.free(v);
            return self.setParam(k, v);
        }
        fail("unsupported MIMEParams method");
    }
};

pub const MimeTypeObj = struct {
    const eq = std.mem.eql;

    mime_type: []u8,
    subtype: []u8,
    params_col: *Collection,

    fn deinit(self: *MimeTypeObj) void {
        RtHelpers.freeBytes(allocator, self.mime_type);
        RtHelpers.freeBytes(allocator, self.subtype);
        self.params_col.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const MimeTypeObj, target: *Collection) bool {
        return self.params_col.reaches(target);
    }
    fn clone(self: *const MimeTypeObj) *MimeTypeObj {
        const copy = allocator.create(MimeTypeObj) catch @panic("out of memory");
        copy.* = .{
            .mime_type = RtHelpers.dupeBytes(allocator, self.mime_type),
            .subtype = RtHelpers.dupeBytes(allocator, self.subtype),
            .params_col = Collection.makePtr(.mime_params, "mime_params", self.params_col.data.mime_params.?.clone()).asCol(),
        };
        return copy;
    }
    fn parseQuotedParamValue(s: []const u8, pos: *usize) []u8 {
        var idx = pos.* + 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        while (idx < s.len) {
            const c = s[idx];
            if (c == '\\') {
                if (idx + 1 < s.len) {
                    out.append(allocator, s[idx + 1]) catch @panic("out of memory");
                    idx += 2;
                } else {
                    out.append(allocator, '\\') catch @panic("out of memory");
                    idx += 1;
                }
                continue;
            }
            if (c == '"') {
                idx += 1;
                break;
            }
            out.append(allocator, c) catch @panic("out of memory");
            idx += 1;
        }
        while (idx < s.len and s[idx] != ';') idx += 1;
        pos.* = idx;
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn parseParamsInto(params: *MimeParamsObj, s: []const u8, start_pos: usize) void {
        var pos = start_pos;
        while (pos < s.len) {
            if (s[pos] == ';') pos += 1;
            while (pos < s.len and (s[pos] == ' ' or s[pos] == '\t' or s[pos] == '\r' or s[pos] == '\n')) pos += 1;
            if (pos >= s.len) break;
            const name_start = pos;
            while (pos < s.len and s[pos] != ';' and s[pos] != '=') pos += 1;
            const raw_name = s[name_start..pos];
            if (pos >= s.len) break;
            if (s[pos] == ';') continue;
            pos += 1;
            if (pos >= s.len) break;
            const is_quoted = s[pos] == '"';
            const val_owned: []u8 = if (is_quoted)
                parseQuotedParamValue(s, &pos)
            else blk: {
                const vstart = pos;
                while (pos < s.len and s[pos] != ';') pos += 1;
                break :blk allocator.dupe(u8, std.mem.trimEnd(u8, s[vstart..pos], " \t\r\n")) catch @panic("out of memory");
            };
            if ((is_quoted or val_owned.len > 0) and MimeParamsObj.isHttpToken(raw_name) and MimeParamsObj.isHttpQuotedStringToken(val_owned) and !params.hasKey(raw_name)) {
                params.entries.append(allocator, .{ .key = MimeParamsObj.lowerDupe(raw_name), .value = val_owned }) catch @panic("out of memory");
            } else allocator.free(val_owned);
        }
    }
    fn parseInput(raw: []const u8) ?*MimeTypeObj {
        const s = std.mem.trim(u8, raw, " \t\r\n");
        const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
        const type_raw = s[0..slash];
        if (!MimeParamsObj.isHttpToken(type_raw)) return null;
        const after_slash = slash + 1;
        const semi_rel = std.mem.indexOfScalar(u8, s[after_slash..], ';');
        const sub_end = if (semi_rel) |r| after_slash + r else s.len;
        const sub_raw = std.mem.trimEnd(u8, s[after_slash..sub_end], " \t\r\n");
        if (!MimeParamsObj.isHttpToken(sub_raw)) return null;
        const params = MimeParamsObj.create();
        if (semi_rel != null) parseParamsInto(params, s, sub_end);
        const obj = allocator.create(MimeTypeObj) catch @panic("out of memory");
        obj.* = .{
            .mime_type = MimeParamsObj.lowerDupe(type_raw),
            .subtype = MimeParamsObj.lowerDupe(sub_raw),
            .params_col = Collection.makePtr(.mime_params, "mime_params", params).asCol(),
        };
        return obj;
    }
    fn formatFull(self: *const MimeTypeObj) []u8 {
        const ps = self.params_col.data.mime_params.?.serialize();
        defer allocator.free(ps);
        if (ps.len == 0) return std.mem.concat(allocator, u8, &.{ self.mime_type, "/", self.subtype }) catch @panic("out of memory");
        return std.mem.concat(allocator, u8, &.{ self.mime_type, "/", self.subtype, ";", ps }) catch @panic("out of memory");
    }
    fn create(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"input\" argument must be specified");
        const raw: []u8 = if (args[0].isCol() and args[0].asCol().kind == .mime_type)
            args[0].asCol().data.mime_type.?.formatFull()
        else
            WebGlobals.toStringOwned(args[0]);
        defer allocator.free(raw);
        const obj = parseInput(raw) orelse return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_MIME_SYNTAX", "Invalid MIME type");
        return Collection.makePtr(.mime_type, "mime_type", obj);
    }
    fn getProperty(self: *const MimeTypeObj, name: []const u8) V {
        if (eq(u8, name, "type")) return RtHelpers.makeStr(self.mime_type);
        if (eq(u8, name, "subtype")) return RtHelpers.makeStr(self.subtype);
        if (eq(u8, name, "essence")) return String.adopt(std.mem.concat(allocator, u8, &.{ self.mime_type, "/", self.subtype }) catch @panic("out of memory"));
        if (eq(u8, name, "params")) return self.params_col.read();
        if (eq(u8, name, "toString") or eq(u8, name, "toJSON")) fail("MIMEType methods require direct calls");
        return .undef;
    }
    fn setProperty(self: *MimeTypeObj, name: []const u8, value: V) void {
        if (!eq(u8, name, "type") and !eq(u8, name, "subtype")) return;
        const raw = WebGlobals.toStringOwned(value);
        defer allocator.free(raw);
        if (!MimeParamsObj.isHttpToken(raw)) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid MIME type or subtype");
            return;
        }
        const lowered = MimeParamsObj.lowerDupe(raw);
        if (eq(u8, name, "type")) RtHelpers.adoptStr(&self.mime_type, lowered) else RtHelpers.adoptStr(&self.subtype, lowered);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "toJSON")) return String.adopt(base.asCol().data.mime_type.?.formatFull());
        fail("unsupported MIMEType method");
    }
};
