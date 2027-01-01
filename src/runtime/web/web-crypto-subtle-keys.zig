// WebCrypto SubtleCrypto key generation, import, and export helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoSubtleKeys = struct {
    const eq = WebCryptoSubtle.eq;
    const K = WebCryptoSubtle.K;
    const resolveProm = WebCryptoSubtle.resolveProm;
    const rejectDom = WebCryptoSubtle.rejectDom;
    const rejectType = WebCryptoSubtle.rejectType;
    const makeArrayBuffer = WebCryptoSubtle.makeArrayBuffer;
    const makeKeyProm = WebCryptoSubtle.makeKeyProm;
    const getWebKey = WebCryptoSubtle.getWebKey;
    const aes_usages = WebCryptoSubtle.aes_usages;
    const sign = WebCryptoSubtle.sign;

    fn parseAesBits(alg_v: V) ?u16 {
        const lv = K.objField(alg_v, "length");
        return if (lv.isNum() and lv.asNum() == 128.0)
            128
        else if (lv.isNum() and lv.asNum() == 192.0)
            192
        else if (lv.isNum() and lv.asNum() == 256.0)
            256
        else
            null;
    }

    fn parseHmacBitLen(alg_v: V, h: CryptoHasher.Algo) ?usize {
        const lv = K.objField(alg_v, "length");
        if (lv.isUndef()) {
            if (h == .sha384 or h == .sha512) {
                return 1024;
            } else {
                return 512;
            }
        }

        if (!lv.isNum() or !std.math.isFinite(lv.asNum()) or @trunc(lv.asNum()) != lv.asNum()) {
            return null;
        }

        if (lv.asNum() < 8.0 or lv.asNum() > @as(f64, @floatFromInt(NodeCrypto.max_bytes * 8))) {
            return null;
        }

        const bits: usize = @intFromFloat(lv.asNum());
        return if (bits % 8 == 0) bits else null;
    }

    fn generateKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const ext = Builtins.arg(args, 1).truthy();
        const usages = K.parseUsages(Builtins.arg(args, 2)) orelse return rejectType("Invalid keyUsages");
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| {
            return WebCryptoExtra.rsaGenerateKey(alg_v, rk, ext, usages);
        }

        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized algorithm",
        );
        switch (kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                }

                const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return rejectDom(
                    "NotSupportedError",
                    "Invalid HMAC hash",
                );
                const bits = parseHmacBitLen(alg_v, h) orelse return rejectDom(
                    "OperationError",
                    "Invalid HMAC length",
                );
                const raw = allocator.alloc(u8, bits / 8) catch @panic("out of memory");
                defer allocator.free(raw);
                NodeCrypto.fillRandom(raw);
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, raw);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for AES");
                }

                const bits = parseAesBits(alg_v) orelse return rejectDom(
                    "OperationError",
                    "AES key length must be 128, 192, or 256",
                );
                var raw: [32]u8 = undefined;
                NodeCrypto.fillRandom(raw[0 .. bits / 8]);
                return makeKeyProm(.secret, kind, null, bits, ext, usages, raw[0 .. bits / 8]);
            },
            .ed25519 => {
                if ((usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0 or (usages & K.USE_SIGN) == 0)
                    return rejectDom("SyntaxError", "Invalid key usages for Ed25519");
                const pair = NodeCryptoAsym.ed25519Generate();
                const pub_k = Collection.makeCryptoKey(K.create(
                    true,
                    .public,
                    .ed25519,
                    null,
                    0,
                    true,
                    usages & K.USE_VERIFY,
                    &pair.pub32,
                ));
                const priv_k = Collection.makeCryptoKey(K.create(
                    true,
                    .private,
                    .ed25519,
                    null,
                    0,
                    ext,
                    usages & K.USE_SIGN,
                    &pair.full64,
                ));
                return resolveProm(Collection.make(
                    false,
                    &.{ str("publicKey"), pub_k, str("privateKey"), priv_k },
                ));
            },
            .ecdsa_p256, .ecdsa_p384 => return NodeCryptoEc.subtleGenerateKey(alg_v, true, ext, usages),
            .ecdh_p256, .ecdh_p384 => {
                const nc_v = K.objField(alg_v, "namedCurve");
                if (!nc_v.isStr()) {
                    return rejectDom("NotSupportedError", "Unsupported ECDH namedCurve");
                }

                return WebCryptoExtra.ecdhGenerateKey(nc_v.asStr().bytes, ext, usages);
            },
            .x25519 => return NodeCryptoEc.subtleGenerateKey(alg_v, false, ext, usages),
            .hkdf, .pbkdf2, .ml_kem_512, .ml_kem_768, .ml_kem_1024, .rsa, .rsa_pss => return rejectDom(
                "NotSupportedError",
                "generateKey is not supported for this algorithm",
            ),
        }
    }

    fn importRaw(bytes: []const u8, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16, jwk_alg: V) V {
        switch (kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                }

                if (bytes.len == 0) return rejectDom("DataError", "HMAC key must not be empty");
                const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return rejectDom(
                    "NotSupportedError",
                    "Invalid HMAC hash",
                );
                const lv = K.objField(alg_v, "length");
                if (!lv.isUndef() and (!lv.isNum() or lv.asNum() != @as(f64, @floatFromInt(bytes.len * 8))))
                    return rejectDom("DataError", "HMAC key length mismatch");
                if (!jwk_alg.isUndef() and (!jwk_alg.isStr() or !eq(
                    u8,
                    jwk_alg.asStr().bytes,
                    K.jwkAlgName(.hmac, h, 0) orelse "",
                )))
                    return rejectDom("DataError", "JWK alg mismatch");
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, bytes);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for AES");
                }

                if (bytes.len != 16 and bytes.len != 24 and bytes.len != 32) {
                    return rejectDom("DataError", "AES key must be 128, 192, or 256 bits");
                }

                const bits: u16 = @intCast(bytes.len * 8);
                if (!jwk_alg.isUndef() and (!jwk_alg.isStr() or !eq(
                    u8,
                    jwk_alg.asStr().bytes,
                    K.jwkAlgName(kind, null, bits) orelse "",
                )))
                    return rejectDom("DataError", "JWK alg mismatch");
                return makeKeyProm(.secret, kind, null, bits, ext, usages, bytes);
            },
            .hkdf, .pbkdf2 => {
                if (ext) return rejectDom("SyntaxError", "Key cannot be extractable");
                if (usages == 0 or (usages & ~(K.USE_DERIVE_BITS | K.USE_DERIVE_KEY)) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for KDF");
                }

                return makeKeyProm(.secret, kind, null, 0, false, usages, bytes);
            },
            .ed25519 => {
                if ((usages & ~K.USE_VERIFY) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for Ed25519 public key");
                }

                if (bytes.len != 32) {
                    return rejectDom("DataError", "Ed25519 raw public key must be 32 bytes");
                }

                return makeKeyProm(.public, .ed25519, null, 0, ext, usages, bytes);
            },
            .ecdsa_p256, .ecdsa_p384, .ecdh_p256, .ecdh_p384, .x25519 => unreachable,
            .ml_kem_512, .ml_kem_768, .ml_kem_1024, .rsa, .rsa_pss => unreachable,
        }
    }

    fn importJwkEd25519(jwk: V, ext: bool, usages: u16) V {
        const kty = K.objField(jwk, "kty");
        const crv = K.objField(jwk, "crv");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "OKP") or !crv.isStr() or !eq(
            u8,
            crv.asStr().bytes,
            "Ed25519",
        ))
            return rejectDom("DataError", "Invalid Ed25519 JWK");
        const j_alg = K.objField(jwk, "alg");
        if (!j_alg.isUndef() and (!j_alg.isStr() or (!eq(
            u8,
            j_alg.asStr().bytes,
            "Ed25519",
        ) and !eq(u8, j_alg.asStr().bytes, "EdDSA"))))
            return rejectDom("DataError", "JWK alg mismatch");
        const x_v = K.objField(jwk, "x");
        if (!x_v.isStr()) return rejectDom("DataError", "Missing JWK x parameter");
        const x_bytes = K.decodeB64Url(x_v.asStr().bytes) orelse return rejectDom(
            "DataError",
            "Invalid JWK x encoding",
        );
        defer allocator.free(x_bytes);
        if (x_bytes.len != 32) return rejectDom("DataError", "Invalid Ed25519 public key length");
        const d_v = K.objField(jwk, "d");
        if (!d_v.isUndef()) {
            if (usages == 0 or (usages & ~K.USE_SIGN) != 0) {
                return rejectDom("SyntaxError", "Invalid key usages for Ed25519 private key");
            }

            if (!d_v.isStr()) return rejectDom("DataError", "Invalid JWK d parameter");
            const d_bytes = K.decodeB64Url(d_v.asStr().bytes) orelse return rejectDom(
                "DataError",
                "Invalid JWK d encoding",
            );
            defer allocator.free(d_bytes);
            if (d_bytes.len != 32) {
                return rejectDom("DataError", "Invalid Ed25519 private key length");
            }

            const kp = std.crypto.sign.Ed25519.KeyPair.generateDeterministic(d_bytes[0..32].*) catch
                return rejectDom(
                    "DataError",
                    "Invalid Ed25519 seed",
                );
            const pub_check = kp.public_key.toBytes();
            if (!eq(u8, &pub_check, x_bytes)) {
                return rejectDom("DataError", "JWK public key does not match private key");
            }

            const full64 = kp.secret_key.toBytes();
            return makeKeyProm(.private, .ed25519, null, 0, ext, usages, &full64);
        }

        if ((usages & ~K.USE_VERIFY) != 0) {
            return rejectDom("SyntaxError", "Invalid key usages for Ed25519 public key");
        }

        return makeKeyProm(.public, .ed25519, null, 0, ext, usages, x_bytes);
    }

    fn importJwk(jwk: V, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16) V {
        if (!jwk.isCol() or jwk.asCol().kind != .object) {
            return rejectType("JWK keyData must be an object");
        }

        const j_ext = K.objField(jwk, "ext");
        if (j_ext.isBool() and !j_ext.asBool() and ext) {
            return rejectDom("DataError", "JWK is not extractable");
        }

        const ops_v = K.objField(jwk, "key_ops");
        if (!ops_v.isUndef()) {
            const ops = K.parseUsages(ops_v) orelse return rejectDom("DataError", "Invalid JWK key_ops");
            if ((usages & ~ops) != 0) {
                return rejectDom("DataError", "Requested usages exceed JWK key_ops");
            }
        }

        if (kind == .ed25519) return importJwkEd25519(jwk, ext, usages);
        if (kind == .hkdf or kind == .pbkdf2) {
            return rejectDom("NotSupportedError", "JWK not supported for KDF");
        }

        const kty = K.objField(jwk, "kty");
        const k_v = K.objField(jwk, "k");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "oct") or !k_v.isStr()) {
            return rejectDom("DataError", "Invalid symmetric JWK");
        }

        const raw = K.decodeB64Url(k_v.asStr().bytes) orelse return rejectDom(
            "DataError",
            "Invalid JWK k encoding",
        );
        defer allocator.free(raw);
        return importRaw(raw, alg_v, kind, ext, usages, K.objField(jwk, "alg"));
    }

    fn importKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return rejectType("The \"format\" argument must be a string");
        const data_v = Builtins.arg(args, 1);
        const alg_v = Builtins.arg(args, 2);
        const ext = Builtins.arg(args, 3).truthy();
        const usages = K.parseUsages(Builtins.arg(args, 4)) orelse return rejectType("Invalid keyUsages");
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| {
            return WebCryptoExtra.rsaImportKey(fmt_v.asStr().bytes, data_v, alg_v, rk, ext, usages);
        }

        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized algorithm",
        );
        const fmt = fmt_v.asStr().bytes;
        if (NodeCryptoEc.isEcOrX25519(kind)) {
            return NodeCryptoEc.subtleImportKey(fmt, data_v, alg_v, kind, ext, usages);
        }

        if (eq(u8, fmt, "jwk")) return importJwk(data_v, alg_v, kind, ext, usages);
        const bytes = BinaryViews.extractBytes(data_v) orelse
            return rejectType("keyData must be a BufferSource");
        if (eq(u8, fmt, "raw")) return importRaw(bytes, alg_v, kind, ext, usages, .undef);
        if (eq(u8, fmt, "spki")) {
            if (kind != .ed25519) {
                return rejectDom("NotSupportedError", "spki only supported for Ed25519");
            }

            if ((usages & ~K.USE_VERIFY) != 0) {
                return rejectDom("SyntaxError", "Invalid key usages for spki");
            }

            const pub32 = NodeCryptoAsym.decodeEd25519Spki(bytes) orelse return rejectDom(
                "DataError",
                "Invalid Ed25519 spki key",
            );
            return makeKeyProm(.public, .ed25519, null, 0, ext, usages, &pub32);
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (kind != .ed25519) {
                return rejectDom("NotSupportedError", "pkcs8 only supported for Ed25519");
            }

            if (usages == 0 or (usages & ~K.USE_SIGN) != 0) {
                return rejectDom("SyntaxError", "Invalid key usages for pkcs8");
            }

            const full64 = NodeCryptoAsym.decodeEd25519Pkcs8(bytes) orelse return rejectDom(
                "DataError",
                "Invalid Ed25519 pkcs8 key",
            );
            return makeKeyProm(.private, .ed25519, null, 0, ext, usages, &full64);
        }

        return rejectDom("NotSupportedError", "Unsupported key format");
    }

    fn exportJwk(k: *const K) V {
        const alg_s = K.jwkAlgName(k.algo, k.hash_algo, k.aes_bits) orelse return rejectDom(
            "NotSupportedError",
            "JWK export not supported",
        );
        if (k.algo == .ed25519) {
            if (k.key_type == .public) {
                return resolveProm(Collection.make(
                    false,
                    &.{
                        str("kty"), str("OKP"),             str("crv"),     str("Ed25519"),
                        str("alg"), str(alg_s),             str("x"),
                        BufferBuiltin.decodeBytes(
                            k.raw[0..32],
                            .base64url,
                        ),
                        str("ext"), boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages),
                    },
                ));
            }

            return resolveProm(Collection.make(
                false,
                &.{
                    str("kty"), str("OKP"),             str("crv"),     str("Ed25519"),
                    str("alg"), str(alg_s),             str("x"),
                    BufferBuiltin.decodeBytes(
                        k.raw[32..64],
                        .base64url,
                    ),
                    str("d"),
                    BufferBuiltin.decodeBytes(
                        k.raw[0..32],
                        .base64url,
                    ),
                    str("ext"), boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages),
                },
            ));
        }

        return resolveProm(Collection.make(
            false,
            &.{
                str("kty"),             str("oct"),     str("k"),
                BufferBuiltin.decodeBytes(
                    k.raw,
                    .base64url,
                ),
                str("alg"),             str(alg_s),     str("ext"),
                boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages),
            },
        ));
    }

    fn exportKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return rejectType("The \"format\" argument must be a string");
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"key\" argument must be a CryptoKey");
        if (!k.extractable) return rejectDom("InvalidAccessError", "key is not extractable");
        const fmt = fmt_v.asStr().bytes;
        if (WebCryptoExtra.isRsaKey(k)) return WebCryptoExtra.rsaExportKey(fmt, k);
        if (NodeCryptoEc.isEcOrX25519(k.algo)) return NodeCryptoEc.subtleExportKey(fmt, k);
        if (eq(u8, fmt, "jwk")) return exportJwk(k);
        if (eq(u8, fmt, "raw")) {
            if (k.key_type != .secret and !(k.algo == .ed25519 and k.key_type == .public))
                return rejectDom("NotSupportedError", "raw export is not supported for this key");
            return resolveProm(makeArrayBuffer(allocator.dupe(u8, k.raw) catch @panic("out of memory")));
        }

        if (eq(u8, fmt, "spki")) {
            if (k.algo != .ed25519 or k.key_type != .public) {
                return rejectDom("InvalidAccessError", "spki requires a public Ed25519 key");
            }

            return resolveProm(makeArrayBuffer(NodeCryptoAsym.encodeEd25519Spki(k.raw[0..32].*)));
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (k.algo != .ed25519 or k.key_type != .private) {
                return rejectDom("InvalidAccessError", "pkcs8 requires a private Ed25519 key");
            }

            return resolveProm(makeArrayBuffer(NodeCryptoAsym.encodeEd25519Pkcs8(k.raw[0..32].*)));
        }

        return rejectDom("NotSupportedError", "Unsupported key export format");
    }
};
