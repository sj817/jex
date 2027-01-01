// Extended native node:net APIs: SocketAddress and BlockList.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const formatIp = _zls.formatIp;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const NetSocketAddrObj = struct {
    const eq = std.mem.eql;

    address: []u8,
    is_v6: bool,
    port: u16,
    flowlabel: u32,

    fn make(addr_str: []const u8, is_v6: bool, port: u16, flowlabel: u32) V {
        const obj = allocator.create(NetSocketAddrObj) catch @panic("out of memory");
        obj.* = .{
            .address = RtHelpers.dupeBytes(allocator, addr_str),
            .is_v6 = is_v6,
            .port = port,
            .flowlabel = flowlabel,
        };
        return Collection.makePtr(.net_sockaddr, "net_sockaddr", obj);
    }

    fn clone(self: *const NetSocketAddrObj) *NetSocketAddrObj {
        const copy = allocator.create(NetSocketAddrObj) catch @panic("out of memory");
        copy.* = .{
            .address = RtHelpers.dupeBytes(allocator, self.address),
            .is_v6 = self.is_v6,
            .port = self.port,
            .flowlabel = self.flowlabel,
        };
        return copy;
    }

    fn deinit(self: *NetSocketAddrObj) void {
        RtHelpers.freeBytes(allocator, self.address);
        allocator.destroy(self);
    }

    fn parseIpStrict(s: []const u8) ?std.Io.net.IpAddress {
        if (s.len == 0) return null;
        for (s) |c| {
            if (c == '[' or c == ']' or c == '%') return null;
        }
        return std.Io.net.IpAddress.parse(s, 0) catch null;
    }

    fn parsePortDigits(s: []const u8) ?u16 {
        if (s.len == 0) return null;
        for (s) |c| {
            if (c < '0' or c > '9') return null;
        }
        return std.fmt.parseInt(u16, s, 10) catch null;
    }

    fn parseFamilyOpt(v: V, out_v6: *bool) bool {
        if (v.isUndef()) return true;
        if (!v.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.family\" property must be of type string",
            );
            return false;
        }
        if (std.ascii.eqlIgnoreCase(v.asStr().bytes, "ipv4")) {
            out_v6.* = false;
            return true;
        }
        if (std.ascii.eqlIgnoreCase(v.asStr().bytes, "ipv6")) {
            out_v6.* = true;
            return true;
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "The property 'options.family' must be one of 'ipv4' or 'ipv6'",
        );
        return false;
    }

    fn parsePortOpt(v: V, out_port: *u16) bool {
        if (v.isUndef()) return true;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.port\" property must be of type number",
            );
            return false;
        }
        if (!std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < 0.0 or
            v.asNum() > 65535.0)
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_SOCKET_BAD_PORT",
                "Port should be >= 0 and < 65536",
            );
            return false;
        }
        out_port.* = @intFromFloat(v.asNum());
        return true;
    }

    fn parseFlowlabelOpt(v: V, is_v6: bool, out_flow: *u32) bool {
        if (v.isUndef()) return true;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.flowlabel\" property must be of type number",
            );
            return false;
        }
        if (!std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < 0.0 or
            v.asNum() > 1048575.0)
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"options.flowlabel\" is out of range. It must be >= 0 and <= 1048575",
            );
            return false;
        }
        const flow: u32 = @intFromFloat(v.asNum());
        if (!is_v6 and flow != 0) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The property 'options.flowlabel' is not valid for IPv4",
            );
            return false;
        }
        out_flow.* = flow;
        return true;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const opts = Builtins.arg(args, 0);
        var is_v6 = false;
        var addr_raw: ?[]const u8 = null;
        var port: u16 = 0;
        var flowlabel: u32 = 0;
        if (!opts.isUndef()) {
            if (!opts.isCol() or opts.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            const obj = opts.asCol();
            if (obj.lookup("family")) |sl| {
                if (!parseFamilyOpt(sl.*, &is_v6)) return .undef;
            }
            if (obj.lookup("address")) |sl| {
                if (!sl.*.isUndef()) {
                    if (!sl.*.isStr()) {
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.address\" property must be of type string",
                        );
                    }
                    addr_raw = sl.asStr().bytes;
                }
            }
            if (obj.lookup("port")) |sl| {
                if (!parsePortOpt(sl.*, &port)) return .undef;
            }
            if (obj.lookup("flowlabel")) |sl| {
                if (!parseFlowlabelOpt(sl.*, is_v6, &flowlabel)) return .undef;
            }
        }
        const raw = addr_raw orelse if (is_v6) "::" else "127.0.0.1";
        const parsed = parseIpStrict(raw) orelse
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ADDRESS", "Invalid IP address");
        if ((parsed == .ip6) != is_v6) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ADDRESS",
                "IP address does not match family",
            );
        }
        var buf: [64]u8 = undefined;
        return make(formatIp(parsed, &buf), is_v6, port, flowlabel);
    }

    fn parseStatic(args: []const V) V {
        defer Builtins.release(args);
        const inp = Builtins.arg(args, 0);
        if (!inp.isStr() or inp.asStr().bytes.len == 0) return .undef;
        const s = inp.asStr().bytes;
        var buf: [64]u8 = undefined;
        if (s[0] == '[') {
            const close_idx = std.mem.indexOfScalar(u8, s, ']') orelse return .undef;
            const host = s[1..close_idx];
            const rest = s[close_idx + 1 ..];
            var port: u16 = 0;
            if (rest.len > 0) {
                if (rest[0] != ':') return .undef;
                port = parsePortDigits(rest[1..]) orelse return .undef;
            }
            const parsed = parseIpStrict(host) orelse return .undef;
            if (parsed != .ip6) return .undef;
            return make(formatIp(parsed, &buf), true, port, 0);
        }
        var host = s;
        var port: u16 = 0;
        if (std.mem.indexOfScalar(u8, s, ':')) |colon| {
            if (std.mem.indexOfScalar(u8, s[colon + 1 ..], ':') != null) return .undef;
            host = s[0..colon];
            port = parsePortDigits(s[colon + 1 ..]) orelse return .undef;
        }
        const parsed = parseIpStrict(host) orelse return .undef;
        if (parsed != .ip4) return .undef;
        return make(formatIp(parsed, &buf), false, port, 0);
    }

    fn getProperty(self: *const NetSocketAddrObj, name: []const u8) V {
        if (eq(u8, name, "address")) return RtHelpers.makeStr(self.address);
        if (eq(u8, name, "family")) {
            return str(if (self.is_v6) "ipv6" else "ipv4");
        }
        if (eq(u8, name, "port")) return num(@floatFromInt(self.port));
        if (eq(u8, name, "flowlabel")) return num(@floatFromInt(self.flowlabel));
        return .undef;
    }
};

