// Native node:crypto X509Certificate ASN.1 DER/PEM parser, properties, and signature verification.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const X509CertObj = struct {
    const eq = std.mem.eql;

    const SigOidKind = enum { unknown, ed25519, ecdsa_sha256, ecdsa_sha384, rsa_sha1, rsa_sha256, rsa_sha384, rsa_sha512 };

    const DerTlv = struct { tag: u8, full: []const u8, val: []const u8, rest: []const u8 };

    const oid_ed25519 = [_]u8{ 0x2b, 0x65, 0x70 };
    const oid_ecdsa_sha256 = [_]u8{ 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02 };
    const oid_ecdsa_sha384 = [_]u8{ 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x03 };
    const oid_rsa_sha1 = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x05 };
    const oid_rsa_sha256 = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b };
    const oid_rsa_sha384 = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0c };
    const oid_rsa_sha512 = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d };
    const oid_basic_constraints = [_]u8{ 0x55, 0x1d, 0x13 };
    const months = [_][]const u8{
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    };

    der: []u8,
    tbs: []const u8,
    sig_oid_kind: SigOidKind,
    sig_bytes: []const u8,
    spki_der: []const u8,
    serial_hex: []u8,
    issuer: []u8,
    subject: []u8,
    valid_from: []u8,
    valid_to: []u8,
    is_ca: bool = false,

    fn readTlv(data: []const u8) ?DerTlv {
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

    fn expectTag(data: []const u8, tag: u8) ?DerTlv {
        const tlv = readTlv(data) orelse return null;
        return if (tlv.tag == tag) tlv else null;
    }

    fn parseSigOid(alg_seq_val: []const u8) SigOidKind {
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

    fn formatSerialHex(raw: []const u8) []u8 {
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

    fn attrName(oid: []const u8) ?[]const u8 {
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

    fn parseName(seq_val: []const u8) ?[]u8 {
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

    fn parseTwoDigits(s: []const u8) ?u32 {
        if (s.len < 2) return null;
        if (s[0] < '0' or s[0] > '9' or s[1] < '0' or s[1] > '9') return null;
        return @as(u32, s[0] - '0') * 10 + @as(u32, s[1] - '0');
    }

    fn parseAsn1Time(tlv: DerTlv) ?[]u8 {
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

    fn parseBasicConstraintsCa(ext_list_val: []const u8) bool {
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

    fn parseExtensions(tail_in: []const u8) bool {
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

    fn parseDer(der_owned: []u8) ?*X509CertObj {
        const outer = expectTag(der_owned, 0x30) orelse return null;
        if (outer.rest.len != 0) return null;
        const tbs_tlv = expectTag(outer.val, 0x30) orelse return null;
        const sig_alg = expectTag(tbs_tlv.rest, 0x30) orelse return null;
        const sig_bit = expectTag(sig_alg.rest, 0x03) orelse return null;
        if (sig_bit.rest.len != 0 or sig_bit.val.len < 1 or sig_bit.val[0] != 0) return null;

        var cur = tbs_tlv.val;
        if (cur.len > 0 and cur[0] == 0xa0) {
            const ver = readTlv(cur) orelse return null;
            cur = ver.rest;
        }
        const serial = expectTag(cur, 0x02) orelse return null;
        const tbs_alg = expectTag(serial.rest, 0x30) orelse return null;
        const issuer_tlv = expectTag(tbs_alg.rest, 0x30) orelse return null;
        const val_tlv = expectTag(issuer_tlv.rest, 0x30) orelse return null;
        const from_tlv = readTlv(val_tlv.val) orelse return null;
        const to_tlv = readTlv(from_tlv.rest) orelse return null;
        if (to_tlv.rest.len != 0) return null;
        const subject_tlv = expectTag(val_tlv.rest, 0x30) orelse return null;
        const spki_tlv = expectTag(subject_tlv.rest, 0x30) orelse return null;

        var ok = false;
        const issuer_str = parseName(issuer_tlv.val) orelse return null;
        defer if (!ok) allocator.free(issuer_str);
        const subject_str = parseName(subject_tlv.val) orelse return null;
        defer if (!ok) allocator.free(subject_str);
        const valid_from = parseAsn1Time(from_tlv) orelse return null;
        defer if (!ok) allocator.free(valid_from);
        const valid_to = parseAsn1Time(to_tlv) orelse return null;
        defer if (!ok) allocator.free(valid_to);
        const serial_hex = formatSerialHex(serial.val);

        const cert = allocator.create(X509CertObj) catch @panic("out of memory");
        cert.* = .{
            .der = der_owned,
            .tbs = tbs_tlv.full,
            .sig_oid_kind = parseSigOid(sig_alg.val),
            .sig_bytes = sig_bit.val[1..],
            .spki_der = spki_tlv.full,
            .serial_hex = serial_hex,
            .issuer = issuer_str,
            .subject = subject_str,
            .valid_from = valid_from,
            .valid_to = valid_to,
            .is_ca = parseExtensions(spki_tlv.rest),
        };
        ok = true;
        return cert;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const raw_v = Builtins.arg(args, 0);
        const raw: []const u8 = if (raw_v.isStr())
            raw_v.asStr().bytes
        else if (BinaryViews.extractBytes(raw_v)) |b|
            b
        else
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"buffer\" argument must be of type string or an instance of Buffer, TypedArray, DataView, or ArrayBuffer",
            );
        const is_pem = std.mem.indexOf(u8, raw, "-----BEGIN CERTIFICATE-----") != null or NodeCryptoAsym.looksLikePem(raw);
        const der: []u8 = if (is_pem) blk: {
            if (std.mem.indexOf(u8, raw, "-----BEGIN CERTIFICATE-----") == null) {
                return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_CERT", "Invalid PEM certificate");
            }
            break :blk NodeCryptoAsym.decodePem(raw) orelse
                return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_CERT", "Invalid PEM certificate");
        } else allocator.dupe(u8, raw) catch @panic("out of memory");
        const cert = parseDer(der) orelse {
            allocator.free(der);
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_CERT", "Invalid X.509 certificate");
        };

        return Collection.makePtr(.x509_cert, "x509_cert", cert);
    }

    fn rebaseSlice(old_base: []const u8, new_base: []const u8, sub: []const u8) []const u8 {
        if (sub.len == 0) return &.{};
        const off = @intFromPtr(sub.ptr) - @intFromPtr(old_base.ptr);
        return new_base[off .. off + sub.len];
    }

    fn clone(self: *const X509CertObj) *X509CertObj {
        const new_der = allocator.dupe(u8, self.der) catch @panic("out of memory");
        const copy = allocator.create(X509CertObj) catch @panic("out of memory");
        copy.* = .{
            .der = new_der,
            .tbs = rebaseSlice(self.der, new_der, self.tbs),
            .sig_oid_kind = self.sig_oid_kind,
            .sig_bytes = rebaseSlice(self.der, new_der, self.sig_bytes),
            .spki_der = rebaseSlice(self.der, new_der, self.spki_der),
            .serial_hex = allocator.dupe(u8, self.serial_hex) catch @panic("out of memory"),
            .issuer = allocator.dupe(u8, self.issuer) catch @panic("out of memory"),
            .subject = allocator.dupe(u8, self.subject) catch @panic("out of memory"),
            .valid_from = allocator.dupe(u8, self.valid_from) catch @panic("out of memory"),
            .valid_to = allocator.dupe(u8, self.valid_to) catch @panic("out of memory"),
            .is_ca = self.is_ca,
        };
        return copy;
    }

    fn deinit(self: *X509CertObj) void {
        allocator.free(self.der);
        allocator.free(self.serial_hex);
        allocator.free(self.issuer);
        allocator.free(self.subject);
        allocator.free(self.valid_from);
        allocator.free(self.valid_to);
        allocator.destroy(self);
    }

    fn formatFingerprint(self: *const X509CertObj, algo: CryptoHasher.Algo) V {
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(self.der);
        var digest: [64]u8 = undefined;
        const dlen = hasher.finalizeInto(&digest);
        const hex = "0123456789ABCDEF";
        const out = allocator.alloc(u8, dlen * 3 - 1) catch @panic("out of memory");
        for (digest[0..dlen], 0..) |b, i| {
            const pos = i * 3;
            out[pos] = hex[b >> 4];
            out[pos + 1] = hex[b & 0x0f];
            if (i + 1 < dlen) out[pos + 2] = ':';
        }
        return String.adopt(out);
    }

    fn decodeSpkiPublicKey(spki: []const u8) ?NodeCryptoEc.DecodedKey {
        if (NodeCryptoAsym.decodeEd25519Spki(spki)) |pub32| {
            return .{ .algo = .ed25519, .raw = allocator.dupe(u8, &pub32) catch @panic("out of memory") };
        }
        return NodeCryptoEc.decodeSpki(spki);
    }

    fn rsaHashForSig(self: *const X509CertObj) ?CryptoHasher.Algo {
        return switch (self.sig_oid_kind) {
            .rsa_sha1 => .sha1,
            .rsa_sha256 => .sha256,
            .rsa_sha384 => .sha384,
            .rsa_sha512 => .sha512,
            else => null,
        };
    }

    fn verifyBytes(self: *const X509CertObj, algo: CryptoKeyObj.AlgoKind, pub_bytes: []const u8) bool {
        return switch (self.sig_oid_kind) {
            .ed25519 => algo == .ed25519 and pub_bytes.len == 32 and
                NodeCryptoAsym.ed25519Verify(pub_bytes[0..32].*, self.sig_bytes, self.tbs),
            .ecdsa_sha256 => (algo == .ecdsa_p256 or algo == .ecdsa_p384) and
                NodeCryptoEc.verifyEc(algo, .sha256, pub_bytes, self.sig_bytes, self.tbs, false),
            .ecdsa_sha384 => (algo == .ecdsa_p256 or algo == .ecdsa_p384) and
                NodeCryptoEc.verifyEc(algo, .sha384, pub_bytes, self.sig_bytes, self.tbs, false),
            .rsa_sha1, .rsa_sha256, .rsa_sha384, .rsa_sha512 => blk: {
                if (algo != .rsa and algo != .rsa_pss) break :blk false;
                if (comptime feat.mbedtls) {
                    const h = self.rsaHashForSig() orelse break :blk false;
                    break :blk NodeCryptoRsa.verifyRaw(h, self.tbs, pub_bytes, false, false, -2, self.sig_bytes);
                } else {
                    break :blk false;
                }
            },
            .unknown => false,
        };
    }

    fn getProperty(self: *const X509CertObj, name: []const u8) V {
        if (eq(u8, name, "subject")) return RtHelpers.makeStr(self.subject);
        if (eq(u8, name, "issuer")) return RtHelpers.makeStr(self.issuer);
        if (eq(u8, name, "serialNumber")) return RtHelpers.makeStr(self.serial_hex);
        if (eq(u8, name, "validFrom")) return RtHelpers.makeStr(self.valid_from);
        if (eq(u8, name, "validTo")) return RtHelpers.makeStr(self.valid_to);
        if (eq(u8, name, "ca")) return boolean(self.is_ca);
        if (eq(u8, name, "raw")) {
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, self.der) catch @panic("out of memory"), true);
        }

        if (eq(u8, name, "fingerprint")) return self.formatFingerprint(.sha1);
        if (eq(u8, name, "fingerprint256")) return self.formatFingerprint(.sha256);
        if (eq(u8, name, "fingerprint512")) return self.formatFingerprint(.sha512);
        if (eq(u8, name, "publicKey")) {
            if (decodeSpkiPublicKey(self.spki_der)) |dec| {
                defer allocator.free(dec.raw);
                return Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, dec.algo, null, 0, true, 0, dec.raw));
            }
            if (comptime feat.mbedtls) {
                if (NodeCryptoRsa.parsePublicDerToKeyObj(self.spki_der)) |k| {
                    return Collection.makeCryptoKey(k);
                }
            }
            return .undef;
        }
        const methods = [_][]const u8{ "toString", "toJSON", "verify", "checkIssued" };

        for (methods) |m| if (eq(u8, name, m)) fail("X509Certificate methods require direct calls");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.x509_cert.?;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "toJSON")) {
            return String.adopt(NodeCryptoAsym.encodePem("CERTIFICATE", self.der));
        }
        if (comptime eq(u8, name, "verify")) {
            const pk_v = Builtins.arg(args, 0);
            if (!pk_v.isCol() or pk_v.asCol().kind != .crypto_key) {
                return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"publicKey\" argument must be an instance of KeyObject");
            }
            const k = pk_v.asCol().data.crypto_key.?;
            if (comptime feat.mbedtls) {
                if (k.algo == .rsa or k.algo == .rsa_pss) {
                    const h = self.rsaHashForSig() orelse return boolean(false);
                    return boolean(NodeCryptoRsa.verifyRaw(h, self.tbs, k.raw, k.key_type == .private, false, -2, self.sig_bytes));
                }
            }
            const pub_bytes = if (k.key_type == .public) k.raw else NodeCryptoEc.pubFromPrivate(k.algo, k.raw);
            return boolean(self.verifyBytes(k.algo, pub_bytes));
        }

        if (comptime eq(u8, name, "checkIssued")) {
            const other_v = Builtins.arg(args, 0);
            if (!other_v.isCol() or other_v.asCol().kind != .x509_cert) {
                return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"otherCert\" argument must be an instance of X509Certificate");
            }
            const other = other_v.asCol().data.x509_cert.?;
            if (!eq(u8, self.issuer, other.subject)) return boolean(false);
            if (self.sig_oid_kind != .unknown) {
                if (decodeSpkiPublicKey(other.spki_der)) |dec| {
                    defer allocator.free(dec.raw);
                    return boolean(self.verifyBytes(dec.algo, dec.raw));
                }
                if (comptime feat.mbedtls) {
                    if (self.rsaHashForSig() != null) {
                        return boolean(self.verifyBytes(.rsa, other.spki_der));
                    }
                }
            }
            return boolean(true);
        }
        fail("unsupported X509Certificate method");
    }
};
