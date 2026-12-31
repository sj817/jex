// Extended native node:net APIs: SocketAddress and BlockList.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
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
        for (s) |c| if (c == '[' or c == ']' or c == '%') return null;
        return std.Io.net.IpAddress.parse(s, 0) catch null;
    }

    fn parsePortDigits(s: []const u8) ?u16 {
        if (s.len == 0) return null;
        for (s) |c| if (c < '0' or c > '9') return null;
        return std.fmt.parseInt(u16, s, 10) catch null;
    }

    fn parseFamilyOpt(v: V, out_v6: *bool) bool {
        if (v.isUndef()) return true;
        if (!v.isStr()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.family\" property must be of type string");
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
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.family' must be one of 'ipv4' or 'ipv6'");
        return false;
    }

    fn parsePortOpt(v: V, out_port: *u16) bool {
        if (v.isUndef()) return true;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.port\" property must be of type number");
            return false;
        }
        if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < 0.0 or v.asNum() > 65535.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be >= 0 and < 65536");
            return false;
        }
        out_port.* = @intFromFloat(v.asNum());
        return true;
    }

    fn parseFlowlabelOpt(v: V, is_v6: bool, out_flow: *u32) bool {
        if (v.isUndef()) return true;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.flowlabel\" property must be of type number");
            return false;
        }
        if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < 0.0 or v.asNum() > 1048575.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.flowlabel\" is out of range. It must be >= 0 and <= 1048575");
            return false;
        }
        const flow: u32 = @intFromFloat(v.asNum());
        if (!is_v6 and flow != 0) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.flowlabel' is not valid for IPv4");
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
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            const obj = opts.asCol();
            if (obj.lookup("family")) |sl| if (!parseFamilyOpt(sl.*, &is_v6)) return .undef;
            if (obj.lookup("address")) |sl| if (!sl.*.isUndef()) {
                if (!sl.*.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.address\" property must be of type string");
                addr_raw = sl.asStr().bytes;
            };
            if (obj.lookup("port")) |sl| if (!parsePortOpt(sl.*, &port)) return .undef;
            if (obj.lookup("flowlabel")) |sl| if (!parseFlowlabelOpt(sl.*, is_v6, &flowlabel)) return .undef;
        }
        const raw = addr_raw orelse if (is_v6) "::" else "127.0.0.1";
        const parsed = parseIpStrict(raw) orelse return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ADDRESS", "Invalid IP address");
        if ((parsed == .ip6) != is_v6) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ADDRESS", "IP address does not match family");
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
        if (eq(u8, name, "family")) return str(if (self.is_v6) "ipv6" else "ipv4");
        if (eq(u8, name, "port")) return num(@floatFromInt(self.port));
        if (eq(u8, name, "flowlabel")) return num(@floatFromInt(self.flowlabel));
        return .undef;
    }
};

