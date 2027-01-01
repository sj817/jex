// Native WebCrypto SubtleCrypto extensions: ECDH, RSA (PKCS1-v1_5/PSS/OAEP), wrapKey/unwrapKey.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeCryptoEc = _zls.NodeCryptoEc;
const String = _zls.String;
const V = _zls.V;
const WebCryptoJwk = _zls.WebCryptoJwk;
const WebCryptoRsa = _zls.WebCryptoRsa;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebCryptoExtra = struct {
    const rsaJwkAlg = WebCryptoJwk.rsaJwkAlg;
    const rsaImportJwk = WebCryptoJwk.rsaImportJwk;
    const rsaImportKey = WebCryptoJwk.rsaImportKey;
    const rsaExportJwk = WebCryptoJwk.rsaExportJwk;
    const rsaExportKey = WebCryptoJwk.rsaExportKey;

    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;
    const K = CryptoKeyObj;
    const Sub = WebCryptoSubtle;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;

    const RsaKind = enum { pkcs1, pss, oaep };
    const rsa_alg_id =
        [_]u8{ 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00 };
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

        const pair = NodeCryptoEc.generateEcPair(if (algo == .ecdh_p256)
            .ecdsa_p256
        else
            .ecdsa_p384);
        defer allocator.free(pair.pub_raw);
        defer {
            std.crypto.secureZero(u8, pair.priv_raw);
            allocator.free(pair.priv_raw);
        }

        const pub_k = Collection.makeCryptoKey(K.create(true, .public, algo, null, 0, true, 0, pair.pub_raw));
        const priv_k = Collection.makeCryptoKey(K.create(
            true,
            .private,
            algo,
            null,
            0,
            extractable,
            usages,
            pair.priv_raw,
        ));
        return Sub.resolveProm(Collection.make(
            false,
            &.{ str("publicKey"), pub_k, str("privateKey"), priv_k },
        ));
    }

    fn ecdhDeriveRaw(base_key: *const K, pub_key: *const K, len_bits: ?usize, err_out: *?V) ?[]u8 {
        if (base_key.key_type != .private or (base_key.algo != .ecdh_p256 and base_key.algo != .ecdh_p384)) {
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("InvalidAccessError", "ECDH derivation requires an ECDH private key"),
            );
        }

        if (pub_key.key_type != .public or pub_key.algo != base_key.algo) {
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("InvalidAccessError", "ECDH public key curve mismatch"),
            );
        }

        const is_p256 = base_key.algo == .ecdh_p256;
        const max_bits: usize = if (is_p256) 256 else 384;
        const bits = len_bits orelse max_bits;
        if (bits > max_bits) {
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("OperationError", "ECDH derived length exceeds curve size"),
            );
        }

        var shared_x: [48]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &shared_x);
        if (is_p256) {
            if (base_key.raw.len < 32) {
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH private key"));
            }

            const pt = P256.fromSec1(pub_key.raw) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            pt.rejectIdentity() catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH public key"));
            const shared = pt.mul(base_key.raw[0..32].*, .big) catch
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "ECDH derivation failed"));
            const sec1 = shared.toUncompressedSec1();
            @memcpy(shared_x[0..32], sec1[1..33]);
        } else {
            if (base_key.raw.len < 48) {
                return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "Invalid ECDH private key"));
            }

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
        const kind = K.parseAlgoKind(alg_v) orelse return Sub.rejectDom(
            "NotSupportedError",
            "Unrecognized wrap algorithm",
        );
        if (k.algo != kind) {
            return Sub.rejectDom("InvalidAccessError", "Key algorithm does not match wrap algorithm");
        }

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
        const key = Sub.getWebKey(key_v) orelse
            return Sub.rejectType("The \"key\" argument must be a CryptoKey");
        const wrap_key = Sub.getWebKey(Builtins.arg(args, 2)) orelse
            return Sub.rejectType("The \"wrappingKey\" argument must be a CryptoKey");
        const wrap_algo_v = Builtins.arg(args, 3);
        if ((wrap_key.usages & K.USE_WRAP_KEY) == 0) {
            return Sub.rejectDom("InvalidAccessError", "wrappingKey does not support wrapKey");
        }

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
        const plain = BinaryViews.extractBytes(exported) orelse return Sub.rejectDom(
            "OperationError",
            "Exported key is not binary",
        );
        return cryptWrapBytes(wrap_algo_v, wrap_key, plain, false);
    }

    fn unwrapKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return Sub.rejectType("The \"format\" argument must be a string");
        const wrapped = BinaryViews.extractBytes(Builtins.arg(args, 1)) orelse
            return Sub.rejectType("wrappedKey must be a BufferSource");
        const unwrap_key = Sub.getWebKey(Builtins.arg(args, 2)) orelse
            return Sub.rejectType("The \"unwrappingKey\" argument must be a CryptoKey");
        const unwrap_algo_v = Builtins.arg(args, 3);
        const target_algo_v = Builtins.arg(args, 4);
        const ext_v = Builtins.arg(args, 5);
        const usages_v = Builtins.arg(args, 6);
        if ((unwrap_key.usages & K.USE_UNWRAP_KEY) == 0) {
            return Sub.rejectDom("InvalidAccessError", "unwrappingKey does not support unwrapKey");
        }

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

        return Sub.importKey(
            &.{ fmt_v.read(), key_data, target_algo_v.read(), ext_v.read(), usages_v.read() },
        );
    }

    pub const parseRsaAlgo = WebCryptoRsa.parseRsaAlgo;
    pub const rsaKindOfKey = WebCryptoRsa.rsaKindOfKey;
    pub const isRsaKey = WebCryptoRsa.isRsaKey;
    pub const makeWebRsaKey = WebCryptoRsa.makeWebRsaKey;
    pub const rsaWebAlgorithm = WebCryptoRsa.rsaWebAlgorithm;
    pub const rsaGenerateKey = WebCryptoRsa.rsaGenerateKey;
    pub const rsaSign = WebCryptoRsa.rsaSign;
    pub const rsaVerify = WebCryptoRsa.rsaVerify;
    pub const rsaCryptKey = WebCryptoRsa.rsaCryptKey;
    pub const rsaCrypt = WebCryptoRsa.rsaCrypt;
};
