// Native node:crypto RSA sign/verify/OAEP/raw helpers (NodeCryptoRsaOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const NodeCryptoRsaRaw = _zls.NodeCryptoRsaRaw;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoRsaOps = struct {
    const CryptMode = NodeCryptoRsa.CryptMode;
    const RSA_PKCS1_OAEP_PADDING = NodeCryptoRsa.RSA_PKCS1_OAEP_PADDING;
    const RSA_PKCS1_PADDING = NodeCryptoRsa.RSA_PKCS1_PADDING;
    const RSA_PKCS1_PSS_PADDING = NodeCryptoRsa.RSA_PKCS1_PSS_PADDING;
    const RsaCryptOpt = NodeCryptoRsa.RsaCryptOpt;
    const RsaKeyPairRaw = NodeCryptoRsa.RsaKeyPairRaw;
    const RsaParsedKey = NodeCryptoRsa.RsaParsedKey;
    const RsaSignOpt = NodeCryptoRsa.RsaSignOpt;
    const cPtr = NodeCryptoRsa.cPtr;
    const hashData = NodeCryptoRsa.hashData;
    const mbFree = NodeCryptoRsa.mbFree;
    const mbFreeZero = NodeCryptoRsa.mbFreeZero;
    const mdIdForAlgo = NodeCryptoRsa.mdIdForAlgo;
    const parseDigestAlgo = NodeCryptoRsa.parseDigestAlgo;
    const parseIntOpt = NodeCryptoRsa.parseIntOpt;
    const jex_rsa_keygen = NodeCryptoRsa.jex_rsa_keygen;
    const jex_rsa_parse_pub = NodeCryptoRsa.jex_rsa_parse_pub;
    const jex_rsa_parse_priv = NodeCryptoRsa.jex_rsa_parse_priv;
    const jex_rsa_export = NodeCryptoRsa.jex_rsa_export;
    const jex_rsa_sign = NodeCryptoRsa.jex_rsa_sign;
    const jex_rsa_verify = NodeCryptoRsa.jex_rsa_verify;
    const jex_rsa_pub_encrypt = NodeCryptoRsa.jex_rsa_pub_encrypt;
    const jex_rsa_priv_decrypt = NodeCryptoRsa.jex_rsa_priv_decrypt;
    const jex_rsa_priv_encrypt = NodeCryptoRsa.jex_rsa_priv_encrypt;
    const jex_rsa_pub_decrypt = NodeCryptoRsa.jex_rsa_pub_decrypt;

    pub fn parseSignOpt(key_v: V, algo: CryptoKeyObj.AlgoKind) ?RsaSignOpt {
        var is_pss = algo == .rsa_pss;
        var salt_len: c_int = -2;
        if (!key_v.isCol() or key_v.asCol().kind != .object) {
            return .{ .is_pss = is_pss, .salt_len = salt_len };
        }

        const pad_v = CryptoKeyObj.objField(key_v, "padding");
        if (!pad_v.isUndef()) {
            const pad = parseIntOpt(
                pad_v,
                -2147483648.0,
                2147483647.0,
                "The \"padding\" property must be of type number",
                "Invalid RSA signing padding",
            ) orelse return null;
            if (pad == RSA_PKCS1_PSS_PADDING) {
                is_pss = true;
            } else if (pad == RSA_PKCS1_PADDING) {
                if (algo == .rsa_pss) {
                    _ = NodeCrypto.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_VALUE",
                        "RSA-PSS key requires RSA_PKCS1_PSS_PADDING",
                    );
                    return null;
                }
                is_pss = false;
            } else {
                _ = NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "Invalid RSA signing padding",
                );
                return null;
            }
        }

        const salt_v = CryptoKeyObj.objField(key_v, "saltLength");

        if (!salt_v.isUndef()) {
            salt_len = parseIntOpt(
                salt_v,
                -3.0,
                65535.0,
                "The \"saltLength\" property must be of type number",
                "The value of \"saltLength\" is out of range",
            ) orelse return null;
        }

        return .{ .is_pss = is_pss, .salt_len = salt_len };
    }

    pub fn signRaw(
        hash_algo: CryptoHasher.Algo,
        data: []const u8,
        priv_der: []const u8,
        is_pss: bool,
        salt_len: c_int,
    ) ?[]u8 {
        const md_id = mdIdForAlgo(hash_algo) orelse return null;
        var digest: [64]u8 = undefined;
        const dlen = hashData(hash_algo, data, &digest);
        var sig_ptr: ?[*]u8 = null;
        var sig_len: usize = 0;
        defer mbFree(sig_ptr);
        const rc = jex_rsa_sign(
            cPtr(priv_der),
            priv_der.len,
            md_id,
            if (is_pss) 1 else 0,
            salt_len,
            &digest,
            dlen,
            &sig_ptr,
            &sig_len,
        );
        if (rc != 0 or sig_ptr == null) return null;
        return allocator.dupe(u8, sig_ptr.?[0..sig_len]) catch @panic("out of memory");
    }

    pub fn signBytes(
        hash_algo: CryptoHasher.Algo,
        data: []const u8,
        key_v: V,
        key_algo: CryptoKeyObj.AlgoKind,
        priv_der: []const u8,
    ) ?[]u8 {
        if (mdIdForAlgo(hash_algo) == null) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Unsupported digest algorithm for RSA",
            );
            return null;
        }

        const opt = parseSignOpt(key_v, key_algo) orelse return null;
        return signRaw(hash_algo, data, priv_der, opt.is_pss, opt.salt_len) orelse {
            _ = Flow.throwError("Error", "RSA signing failed");
            return null;
        };
    }

    pub fn verifyRaw(
        hash_algo: CryptoHasher.Algo,
        data: []const u8,
        der: []const u8,
        is_priv: bool,
        is_pss: bool,
        salt_len: c_int,
        sig: []const u8,
    ) bool {
        if (sig.len == 0 or der.len == 0) return false;
        const md_id = mdIdForAlgo(hash_algo) orelse return false;
        var digest: [64]u8 = undefined;
        const dlen = hashData(hash_algo, data, &digest);
        const rc = jex_rsa_verify(
            der.ptr,
            der.len,
            if (is_priv) 1 else 0,
            md_id,
            if (is_pss) 1 else 0,
            salt_len,
            &digest,
            dlen,
            sig.ptr,
            sig.len,
        );
        return rc == 1;
    }

    pub fn verifyBytes(
        hash_algo: CryptoHasher.Algo,
        data: []const u8,
        key_v: V,
        key_algo: CryptoKeyObj.AlgoKind,
        pub_der: []const u8,
        sig: []const u8,
    ) ?bool {
        if (mdIdForAlgo(hash_algo) == null) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Unsupported digest algorithm for RSA",
            );
            return null;
        }

        const opt = parseSignOpt(key_v, key_algo) orelse return null;
        return verifyRaw(hash_algo, data, pub_der, false, opt.is_pss, opt.salt_len, sig);
    }

    pub fn signOneShot(
        alg_v: V,
        data: []const u8,
        key_v: V,
        key_algo: CryptoKeyObj.AlgoKind,
        priv_der: []const u8,
    ) V {
        const hash_algo = (if (alg_v.isStr())
            parseDigestAlgo(alg_v.asStr().bytes)
        else
            null) orelse
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "RSA sign requires a supported digest algorithm",
            );
        const sig = signBytes(hash_algo, data, key_v, key_algo, priv_der) orelse return .undef;
        return BufferBuiltin.makeFromRaw(sig, true);
    }

    pub fn verifyOneShot(
        alg_v: V,
        data: []const u8,
        key_v: V,
        key_algo: CryptoKeyObj.AlgoKind,
        pub_der: []const u8,
        sig: []const u8,
    ) V {
        const hash_algo = (if (alg_v.isStr())
            parseDigestAlgo(alg_v.asStr().bytes)
        else
            null) orelse
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "RSA verify requires a supported digest algorithm",
            );
        const ok = verifyBytes(hash_algo, data, key_v, key_algo, pub_der, sig) orelse return .undef;
        return boolean(ok);
    }

    pub fn parseOaepOpts(key_v: V) ?RsaCryptOpt {
        var opt: RsaCryptOpt = .{ .padding = RSA_PKCS1_OAEP_PADDING, .oaep_md_id = 1, .label = &.{} };
        if (!key_v.isCol() or key_v.asCol().kind != .object) return opt;
        const pad_v = CryptoKeyObj.objField(key_v, "padding");
        if (!pad_v.isUndef()) {
            const pad = parseIntOpt(
                pad_v,
                -2147483648.0,
                2147483647.0,
                "The \"padding\" property must be of type number",
                "Unsupported RSA encryption padding",
            ) orelse return null;
            if (pad != RSA_PKCS1_PADDING and pad != RSA_PKCS1_OAEP_PADDING) {
                _ = NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "Unsupported RSA encryption padding",
                );
                return null;
            }
            opt.padding = pad;
        }

        const hash_v = CryptoKeyObj.objField(key_v, "oaepHash");

        if (!hash_v.isUndef()) {
            if (!hash_v.isStr()) {
                _ = NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"oaepHash\" property must be of type string",
                );
                return null;
            }

            const hash_algo = parseDigestAlgo(hash_v.asStr().bytes) orelse {
                _ = NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_CRYPTO_INVALID_DIGEST",
                    "Invalid OAEP hash algorithm",
                );
                return null;
            };
            opt.oaep_md_id = mdIdForAlgo(hash_algo).?;
        }

        const label_v = CryptoKeyObj.objField(key_v, "oaepLabel");

        if (!label_v.isUndef()) {
            opt.label = NodeCryptoAsym.extractDataBytes(
                label_v,
                "The \"oaepLabel\" property must be a string, Buffer, TypedArray, DataView, or ArrayBuffer",
            ) orelse return null;
        }

        return opt;
    }

    pub fn parsePkcs1OnlyPadding(key_v: V) bool {
        if (!key_v.isCol() or key_v.asCol().kind != .object) return true;
        const pad_v = CryptoKeyObj.objField(key_v, "padding");
        if (pad_v.isUndef()) return true;
        const pad = parseIntOpt(
            pad_v,
            -2147483648.0,
            2147483647.0,
            "The \"padding\" property must be of type number",
            "Unsupported RSA padding",
        ) orelse return false;
        if (pad != RSA_PKCS1_PADDING) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Only RSA_PKCS1_PADDING is supported",
            );
            return false;
        }

        return true;
    }

    pub fn runCrypt(args: []const V, comptime mode: CryptMode) V {
        if (comptime !feat.crypto_asym or !feat.binary or !feat.crypto) {
            Builtins.release(args);
            fail("RSA crypto requires crypto_asym and binary runtime");
        } else {
            defer Builtins.release(args);
            const key_v = Builtins.arg(args, 0);
            const data = NodeCryptoAsym.extractDataBytes(
                Builtins.arg(args, 1),
                "The \"buffer\" argument must be a string, Buffer, TypedArray, DataView, or ArrayBuffer",
            ) orelse return .undef;
            const use_oaep = mode == .pub_enc or mode == .priv_dec;
            const opt: RsaCryptOpt = if (comptime use_oaep)
                parseOaepOpts(key_v) orelse return .undef
            else blk: {
                if (!parsePkcs1OnlyPadding(key_v)) return .undef;
                break :blk .{ .padding = RSA_PKCS1_PADDING, .oaep_md_id = 1, .label = &.{} };
            };
            const is_priv_key = mode == .priv_dec or mode == .priv_enc;
            const dec = (if (comptime is_priv_key)
                NodeCryptoAsym.resolvePrivateKey(key_v)
            else
                NodeCryptoAsym.resolvePublicKey(key_v)) orelse
                return .undef;
            defer allocator.free(dec.raw);
            if (dec.algo != .rsa and dec.algo != .rsa_pss) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                    if (comptime is_priv_key)
                        "Expected an RSA private key"
                    else
                        "Expected an RSA key",
                );
            }

            var out_ptr: ?[*]u8 = null;
            var out_len: usize = 0;
            defer mbFreeZero(out_ptr, out_len, is_priv_key);
            const rc: c_int = switch (mode) {
                .pub_enc => jex_rsa_pub_encrypt(
                    cPtr(dec.raw),
                    dec.raw.len,
                    0,
                    opt.padding,
                    opt.oaep_md_id,
                    cPtr(opt.label),
                    opt.label.len,
                    cPtr(data),
                    data.len,
                    &out_ptr,
                    &out_len,
                ),
                .priv_dec => jex_rsa_priv_decrypt(
                    cPtr(dec.raw),
                    dec.raw.len,
                    opt.padding,
                    opt.oaep_md_id,
                    cPtr(opt.label),
                    opt.label.len,
                    cPtr(data),
                    data.len,
                    &out_ptr,
                    &out_len,
                ),
                .priv_enc => jex_rsa_priv_encrypt(
                    cPtr(dec.raw),
                    dec.raw.len,
                    cPtr(data),
                    data.len,
                    &out_ptr,
                    &out_len,
                ),
                .pub_dec => jex_rsa_pub_decrypt(
                    cPtr(dec.raw),
                    dec.raw.len,
                    0,
                    cPtr(data),
                    data.len,
                    &out_ptr,
                    &out_len,
                ),
            };
            if (rc != 0 or out_ptr == null) {
                const code: []const u8 = switch (mode) {
                    .pub_enc, .priv_enc => "ERR_OSSL_RSA_DATA_TOO_LARGE_FOR_KEY_SIZE",
                    .priv_dec => if (opt.padding == RSA_PKCS1_PADDING)
                        "ERR_OSSL_RSA_PADDING_CHECK_FAILED"
                    else
                        "ERR_OSSL_RSA_OAEP_DECODING_ERROR",
                    .pub_dec => "ERR_OSSL_RSA_PADDING_CHECK_FAILED",
                };
                return NodeCrypto.throwCodeError("Error", code, "RSA operation failed");
            }

            return BufferBuiltin.makeFromRaw(
                allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory"),
                true,
            );
        }
    }

    pub fn publicEncrypt(args: []const V) V {
        return runCrypt(args, .pub_enc);
    }

    pub fn privateDecrypt(args: []const V) V {
        return runCrypt(args, .priv_dec);
    }

    pub fn privateEncrypt(args: []const V) V {
        return runCrypt(args, .priv_enc);
    }

    pub fn publicDecrypt(args: []const V) V {
        return runCrypt(args, .pub_dec);
    }

    pub const keygenRaw = NodeCryptoRsaRaw.keygenRaw;
    pub const parseDerRaw = NodeCryptoRsaRaw.parseDerRaw;
    pub const exportPkcs1Raw = NodeCryptoRsaRaw.exportPkcs1Raw;
    pub const oaepCryptRaw = NodeCryptoRsaRaw.oaepCryptRaw;
};