pub const NetBlockListObj = struct {
    const eq = std.mem.eql;
    const ParsedAddr = struct { is_v6: bool, ip: [16]u8 };
    const Rule = union(enum) {
        addr: struct { is_v6: bool, ip: [16]u8 },
        range: struct { is_v6: bool, start: [16]u8, end: [16]u8 },
        subnet: struct { is_v6: bool, net: [16]u8, prefix: u8 },
    };

    rules: std.ArrayList(Rule) = .empty,

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const obj = allocator.create(NetBlockListObj) catch @panic("out of memory");
        obj.* = .{};
        return Collection.makePtr(.net_blocklist, "net_blocklist", obj);
    }

    fn clone(self: *const NetBlockListObj) *NetBlockListObj {
        const copy = allocator.create(NetBlockListObj) catch @panic("out of memory");
        copy.* = .{};
        copy.rules.appendSlice(allocator, self.rules.items) catch @panic("out of memory");
        return copy;
    }

    fn deinit(self: *NetBlockListObj) void {
        self.rules.deinit(allocator);
        allocator.destroy(self);
    }

    fn isBlockList(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v.isCol() and v.asCol().kind == .net_blocklist);
    }

    fn ipToAddr(is_v6: bool, ip: [16]u8) std.Io.net.IpAddress {
        if (is_v6) {
            var a6 = std.Io.net.Ip6Address.loopback(0);
            a6.bytes = ip;
            return .{ .ip6 = a6 };
        }
        var a4 = std.Io.net.Ip4Address.loopback(0);
        a4.bytes = ip[0..4].*;
        return .{ .ip4 = a4 };
    }

    fn addrToBytes(addr: std.Io.net.IpAddress) ParsedAddr {
        var ip: [16]u8 = @splat(0);
        switch (addr) {
            .ip4 => |a| {
                @memcpy(ip[0..4], &a.bytes);
                return .{ .is_v6 = false, .ip = ip };
            },
            .ip6 => |a| {
                ip = a.bytes;
                return .{ .is_v6 = true, .ip = ip };
            },
        }
    }

    fn parseAddrArg(addr_v: V, type_v: V) ?ParsedAddr {
        if (addr_v.isCol() and addr_v.asCol().kind == .net_sockaddr) {
            const sa = addr_v.asCol().data.net_sockaddr.?;
            const parsed = NetSocketAddrObj.parseIpStrict(sa.address) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_IP_ADDRESS", "Invalid IP address");
                return null;
            };
            return addrToBytes(parsed);
        }
        if (!addr_v.isStr()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"address\" argument must be of type string or an instance of SocketAddress");
            return null;
        }
        var is_v6 = false;
        if (!type_v.isUndef()) {
            if (!type_v.isStr()) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"type\" argument must be of type string");
                return null;
            }
            if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "ipv4")) {
                is_v6 = false;
            } else if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "ipv6")) {
                is_v6 = true;
            } else {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'type' must be 'ipv4' or 'ipv6'");
                return null;
            }
        }
        const parsed = NetSocketAddrObj.parseIpStrict(addr_v.asStr().bytes) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_IP_ADDRESS", "Invalid IP address");
            return null;
        };
        if ((parsed == .ip6) != is_v6) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_IP_ADDRESS", "IP address does not match family");
            return null;
        }
        return addrToBytes(parsed);
    }

    fn maskIp(ip: *[16]u8, is_v6: bool, prefix: u8) void {
        const len: usize = if (is_v6) 16 else 4;
        const full: usize = @as(usize, prefix) / 8;
        const rem: u3 = @intCast(prefix % 8);
        var i: usize = full;
        if (i < len and rem > 0) {
            const mask: u8 = @as(u8, 0xFF) << @intCast(8 - @as(u4, rem));
            ip[i] &= mask;
            i += 1;
        }
        while (i < len) : (i += 1) ip[i] = 0;
    }

    fn isV4MappedV6(ip: [16]u8) bool {
        return eq(u8, ip[0..10], &([1]u8{0} ** 10)) and ip[10] == 0xFF and ip[11] == 0xFF;
    }

    fn ruleIsV6(rule: Rule) bool {
        return switch (rule) {
            .addr => |r| r.is_v6,
            .range => |r| r.is_v6,
            .subnet => |r| r.is_v6,
        };
    }

    fn matchesSameFamily(rule: Rule, q_ip: [16]u8) bool {
        switch (rule) {
            .addr => |r| {
                const len: usize = if (r.is_v6) 16 else 4;
                return eq(u8, q_ip[0..len], r.ip[0..len]);
            },
            .range => |r| {
                const len: usize = if (r.is_v6) 16 else 4;
                return std.mem.order(u8, q_ip[0..len], r.start[0..len]) != .lt and
                    std.mem.order(u8, q_ip[0..len], r.end[0..len]) != .gt;
            },
            .subnet => |r| {
                const len: usize = if (r.is_v6) 16 else 4;
                var masked = q_ip;
                maskIp(&masked, r.is_v6, r.prefix);
                return eq(u8, masked[0..len], r.net[0..len]);
            },
        }
    }

    fn matches(self: *const NetBlockListObj, q: ParsedAddr) bool {
        var v4_mapped: ?[16]u8 = null;
        if (q.is_v6 and isV4MappedV6(q.ip)) {
            var tmp: [16]u8 = @splat(0);
            @memcpy(tmp[0..4], q.ip[12..16]);
            v4_mapped = tmp;
        }
        for (self.rules.items) |rule| {
            const r_v6 = ruleIsV6(rule);
            if (r_v6 == q.is_v6) {
                if (matchesSameFamily(rule, q.ip)) return true;
            } else if (!r_v6) {
                if (v4_mapped) |mapped| if (matchesSameFamily(rule, mapped)) return true;
            }
        }
        return false;
    }

    fn formatRule(rule: Rule) V {
        var b1: [64]u8 = undefined;
        var b2: [64]u8 = undefined;
        const text = switch (rule) {
            .addr => |r| std.fmt.allocPrint(allocator, "Address: {s} {s}", .{
                if (r.is_v6) "IPv6" else "IPv4",
                formatIp(ipToAddr(r.is_v6, r.ip), &b1),
            }) catch @panic("out of memory"),
            .subnet => |r| std.fmt.allocPrint(allocator, "Subnet: {s} {s}/{d}", .{
                if (r.is_v6) "IPv6" else "IPv4",
                formatIp(ipToAddr(r.is_v6, r.net), &b1),
                r.prefix,
            }) catch @panic("out of memory"),
            .range => |r| std.fmt.allocPrint(allocator, "Range: {s} {s}-{s}", .{
                if (r.is_v6) "IPv6" else "IPv4",
                formatIp(ipToAddr(r.is_v6, r.start), &b1),
                formatIp(ipToAddr(r.is_v6, r.end), &b2),
            }) catch @panic("out of memory"),
        };
        return String.adopt(text);
    }

    fn buildRulesArray(self: *const NetBlockListObj) V {
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (self.rules.items) |rule| {
            if (rule == .addr) out.append(allocator, formatRule(rule)) catch @panic("out of memory");
        }
        var idx = self.rules.items.len;
        while (idx > 0) {
            idx -= 1;
            if (self.rules.items[idx] == .subnet) out.append(allocator, formatRule(self.rules.items[idx])) catch @panic("out of memory");
        }
        idx = self.rules.items.len;
        while (idx > 0) {
            idx -= 1;
            if (self.rules.items[idx] == .range) out.append(allocator, formatRule(self.rules.items[idx])) catch @panic("out of memory");
        }
        return Collection.make(true, out.items);
    }

    fn getProperty(self: *const NetBlockListObj, name: []const u8) V {
        if (eq(u8, name, "rules")) return self.buildRulesArray();
        for ([_][]const u8{ "addAddress", "addRange", "addSubnet", "check" }) |m| {
            if (eq(u8, name, m)) fail("BlockList methods require direct calls");
        }
        return .undef;
    }

    fn addRangeOp(self: *NetBlockListObj, args: []const V) V {
        if (!use_arc) fail("BlockList mutation requires ARC");
        const type_v = Builtins.arg(args, 2);
        const start = parseAddrArg(Builtins.arg(args, 0), type_v) orelse return .undef;
        const end = parseAddrArg(Builtins.arg(args, 1), type_v) orelse return .undef;
        if (start.is_v6 != end.is_v6) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "start and end addresses must have the same family");
        }
        const len: usize = if (start.is_v6) 16 else 4;
        if (std.mem.order(u8, start.ip[0..len], end.ip[0..len]) == .gt) {
            return RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", "start address must be less than or equal to end address");
        }
        self.rules.append(allocator, .{ .range = .{ .is_v6 = start.is_v6, .start = start.ip, .end = end.ip } }) catch @panic("out of memory");
        return .undef;
    }

    fn addSubnetOp(self: *NetBlockListObj, args: []const V) V {
        if (!use_arc) fail("BlockList mutation requires ARC");
        const addr = parseAddrArg(Builtins.arg(args, 0), Builtins.arg(args, 2)) orelse return .undef;
        const prefix_v = Builtins.arg(args, 1);
        if (!prefix_v.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"prefix\" argument must be of type number");
        }
        const max_p: f64 = if (addr.is_v6) 128.0 else 32.0;
        if (!std.math.isFinite(prefix_v.asNum()) or @trunc(prefix_v.asNum()) != prefix_v.asNum() or prefix_v.asNum() < 0.0 or prefix_v.asNum() > max_p) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"prefix\" is out of range");
        }
        const prefix: u8 = @intFromFloat(prefix_v.asNum());
        var masked = addr.ip;
        maskIp(&masked, addr.is_v6, prefix);
        self.rules.append(allocator, .{ .subnet = .{ .is_v6 = addr.is_v6, .net = masked, .prefix = prefix } }) catch @panic("out of memory");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.net_blocklist.?;
        if (comptime eq(u8, name, "addAddress")) {
            if (!use_arc) fail("BlockList mutation requires ARC");
            const addr = parseAddrArg(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
            self.rules.append(allocator, .{ .addr = .{ .is_v6 = addr.is_v6, .ip = addr.ip } }) catch @panic("out of memory");
            return .undef;
        }
        if (comptime eq(u8, name, "addRange")) return self.addRangeOp(args);
        if (comptime eq(u8, name, "addSubnet")) return self.addSubnetOp(args);
        if (comptime eq(u8, name, "check")) {
            const q = parseAddrArg(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
            return boolean(self.matches(q));
        }
        fail("unsupported BlockList method");
    }
};

