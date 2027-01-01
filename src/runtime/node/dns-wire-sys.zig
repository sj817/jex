// Native DNS UDP and system query helpers (DnsWireSys).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const DnsWire = _zls.DnsWire;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const DnsWireSys = struct {
    const QueryStatus = DnsWire.QueryStatus;

    const Record = DnsWire.Record;

    const RrType = DnsWire.RrType;

    const SysQueryStatus = DnsWire.SysQueryStatus;

    const allocTxid = DnsWire.allocTxid;

    const buildQuery = DnsWire.buildQuery;

    const builtin = DnsWire.builtin;

    const decodeCaaSlice = DnsWire.decodeCaaSlice;

    const decodeResponse = DnsWire.decodeResponse;

    const finishDecode = DnsWire.finishDecode;

    const fmtIp4 = DnsWire.fmtIp4;

    const fmtIp6 = DnsWire.fmtIp6;

    const readU16Be = DnsWire.readU16Be;

    pub const WinApi = if (builtin.os.tag == .windows) struct {
        const SockAddrIn = extern struct { family: u16, port: u16, addr: [4]u8, zero: [8]u8 = @splat(0) };

        const SockAddrIn6 = extern struct {
            family: u16,
            port: u16,
            flowinfo: u32 = 0,
            addr: [16]u8,
            scope_id: u32 = 0,
        };

        const WsaStartupFn = *const fn (u16, *anyopaque) callconv(.winapi) i32;

        const WsaVoidFn = *const fn () callconv(.winapi) i32;

        const SocketFn = *const fn (i32, i32, i32) callconv(.winapi) usize;

        const SetSockOptFn = *const fn (usize, i32, i32, [*]const u8, i32) callconv(.winapi) i32;

        const SendToFn = *const fn (
            usize,
            [*]const u8,
            i32,
            i32,
            *const anyopaque,
            i32,
        ) callconv(.winapi) i32;

        const RecvFromFn = *const fn (usize, [*]u8, i32, i32, ?*anyopaque, ?*i32) callconv(.winapi) i32;
        const CloseSocketFn = *const fn (usize) callconv(.winapi) i32;
        const DnsQueryWFn = *const fn (
            [*:0]const u16,
            u16,
            u32,
            ?*anyopaque,
            *?*anyopaque,
            ?*anyopaque,
        ) callconv(.winapi) i32;
        const DnsFreeFn = *const fn (?*anyopaque, i32) callconv(.winapi) void;
        const DnsQueryCfgFn = *const fn (
            u32,
            u32,
            ?[*:0]const u16,
            ?*anyopaque,
            ?*anyopaque,
            *u32,
        ) callconv(.winapi) i32;
        const WinDnsHeader = extern struct {
            next: ?*WinDnsHeader,
            name: ?[*:0]const u16,
            wtype: u16,
            data_len: u16,
            flags: u32,
            ttl: u32,
            reserved: u32,
        };
        const WinDnsPtr = extern struct { host: ?[*:0]const u16 };
        const WinDnsMx = extern struct { exchange: ?[*:0]const u16, preference: u16, pad: u16 };
        const WinDnsTxt = extern struct { count: u32, strings: [1]?[*:0]const u16 };
        const WinDnsSrv = extern struct {
            target: ?[*:0]const u16,
            priority: u16,
            weight: u16,
            port: u16,
            pad: u16,
        };
        const WinDnsSoa = extern struct {
            primary: ?[*:0]const u16,
            admin: ?[*:0]const u16,
            serial: u32,
            refresh: u32,
            retry: u32,
            expire: u32,
            default_ttl: u32,
        };
        extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn FreeLibrary(hLibModule: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetProcAddress(
            hModule: *anyopaque,
            lpProcName: [*:0]const u8,
        ) callconv(.winapi) ?*anyopaque;
        fn loadSym(comptime T: type, lib: *anyopaque, name: [*:0]const u8) ?T {
            const p = GetProcAddress(lib, name) orelse return null;
            return @ptrCast(@alignCast(p));
        }
    } else struct {};

    pub fn mapWsaErr(code: i32) QueryStatus {
        return switch (code) {
            10060 => .timeout,
            10054, 10061, 10051, 10065 => .connrefused,
            else => .servfail,
        };
    }

    pub fn queryUdpWin(
        alloc: std.mem.Allocator,
        server: std.Io.net.IpAddress,
        query: []const u8,
        txid: u16,
        qtype: RrType,
        out: *std.ArrayList(Record),
    ) QueryStatus {
        const lib = WinApi.LoadLibraryA("ws2_32.dll") orelse return .servfail;
        defer _ = WinApi.FreeLibrary(lib);
        const wsa_start = WinApi.loadSym(WinApi.WsaStartupFn, lib, "WSAStartup") orelse return .servfail;
        const wsa_clean = WinApi.loadSym(WinApi.WsaVoidFn, lib, "WSACleanup") orelse return .servfail;
        const wsa_err = WinApi.loadSym(WinApi.WsaVoidFn, lib, "WSAGetLastError") orelse return .servfail;
        const ws_socket = WinApi.loadSym(WinApi.SocketFn, lib, "socket") orelse return .servfail;
        const ws_setopt = WinApi.loadSym(WinApi.SetSockOptFn, lib, "setsockopt") orelse return .servfail;
        const ws_sendto = WinApi.loadSym(WinApi.SendToFn, lib, "sendto") orelse return .servfail;
        const ws_recvfrom = WinApi.loadSym(WinApi.RecvFromFn, lib, "recvfrom") orelse return .servfail;
        const ws_close = WinApi.loadSym(WinApi.CloseSocketFn, lib, "closesocket") orelse return .servfail;
        var wsa_buf: [512]u8 align(8) = undefined;
        if (wsa_start(0x0202, &wsa_buf) != 0) return .servfail;
        defer _ = wsa_clean();
        const sock = ws_socket(if (server == .ip4) 2 else 23, 2, 17);
        if (sock == ~@as(usize, 0)) return .servfail;
        defer _ = ws_close(sock);
        const timeout_ms: u32 = 2000;
        _ = ws_setopt(sock, 0xFFFF, 0x1006, std.mem.asBytes(&timeout_ms), 4);
        var sa4 = std.mem.zeroes(WinApi.SockAddrIn);
        var sa6 = std.mem.zeroes(WinApi.SockAddrIn6);
        if (server == .ip4) {
            sa4 = .{ .family = 2, .port = std.mem.nativeToBig(
                u16,
                server.ip4.port,
            ), .addr = server.ip4.bytes };
        } else {
            sa6 = .{ .family = 23, .port = std.mem.nativeToBig(
                u16,
                server.ip6.port,
            ), .addr = server.ip6.bytes, .scope_id = server.ip6.interface.index };
        }
        const send_rc = if_blk_1: {
            if (server == .ip4) {
                break :if_blk_1 ws_sendto(
                    sock,
                    query.ptr,
                    @intCast(query.len),
                    0,
                    &sa4,
                    @sizeOf(WinApi.SockAddrIn),
                );
            }
            break :if_blk_1 ws_sendto(
                sock,
                query.ptr,
                @intCast(query.len),
                0,
                &sa6,
                @sizeOf(WinApi.SockAddrIn6),
            );
        };
        if (send_rc < 0) return mapWsaErr(wsa_err());
        var rbuf: [4096]u8 = undefined;
        const before_len = out.items.len;
        for (0..4) |_| {
            const n = ws_recvfrom(sock, &rbuf, @intCast(rbuf.len), 0, null, null);
            if (n < 0) return mapWsaErr(wsa_err());
            const pkt = rbuf[0..@intCast(n)];
            if (pkt.len >= 2 and readU16Be(pkt[0..2]) != txid) continue;
            return finishDecode(alloc, decodeResponse(alloc, pkt, txid, out), qtype, before_len, out);
        }
        return .timeout;
    }

    pub fn mapPosixIoErr(err: anyerror) QueryStatus {
        return switch (err) {
            error.Timeout => .timeout,
            error.ConnectionRefused, error.ConnectionResetByPeer, error.PortUnreachable => .connrefused,
            else => .servfail,
        };
    }

    pub fn queryUdpPosix(
        alloc: std.mem.Allocator,
        server: std.Io.net.IpAddress,
        query: []const u8,
        txid: u16,
        qtype: RrType,
        out: *std.ArrayList(Record),
    ) QueryStatus {
        const bind_addr: std.Io.net.IpAddress = if (server == .ip4)
            .{ .ip4 = .unspecified(0) }
        else
            .{ .ip6 = .unspecified(0) };
        const sock = bind_addr.bind(
            global_io,
            .{ .mode = .dgram, .protocol = .udp },
        ) catch return .servfail;
        defer sock.close(global_io);
        sock.send(global_io, &server, query) catch |err| return mapPosixIoErr(err);
        var rbuf: [4096]u8 = undefined;
        const before_len = out.items.len;
        for (0..4) |_| {
            const msg = sock.receiveTimeout(
                global_io,
                &rbuf,
                .{ .duration = .{ .raw = .fromMilliseconds(2000), .clock = .awake } },
            ) catch |err| return mapPosixIoErr(err);
            if (msg.data.len >= 2 and readU16Be(msg.data[0..2]) != txid) continue;
            return finishDecode(alloc, decodeResponse(alloc, msg.data, txid, out), qtype, before_len, out);
        }
        return .timeout;
    }

    pub fn queryUdp(
        alloc: std.mem.Allocator,
        server: std.Io.net.IpAddress,
        qname: []const u8,
        qtype: RrType,
        out: *std.ArrayList(Record),
    ) QueryStatus {
        var qbuf: [512]u8 = undefined;
        const txid = allocTxid();
        const qlen = buildQuery(&qbuf, txid, qname, qtype) orelse return .badresp;
        if (comptime builtin.os.tag == .windows) {
            return queryUdpWin(alloc, server, qbuf[0..qlen], txid, qtype, out);
        }
        return queryUdpPosix(alloc, server, qbuf[0..qlen], txid, qtype, out);
    }

    pub fn winStrAlloc(alloc: std.mem.Allocator, raw: ?[*:0]const u16, strip_dot: bool) []u8 {
        const ptr = raw orelse return &.{};
        var slice: []const u16 = std.mem.span(ptr);
        if (strip_dot and slice.len > 0 and slice[slice.len - 1] == '.') slice = slice[0 .. slice.len - 1];
        if (slice.len == 0) return &.{};
        return std.unicode.wtf16LeToWtf8Alloc(alloc, slice) catch @panic("out of memory");
    }

    pub fn decodeWinRecord(
        alloc: std.mem.Allocator,
        rec: *const WinApi.WinDnsHeader,
        out: *std.ArrayList(Record),
    ) void {
        const data_ptr: [*]const u8 = @as([*]const u8, @ptrCast(rec)) + @sizeOf(WinApi.WinDnsHeader);
        switch (rec.wtype) {
            1 => if (rec.data_len >= 4) out.append(
                alloc,
                .{ .a = .{ .ip = fmtIp4(alloc, data_ptr[0..4]), .ttl = rec.ttl } },
            ) catch @panic("out of memory"),
            28 => if (rec.data_len >= 16) out.append(
                alloc,
                .{ .aaaa = .{ .ip = fmtIp6(alloc, data_ptr[0..16]), .ttl = rec.ttl } },
            ) catch @panic("out of memory"),
            2, 5, 12 => {
                if (rec.data_len < @sizeOf(WinApi.WinDnsPtr)) return;
                const p: *const WinApi.WinDnsPtr = @ptrCast(@alignCast(data_ptr));
                const name = winStrAlloc(alloc, p.host, true);
                const r: Record = if (rec.wtype == 2)
                    .{ .ns = name }
                else if (rec.wtype == 5) .{ .cname = name } else .{ .ptr = name };
                out.append(alloc, r) catch @panic("out of memory");
            },
            15 => {
                if (rec.data_len < @sizeOf(WinApi.WinDnsMx)) return;
                const m: *const WinApi.WinDnsMx = @ptrCast(@alignCast(data_ptr));
                out.append(
                    alloc,
                    .{ .mx = .{ .exchange = winStrAlloc(
                        alloc,
                        m.exchange,
                        true,
                    ), .priority = m.preference } },
                ) catch @panic("out of memory");
            },
            16 => {
                if (rec.data_len < 4) return;
                const t: *const WinApi.WinDnsTxt = @ptrCast(@alignCast(data_ptr));
                const ptrs: [*]const ?[*:0]const u16 = &t.strings;
                var chunks: std.ArrayList([]u8) = .empty;
                for (0..t.count) |i| chunks.append(
                    alloc,
                    winStrAlloc(alloc, ptrs[i], false),
                ) catch @panic("out of memory");
                out.append(alloc, .{ .txt = chunks }) catch @panic("out of memory");
            },
            33 => {
                if (rec.data_len < @sizeOf(WinApi.WinDnsSrv)) return;
                const s: *const WinApi.WinDnsSrv = @ptrCast(@alignCast(data_ptr));
                out.append(
                    alloc,
                    .{ .srv = .{ .name = winStrAlloc(
                        alloc,
                        s.target,
                        true,
                    ), .port = s.port, .priority = s.priority, .weight = s.weight } },
                ) catch @panic("out of memory");
            },
            6 => {
                if (rec.data_len < @sizeOf(WinApi.WinDnsSoa)) return;
                const s: *const WinApi.WinDnsSoa = @ptrCast(@alignCast(data_ptr));
                out.append(
                    alloc,
                    .{ .soa = .{
                        .nsname = winStrAlloc(
                            alloc,
                            s.primary,
                            true,
                        ),
                        .hostmaster = winStrAlloc(alloc, s.admin, true),
                        .serial = s.serial,
                        .refresh = s.refresh,
                        .retry = s.retry,
                        .expire = s.expire,
                        .minttl = s.default_ttl,
                    } },
                ) catch @panic("out of memory");
            },
            257 => _ = decodeCaaSlice(alloc, data_ptr[0..rec.data_len], out),
            else => {},
        }
    }

    pub fn fallbackWinUdp(
        alloc: std.mem.Allocator,
        lib: *anyopaque,
        qname: []const u8,
        qtype: RrType,
        out: *std.ArrayList(Record),
    ) SysQueryStatus {
        const dns_cfg = WinApi.loadSym(
            WinApi.DnsQueryCfgFn,
            lib,
            "DnsQueryConfig",
        ) orelse return .unavailable;
        var ip_buf: [132]u8 align(4) = undefined;
        var ip_len: u32 = ip_buf.len;
        if (dns_cfg(6, 0, null, null, &ip_buf, &ip_len) != 0 or ip_len < 8) return .unavailable;
        const cnt = @min(std.mem.readInt(u32, ip_buf[0..4], .little), (ip_len - 4) / 4);
        for (0..cnt) |i| {
            const off = 4 + i * 4;
            const srv: std.Io.net.IpAddress = .{ .ip4 = .{ .bytes = ip_buf[off..][0..4].*, .port = 53 } };
            switch (queryUdp(alloc, srv, qname, qtype, out)) {
                .ok => return .ok,
                .notfound => return .notfound,
                .nodata => return .nodata,
                else => {},
            }
        }
        return .unavailable;
    }

    pub fn querySystemWindows(
        alloc: std.mem.Allocator,
        qname: []const u8,
        qtype: RrType,
        out: *std.ArrayList(Record),
    ) SysQueryStatus {
        if (comptime builtin.os.tag != .windows) return .unavailable;
        const lib = WinApi.LoadLibraryA("dnsapi.dll") orelse return .unavailable;
        defer _ = WinApi.FreeLibrary(lib);
        const dns_query = WinApi.loadSym(WinApi.DnsQueryWFn, lib, "DnsQuery_W") orelse return .unavailable;
        const dns_free = WinApi.loadSym(
            WinApi.DnsFreeFn,
            lib,
            "DnsRecordListFree",
        ) orelse return .unavailable;
        const wname = std.unicode.wtf8ToWtf16LeAllocZ(alloc, qname) catch return .servfail;
        defer alloc.free(wname);
        var head: ?*anyopaque = null;
        const rc = dns_query(wname.ptr, @intFromEnum(qtype), 0, null, &head, null);
        defer if (head) |h| dns_free(h, 1);
        if (rc != 0) {
            if (rc == 9003) {
                return .notfound;
            }
            if (rc == 9501) {
                return .nodata;
            }
            if (rc == 9001 or rc == 9002 or rc == 9004 or rc == 9005) {
                return .servfail;
            }
            return fallbackWinUdp(alloc, lib, qname, qtype, out);
        }
        const before_len = out.items.len;
        var cur: ?*const WinApi.WinDnsHeader = if (head) |h|
            @ptrCast(@alignCast(h))
        else
            null;
        while (cur) |rec| : (cur = rec.next) {
            if ((rec.flags & 0x3) > 1) continue;
            if (qtype != .ANY and rec.wtype != @intFromEnum(qtype)) continue;
            decodeWinRecord(alloc, rec, out);
        }
        if (out.items.len > before_len) {
            return .ok;
        }
        return .nodata;
    }
};
