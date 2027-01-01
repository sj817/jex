// Native node:net BlockList implementation.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NetSocketAddrObj = _zls.NetSocketAddrObj;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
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
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"address\" argument must be of type string or an instance of SocketAddress",
            );
            return null;
        }
        var is_v6 = false;
        if (!type_v.isUndef()) {
            if (!type_v.isStr()) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"type\" argument must be of type string",
                );
                return null;
            }
            if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "ipv4")) {
                is_v6 = false;
            } else if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "ipv6")) {
                is_v6 = true;
            } else {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'type' must be 'ipv4' or 'ipv6'",
                );
                return null;
            }
        }
        const parsed = NetSocketAddrObj.parseIpStrict(addr_v.asStr().bytes) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_IP_ADDRESS", "Invalid IP address");
            return null;
        };
        if ((parsed == .ip6) != is_v6) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_IP_ADDRESS",
                "IP address does not match family",
            );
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
                if (v4_mapped) |mapped| {
                    if (matchesSameFamily(rule, mapped)) return true;
                }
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
            if (rule == .addr) {
                out.append(allocator, formatRule(rule)) catch @panic("out of memory");
            }
        }
        var idx = self.rules.items.len;
        while (idx > 0) {
            idx -= 1;
            if (self.rules.items[idx] == .subnet) {
                out.append(allocator, formatRule(self.rules.items[idx])) catch @panic("out of memory");
            }
        }
        idx = self.rules.items.len;
        while (idx > 0) {
            idx -= 1;
            if (self.rules.items[idx] == .range) {
                out.append(allocator, formatRule(self.rules.items[idx])) catch @panic("out of memory");
            }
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
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "start and end addresses must have the same family",
            );
        }
        const len: usize = if (start.is_v6) 16 else 4;
        if (std.mem.order(u8, start.ip[0..len], end.ip[0..len]) == .gt) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_INVALID_ARG_VALUE",
                "start address must be less than or equal to end address",
            );
        }
        self.rules.append(
            allocator,
            .{ .range = .{ .is_v6 = start.is_v6, .start = start.ip, .end = end.ip } },
        ) catch @panic("out of memory");
        return .undef;
    }

    fn addSubnetOp(self: *NetBlockListObj, args: []const V) V {
        if (!use_arc) fail("BlockList mutation requires ARC");
        const addr = parseAddrArg(Builtins.arg(args, 0), Builtins.arg(args, 2)) orelse return .undef;
        const prefix_v = Builtins.arg(args, 1);
        if (!prefix_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"prefix\" argument must be of type number",
            );
        }
        const max_p: f64 = if (addr.is_v6) 128.0 else 32.0;
        if (!std.math.isFinite(prefix_v.asNum()) or
            @trunc(prefix_v.asNum()) != prefix_v.asNum() or
            prefix_v.asNum() < 0.0 or
            prefix_v.asNum() > max_p)
        {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"prefix\" is out of range",
            );
        }
        const prefix: u8 = @intFromFloat(prefix_v.asNum());
        var masked = addr.ip;
        maskIp(&masked, addr.is_v6, prefix);
        self.rules.append(
            allocator,
            .{ .subnet = .{ .is_v6 = addr.is_v6, .net = masked, .prefix = prefix } },
        ) catch @panic("out of memory");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.net_blocklist.?;
        if (comptime eq(u8, name, "addAddress")) {
            if (!use_arc) fail("BlockList mutation requires ARC");
            const addr = parseAddrArg(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
            self.rules.append(allocator, .{ .addr = .{ .is_v6 = addr.is_v6, .ip = addr.ip } }) catch
                @panic("out of memory");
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

// @jex-rt:end
