// Native node:dgram socket option helpers (NodeDgramOpts).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const DgramSockOpt = _zls.DgramSockOpt;
const DgramSocketObj = _zls.DgramSocketObj;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const makeNetErr = _zls.makeNetErr;
const num = _zls.num;
var pending: ?V = null;
// @jex-zls:end

pub const NodeDgramOpts = struct {
    const eq = std.mem.eql;
    fn requireRunningHandle(ds: *const DgramSocketObj) ?std.Io.net.Socket.Handle {
        if (!ds.bound or ds.closed or ds.socket == null) {
            _ = RtHelpers.throwCodeError("Error", "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");

            return null;
        }

        return ds.socket.?.handle;
    }

    fn throwSockErr(code: []const u8, syscall: []const u8) V {
        var msg_buf: [96]u8 = undefined;

        const msg = std.fmt.bufPrint(&msg_buf, "{s} {s}", .{ syscall, code }) catch syscall;
        pending = makeNetErr(code, syscall, msg);

        return .undef;
    }

    fn parseTtl(v: V, min_v: u8, max_v: u8) ?u8 {
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"ttl\" argument must be of type number",
            );

            return null;
        }

        if (!std.math.isFinite(v.asNum()) or v.asNum() < @as(f64, @floatFromInt(min_v)) or
            v.asNum() > @as(f64, @floatFromInt(max_v)))
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "TTL must be within valid range",
            );

            return null;
        }
        return @intFromFloat(@trunc(v.asNum()));
    }

    fn parseIp4Opt(s: []const u8, syscall: []const u8) ?[4]u8 {
        if (s.len == 0) return .{ 0, 0, 0, 0 };
        const parsed = std.Io.net.Ip4Address.parse(s, 0) catch {
            _ = throwSockErr("EINVAL", syscall);
            return null;
        };
        return parsed.bytes;
    }

    fn parseIp6Scope(s: []const u8) ?u32 {
        if (s.len == 0 or eq(u8, s, "::") or eq(u8, s, "::%0")) return 0;
        if (std.mem.indexOfScalar(u8, s, '%')) |pos| {
            return std.fmt.parseInt(u32, s[pos + 1 ..], 10) catch null;
        }
        if (std.Io.net.Ip6Address.parse(s, 0)) |_| {
            return @as(u32, 0);
        } else |_| {
            return null;
        }
    }

    fn handleSetTtl(ds: *DgramSocketObj, args: []const V, comptime is_mcast: bool) V {
        const syscall = if (is_mcast) "setMulticastTTL" else "setTTL";
        const min_ttl: u8 = if (is_mcast) 0 else 1;
        const ttl = parseTtl(Builtins.arg(args, 0), min_ttl, 255) orelse return .undef;
        const handle = requireRunningHandle(ds) orelse return .undef;
        const err = if (ds.family == .ip4)
            (if (is_mcast) DgramSockOpt.setIpMcastByteOrInt(
                handle,
                DgramSockOpt.ip_mcast_ttl,
                ttl,
            ) else DgramSockOpt.setU32(
                handle,
                DgramSockOpt.ipproto_ip,
                DgramSockOpt.ip_ttl,
                ttl,
            ))
        else
            DgramSockOpt.setU32(
                handle,
                DgramSockOpt.ipproto_ipv6,
                if (is_mcast)
                    DgramSockOpt.ipv6_mcast_hops
                else
                    DgramSockOpt.ipv6_hops,
                ttl,
            );
        if (err) |code| return throwSockErr(code, syscall);
        return num(@floatFromInt(ttl));
    }

    fn handleMulticastIface(ds: *DgramSocketObj, args: []const V) V {
        const iface_v = Builtins.arg(args, 0);
        if (!iface_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"multicastInterface\" argument must be of type string",
            );
        }
        const handle = requireRunningHandle(ds) orelse return .undef;
        if (ds.family == .ip4) {
            const iface = parseIp4Opt(iface_v.asStr().bytes, "setMulticastInterface") orelse return .undef;
            const sr = DgramSockOpt.setRaw(
                handle,
                DgramSockOpt.ipproto_ip,
                DgramSockOpt.ip_mcast_if,
                &iface,
            );
            if (sr) |code| {
                return throwSockErr(code, "setMulticastInterface");
            }
        } else {
            const idx = parseIp6Scope(iface_v.asStr().bytes) orelse return throwSockErr(
                "EINVAL",
                "setMulticastInterface",
            );
            const su = DgramSockOpt.setU32(
                handle,
                DgramSockOpt.ipproto_ipv6,
                DgramSockOpt.ipv6_mcast_if,
                idx,
            );
            if (su) |code| {
                return throwSockErr(code, "setMulticastInterface");
            }
        }
        return .undef;
    }

    fn handleMembership(ds: *DgramSocketObj, args: []const V, comptime is_add: bool) V {
        const syscall = if (is_add) "addMembership" else "dropMembership";
        const addr_v = Builtins.arg(args, 0);
        if (addr_v.isUndef() or addr_v.isNil()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_MISSING_ARGS",
                "Multicast address must be specified",
            );
        }
        if (!addr_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"multicastAddress\" argument must be of type string",
            );
        }
        const iface_v = Builtins.arg(args, 1);

        if (!iface_v.isUndef() and !iface_v.isNil() and !iface_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"multicastInterface\" argument must be of type string",
            );
        }
        const handle = requireRunningHandle(ds) orelse return .undef;
        if (ds.family == .ip4) {
            const mcast = std.Io.net.Ip4Address.parse(
                addr_v.asStr().bytes,
                0,
            ) catch return throwSockErr("EINVAL", syscall);
            if ((mcast.bytes[0] & 0xF0) != 0xE0) return throwSockErr("EINVAL", syscall);
            const iface = if (iface_v.isStr()) (parseIp4Opt(
                iface_v.asStr().bytes,
                syscall,
            ) orelse return .undef) else [4]u8{ 0, 0, 0, 0 };
            const mreq = DgramSockOpt.IpMreq{ .multiaddr = mcast.bytes, .iface = iface };
            const opt = if (is_add)
                DgramSockOpt.ip_add_m
            else
                DgramSockOpt.ip_drop_m;
            if (DgramSockOpt.setRaw(handle, DgramSockOpt.ipproto_ip, opt, std.mem.asBytes(&mreq))) |code| {
                return throwSockErr(code, syscall);
            }
        } else {
            const mcast = std.Io.net.Ip6Address.parse(
                addr_v.asStr().bytes,
                0,
            ) catch return throwSockErr("EINVAL", syscall);
            if (mcast.bytes[0] != 0xFF) return throwSockErr("EINVAL", syscall);
            const idx = if_blk_2: {
                if (iface_v.isStr()) {
                    const sc = parseIp6Scope(iface_v.asStr().bytes) orelse
                        return throwSockErr("EINVAL", syscall);
                    break :if_blk_2 sc;
                }
                break :if_blk_2 @as(u32, 0);
            };
            const mreq6 = DgramSockOpt.Ipv6Mreq{ .multiaddr = mcast.bytes, .iface = idx };
            const opt = if (is_add)
                DgramSockOpt.ipv6_add_m
            else
                DgramSockOpt.ipv6_drop_m;
            if (DgramSockOpt.setRaw(handle, DgramSockOpt.ipproto_ipv6, opt, std.mem.asBytes(&mreq6))) |code| {
                return throwSockErr(code, syscall);
            }
        }

        return .undef;
    }

    fn handleBufSize(
        ds: *DgramSocketObj,
        args: []const V,
        comptime is_recv: bool,
        comptime is_set: bool,
    ) V {
        const syscall = if_blk_3: {
            if (is_set) {
                break :if_blk_3 if (is_recv)
                    "setRecvBufferSize"
                else
                    "setSendBufferSize";
            }
            break :if_blk_3 if (is_recv)
                "getRecvBufferSize"
            else
                "getSendBufferSize";
        };
        if (comptime is_set) {
            const sz_v = Builtins.arg(args, 0);
            if (!sz_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"size\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(sz_v.asNum()) or sz_v.asNum() < 1 or sz_v.asNum() > 2147483647) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "Buffer size is out of range",
                );
            }
            const handle = requireRunningHandle(ds) orelse return .undef;
            if (DgramSockOpt.setBufSize(ds, handle, is_recv, @intFromFloat(@trunc(sz_v.asNum())))) |code| {
                return throwSockErr(code, syscall);
            }
            return .undef;
        }
        const handle = requireRunningHandle(ds) orelse return .undef;
        var code: []const u8 = "EINVAL";
        const sz = DgramSockOpt.getBufSize(
            ds,
            handle,
            is_recv,
            &code,
        ) orelse return throwSockErr(code, syscall);
        return num(@floatFromInt(sz));
    }
};
