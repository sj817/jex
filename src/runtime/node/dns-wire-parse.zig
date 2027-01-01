// RFC 1035 DNS wire response parsing and rdata decoding (DnsWireParse).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const DnsWire = _zls.DnsWire;
const RtHelpers = _zls.RtHelpers;
// @jex-zls:end
pub const DnsWireParse = struct {
    const QueryStatus = DnsWire.QueryStatus;
    const DecodeStatus = DnsWire.DecodeStatus;
    const RrType = DnsWire.RrType;

    const Record = DnsWire.Record;

    const QueryResult = DnsWire.QueryResult;

    const readU16Be = DnsWire.readU16Be;

    const readU32Be = DnsWire.readU32Be;

    const fmtIp4 = DnsWire.fmtIp4;

    const fmtIp6 = DnsWire.fmtIp6;

    fn skipName(pkt: []const u8, start: usize) ?usize {
        var pos = start;
        var steps: usize = 0;

        while (pos < pkt.len and steps < 128) : (steps += 1) {
            const len = pkt[pos];

            if (len == 0) return pos + 1;

            if ((len & 0xC0) == 0xC0) {
                if (pos + 2 <= pkt.len) {
                    return pos + 2;
                }

                return null;
            }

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
        out.append(
            alloc,
            .{ .caa = .{ .critical = slice[0], .tag = RtHelpers.dupeBytes(
                alloc,
                slice[2 .. 2 + tlen],
            ), .val = RtHelpers.dupeBytes(alloc, slice[2 + tlen ..]) } },
        ) catch @panic("out of memory");
        return true;
    }

    fn decodeSoaRdata(
        alloc: std.mem.Allocator,
        pkt: []const u8,
        start: usize,
        end: usize,
        out: *std.ArrayList(Record),
    ) bool {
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
        out.append(
            alloc,
            .{ .soa = .{
                .nsname = ns.name,
                .hostmaster = hm.name,
                .serial = readU32Be(pkt[p .. p + 4]),
                .refresh = readU32Be(pkt[p + 4 .. p + 8]),
                .retry = readU32Be(pkt[p + 8 .. p + 12]),
                .expire = readU32Be(pkt[p + 12 .. p + 16]),
                .minttl = readU32Be(pkt[p + 16 .. p + 20]),
            } },
        ) catch @panic("out of memory");
        return true;
    }

    fn decodeTxtRdata(
        alloc: std.mem.Allocator,
        pkt: []const u8,
        start: usize,
        end: usize,
        out: *std.ArrayList(Record),
    ) bool {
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
            chunks.append(
                alloc,
                RtHelpers.dupeBytes(alloc, pkt[p .. p + slen]),
            ) catch @panic("out of memory");
            p += slen;
        }
        out.append(alloc, .{ .txt = chunks }) catch @panic("out of memory");
        return true;
    }

    fn decodeRdata(
        alloc: std.mem.Allocator,
        pkt: []const u8,
        rr_type: u16,
        ttl: u32,
        start: usize,
        end: usize,
        out: *std.ArrayList(Record),
    ) bool {
        const rdlen = end - start;
        switch (rr_type) {
            1 => {
                if (rdlen != 4) return false;
                out.append(
                    alloc,
                    .{ .a = .{ .ip = fmtIp4(alloc, pkt[start..][0..4]), .ttl = ttl } },
                ) catch @panic("out of memory");
            },
            28 => {
                if (rdlen != 16) return false;
                out.append(
                    alloc,
                    .{ .aaaa = .{ .ip = fmtIp6(alloc, pkt[start..][0..16]), .ttl = ttl } },
                ) catch @panic("out of memory");
            },
            2, 5, 12 => {
                const name = readBoundedName(alloc, pkt, start, end) orelse return false;
                const rec: Record = if (rr_type == 2)
                    .{ .ns = name }
                else if (rr_type == 5) .{ .cname = name } else .{ .ptr = name };
                out.append(alloc, rec) catch @panic("out of memory");
            },
            15 => {
                if (rdlen < 3) return false;
                const exch = readBoundedName(alloc, pkt, start + 2, end) orelse return false;
                out.append(
                    alloc,
                    .{ .mx = .{ .exchange = exch, .priority = readU16Be(pkt[start .. start + 2]) } },
                ) catch @panic("out of memory");
            },
            16 => return decodeTxtRdata(alloc, pkt, start, end, out),
            6 => return decodeSoaRdata(alloc, pkt, start, end, out),
            33 => {
                if (rdlen < 7) return false;
                const target = readBoundedName(alloc, pkt, start + 6, end) orelse return false;
                out.append(
                    alloc,
                    .{ .srv = .{
                        .name = target,
                        .priority = readU16Be(pkt[start .. start + 2]),
                        .weight = readU16Be(pkt[start + 2 .. start + 4]),
                        .port = readU16Be(pkt[start + 4 .. start + 6]),
                    } },
                ) catch @panic("out of memory");
            },
            257 => return decodeCaaSlice(alloc, pkt[start..end], out),
            else => {},
        }
        return true;
    }

    fn decodeAnswers(
        alloc: std.mem.Allocator,
        pkt: []const u8,
        start: usize,
        ancount: u16,
        out: *std.ArrayList(Record),
    ) bool {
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

    pub fn decodeResponse(
        alloc: std.mem.Allocator,
        pkt: []const u8,
        expected_txid: u16,
        out: *std.ArrayList(Record),
    ) DecodeStatus {
        if (pkt.len < 12 or readU16Be(pkt[0..2]) != expected_txid) return .badresp;
        const flags = readU16Be(pkt[2..4]);
        if ((flags & 0x8000) == 0) return .badresp;
        const rcode = flags & 0x000F;
        if (rcode != 0) {
            if (rcode == 3) {
                return .notfound;
            }
            if (rcode == 2) {
                return .servfail;
            }
            return .badresp;
        }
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
        if (out.items.len > before_len) {
            return .ok;
        }
        return .nodata;
    }

    fn recordMatchesType(rec: Record, qtype: RrType) bool {
        return qtype == .ANY or std.ascii.eqlIgnoreCase(@tagName(rec), @tagName(qtype));
    }

    pub fn finishDecode(
        alloc: std.mem.Allocator,
        st: DecodeStatus,
        qtype: RrType,
        before_len: usize,
        out: *std.ArrayList(Record),
    ) QueryStatus {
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
        if (out.items.len > before_len) {
            return .ok;
        }
        return .nodata;
    }
};
