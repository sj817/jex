// X.509 DER/ASN.1 parsing helpers, split from node-crypto-x509.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const X509CertObj = _zls.X509CertObj;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoX509Der = struct {
    const oid_ecdsa_sha256 = X509CertObj.oid_ecdsa_sha256;
    const oid_ecdsa_sha384 = X509CertObj.oid_ecdsa_sha384;
    const oid_rsa_sha1 = X509CertObj.oid_rsa_sha1;
    const oid_rsa_sha256 = X509CertObj.oid_rsa_sha256;
    const oid_rsa_sha384 = X509CertObj.oid_rsa_sha384;
    const oid_rsa_sha512 = X509CertObj.oid_rsa_sha512;
    const oid_ed25519 = X509CertObj.oid_ed25519;
    const oid_basic_constraints = X509CertObj.oid_basic_constraints;
    const months = X509CertObj.months;
    const eq = std.mem.eql;
    const DerTlv = X509CertObj.DerTlv;
    const SigOidKind = X509CertObj.SigOidKind;

    pub fn readTlv(data: []const u8) ?DerTlv {
        if (data.len < 2) return null;
        const b1 = data[1];
        var len: usize = 0;
        var off: usize = 2;
        if (b1 < 0x80) {
            len = b1;
        } else {
            const count = b1 & 0x7f;
            if (count == 0 or count > 4 or off + count > data.len) return null;
            for (0..count) |i| len = (len << 8) | data[off + i];
            off += count;
        }
        if (len > data.len - off) return null;
        return .{
            .tag = data[0],
            .full = data[0 .. off + len],
            .val = data[off .. off + len],
            .rest = data[off + len ..],
        };
    }

    pub fn expectTag(data: []const u8, tag: u8) ?DerTlv {
        const tlv = readTlv(data) orelse return null;
        if (tlv.tag == tag) {
            return tlv;
        }
        return null;
    }

    pub fn parseSigOid(alg_seq_val: []const u8) SigOidKind {
        const oid = expectTag(alg_seq_val, 0x06) orelse return .unknown;
        if (eq(u8, oid.val, &oid_ed25519)) return .ed25519;
        if (eq(u8, oid.val, &oid_ecdsa_sha256)) return .ecdsa_sha256;
        if (eq(u8, oid.val, &oid_ecdsa_sha384)) return .ecdsa_sha384;
        if (eq(u8, oid.val, &oid_rsa_sha1)) return .rsa_sha1;
        if (eq(u8, oid.val, &oid_rsa_sha256)) return .rsa_sha256;
        if (eq(u8, oid.val, &oid_rsa_sha384)) return .rsa_sha384;
        if (eq(u8, oid.val, &oid_rsa_sha512)) return .rsa_sha512;
        return .unknown;
    }

    pub fn formatSerialHex(raw: []const u8) []u8 {
        var trimmed = raw;
        while (trimmed.len > 1 and trimmed[0] == 0) trimmed = trimmed[1..];
        const hex = "0123456789ABCDEF";
        const out = allocator.alloc(u8, trimmed.len * 2) catch @panic("out of memory");
        for (trimmed, 0..) |b, i| {
            out[i * 2] = hex[b >> 4];
            out[i * 2 + 1] = hex[b & 0x0f];
        }
        return out;
    }

    pub fn attrName(oid: []const u8) ?[]const u8 {
        if (oid.len != 3 or oid[0] != 0x55 or oid[1] != 0x04) return null;
        return switch (oid[2]) {
            0x03 => "CN",
            0x06 => "C",
            0x07 => "L",
            0x08 => "ST",
            0x0a => "O",
            0x0b => "OU",
            else => null,
        };
    }

    pub fn parseName(seq_val: []const u8) ?[]u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var cur = seq_val;
        while (cur.len > 0) {
            const rdn = expectTag(cur, 0x31) orelse return null;
            cur = rdn.rest;
            var attrs = rdn.val;
            while (attrs.len > 0) {
                const atv = expectTag(attrs, 0x30) orelse return null;
                attrs = atv.rest;
                const oid = expectTag(atv.val, 0x06) orelse return null;
                const val = readTlv(oid.rest) orelse return null;
                if (attrName(oid.val)) |label| {
                    if (out.items.len > 0) {
                        out.append(allocator, '\n') catch @panic("out of memory");
                    }
                    out.appendSlice(allocator, label) catch @panic("out of memory");
                    out.append(allocator, '=') catch @panic("out of memory");
                    out.appendSlice(allocator, val.val) catch @panic("out of memory");
                }
            }
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    pub fn parseTwoDigits(s: []const u8) ?u32 {
        if (s.len < 2) return null;
        if (s[0] < '0' or s[0] > '9' or s[1] < '0' or s[1] > '9') return null;
        return @as(u32, s[0] - '0') * 10 + @as(u32, s[1] - '0');
    }

    pub fn parseAsn1Time(tlv: DerTlv) ?[]u8 {
        var year: u32 = 0;
        var rest: []const u8 = &.{};
        if (tlv.tag == 0x17) {
            if (tlv.val.len != 13 or tlv.val[12] != 'Z') return null;
            const yy = parseTwoDigits(tlv.val[0..2]) orelse return null;
            year = if (yy >= 50) 1900 + yy else 2000 + yy;
            rest = tlv.val[2..12];
        } else if (tlv.tag == 0x18) {
            if (tlv.val.len != 15 or tlv.val[14] != 'Z') return null;
            const hi = parseTwoDigits(tlv.val[0..2]) orelse return null;
            const lo = parseTwoDigits(tlv.val[2..4]) orelse return null;
            year = hi * 100 + lo;
            rest = tlv.val[4..14];
        } else {
            return null;
        }
        const mon = parseTwoDigits(rest[0..2]) orelse return null;
        const day = parseTwoDigits(rest[2..4]) orelse return null;
        const hour = parseTwoDigits(rest[4..6]) orelse return null;
        const min = parseTwoDigits(rest[6..8]) orelse return null;
        const sec = parseTwoDigits(rest[8..10]) orelse return null;

        if (mon < 1 or mon > 12 or day < 1 or day > 31 or hour > 23 or min > 59 or sec > 59) {
            return null;
        }
        const out = allocator.alloc(u8, 24) catch @panic("out of memory");
        @memcpy(out[0..3], months[mon - 1]);
        out[3] = ' ';
        out[4] = if (day < 10) ' ' else @as(u8, @intCast('0' + day / 10));
        out[5] = @as(u8, @intCast('0' + day % 10));
        out[6] = ' ';
        out[7] = rest[4];
        out[8] = rest[5];
        out[9] = ':';
        out[10] = rest[6];
        out[11] = rest[7];
        out[12] = ':';
        out[13] = rest[8];
        out[14] = rest[9];
        out[15] = ' ';
        out[16] = @as(u8, @intCast('0' + (year / 1000) % 10));
        out[17] = @as(u8, @intCast('0' + (year / 100) % 10));
        out[18] = @as(u8, @intCast('0' + (year / 10) % 10));
        out[19] = @as(u8, @intCast('0' + year % 10));
        @memcpy(out[20..24], " GMT");

        return out;
    }

    pub fn parseBasicConstraintsCa(ext_list_val: []const u8) bool {
        var cur = ext_list_val;
        while (cur.len > 0) {
            const ext = expectTag(cur, 0x30) orelse return false;
            cur = ext.rest;
            const oid = expectTag(ext.val, 0x06) orelse continue;
            if (!eq(u8, oid.val, &oid_basic_constraints)) continue;
            var rem = oid.rest;
            if (rem.len > 0 and rem[0] == 0x01) {
                const crit = readTlv(rem) orelse return false;
                rem = crit.rest;
            }
            const oct = expectTag(rem, 0x04) orelse return false;
            const bc_seq = expectTag(oct.val, 0x30) orelse return false;
            if (bc_seq.val.len == 0) return false;
            const flag = expectTag(bc_seq.val, 0x01) orelse return false;
            return flag.val.len >= 1 and flag.val[0] != 0;
        }
        return false;
    }

    pub fn parseExtensions(tail_in: []const u8) bool {
        var tail = tail_in;
        while (tail.len > 0) {
            const opt = readTlv(tail) orelse return false;
            tail = opt.rest;
            if (opt.tag == 0xa3) {
                const seq = expectTag(opt.val, 0x30) orelse return false;
                return parseBasicConstraintsCa(seq.val);
            }
        }
        return false;
    }
};