pub const NetUnix = struct {
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const is_posix = !is_windows and builtin.os.tag != .wasi;

    const Target = union(enum) {
        tcp: struct { port: u16, host: []const u8, cb: ?V },
        unix: struct {
            path: []const u8,
            cb: ?V,
            readable_all: bool = false,
            writable_all: bool = false,
        },
    };

    fn isPipePath(s: []const u8) bool {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        if (trimmed.len == 0) return false;
        const n = std.fmt.parseFloat(f64, trimmed) catch return true;
        return !std.math.isFinite(n) or n < 0.0;
    }

    fn isWinNamedPipe(raw: []const u8) bool {
        if (raw.len < 9) return false;
        const slash0 =
            (raw[0] == '\\' and raw[1] == '\\' and
                (raw[2] == '.' or raw[2] == '?') and raw[3] == '\\' and raw[8] == '\\');
        const slash1 =
            (raw[0] == '/' and raw[1] == '/' and
                (raw[2] == '.' or raw[2] == '?') and raw[3] == '/' and raw[8] == '/');
        return (slash0 or slash1) and std.ascii.eqlIgnoreCase(raw[4..8], "pipe");
    }

    fn resolveFsPath(alloc: std.mem.Allocator, raw: []const u8) []u8 {
        if (comptime is_windows) {
            if (isWinNamedPipe(raw)) {
                var h: u64 = 0xcbf29ce484222325;
                for (raw[9..]) |c| {
                    const b: u8 = if (c == '/') '\\' else std.ascii.toLower(c);
                    h = (h ^ b) *% 0x100000001b3;
                }
                const tmp_dir = ProcessBuiltin.envMap().get("TEMP") orelse
                    ProcessBuiltin.envMap().get("TMP") orelse ".";
                return std.fmt.allocPrint(alloc, "{s}\\jex-ipc-{x:0>16}.sock", .{ tmp_dir, h }) catch
                    @panic("out of memory");
            }
        }
        return RtHelpers.dupeBytes(alloc, raw);
    }

    fn firstCallable(slice: []const V) ?V {
        for (slice) |v| {
            if (v.isCall()) return v;
        }
        return null;
    }

    fn optBool(obj: *Collection, k: []const u8) bool {
        const sl = obj.lookup(k) orelse return false;
        return sl.*.isBool() and sl.asBool();
    }

    fn parseOptPath(obj: *Collection, has_path: *bool) ?[]const u8 {
        const ps = obj.lookup("path") orelse return null;
        if (ps.*.isUndef() or ps.*.isNil()) return null;
        has_path.* = true;
        if (!ps.*.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.path\" property must be of type string",
            );
            return null;
        }
        if (ps.asStr().bytes.len == 0) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The property 'options.path' cannot be empty",
            );
            return null;
        }
        return ps.asStr().bytes;
    }

    fn parseListenTarget(args: []const V) ?Target {
        const a0 = Builtins.arg(args, 0);
        if (a0.isStr() and isPipePath(a0.asStr().bytes)) {
            return .{ .unix = .{
                .path = a0.asStr().bytes,
                .cb = if (args.len > 1) firstCallable(args[1..]) else null,
            } };
        }
        if (a0.isCol() and a0.asCol().kind == .object) {
            var has_path = false;
            const path = parseOptPath(a0.asCol(), &has_path);
            if (has_path) {
                const p = path orelse return null;
                return .{ .unix = .{
                    .path = p,
                    .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null,
                    .readable_all = optBool(a0.asCol(), "readableAll"),
                    .writable_all = optBool(a0.asCol(), "writableAll"),
                } };
            }
        }
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        return .{ .tcp = .{ .port = spec.port, .host = spec.host, .cb = spec.cb } };
    }

    fn parseConnectTarget(args: []const V) ?Target {
        const a0 = Builtins.arg(args, 0);
        if (a0.isStr() and isPipePath(a0.asStr().bytes)) {
            return .{ .unix = .{
                .path = a0.asStr().bytes,
                .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null,
            } };
        }
        if (a0.isCol() and a0.asCol().kind == .object) {
            var has_path = false;
            const path = parseOptPath(a0.asCol(), &has_path);
            if (has_path) {
                return .{ .unix = .{
                    .path = path orelse return null,
                    .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null,
                } };
            }
            const has_port = b363: {
                if (a0.asCol().lookup("port")) |ps| {
                    break :b363 !ps.*.isUndef() and !ps.*.isNil();
                } else {
                    break :b363 false;
                }
            };
            if (!has_port) {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_SOCKET_BAD_PORT",
                    "Port should be >= 0 and < 65536",
                );
                return null;
            }
        } else if (a0.isUndef() or a0.isNil() or a0.isCall()) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_SOCKET_BAD_PORT",
                "Port should be >= 0 and < 65536",
            );
            return null;
        }
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        return .{ .tcp = .{ .port = spec.port, .host = spec.host, .cb = spec.cb } };
    }

    fn listenUnix(fs_path: []const u8, readable_all: bool, writable_all: bool) !std.Io.net.Server {
        const ua = try std.Io.net.UnixAddress.init(fs_path);
        const srv = try ua.listen(global_io, .{});
        if (comptime is_posix) {
            if ((readable_all or writable_all) and fs_path.len > 0 and fs_path[0] != 0) {
                var zbuf: [std.fs.max_path_bytes]u8 = undefined;
                if (std.fmt.bufPrintZ(&zbuf, "{s}", .{fs_path})) |zp| {
                    const mode: std.posix.mode_t = b391: {
                        if (readable_all and writable_all) {
                            break :b391 0o666;
                        } else if (readable_all) {
                            break :b391 0o644;
                        } else {
                            break :b391 0o622;
                        }
                    };
                    if (comptime @hasDecl(std.posix.system, "chmod")) {
                        _ = std.posix.system.chmod(zp.ptr, mode);
                    }
                } else |_| {}
            }
        }
        return srv;
    }

    fn connectUnix(fs_path: []const u8) !std.Io.net.Stream {
        if (fs_path.len > 0 and fs_path[0] != 0) {
            std.Io.Dir.cwd().access(global_io, fs_path, .{}) catch return error.FileNotFound;
        }
        const ua = try std.Io.net.UnixAddress.init(fs_path);
        return ua.connect(global_io);
    }

    fn wakeUnixServer(fs_path: []const u8) ?std.Io.net.Stream {
        const ua = std.Io.net.UnixAddress.init(fs_path) catch return null;
        return ua.connect(global_io) catch null;
    }

    fn unlinkSocket(fs_path: []const u8) void {
        if (fs_path.len == 0 or fs_path[0] == 0) return;
        std.Io.Dir.cwd().deleteFile(global_io, fs_path) catch {};
    }

    fn mapListenErr(err: anyerror) []const u8 {
        return switch (err) {
            error.AddressInUse => "EADDRINUSE",
            error.AccessDenied, error.PermissionDenied => "EACCES",
            error.FileNotFound, error.NotDir => "ENOENT",
            error.NameTooLong => "EINVAL",
            else => "EADDRNOTAVAIL",
        };
    }

    fn mapConnectErr(err: anyerror) []const u8 {
        return switch (err) {
            error.FileNotFound, error.NotDir => "ENOENT",
            error.AccessDenied, error.PermissionDenied => "EACCES",
            error.NameTooLong => "EINVAL",
            else => "ECONNREFUSED",
        };
    }
};
