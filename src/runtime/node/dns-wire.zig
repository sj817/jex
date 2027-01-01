// RFC 1035 DNS wire protocol codec, UDP transport, and Windows dnsapi.dll system resolver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const DnsWireParse = _zls.DnsWireParse;
const DnsWireSys = _zls.DnsWireSys;
const RtHelpers = _zls.RtHelpers;
const formatIp = _zls.formatIp;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const DnsWire = struct {
    pub const builtin = @import("builtin");

    pub const RrType = enum(u16) {
        A = 1,
        NS = 2,
        CNAME = 5,
        SOA = 6,
        PTR = 12,
        MX = 15,
        TXT = 16,
        AAAA = 28,
        SRV = 33,
        ANY = 255,
        CAA = 257,
    };

    pub const DecodeStatus = enum { ok, notfound, nodata, servfail, badresp };

    pub const QueryStatus = enum { ok, notfound, nodata, servfail, timeout, connrefused, badresp };

    pub const SysQueryStatus = enum { ok, notfound, nodata, servfail, unavailable };

    pub const Record = union(enum) {
        a: struct { ip: []u8, ttl: u32 },
        aaaa: struct { ip: []u8, ttl: u32 },
        ns: []u8,
        cname: []u8,
        ptr: []u8,
        mx: struct { exchange: []u8, priority: u16 },
        txt: std.ArrayList([]u8),
        srv: struct { name: []u8, port: u16, priority: u16, weight: u16 },
        soa: struct {
            nsname: []u8,
            hostmaster: []u8,
            serial: u32,
            refresh: u32,
            retry: u32,
            expire: u32,
            minttl: u32,
        },
        caa: struct { critical: u8, tag: []u8, val: []u8 },

        pub fn deinit(self: *Record, alloc: std.mem.Allocator) void {
            switch (self.*) {
                inline .a, .aaaa => |r| RtHelpers.freeBytes(alloc, r.ip),
                .ns, .cname, .ptr => |s| RtHelpers.freeBytes(alloc, s),
                .mx => |r| RtHelpers.freeBytes(alloc, r.exchange),
                .txt => |*list| {
                    for (list.items) |chunk| RtHelpers.freeBytes(alloc, chunk);
                    list.deinit(alloc);
                },
                .srv => |r| RtHelpers.freeBytes(alloc, r.name),
                .soa => |r| {
                    RtHelpers.freeBytes(alloc, r.nsname);
                    RtHelpers.freeBytes(alloc, r.hostmaster);
                },
                .caa => |r| {
                    RtHelpers.freeBytes(alloc, r.tag);
                    RtHelpers.freeBytes(alloc, r.val);
                },
            }
        }
    };

    var next_txid: std.atomic.Value(u32) = .init(0x1337);

    pub fn parseRrType(s: []const u8) ?RrType {
        inline for (@typeInfo(RrType).@"enum".fields) |f| {
            if (std.ascii.eqlIgnoreCase(s, f.name)) return @enumFromInt(f.value);
        }
        return null;
    }

    pub fn reverseIpToPtr(alloc: std.mem.Allocator, ip_str: []const u8) ?[]u8 {
        if (std.Io.net.Ip4Address.parse(ip_str, 0)) |ip4| {
            return std.fmt.allocPrint(
                alloc,
                "{d}.{d}.{d}.{d}.in-addr.arpa",
                .{ ip4.bytes[3], ip4.bytes[2], ip4.bytes[1], ip4.bytes[0] },
            ) catch return null;
        } else |_| {}
        const ip6 = std.Io.net.Ip6Address.parse(ip_str, 0) catch return null;
        const hex = "0123456789abcdef";
        const out = alloc.alloc(u8, 72) catch return null;
        var pos: usize = 0;
        var idx: usize = 16;
        while (idx > 0) {
            idx -= 1;
            const b = ip6.bytes[idx];
            out[pos..][0..4].* = .{ hex[b & 0x0f], '.', hex[b >> 4], '.' };
            pos += 4;
        }
        @memcpy(out[pos .. pos + 8], "ip6.arpa");
        return out;
    }

    pub fn parseServerAddr(spec: []const u8) ?std.Io.net.IpAddress {
        if (spec.len == 0) return null;
        if (spec[0] == '[') {
            const close_idx = std.mem.indexOfScalar(u8, spec, ']') orelse return null;
            const rest = spec[close_idx + 1 ..];
            var port: u16 = 53;
            if (rest.len > 0) {
                if (rest[0] != ':') return null;
                port = std.fmt.parseInt(u16, rest[1..], 10) catch return null;
            }
            const ip6 = std.Io.net.Ip6Address.parse(spec[1..close_idx], port) catch return null;
            return .{ .ip6 = ip6 };
        }
        if (std.Io.net.Ip4Address.parse(spec, 53)) |ip4| {
            return .{ .ip4 = ip4 };
        } else |_| {}
        if (std.Io.net.Ip6Address.parse(spec, 53)) |ip6| {
            return .{ .ip6 = ip6 };
        } else |_| {}
        const colon = std.mem.indexOfScalar(u8, spec, ':') orelse return null;
        if (std.mem.indexOfScalar(u8, spec[colon + 1 ..], ':') != null) return null;
        const port = std.fmt.parseInt(u16, spec[colon + 1 ..], 10) catch return null;
        const ip4 = std.Io.net.Ip4Address.parse(spec[0..colon], port) catch return null;
        return .{ .ip4 = ip4 };
    }

    pub fn readU16Be(p: []const u8) u16 {
        return (@as(u16, p[0]) << 8) | @as(u16, p[1]);
    }

    pub fn readU32Be(p: []const u8) u32 {
        return (@as(u32, p[0]) << 24) | (@as(u32, p[1]) << 16) | (@as(u32, p[2]) << 8) | @as(u32, p[3]);
    }

    fn writeU16Be(dst: []u8, v: u16) void {
        dst[0] = @truncate(v >> 8);
        dst[1] = @truncate(v);
    }

    pub fn fmtIp4(alloc: std.mem.Allocator, b: *const [4]u8) []u8 {
        return std.fmt.allocPrint(
            alloc,
            "{d}.{d}.{d}.{d}",
            .{ b[0], b[1], b[2], b[3] },
        ) catch @panic("out of memory");
    }

    pub fn fmtIp6(alloc: std.mem.Allocator, b: *const [16]u8) []u8 {
        var buf: [64]u8 = undefined;
        return RtHelpers.dupeBytes(alloc, formatIp(.{ .ip6 = .{ .bytes = b.*, .port = 0 } }, &buf));
    }

    pub fn buildQuery(buf: []u8, txid: u16, qname: []const u8, qtype: RrType) ?usize {
        if (buf.len < 17 or qname.len == 0) return null;
        writeU16Be(buf[0..2], txid);
        writeU16Be(buf[2..4], 0x0100);
        writeU16Be(buf[4..6], 1);
        @memset(buf[6..12], 0);
        var pos: usize = 12;
        const trimmed = if (qname[qname.len - 1] == '.')
            qname[0 .. qname.len - 1]
        else
            qname;
        if (trimmed.len > 0) {
            var it = std.mem.splitScalar(u8, trimmed, '.');
            while (it.next()) |label| {
                if (label.len == 0 or label.len > 63) return null;
                if (pos - 12 + 1 + label.len + 1 > 255 or pos + 1 + label.len + 5 > buf.len) return null;
                buf[pos] = @intCast(label.len);
                pos += 1;
                @memcpy(buf[pos .. pos + label.len], label);
                pos += label.len;
            }
        }
        if (pos + 5 > buf.len) return null;
        buf[pos] = 0;
        pos += 1;
        writeU16Be(buf[pos .. pos + 2], @intFromEnum(qtype));
        writeU16Be(buf[pos + 2 .. pos + 4], 1);
        return pos + 4;
    }

    const skipName = DnsWireParse.skipName;
    const readName = DnsWireParse.readName;
    const readBoundedName = DnsWireParse.readBoundedName;
    pub const decodeCaaSlice = DnsWireParse.decodeCaaSlice;
    const decodeSoaRdata = DnsWireParse.decodeSoaRdata;
    const decodeTxtRdata = DnsWireParse.decodeTxtRdata;
    const decodeRdata = DnsWireParse.decodeRdata;
    const decodeAnswers = DnsWireParse.decodeAnswers;
    pub const decodeResponse = DnsWireParse.decodeResponse;
    const recordMatchesType = DnsWireParse.recordMatchesType;
    pub const finishDecode = DnsWireParse.finishDecode;

    pub fn allocTxid() u16 {
        const n = next_txid.fetchAdd(1, .monotonic);
        const t: u64 = @truncate(@as(u96, @bitCast(std.Io.Clock.awake.now(global_io).nanoseconds)));
        const id: u16 = @truncate((n *% 2654435761) ^ @as(u32, @truncate(t)));
        if (id == 0) {
            return 1;
        }
        return id;
    }

    const WinApi = DnsWireSys.WinApi;
    const mapWsaErr = DnsWireSys.mapWsaErr;
    const queryUdpWin = DnsWireSys.queryUdpWin;
    const mapPosixIoErr = DnsWireSys.mapPosixIoErr;
    const queryUdpPosix = DnsWireSys.queryUdpPosix;
    pub const queryUdp = DnsWireSys.queryUdp;
    const winStrAlloc = DnsWireSys.winStrAlloc;
    const decodeWinRecord = DnsWireSys.decodeWinRecord;
    const fallbackWinUdp = DnsWireSys.fallbackWinUdp;
    pub const querySystemWindows = DnsWireSys.querySystemWindows;
};
