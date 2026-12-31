// Native WebCrypto SubtleCrypto extensions: ECDH, RSA (PKCS1-v1_5/PSS/OAEP), wrapKey/unwrapKey.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const String = _zls.String;
const V = _zls.V;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebCryptoExtra = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;
    const K = CryptoKeyObj;
    const Sub = WebCryptoSubtle;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;
    const RsaKind = enum { pkcs1, pss, oaep };
    const rsa_alg_id = [_]u8{ 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00 };
    const oaep_usages: u16 = K.USE_ENCRYPT | K.USE_DECRYPT | K.USE_WRAP_KEY | K.USE_UNWRAP_KEY;

    fn ecdhGenerateKey(curve_name: []const u8, extractable: bool, usages: u16) V {
        const algo: K.AlgoKind = if (eq(u8, curve_name, "P-256"))
            .ecdh_p256
        else if (eq(u8, curve_name, "P-384"))
            .ecdh_p384
        else
            return Sub.rejectDom("NotSupportedError", "Unsupported ECDH namedCurve");
        if (usages == 0 or (usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) != 0) {
            return Sub.rejectDom("SyntaxError", "Invalid key usages for ECDH");
        }
        const pair = NodeCryptoEc.generateEcPair(if (algo == .ecdh_p256) .ecdsa_p256 else .ecdsa_p384);
        defer allocator.free(pair.pub_raw);
        defer {
            std.crypto.secureZero(u8, pair.priv_raw);
            allocator.free(pair.priv_raw);
        }
        const pub_k = Collection.makeCryptoKey(K.create(true, .public, algo, null, 0, true, 0, pair.pub_raw));
        const priv_k = Collection.makeCryptoKey(K.create(true, .private, algo, null, 0, extractable, usages, pair.priv_raw));
        return Sub.resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
    }

    fn ecdhDeriveRaw(base_key: *const K, pub_key: *const K, len_bits: ?usize, err_out: *?V) ?[]u8 {
        if (base_key.key_type != .private or (base_key.algo != .ecdh_p256 and base_key.algo != .ecdh_p384)) {
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "ECDH derivation requires an ECDH private key"));
        }
        if (pub_key.key_type != .public or pub_key.algo != base_key.algo) {
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "ECDH public key curve mismatch"));
        }
        const is_p256 = base_key.algo == .ecdh_p256;
        const max_bits: usize = if (is_p256) 256 else 384;
        const bits = len_bits orelse max_bits;
        if (bits > max_bits) {
            return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "ECDH derived length exceeds curve size"));
        }
        var shared_x: [48]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &shared_x);
        if (is_p256) {
            if (base_key.raw.len < 32) return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH private key"));
            const pt = P256.fromSec1(pub_key.raw) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            pt.rejectIdentity() catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            const shared = pt.mul(base_key.raw[0..32].*, .big) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "ECDH derivation failed"));
            const sec1 = shared.toUncompressedSec1();
            @memcpy(shared_x[0..32], sec1[1..33]);
        } else {
            if (base_key.raw.len < 48) return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH private key"));
            const pt = P384.fromSec1(pub_key.raw) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            pt.rejectIdentity() catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            const shared = pt.mul(base_key.raw[0..48].*, .big) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "ECDH derivation failed"));
            const sec1 = shared.toUncompressedSec1();
            @memcpy(shared_x[0..48], sec1[1..49]);
        }
        const byte_len = (bits + 7) / 8;
        const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        if (byte_len > 0) {
            @memcpy(out, shared_x[0..byte_len]);
            const rem = bits % 8;
            if (rem != 0) out[byte_len - 1] &= ~((@as(u8, 1) << @as(u3, @intCast(8 - rem))) - 1);
        }
        return out;
    }

    fn ecdhDeriveBits(base_key: *const K, pub_key: *const K, len_bits: ?usize) V {
        var err_p: ?V = null;
        const raw = ecdhDeriveRaw(base_key, pub_key, len_bits, &err_p) orelse return err_p.?;
        return Sub.resolveProm(Sub.makeArrayBuffer(raw));
    }

    fn cryptWrapBytes(alg_v: V, k: *const K, data: []const u8, comptime is_dec: bool) V {
        if (parseRsaAlgo(alg_v)) |rk| return rsaCryptKey(alg_v, rk, k, data, is_dec, true);
        const kind = K.parseAlgoKind(alg_v) orelse return Sub.rejectDom("NotSupportedError", "Unrecognized wrap algorithm");
        if (k.algo != kind) return Sub.rejectDom("InvalidAccessError", "Key algorithm does not match wrap algorithm");
        return switch (kind) {
            .aes_gcm => Sub.cryptGcm(alg_v, k, data, is_dec),
            .aes_cbc => Sub.cryptCbc(alg_v, k, data, is_dec),
            .aes_ctr => Sub.cryptCtr(alg_v, k, data),
            else => Sub.rejectDom("NotSupportedError", "Algorithm does not support wrapKey/unwrapKey"),
        };
    }

    fn wrapKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return Sub.rejectType("The \"format\" argument must be a string");
        const key_v = Builtins.arg(args, 1);
        const key = Sub.getWebKey(key_v) orelse return Sub.rejectType("The \"key\" argument must be a CryptoKey");
        const wrap_key = Sub.getWebKey(Builtins.arg(args, 2)) orelse return Sub.rejectType("The \"wrappingKey\" argument must be a CryptoKey");
        const wrap_algo_v = Builtins.arg(args, 3);
        if ((wrap_key.usages & K.USE_WRAP_KEY) == 0) return Sub.rejectDom("InvalidAccessError", "wrappingKey does not support wrapKey");
        if (!key.extractable) return Sub.rejectDom("InvalidAccessError", "key is not extractable");

        const exp_prom = Sub.exportKey(&.{ fmt_v.read(), key_v.read() });
        if (exp_prom.asCol().data.promise.?.status != .fulfilled) return exp_prom;
        const exported = exp_prom.asCol().data.promise.?.value.read();
        exp_prom.drop();

        if (eq(u8, fmt_v.asStr().bytes, "jwk")) {
            if (comptime !feat.json) {
                exported.drop();
                return Sub.rejectDom("NotSupportedError", "JSON support required for JWK wrapKey");
            }
            const json_v = JsonBuiltin.stringify(&.{exported});
            defer json_v.drop();
            if (pending != null) return Sub.rejectProm(Flow.caught());
            if (!json_v.isStr()) return Sub.rejectDom("OperationError", "Failed to serialize JWK");
            return cryptWrapBytes(wrap_algo_v, wrap_key, json_v.asStr().bytes, false);
        }
        defer exported.drop();
        const plain = BinaryViews.extractBytes(exported) orelse return Sub.rejectDom("OperationError", "Exported key is not binary");
        return cryptWrapBytes(wrap_algo_v, wrap_key, plain, false);
    }

    fn unwrapKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return Sub.rejectType("The \"format\" argument must be a string");
        const wrapped = BinaryViews.extractBytes(Builtins.arg(args, 1)) orelse return Sub.rejectType("wrappedKey must be a BufferSource");
        const unwrap_key = Sub.getWebKey(Builtins.arg(args, 2)) orelse return Sub.rejectType("The \"unwrappingKey\" argument must be a CryptoKey");
        const unwrap_algo_v = Builtins.arg(args, 3);
        const target_algo_v = Builtins.arg(args, 4);
        const ext_v = Builtins.arg(args, 5);
        const usages_v = Builtins.arg(args, 6);
        if ((unwrap_key.usages & K.USE_UNWRAP_KEY) == 0) return Sub.rejectDom("InvalidAccessError", "unwrappingKey does not support unwrapKey");

        const dec_prom = cryptWrapBytes(unwrap_algo_v, unwrap_key, wrapped, true);
        if (dec_prom.asCol().data.promise.?.status != .fulfilled) return dec_prom;
        const plain_ab = dec_prom.asCol().data.promise.?.value.read();
        dec_prom.drop();

        var key_data: V = plain_ab;
        if (eq(u8, fmt_v.asStr().bytes, "jwk")) {
            if (comptime !feat.json) {
                plain_ab.drop();
                return Sub.rejectDom("NotSupportedError", "JSON support required for JWK unwrapKey");
            }
            const plain_bytes = BinaryViews.extractBytes(plain_ab) orelse {
                plain_ab.drop();
                return Sub.rejectDom("DataError", "Invalid unwrapped JWK buffer");
            };
            const str_v = String.adopt(allocator.dupe(u8, plain_bytes) catch @panic("out of memory"));
            plain_ab.drop();
            const parsed = JsonBuiltin.parse(&.{str_v});
            if (pending != null) {
                Flow.caught().drop();
                parsed.drop();
                return Sub.rejectDom("DataError", "Invalid JWK JSON in unwrapped key");
            }
            key_data = parsed;
        }
        return Sub.importKey(&.{ fmt_v.read(), key_data, target_algo_v.read(), ext_v.read(), usages_v.read() });
    }

    fn parseRsaAlgo(alg_v: V) ?RsaKind {
        const name = K.algName(alg_v) orelse return null;
        if (eqlCI(name, "RSASSA-PKCS1-v1_5")) return .pkcs1;
        if (eqlCI(name, "RSA-PSS")) return .pss;
        if (eqlCI(name, "RSA-OAEP")) return .oaep;
        return null;
    }

    fn rsaKindOfKey(k: *const K) ?RsaKind {
        if (k.algo == .rsa_pss) return .pss;
        if (k.algo == .rsa) return if (k.aes_bits == 1) .oaep else .pkcs1;
        return null;
    }

    fn isRsaKey(k: *const K) bool {
        return k.algo == .rsa or k.algo == .rsa_pss;
    }

    fn makeWebRsaKey(kt: K.KeyType, rk: RsaKind, h: CryptoHasher.Algo, bits: u16, exp: u64, ext: bool, usages: u16, raw: []const u8) V {
        const algo: K.AlgoKind = if (rk == .pss) .rsa_pss else .rsa;
        const k = K.create(true, kt, algo, h, if (rk == .oaep) 1 else 0, ext, usages, raw);
        k.rsa_bits = bits;
        k.rsa_exp = exp;
        return Collection.makeCryptoKey(k);
    }

    fn encodePublicExponent(exp: u64) V {
        var tmp: [8]u8 = undefined;
        std.mem.writeInt(u64, &tmp, exp, .big);
        var start: usize = 0;
        while (start < 7 and tmp[start] == 0) start += 1;
        return BufferBuiltin.makeFromRaw(allocator.dupe(u8, tmp[start..]) catch @panic("out of memory"), false);
    }

    pub fn rsaWebAlgorithm(k: *const K) V {
        const name: []const u8 = switch (rsaKindOfKey(k) orelse .pkcs1) {
            .pkcs1 => "RSASSA-PKCS1-v1_5",
            .pss => "RSA-PSS",
            .oaep => "RSA-OAEP",
        };
        const h = NodeCryptoAsym.webHashName(k.hash_algo orelse .sha256);
        return Collection.make(false, &.{
            str("name"),           str(name),
            str("modulusLength"),  num(@floatFromInt(k.rsa_bits)),
            str("publicExponent"), encodePublicExponent(k.rsa_exp),
            str("hash"),           Collection.make(false, &.{ str("name"), str(h) }),
        });
    }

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

    fn parseRsaPubExpBytes(bytes: []const u8) ?u64 {
        var s = bytes;
        while (s.len > 0 and s[0] == 0) s = s[1..];
        if (s.len == 0 or s.len > 4) return null;
        var val: u64 = 0;
        for (s) |b| val = (val << 8) | b;
        return if (val >= 3 and (val & 1) == 1 and val <= 2147483647) val else null;
    }

    fn rsaGenerateKey(alg_v: V, rk: RsaKind, ext: bool, usages: u16) V {
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid RSA hash");
            const ml_v = K.objField(alg_v, "modulusLength");
            if (!ml_v.isNum()) return Sub.rejectType("RSA modulusLength must be a number");
            if (!std.math.isFinite(ml_v.asNum()) or @trunc(ml_v.asNum()) != ml_v.asNum() or ml_v.asNum() < 512.0 or ml_v.asNum() > 8192.0)
                return Sub.rejectDom("OperationError", "Invalid RSA modulusLength");
            const bits: c_int = @intFromFloat(ml_v.asNum());
            if (@rem(bits, 8) != 0) return Sub.rejectDom("OperationError", "RSA modulusLength must be a multiple of 8");
            const exp_bytes = BinaryViews.extractBytes(K.objField(alg_v, "publicExponent")) orelse
                return Sub.rejectType("RSA publicExponent must be a Uint8Array");
            const exp = parseRsaPubExpBytes(exp_bytes) orelse return Sub.rejectDom("OperationError", "Unsupported RSA publicExponent");
            const allowed: u16 = if (rk == .oaep) oaep_usages else (K.USE_SIGN | K.USE_VERIFY);
            const priv_mask: u16 = if (rk == .oaep) (K.USE_DECRYPT | K.USE_UNWRAP_KEY) else K.USE_SIGN;
            const pub_mask: u16 = if (rk == .oaep) (K.USE_ENCRYPT | K.USE_WRAP_KEY) else K.USE_VERIFY;
            if ((usages & ~allowed) != 0 or (usages & priv_mask) == 0)
                return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA");
            const pair = NodeCryptoRsa.keygenRaw(bits, exp) orelse return Sub.rejectDom("OperationError", "RSA key generation failed");
            defer allocator.free(pair.spki);
            defer {
                std.crypto.secureZero(u8, pair.pkcs8);
                allocator.free(pair.pkcs8);
            }
            const pub_k = makeWebRsaKey(.public, rk, h, pair.bits, pair.exp, true, usages & pub_mask, pair.spki);
            const priv_k = makeWebRsaKey(.private, rk, h, pair.bits, pair.exp, ext, usages & priv_mask, pair.pkcs8);
            return Sub.resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
        }
    }

    fn appendDerLen(out: *std.ArrayList(u8), len: usize) void {
        if (len < 0x80) {
            out.append(allocator, @intCast(len)) catch @panic("out of memory");
        } else if (len < 0x100) {
            out.appendSlice(allocator, &.{ 0x81, @intCast(len) }) catch @panic("out of memory");
        } else {
            out.appendSlice(allocator, &.{ 0x82, @intCast((len >> 8) & 0xff), @intCast(len & 0xff) }) catch @panic("out of memory");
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
            return if (is_priv) usages != 0 and (usages & ~(K.USE_DECRYPT | K.USE_UNWRAP_KEY)) == 0 else (usages & ~(K.USE_ENCRYPT | K.USE_WRAP_KEY)) == 0;
        }
        return if (is_priv) usages != 0 and (usages & ~K.USE_SIGN) == 0 else (usages & ~K.USE_VERIFY) == 0;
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
            if (is_priv and body.items.len > 0) std.crypto.secureZero(u8, body.items);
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
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            if (NodeCryptoEc.checkJwkMeta(jwk, ext, usages)) |err_p| return err_p;
            const kty = K.objField(jwk, "kty");
            if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "RSA")) return Sub.rejectDom("DataError", "Invalid RSA JWK");
            const use_v = K.objField(jwk, "use");
            if (!use_v.isUndef()) {
                const want_use: []const u8 = if (rk == .oaep) "enc" else "sig";
                if (!use_v.isStr() or (usages != 0 and !eq(u8, use_v.asStr().bytes, want_use)))
                    return Sub.rejectDom("DataError", "JWK use mismatch");
            }
            const j_alg = K.objField(jwk, "alg");
            if (!j_alg.isUndef()) {
                const expect_alg = rsaJwkAlg(rk, h) orelse "";
                if (!j_alg.isStr() or !eq(u8, j_alg.asStr().bytes, expect_alg)) return Sub.rejectDom("DataError", "JWK alg mismatch");
            }
            const is_priv = !K.objField(jwk, "d").isUndef();
            if (!rsaUsagesValid(rk, is_priv, usages)) return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA JWK");
            const der = encodeJwkRsaDer(jwk, is_priv) orelse return Sub.rejectDom("DataError", "Invalid RSA JWK parameters");
            defer {
                if (is_priv) std.crypto.secureZero(u8, der);
                allocator.free(der);
            }
            const parsed = NodeCryptoRsa.parseDerRaw(der, is_priv) orelse return Sub.rejectDom("DataError", "Invalid RSA JWK key");
            defer {
                if (is_priv) std.crypto.secureZero(u8, parsed.der);
                allocator.free(parsed.der);
            }
            return Sub.resolveProm(makeWebRsaKey(if (is_priv) .private else .public, rk, h, parsed.bits, parsed.exp, ext, usages, parsed.der));
        }
    }

    fn rsaImportKey(fmt: []const u8, data_v: V, alg_v: V, rk: RsaKind, ext: bool, usages: u16) V {
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid RSA hash");
        if (eq(u8, fmt, "jwk")) return rsaImportJwk(data_v, rk, h, ext, usages);
        const is_spki = eq(u8, fmt, "spki");
        const is_pkcs8 = eq(u8, fmt, "pkcs8");
        if (!is_spki and !is_pkcs8) return Sub.rejectDom("NotSupportedError", "Unsupported key format for RSA");
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            const bytes = BinaryViews.extractBytes(data_v) orelse return Sub.rejectType("keyData must be a BufferSource");
            if (!rsaUsagesValid(rk, is_pkcs8, usages)) return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA");
            const env_ok = if (is_pkcs8) isPkcs8Envelope(bytes) else isSpkiEnvelope(bytes);
            if (!env_ok) return Sub.rejectDom("DataError", if (is_pkcs8) "Invalid RSA pkcs8 key" else "Invalid RSA spki key");
            const parsed = NodeCryptoRsa.parseDerRaw(bytes, is_pkcs8) orelse
                return Sub.rejectDom("DataError", if (is_pkcs8) "Invalid RSA pkcs8 key" else "Invalid RSA spki key");
            defer {
                if (is_pkcs8) std.crypto.secureZero(u8, parsed.der);
                allocator.free(parsed.der);
            }
            return Sub.resolveProm(makeWebRsaKey(if (is_pkcs8) .private else .public, rk, h, parsed.bits, parsed.exp, ext, usages, parsed.der));
        }
    }

    fn rsaExportJwk(k: *const K, rk: RsaKind) V {
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            const alg_s = rsaJwkAlg(rk, k.hash_algo orelse .sha256) orelse return Sub.rejectDom("NotSupportedError", "Unsupported RSA hash");
            const is_priv = k.key_type == .private;
            const pk1 = NodeCryptoRsa.exportPkcs1Raw(k.raw, is_priv) orelse return Sub.rejectDom("OperationError", "RSA JWK export failed");
            defer {
                if (is_priv) std.crypto.secureZero(u8, pk1);
                allocator.free(pk1);
            }
            const seq = NodeCryptoEc.expectTag(pk1, 0x30) orelse return Sub.rejectDom("OperationError", "RSA JWK export failed");
            var cur = seq.val;
            const count: usize = if (is_priv) 9 else 2;
            var ints: [9][]const u8 = undefined;
            for (0..count) |i| {
                const it = readDerUInt(cur) orelse return Sub.rejectDom("OperationError", "RSA JWK export failed");
                ints[i] = it.bytes;
                cur = it.rest;
            }
            if (cur.len != 0 or (is_priv and (ints[0].len != 1 or ints[0][0] != 0))) return Sub.rejectDom("OperationError", "RSA JWK export failed");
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
            if (k.key_type != .public) return Sub.rejectDom("InvalidAccessError", "spki requires a public key");
            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(u8, k.raw) catch @panic("out of memory")));
        }
        if (eq(u8, fmt, "pkcs8")) {
            if (k.key_type != .private) return Sub.rejectDom("InvalidAccessError", "pkcs8 requires a private key");
            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(u8, k.raw) catch @panic("out of memory")));
        }
        return Sub.rejectDom("NotSupportedError", "Unsupported key export format");
    }

    fn parsePssSaltLen(alg_v: V, err_out: *?V) ?c_int {
        const sl_v = K.objField(alg_v, "saltLength");
        if (!sl_v.isNum()) {
            err_out.* = Sub.rejectType("RSA-PSS saltLength must be a number");
            return null;
        }
        if (!std.math.isFinite(sl_v.asNum()) or @trunc(sl_v.asNum()) != sl_v.asNum() or sl_v.asNum() < 0.0 or sl_v.asNum() > 2147483647.0) {
            err_out.* = Sub.rejectDom("OperationError", "Invalid RSA-PSS saltLength");
            return null;
        }
        return @intFromFloat(sl_v.asNum());
    }

    fn rsaSign(alg_v: V, rk: RsaKind, key_v: V, data_v: V) V {
        if (rk == .oaep) return Sub.rejectDom("NotSupportedError", "RSA-OAEP does not support sign");
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            const k = Sub.getWebKey(key_v) orelse return Sub.rejectType("The \"key\" argument must be a CryptoKey");
            if (rsaKindOfKey(k) != rk or k.key_type != .private or (k.usages & K.USE_SIGN) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support sign");
            const data = BinaryViews.extractBytes(data_v) orelse return Sub.rejectType("data must be a BufferSource");
            var err_p: ?V = null;
            const salt_len: c_int = if (rk == .pss) (parsePssSaltLen(alg_v, &err_p) orelse return err_p.?) else 0;
            const sig = NodeCryptoRsa.signRaw(k.hash_algo orelse .sha256, data, k.raw, rk == .pss, salt_len) orelse
                return Sub.rejectDom("OperationError", "RSA signing failed");
            return Sub.resolveProm(Sub.makeArrayBuffer(sig));
        }
    }

    fn rsaVerify(alg_v: V, rk: RsaKind, key_v: V, sig_v: V, data_v: V) V {
        if (rk == .oaep) return Sub.rejectDom("NotSupportedError", "RSA-OAEP does not support verify");
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            const k = Sub.getWebKey(key_v) orelse return Sub.rejectType("The \"key\" argument must be a CryptoKey");
            if (rsaKindOfKey(k) != rk or k.key_type != .public or (k.usages & K.USE_VERIFY) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support verify");
            const sig = BinaryViews.extractBytes(sig_v) orelse return Sub.rejectType("signature must be a BufferSource");
            const data = BinaryViews.extractBytes(data_v) orelse return Sub.rejectType("data must be a BufferSource");
            var err_p: ?V = null;
            const salt_len: c_int = if (rk == .pss) (parsePssSaltLen(alg_v, &err_p) orelse return err_p.?) else 0;
            const ok = NodeCryptoRsa.verifyRaw(k.hash_algo orelse .sha256, data, k.raw, false, rk == .pss, salt_len, sig);
            return Sub.resolveProm(boolean(ok));
        }
    }

    fn rsaCryptKey(alg_v: V, rk: RsaKind, k: *const K, data: []const u8, comptime is_dec: bool, comptime is_wrap: bool) V {
        if (rk != .oaep) return Sub.rejectDom("NotSupportedError", "Algorithm does not support encrypt/decrypt");
        if (comptime !feat.mbedtls) return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support") else {
            if (rsaKindOfKey(k) != .oaep) return Sub.rejectDom("InvalidAccessError", "Key algorithm does not match RSA-OAEP");
            if (!is_wrap and (k.usages & (if (is_dec) K.USE_DECRYPT else K.USE_ENCRYPT)) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support this cipher operation");
            if (k.key_type != (if (is_dec) K.KeyType.private else K.KeyType.public))
                return Sub.rejectDom("InvalidAccessError", if (is_dec) "RSA-OAEP decrypt requires a private key" else "RSA-OAEP encrypt requires a public key");
            const label_v = K.objField(alg_v, "label");
            const label: []const u8 = if (label_v.isUndef()) &.{} else BinaryViews.extractBytes(label_v) orelse
                return Sub.rejectType("RSA-OAEP label must be a BufferSource");
            const out = NodeCryptoRsa.oaepCryptRaw(k.raw, k.hash_algo orelse .sha256, label, data, is_dec) orelse
                return Sub.rejectDom("OperationError", if (is_dec) "RSA-OAEP decryption failed" else "RSA-OAEP encryption failed");
            return Sub.resolveProm(Sub.makeArrayBuffer(out));
        }
    }

    fn rsaCrypt(alg_v: V, rk: RsaKind, key_v: V, data_v: V, comptime is_dec: bool) V {
        const k = Sub.getWebKey(key_v) orelse return Sub.rejectType("The \"key\" argument must be a CryptoKey");
        const data = BinaryViews.extractBytes(data_v) orelse return Sub.rejectType("data must be a BufferSource");
        return rsaCryptKey(alg_v, rk, k, data, is_dec, false);
    }
};
