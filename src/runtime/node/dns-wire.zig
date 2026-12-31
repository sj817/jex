// RFC 1035 DNS wire protocol codec, UDP transport, and Windows dnsapi.dll system resolver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const DnsWireSys = _zls.DnsWireSys;
const RtHelpers = _zls.RtHelpers;
const formatIp = _zls.formatIp;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const DnsWire = struct {
    pub const builtin = @import("builtin");

    pub const RrType = enum(u16) { A = 1, NS = 2, CNAME = 5, SOA = 6, PTR = 12, MX = 15, TXT = 16, AAAA = 28, SRV = 33, ANY = 255, CAA = 257 };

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
        soa: struct { nsname: []u8, hostmaster: []u8, serial: u32, refresh: u32, retry: u32, expire: u32, minttl: u32 },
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
            return std.fmt.allocPrint(alloc, "{d}.{d}.{d}.{d}.in-addr.arpa", .{ ip4.bytes[3], ip4.bytes[2], ip4.bytes[1], ip4.bytes[0] }) catch return null;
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
        if (std.Io.net.Ip4Address.parse(spec, 53)) |ip4| return .{ .ip4 = ip4 } else |_| {}
        if (std.Io.net.Ip6Address.parse(spec, 53)) |ip6| return .{ .ip6 = ip6 } else |_| {}
        const colon = std.mem.indexOfScalar(u8, spec, ':') orelse return null;
        if (std.mem.indexOfScalar(u8, spec[colon + 1 ..], ':') != null) return null;
        const port = std.fmt.parseInt(u16, spec[colon + 1 ..], 10) catch return null;
        const ip4 = std.Io.net.Ip4Address.parse(spec[0..colon], port) catch return null;
        return .{ .ip4 = ip4 };
    }

    pub fn readU16Be(p: []const u8) u16 {
        return (@as(u16, p[0]) << 8) | @as(u16, p[1]);
    }

    fn readU32Be(p: []const u8) u32 {
        return (@as(u32, p[0]) << 24) | (@as(u32, p[1]) << 16) | (@as(u32, p[2]) << 8) | @as(u32, p[3]);
    }

    fn writeU16Be(dst: []u8, v: u16) void {
        dst[0] = @truncate(v >> 8);
        dst[1] = @truncate(v);
    }

    pub fn fmtIp4(alloc: std.mem.Allocator, b: *const [4]u8) []u8 {
        return std.fmt.allocPrint(alloc, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch @panic("out of memory");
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
        const trimmed = if (qname[qname.len - 1] == '.') qname[0 .. qname.len - 1] else qname;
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

    fn skipName(pkt: []const u8, start: usize) ?usize {
        var pos = start;
        var steps: usize = 0;
        while (pos < pkt.len and steps < 128) : (steps += 1) {
            const len = pkt[pos];
            if (len == 0) return pos + 1;
            if ((len & 0xC0) == 0xC0) return if (pos + 2 <= pkt.len) pos + 2 else null;
            if ((len & 0xC0) != 0) return null;
            pos += 1 + @as(usize, len);
            if (pos > pkt.len) return null;
        }
        return null;
    }

    const DecodedName = struct { name: []u8, next_pos: usize };

    fn readName(alloc: std.mem.Allocator, pkt: []const u8, start: usize) ?DecodedName {
        var out: std.ArrayList(u8) = .empty;
        var ok = false;
        defer if (!ok) out.deinit(alloc);
        var pos = start;
        var end_pos = start;
        var jumped = false;
        var jumps: usize = 0;
        while (true) {
            if (pos >= pkt.len) return null;
            const len = pkt[pos];
            if (len == 0) {
                if (!jumped) end_pos = pos + 1;
                break;
            }
            if ((len & 0xC0) == 0xC0) {
                if (pos + 2 > pkt.len or jumps >= 16) return null;
                jumps += 1;
                const target: usize = (@as(usize, len & 0x3F) << 8) | @as(usize, pkt[pos + 1]);
                if (target >= pkt.len) return null;
                if (!jumped) {
                    end_pos = pos + 2;
                    jumped = true;
                }
                pos = target;
                continue;
            }
            if ((len & 0xC0) != 0 or pos + 1 + len > pkt.len) return null;
            const sep: usize = if (out.items.len > 0) 1 else 0;
            if (out.items.len + sep + len > 255) return null;
            if (sep == 1) out.append(alloc, '.') catch @panic("out of memory");
            out.appendSlice(alloc, pkt[pos + 1 .. pos + 1 + len]) catch @panic("out of memory");
            pos += 1 + len;
        }
        const owned: []u8 = if (out.items.len == 0) &.{} else blk: {
            ok = true;
            break :blk out.toOwnedSlice(alloc) catch @panic("out of memory");
        };
        return .{ .name = owned, .next_pos = end_pos };
    }

    fn readBoundedName(alloc: std.mem.Allocator, pkt: []const u8, start: usize, end: usize) ?[]u8 {
        const dn = readName(alloc, pkt, start) orelse return null;
        if (dn.next_pos > end) {
            RtHelpers.freeBytes(alloc, dn.name);
            return null;
        }
        return dn.name;
    }

    pub fn decodeCaaSlice(alloc: std.mem.Allocator, slice: []const u8, out: *std.ArrayList(Record)) bool {
        if (slice.len < 2) return false;
        const tlen: usize = slice[1];
        if (tlen == 0 or 2 + tlen > slice.len) return false;
        out.append(alloc, .{ .caa = .{ .critical = slice[0], .tag = RtHelpers.dupeBytes(alloc, slice[2 .. 2 + tlen]), .val = RtHelpers.dupeBytes(alloc, slice[2 + tlen ..]) } }) catch @panic("out of memory");
        return true;
    }

    fn decodeSoaRdata(alloc: std.mem.Allocator, pkt: []const u8, start: usize, end: usize, out: *std.ArrayList(Record)) bool {
        const ns = readName(alloc, pkt, start) orelse return false;
        const hm = readName(alloc, pkt, ns.next_pos) orelse {
            RtHelpers.freeBytes(alloc, ns.name);
            return false;
        };
        if (hm.next_pos + 20 > end) {
            RtHelpers.freeBytes(alloc, ns.name);
            RtHelpers.freeBytes(alloc, hm.name);
            return false;
        }
        const p = hm.next_pos;
        out.append(alloc, .{ .soa = .{ .nsname = ns.name, .hostmaster = hm.name, .serial = readU32Be(pkt[p .. p + 4]), .refresh = readU32Be(pkt[p + 4 .. p + 8]), .retry = readU32Be(pkt[p + 8 .. p + 12]), .expire = readU32Be(pkt[p + 12 .. p + 16]), .minttl = readU32Be(pkt[p + 16 .. p + 20]) } }) catch @panic("out of memory");
        return true;
    }
    fn decodeTxtRdata(alloc: std.mem.Allocator, pkt: []const u8, start: usize, end: usize, out: *std.ArrayList(Record)) bool {
        var chunks: std.ArrayList([]u8) = .empty;
        var p = start;
        while (p < end) {
            const slen: usize = pkt[p];
            p += 1;
            if (p + slen > end) {
                for (chunks.items) |c| RtHelpers.freeBytes(alloc, c);
                chunks.deinit(alloc);
                return false;
            }
            chunks.append(alloc, RtHelpers.dupeBytes(alloc, pkt[p .. p + slen])) catch @panic("out of memory");
            p += slen;
        }
        out.append(alloc, .{ .txt = chunks }) catch @panic("out of memory");
        return true;
    }
    fn decodeRdata(alloc: std.mem.Allocator, pkt: []const u8, rr_type: u16, ttl: u32, start: usize, end: usize, out: *std.ArrayList(Record)) bool {
        const rdlen = end - start;
        switch (rr_type) {
            1 => {
                if (rdlen != 4) return false;
                out.append(alloc, .{ .a = .{ .ip = fmtIp4(alloc, pkt[start..][0..4]), .ttl = ttl } }) catch @panic("out of memory");
            },
            28 => {
                if (rdlen != 16) return false;
                out.append(alloc, .{ .aaaa = .{ .ip = fmtIp6(alloc, pkt[start..][0..16]), .ttl = ttl } }) catch @panic("out of memory");
            },
            2, 5, 12 => {
                const name = readBoundedName(alloc, pkt, start, end) orelse return false;
                const rec: Record = if (rr_type == 2) .{ .ns = name } else if (rr_type == 5) .{ .cname = name } else .{ .ptr = name };
                out.append(alloc, rec) catch @panic("out of memory");
            },
            15 => {
                if (rdlen < 3) return false;
                const exch = readBoundedName(alloc, pkt, start + 2, end) orelse return false;
                out.append(alloc, .{ .mx = .{ .exchange = exch, .priority = readU16Be(pkt[start .. start + 2]) } }) catch @panic("out of memory");
            },
            16 => return decodeTxtRdata(alloc, pkt, start, end, out),
            6 => return decodeSoaRdata(alloc, pkt, start, end, out),
            33 => {
                if (rdlen < 7) return false;
                const target = readBoundedName(alloc, pkt, start + 6, end) orelse return false;
                out.append(alloc, .{ .srv = .{ .name = target, .priority = readU16Be(pkt[start .. start + 2]), .weight = readU16Be(pkt[start + 2 .. start + 4]), .port = readU16Be(pkt[start + 4 .. start + 6]) } }) catch @panic("out of memory");
            },
            257 => return decodeCaaSlice(alloc, pkt[start..end], out),
            else => {},
        }
        return true;
    }
    fn decodeAnswers(alloc: std.mem.Allocator, pkt: []const u8, start: usize, ancount: u16, out: *std.ArrayList(Record)) bool {
        var pos = start;
        for (0..ancount) |_| {
            pos = skipName(pkt, pos) orelse return false;
            if (pos + 10 > pkt.len) return false;
            const rr_type = readU16Be(pkt[pos .. pos + 2]);
            const rr_class = readU16Be(pkt[pos + 2 .. pos + 4]);
            const ttl = readU32Be(pkt[pos + 4 .. pos + 8]);
            const rdlen: usize = readU16Be(pkt[pos + 8 .. pos + 10]);
            pos += 10;
            if (pos + rdlen > pkt.len) return false;
            if (rr_class == 1 and !decodeRdata(alloc, pkt, rr_type, ttl, pos, pos + rdlen, out)) return false;
            pos += rdlen;
        }
        return true;
    }

    pub fn decodeResponse(alloc: std.mem.Allocator, pkt: []const u8, expected_txid: u16, out: *std.ArrayList(Record)) DecodeStatus {
        if (pkt.len < 12 or readU16Be(pkt[0..2]) != expected_txid) return .badresp;
        const flags = readU16Be(pkt[2..4]);
        if ((flags & 0x8000) == 0) return .badresp;
        const rcode = flags & 0x000F;
        if (rcode != 0) return if (rcode == 3) .notfound else if (rcode == 2) .servfail else .badresp;
        var pos: usize = 12;
        for (0..readU16Be(pkt[4..6])) |_| {
            pos = skipName(pkt, pos) orelse return .badresp;
            if (pos + 4 > pkt.len) return .badresp;
            pos += 4;
        }
        const before_len = out.items.len;
        if (!decodeAnswers(alloc, pkt, pos, readU16Be(pkt[6..8]), out)) {
            while (out.items.len > before_len) {
                var r = out.pop().?;
                r.deinit(alloc);
            }
            return .badresp;
        }
        return if (out.items.len > before_len) .ok else .nodata;
    }

    fn recordMatchesType(rec: Record, qtype: RrType) bool {
        return qtype == .ANY or std.ascii.eqlIgnoreCase(@tagName(rec), @tagName(qtype));
    }
    pub fn finishDecode(alloc: std.mem.Allocator, st: DecodeStatus, qtype: RrType, before_len: usize, out: *std.ArrayList(Record)) QueryStatus {
        if (st != .ok) return switch (st) {
            .notfound => .notfound,
            .nodata => .nodata,
            .servfail => .servfail,
            else => .badresp,
        };
        if (qtype != .ANY) {
            var i = before_len;
            while (i < out.items.len) {
                if (recordMatchesType(out.items[i], qtype)) i += 1 else {
                    var dropped = out.orderedRemove(i);
                    dropped.deinit(alloc);
                }
            }
        }
        return if (out.items.len > before_len) .ok else .nodata;
    }
    pub fn allocTxid() u16 {
        const n = next_txid.fetchAdd(1, .monotonic);
        const t: u64 = @truncate(@as(u96, @bitCast(std.Io.Clock.awake.now(global_io).nanoseconds)));
        const id: u16 = @truncate((n *% 2654435761) ^ @as(u32, @truncate(t)));
        return if (id == 0) 1 else id;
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
