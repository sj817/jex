// WebCrypto RSA key generation, signing, verification, and OAEP helpers.
// Native WebCrypto SubtleCrypto extensions: ECDH, RSA (PKCS1-v1_5/PSS/OAEP), wrapKey/unwrapKey.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const NodeCryptoAsymOps = _zls.NodeCryptoAsymOps;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoRsa = struct {
    const eq = WebCryptoExtra.eq;
    const eqlCI = WebCryptoExtra.eqlCI;
    const oaep_usages = WebCryptoExtra.oaep_usages;
    const sign_usages = WebCryptoExtra.sign_usages;
    const K = WebCryptoExtra.K;
    const Sub = WebCryptoExtra.Sub;
    const RsaKind = WebCryptoExtra.RsaKind;
    const rsa_alg_id = WebCryptoExtra.rsa_alg_id;
    fn parseRsaAlgo(alg_v: V) ?RsaKind {
        const name = K.algName(alg_v) orelse return null;
        if (eqlCI(name, "RSASSA-PKCS1-v1_5")) return .pkcs1;
        if (eqlCI(name, "RSA-PSS")) return .pss;
        if (eqlCI(name, "RSA-OAEP")) return .oaep;
        return null;
    }

    fn rsaKindOfKey(k: *const K) ?RsaKind {
        if (k.algo == .rsa_pss) return .pss;
        if (k.algo == .rsa) {
            if (k.aes_bits == 1) {
                return .oaep;
            } else {
                return .pkcs1;
            }
        }

        return null;
    }

    fn isRsaKey(k: *const K) bool {
        return k.algo == .rsa or k.algo == .rsa_pss;
    }

    fn makeWebRsaKey(
        kt: K.KeyType,
        rk: RsaKind,
        h: CryptoHasher.Algo,
        bits: u16,
        exp: u64,
        ext: bool,
        usages: u16,
        raw: []const u8,
    ) V {
        const algo: K.AlgoKind = if (rk == .pss) .rsa_pss else .rsa;
        const k = K.create(true, kt, algo, h, if (rk == .oaep)
            1
        else
            0, ext, usages, raw);
        k.rsa_bits = bits;
        k.rsa_exp = exp;
        return Collection.makeCryptoKey(k);
    }

    fn encodePublicExponent(exp: u64) V {
        var tmp: [8]u8 = undefined;
        std.mem.writeInt(u64, &tmp, exp, .big);
        var start: usize = 0;
        while (start < 7 and tmp[start] == 0) start += 1;
        return BufferBuiltin.makeFromRaw(
            allocator.dupe(u8, tmp[start..]) catch @panic("out of memory"),
            false,
        );
    }

    pub fn rsaWebAlgorithm(k: *const K) V {
        const name: []const u8 = switch (rsaKindOfKey(k) orelse .pkcs1) {
            .pkcs1 => "RSASSA-PKCS1-v1_5",
            .pss => "RSA-PSS",
            .oaep => "RSA-OAEP",
        };
        const h = NodeCryptoAsymOps.webHashName(k.hash_algo orelse .sha256);
        return Collection.make(false, &.{
            str("name"),           str(name),
            str("modulusLength"),  num(@floatFromInt(k.rsa_bits)),
            str("publicExponent"), encodePublicExponent(k.rsa_exp),
            str("hash"),           Collection.make(false, &.{ str("name"), str(h) }),
        });
    }

    fn parseRsaPubExpBytes(bytes: []const u8) ?u64 {
        var s = bytes;
        while (s.len > 0 and s[0] == 0) s = s[1..];
        if (s.len == 0 or s.len > 4) return null;
        var val: u64 = 0;
        for (s) |b| val = (val << 8) | b;
        return if (val >= 3 and (val & 1) == 1 and val <= 2147483647)
            val
        else
            null;
    }

    fn rsaGenerateKey(alg_v: V, rk: RsaKind, ext: bool, usages: u16) V {
        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom(
                "NotSupportedError",
                "Invalid RSA hash",
            );
            const ml_v = K.objField(alg_v, "modulusLength");
            if (!ml_v.isNum()) return Sub.rejectType("RSA modulusLength must be a number");
            if (!std.math.isFinite(ml_v.asNum()) or @trunc(ml_v.asNum()) != ml_v.asNum() or
                ml_v.asNum() < 512.0 or ml_v.asNum() > 8192.0)
                return Sub.rejectDom("OperationError", "Invalid RSA modulusLength");
            const bits: c_int = @intFromFloat(ml_v.asNum());
            if (@rem(bits, 8) != 0) {
                return Sub.rejectDom("OperationError", "RSA modulusLength must be a multiple of 8");
            }

            const exp_bytes = BinaryViews.extractBytes(K.objField(alg_v, "publicExponent")) orelse
                return Sub.rejectType("RSA publicExponent must be a Uint8Array");
            const exp = parseRsaPubExpBytes(exp_bytes) orelse return Sub.rejectDom(
                "OperationError",
                "Unsupported RSA publicExponent",
            );
            const allowed: u16 = if (rk == .oaep)
                oaep_usages
            else
                (K.USE_SIGN | K.USE_VERIFY);
            const priv_mask: u16 = if (rk == .oaep)
                (K.USE_DECRYPT | K.USE_UNWRAP_KEY)
            else
                K.USE_SIGN;
            const pub_mask: u16 = if (rk == .oaep)
                (K.USE_ENCRYPT | K.USE_WRAP_KEY)
            else
                K.USE_VERIFY;
            if ((usages & ~allowed) != 0 or (usages & priv_mask) == 0)
                return Sub.rejectDom("SyntaxError", "Invalid key usages for RSA");
            const pair = NodeCryptoRsa.keygenRaw(bits, exp) orelse return Sub.rejectDom(
                "OperationError",
                "RSA key generation failed",
            );
            defer allocator.free(pair.spki);
            defer {
                std.crypto.secureZero(u8, pair.pkcs8);
                allocator.free(pair.pkcs8);
            }

            const pub_k = makeWebRsaKey(
                .public,
                rk,
                h,
                pair.bits,
                pair.exp,
                true,
                usages & pub_mask,
                pair.spki,
            );
            const priv_k = makeWebRsaKey(
                .private,
                rk,
                h,
                pair.bits,
                pair.exp,
                ext,
                usages & priv_mask,
                pair.pkcs8,
            );
            return Sub.resolveProm(Collection.make(
                false,
                &.{ str("publicKey"), pub_k, str("privateKey"), priv_k },
            ));
        }
    }

    fn parsePssSaltLen(alg_v: V, err_out: *?V) ?c_int {
        const sl_v = K.objField(alg_v, "saltLength");
        if (!sl_v.isNum()) {
            err_out.* = Sub.rejectType("RSA-PSS saltLength must be a number");
            return null;
        }

        if (!std.math.isFinite(sl_v.asNum()) or @trunc(sl_v.asNum()) != sl_v.asNum() or
            sl_v.asNum() < 0.0 or sl_v.asNum() > 2147483647.0)
        {
            err_out.* = Sub.rejectDom("OperationError", "Invalid RSA-PSS saltLength");
            return null;
        }

        return @intFromFloat(sl_v.asNum());
    }

    fn rsaSign(alg_v: V, rk: RsaKind, key_v: V, data_v: V) V {
        if (rk == .oaep) {
            return Sub.rejectDom("NotSupportedError", "RSA-OAEP does not support sign");
        }

        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            const k = Sub.getWebKey(key_v) orelse
                return Sub.rejectType("The \"key\" argument must be a CryptoKey");
            if (rsaKindOfKey(k) != rk or k.key_type != .private or (k.usages & K.USE_SIGN) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support sign");
            const data = BinaryViews.extractBytes(data_v) orelse
                return Sub.rejectType("data must be a BufferSource");
            var err_p: ?V = null;
            const salt_len: c_int = if (rk == .pss)
                (parsePssSaltLen(alg_v, &err_p) orelse return err_p.?)
            else
                0;
            const sig = NodeCryptoRsa.signRaw(
                k.hash_algo orelse .sha256,
                data,
                k.raw,
                rk == .pss,
                salt_len,
            ) orelse
                return Sub.rejectDom("OperationError", "RSA signing failed");
            return Sub.resolveProm(Sub.makeArrayBuffer(sig));
        }
    }

    fn rsaVerify(alg_v: V, rk: RsaKind, key_v: V, sig_v: V, data_v: V) V {
        if (rk == .oaep) {
            return Sub.rejectDom("NotSupportedError", "RSA-OAEP does not support verify");
        }

        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            const k = Sub.getWebKey(key_v) orelse
                return Sub.rejectType("The \"key\" argument must be a CryptoKey");
            if (rsaKindOfKey(k) != rk or k.key_type != .public or (k.usages & K.USE_VERIFY) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support verify");
            const sig = BinaryViews.extractBytes(sig_v) orelse
                return Sub.rejectType("signature must be a BufferSource");
            const data = BinaryViews.extractBytes(data_v) orelse
                return Sub.rejectType("data must be a BufferSource");
            var err_p: ?V = null;
            const salt_len: c_int = if (rk == .pss)
                (parsePssSaltLen(alg_v, &err_p) orelse return err_p.?)
            else
                0;
            const ok = NodeCryptoRsa.verifyRaw(
                k.hash_algo orelse .sha256,
                data,
                k.raw,
                false,
                rk == .pss,
                salt_len,
                sig,
            );
            return Sub.resolveProm(boolean(ok));
        }
    }

    fn rsaCryptKey(
        alg_v: V,
        rk: RsaKind,
        k: *const K,
        data: []const u8,
        comptime is_dec: bool,
        comptime is_wrap: bool,
    ) V {
        if (rk != .oaep) {
            return Sub.rejectDom("NotSupportedError", "Algorithm does not support encrypt/decrypt");
        }

        if (comptime !feat.mbedtls)
            return Sub.rejectDom("NotSupportedError", "RSA requires mbedtls support")
        else {
            if (rsaKindOfKey(k) != .oaep) {
                return Sub.rejectDom("InvalidAccessError", "Key algorithm does not match RSA-OAEP");
            }

            const need_use = if (is_dec)
                K.USE_DECRYPT
            else
                K.USE_ENCRYPT;
            if (!is_wrap and (k.usages & need_use) == 0)
                return Sub.rejectDom("InvalidAccessError", "Key does not support this cipher operation");
            const need_type = if (is_dec)
                K.KeyType.private
            else
                K.KeyType.public;
            if (k.key_type != need_type)
                return Sub.rejectDom("InvalidAccessError", if (is_dec)
                    "RSA-OAEP decrypt requires a private key"
                else
                    "RSA-OAEP encrypt requires a public key");
            const label_v = K.objField(alg_v, "label");
            const label: []const u8 = if (label_v.isUndef())
                &.{}
            else
                BinaryViews.extractBytes(label_v) orelse
                    return Sub.rejectType("RSA-OAEP label must be a BufferSource");
            const out = NodeCryptoRsa.oaepCryptRaw(
                k.raw,
                k.hash_algo orelse .sha256,
                label,
                data,
                is_dec,
            ) orelse
                return Sub.rejectDom("OperationError", if (is_dec)
                    "RSA-OAEP decryption failed"
                else
                    "RSA-OAEP encryption failed");
            return Sub.resolveProm(Sub.makeArrayBuffer(out));
        }
    }

    fn rsaCrypt(alg_v: V, rk: RsaKind, key_v: V, data_v: V, comptime is_dec: bool) V {
        const k = Sub.getWebKey(key_v) orelse
            return Sub.rejectType("The \"key\" argument must be a CryptoKey");
        const data = BinaryViews.extractBytes(data_v) orelse
            return Sub.rejectType("data must be a BufferSource");
        return rsaCryptKey(alg_v, rk, k, data, is_dec, false);
    }
};
