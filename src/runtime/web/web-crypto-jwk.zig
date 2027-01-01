// WebCrypto RSA DER/SPKI/PKCS8 and JWK import/export helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoJwk = struct {
    const eq = WebCryptoExtra.eq;
    const K = WebCryptoExtra.K;
    const Sub = WebCryptoExtra.Sub;
    const RsaKind = WebCryptoExtra.RsaKind;
    const rsa_alg_id = WebCryptoExtra.rsa_alg_id;
    const rsaKindOfKey = WebCryptoExtra.rsaKindOfKey;
    const makeWebRsaKey = WebCryptoExtra.makeWebRsaKey;

    fn rsaJwkAlg(rk: RsaKind, h: CryptoHasher.Algo) ?[]const u8 {
        return switch (rk) {
            .pkcs1 => switch (h) {
                .sha1 => "RS1",
                .sha256 => "RS256",
                .sha384 => "RS384",
                .sha512 => "RS512",
                else => null,
            },
            .pss => switch (h) {
                .sha1 => "PS1",
                .sha256 => "PS256",
                .sha384 => "PS384",
                .sha512 => "PS512",
                else => null,
            },
            .oaep => switch (h) {
                .sha1 => "RSA-OAEP",
                .sha256 => "RSA-OAEP-256",
                .sha384 => "RSA-OAEP-384",
                .sha512 => "RSA-OAEP-512",
                else => null,
            },
        };
    }

    fn appendDerLen(out: *std.ArrayList(u8), len: usize) void {
        if (len < 0x80) {
            out.append(allocator, @intCast(len)) catch @panic("out of memory");
        } else if (len < 0x100) {
            out.appendSlice(allocator, &.{ 0x81, @intCast(len) }) catch @panic("out of memory");
        } else {
            out.appendSlice(
                allocator,
                &.{ 0x82, @intCast((len >> 8) & 0xff), @intCast(len & 0xff) },
            ) catch @panic("out of memory");
        }
    }

    fn appendDerUInt(out: *std.ArrayList(u8), raw: []const u8) void {
        var s = raw;
        while (s.len > 1 and s[0] == 0) s = s[1..];
        const pad: usize = if (s.len > 0 and (s[0] & 0x80) != 0) 1 else 0;
        out.append(allocator, 0x02) catch @panic("out of memory");
        appendDerLen(out, s.len + pad);
        if (pad == 1) out.append(allocator, 0x00) catch @panic("out of memory");
        out.appendSlice(allocator, s) catch @panic("out of memory");
    }

    fn wrapDer(tag: u8, body: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        out.append(allocator, tag) catch @panic("out of memory");
        appendDerLen(&out, body.len);
        out.appendSlice(allocator, body) catch @panic("out of memory");
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn readDerUInt(data: []const u8) ?struct { bytes: []const u8, rest: []const u8 } {
        const t = NodeCryptoEc.expectTag(data, 0x02) orelse return null;
        if (t.val.len == 0) return null;
        var s = t.val;
        if (s.len > 1 and s[0] == 0) s = s[1..];
        return .{ .bytes = s, .rest = t.rest };
    }

    fn isSpkiEnvelope(der: []const u8) bool {
        const seq = NodeCryptoEc.expectTag(der, 0x30) orelse return false;
        if (seq.rest.len != 0) return false;
        const alg = NodeCryptoEc.expectTag(seq.val, 0x30) orelse return false;
        const bit = NodeCryptoEc.expectTag(alg.rest, 0x03) orelse return false;
        return bit.rest.len == 0;
    }

    fn isPkcs8Envelope(der: []const u8) bool {
        const seq = NodeCryptoEc.expectTag(der, 0x30) orelse return false;
        if (seq.rest.len != 0) return false;
        const ver = NodeCryptoEc.expectTag(seq.val, 0x02) orelse return false;
        if (ver.val.len != 1 or ver.val[0] != 0) return false;
        const alg = NodeCryptoEc.expectTag(ver.rest, 0x30) orelse return false;
        const oct = NodeCryptoEc.expectTag(alg.rest, 0x04) orelse return false;
        if (oct.rest.len == 0) return true;
        const attrs = NodeCryptoEc.expectTag(oct.rest, 0xa0) orelse return false;
        return attrs.rest.len == 0;
    }

    fn rsaUsagesValid(rk: RsaKind, is_priv: bool, usages: u16) bool {
        if (rk == .oaep) {
            return if (is_priv)
                usages != 0 and (usages & ~(K.USE_DECRYPT | K.USE_UNWRAP_KEY)) == 0
            else
                (usages & ~(K.USE_ENCRYPT | K.USE_WRAP_KEY)) == 0;
        }

        return if (is_priv)
            usages != 0 and (usages & ~K.USE_SIGN) == 0
        else
            (usages & ~K.USE_VERIFY) == 0;
    }

    fn decodeJwkUInt(jwk: V, field: []const u8) ?[]u8 {
        const v = K.objField(jwk, field);
        if (!v.isStr()) return null;
        const b = K.decodeB64Url(v.asStr().bytes) orelse return null;
        if (b.len == 0 or b.len > 2048) {
            allocator.free(b);
            return null;
        }

        return b;
    }

    fn encodeJwkRsaDer(jwk: V, is_priv: bool) ?[]u8 {
        if (!K.objField(jwk, "oth").isUndef()) return null;
        const fields: []const []const u8 = if (is_priv)
            &.{ "n", "e", "d", "p", "q", "dp", "dq", "qi" }
        else
            &.{ "n", "e" };
        if (!is_priv) {
            for (&[_][]const u8{ "p", "q", "dp", "dq", "qi" }) |f| {
                if (!K.objField(jwk, f).isUndef()) return null;
            }
        }

        var parts: [8]?[]u8 = @splat(null);
        defer for (parts) |mp| if (mp) |p| {
            if (is_priv) std.crypto.secureZero(u8, p);
            allocator.free(p);
        };
        for (fields, 0..) |f, i| parts[i] = decodeJwkUInt(jwk, f) orelse return null;
        var body: std.ArrayList(u8) = .empty;
        defer {
            if (is_priv and body.items.len > 0) {
                std.crypto.secureZero(u8, body.items);
            }

            body.deinit(allocator);
        }

        if (is_priv) appendDerUInt(&body, &.{0});
        for (0..fields.len) |i| appendDerUInt(&body, parts[i].?);
        const pk1 = wrapDer(0x30, body.items);
        if (is_priv) return pk1;
        defer allocator.free(pk1);
        var spki_body: std.ArrayList(u8) = .empty;
        defer spki_body.deinit(allocator);
        spki_body.appendSlice(allocator, &rsa_alg_id) catch @panic("out of memory");
        spki_body.append(allocator, 0x03) catch @panic("out of memory");
        appendDerLen(&spki_body, pk1.len + 1);
        spki_body.append(allocator, 0x00) catch @panic("out of memory");
        spki_body.appendSlice(allocator, pk1) catch @panic("out of memory");
        return wrapDer(0x30, spki_body.items);
    }

    fn rsaImportJwk(jwk: V, rk: RsaKind, h: CryptoHasher.Algo, ext: bool, usages: u16) V {
        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            if (NodeCryptoEc.checkJwkMeta(jwk, ext, usages)) |err_p| return err_p;
            const kty = K.objField(jwk, "kty");
            if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "RSA")) {
                return Sub.rejectDom("DataError", "Invalid RSA JWK");
            }

            const use_v = K.objField(jwk, "use");
            if (!use_v.isUndef()) {
                const want_use: []const u8 = if (rk == .oaep) "enc" else "sig";
                if (!use_v.isStr() or (usages != 0 and !eq(u8, use_v.asStr().bytes, want_use)))
                    return Sub.rejectDom("DataError", "JWK use mismatch");
            }

            const j_alg = K.objField(jwk, "alg");
            if (!j_alg.isUndef()) {
                const expect_alg = rsaJwkAlg(rk, h) orelse "";
                if (!j_alg.isStr() or !eq(u8, j_alg.asStr().bytes, expect_alg)) {
                    return Sub.rejectDom("DataError", "JWK alg mismatch");
                }
            }

            const is_priv = !K.objField(jwk, "d").isUndef();
            if (!rsaUsagesValid(rk, is_priv, usages)) {
                return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA JWK");
            }

            const der = encodeJwkRsaDer(jwk, is_priv) orelse return Sub.rejectDom(
                "DataError",
                "Invalid RSA JWK parameters",
            );
            defer {
                if (is_priv) std.crypto.secureZero(u8, der);
                allocator.free(der);
            }

            const parsed = NodeCryptoRsa.parseDerRaw(der, is_priv) orelse return Sub.rejectDom(
                "DataError",
                "Invalid RSA JWK key",
            );
            defer {
                if (is_priv) std.crypto.secureZero(u8, parsed.der);
                allocator.free(parsed.der);
            }

            return Sub.resolveProm(makeWebRsaKey(if (is_priv)
                .private
            else
                .public, rk, h, parsed.bits, parsed.exp, ext, usages, parsed.der));
        }
    }

    fn rsaImportKey(fmt: []const u8, data_v: V, alg_v: V, rk: RsaKind, ext: bool, usages: u16) V {
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom(
            "NotSupportedError",
            "Invalid RSA hash",
        );
        if (eq(u8, fmt, "jwk")) return rsaImportJwk(data_v, rk, h, ext, usages);
        const is_spki = eq(u8, fmt, "spki");
        const is_pkcs8 = eq(u8, fmt, "pkcs8");
        if (!is_spki and !is_pkcs8) {
            return Sub.rejectDom("NotSupportedError", "Unsupported key format for RSA");
        }

        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            const bytes = BinaryViews.extractBytes(data_v) orelse
                return Sub.rejectType("keyData must be a BufferSource");
            if (!rsaUsagesValid(rk, is_pkcs8, usages)) {
                return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA");
            }

            const env_ok = if (is_pkcs8)
                isPkcs8Envelope(bytes)
            else
                isSpkiEnvelope(bytes);
            if (!env_ok) {
                return Sub.rejectDom("DataError", if (is_pkcs8)
                    "Invalid RSA pkcs8 key"
                else
                    "Invalid RSA spki key");
            }

            const parsed = NodeCryptoRsa.parseDerRaw(bytes, is_pkcs8) orelse
                return Sub.rejectDom("DataError", if (is_pkcs8)
                    "Invalid RSA pkcs8 key"
                else
                    "Invalid RSA spki key");
            defer {
                if (is_pkcs8) std.crypto.secureZero(u8, parsed.der);
                allocator.free(parsed.der);
            }

            return Sub.resolveProm(makeWebRsaKey(if (is_pkcs8)
                .private
            else
                .public, rk, h, parsed.bits, parsed.exp, ext, usages, parsed.der));
        }
    }

    fn rsaExportJwk(k: *const K, rk: RsaKind) V {
        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            const alg_s = rsaJwkAlg(rk, k.hash_algo orelse .sha256) orelse return Sub.rejectDom(
                "NotSupportedError",
                "Unsupported RSA hash",
            );
            const is_priv = k.key_type == .private;
            const pk1 = NodeCryptoRsa.exportPkcs1Raw(k.raw, is_priv) orelse return Sub.rejectDom(
                "OperationError",
                "RSA JWK export failed",
            );
            defer {
                if (is_priv) std.crypto.secureZero(u8, pk1);
                allocator.free(pk1);
            }

            const seq = NodeCryptoEc.expectTag(pk1, 0x30) orelse return Sub.rejectDom(
                "OperationError",
                "RSA JWK export failed",
            );
            var cur = seq.val;
            const count: usize = if (is_priv) 9 else 2;
            var ints: [9][]const u8 = undefined;
            for (0..count) |i| {
                const it = readDerUInt(cur) orelse return Sub.rejectDom(
                    "OperationError",
                    "RSA JWK export failed",
                );
                ints[i] = it.bytes;
                cur = it.rest;
            }

            if (cur.len != 0 or (is_priv and (ints[0].len != 1 or ints[0][0] != 0))) {
                return Sub.rejectDom("OperationError", "RSA JWK export failed");
            }

            const b64 = BufferBuiltin.decodeBytes;
            if (!is_priv) {
                return Sub.resolveProm(Collection.make(false, &.{
                    str("kty"),     str("RSA"),
                    str("alg"),     str(alg_s),
                    str("n"),       b64(ints[0], .base64url),
                    str("e"),       b64(ints[1], .base64url),
                    str("ext"),     boolean(k.extractable),
                    str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages),
                }));
            }

            return Sub.resolveProm(Collection.make(false, &.{
                str("kty"),     str("RSA"),
                str("alg"),     str(alg_s),
                str("n"),       b64(ints[1], .base64url),
                str("e"),       b64(ints[2], .base64url),
                str("d"),       b64(ints[3], .base64url),
                str("p"),       b64(ints[4], .base64url),
                str("q"),       b64(ints[5], .base64url),
                str("dp"),      b64(ints[6], .base64url),
                str("dq"),      b64(ints[7], .base64url),
                str("qi"),      b64(ints[8], .base64url),
                str("ext"),     boolean(k.extractable),
                str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages),
            }));
        }
    }

    fn rsaExportKey(fmt: []const u8, k: *const K) V {
        const rk = rsaKindOfKey(k) orelse return Sub.rejectDom("NotSupportedError", "Unsupported RSA key");
        if (eq(u8, fmt, "jwk")) return rsaExportJwk(k, rk);
        if (eq(u8, fmt, "spki")) {
            if (k.key_type != .public) {
                return Sub.rejectDom("InvalidAccessError", "spki requires a public key");
            }

            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(
                u8,
                k.raw,
            ) catch @panic("out of memory")));
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (k.key_type != .private) {
                return Sub.rejectDom("InvalidAccessError", "pkcs8 requires a private key");
            }

            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(
                u8,
                k.raw,
            ) catch @panic("out of memory")));
        }

        return Sub.rejectDom("NotSupportedError", "Unsupported key export format");
    }
};