pub const NetUnix = struct {
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const is_posix = !is_windows and builtin.os.tag != .wasi;

    const Target = union(enum) {
        tcp: struct { port: u16, host: []const u8, cb: ?V },
        unix: struct { path: []const u8, cb: ?V, readable_all: bool = false, writable_all: bool = false },
    };

    fn isPipePath(s: []const u8) bool {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        if (trimmed.len == 0) return false;
        const n = std.fmt.parseFloat(f64, trimmed) catch return true;
        return !std.math.isFinite(n) or n < 0.0;
    }

    fn isWinNamedPipe(raw: []const u8) bool {
        if (raw.len < 9) return false;
        const slash0 = (raw[0] == '\\' and raw[1] == '\\' and (raw[2] == '.' or raw[2] == '?') and raw[3] == '\\' and raw[8] == '\\');
        const slash1 = (raw[0] == '/' and raw[1] == '/' and (raw[2] == '.' or raw[2] == '?') and raw[3] == '/' and raw[8] == '/');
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
                const tmp_dir = ProcessBuiltin.envMap().get("TEMP") orelse ProcessBuiltin.envMap().get("TMP") orelse ".";
                return std.fmt.allocPrint(alloc, "{s}\\jex-ipc-{x:0>16}.sock", .{ tmp_dir, h }) catch @panic("out of memory");
            }
        }
        return RtHelpers.dupeBytes(alloc, raw);
    }

    fn firstCallable(slice: []const V) ?V {
        for (slice) |v| if (v.isCall()) return v;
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
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.path\" property must be of type string");
            return null;
        }
        if (ps.asStr().bytes.len == 0) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.path' cannot be empty");
            return null;
        }
        return ps.asStr().bytes;
    }

    fn parseListenTarget(args: []const V) ?Target {
        const a0 = Builtins.arg(args, 0);
        if (a0.isStr() and isPipePath(a0.asStr().bytes)) {
            return .{ .unix = .{ .path = a0.asStr().bytes, .cb = if (args.len > 1) firstCallable(args[1..]) else null } };
        }
        if (a0.isCol() and a0.asCol().kind == .object) {
            var has_path = false;
            const path = parseOptPath(a0.asCol(), &has_path);
            if (has_path) {
                const p = path orelse return null;
                return .{ .unix = .{ .path = p, .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null, .readable_all = optBool(a0.asCol(), "readableAll"), .writable_all = optBool(a0.asCol(), "writableAll") } };
            }
        }
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        return .{ .tcp = .{ .port = spec.port, .host = spec.host, .cb = spec.cb } };
    }

    fn parseConnectTarget(args: []const V) ?Target {
        const a0 = Builtins.arg(args, 0);
        if (a0.isStr() and isPipePath(a0.asStr().bytes)) return .{ .unix = .{ .path = a0.asStr().bytes, .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null } };
        if (a0.isCol() and a0.asCol().kind == .object) {
            var has_path = false;
            const path = parseOptPath(a0.asCol(), &has_path);
            if (has_path) return .{ .unix = .{ .path = path orelse return null, .cb = if (Builtins.arg(args, 1).isCall()) args[1] else null } };
            const has_port = if (a0.asCol().lookup("port")) |ps| !ps.*.isUndef() and !ps.*.isNil() else false;
            if (!has_port) {
                _ = RtHelpers.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be >= 0 and < 65536");
                return null;
            }
        } else if (a0.isUndef() or a0.isNil() or a0.isCall()) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be >= 0 and < 65536");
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
                    const mode: std.posix.mode_t = if (readable_all and writable_all) 0o666 else if (readable_all) 0o644 else 0o622;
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
