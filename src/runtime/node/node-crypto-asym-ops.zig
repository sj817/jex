// Native node:crypto asymmetric sign/verify/KeyObject helpers (NodeCryptoAsymOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const CryptoPrime = _zls.CryptoPrime;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoAsymOps = struct {
    const ed25519Sign = NodeCryptoAsym.ed25519Sign;
    const ed25519Verify = NodeCryptoAsym.ed25519Verify;
    const encodeEd25519Key = NodeCryptoAsym.encodeEd25519Key;
    const eq = NodeCryptoAsym.eq;
    const extractDataBytes = NodeCryptoAsym.extractDataBytes;
    const parseDsaEncoding = NodeCryptoAsym.parseDsaEncoding;
    const parseExportOpt = NodeCryptoAsym.parseExportOpt;
    const resolvePrivateKey = NodeCryptoAsym.resolvePrivateKey;
    const resolvePublicKey = NodeCryptoAsym.resolvePublicKey;

    pub fn signOneShot(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const data = extractDataBytes(
            Builtins.arg(args, 1),
            "The \"data\" argument must be a string, Buffer, TypedArray, DataView, or ArrayBuffer",
        ) orelse return .undef;
        const key_v = Builtins.arg(args, 2);
        const ieee = parseDsaEncoding(key_v) orelse return .undef;
        const dec = resolvePrivateKey(key_v) orelse return .undef;
        defer allocator.free(dec.raw);
        if (dec.algo == .ed25519) {
            if (!alg_v.isNil() and !alg_v.isUndef()) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "Ed25519 sign requires null or undefined algorithm",
                );
            }
            const sig = ed25519Sign(dec.raw[0..64].*, data) orelse
                return Flow.throwError("Error", "Ed25519 signing failed");
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &sig) catch @panic("out of memory"), true);
        }

        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.signOneShot(alg_v, data, key_v, dec.algo, dec.raw);
            }
        }
        if (dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Key does not support signing",
            );
        }
        const hash_algo = (if (alg_v.isStr())
            CryptoHasher.parseAlgo(alg_v.asStr().bytes)
        else
            null) orelse return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "ECDSA sign requires a digest algorithm",
        );
        const sig = NodeCryptoEc.signEc(
            dec.algo,
            hash_algo,
            dec.raw,
            data,
            ieee,
        ) orelse return Flow.throwError("Error", "ECDSA signing failed");

        return BufferBuiltin.makeFromRaw(sig, true);
    }

    pub fn verifyOneShot(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const data = extractDataBytes(
            Builtins.arg(args, 1),
            "The \"data\" argument must be a string, Buffer, TypedArray, DataView, or ArrayBuffer",
        ) orelse return .undef;
        const key_v = Builtins.arg(args, 2);
        const ieee = parseDsaEncoding(key_v) orelse return .undef;
        const dec = resolvePublicKey(key_v) orelse return .undef;
        defer allocator.free(dec.raw);
        const sig_bytes = BinaryViews.extractBytes(Builtins.arg(args, 3)) orelse
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                ("The \"signature\" argument must be an instance of " ++
                    // keep wrap
                    "Buffer, TypedArray, DataView, or ArrayBuffer"),
            );

        if (dec.algo == .ed25519) {
            if (!alg_v.isNil() and !alg_v.isUndef()) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "Ed25519 verify requires null or undefined algorithm",
                );
            }
            return boolean(ed25519Verify(dec.raw[0..32].*, sig_bytes, data));
        }
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.verifyOneShot(alg_v, data, key_v, dec.algo, dec.raw, sig_bytes);
            }
        }

        if (dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Key does not support verification",
            );
        }
        const hash_algo = (if (alg_v.isStr())
            CryptoHasher.parseAlgo(alg_v.asStr().bytes)
        else
            null) orelse return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "ECDSA verify requires a digest algorithm",
        );
        return boolean(NodeCryptoEc.verifyEc(dec.algo, hash_algo, dec.raw, sig_bytes, data, ieee));
    }

    pub fn webHashName(algo: CryptoHasher.Algo) []const u8 {
        return switch (algo) {
            .sha1 => "SHA-1",
            .sha256 => "SHA-256",
            .sha384 => "SHA-384",
            .sha512 => "SHA-512",
            else => "SHA-256",
        };
    }

    pub fn makeUsagesArray(usages: u16) V {
        var items: [8]V = undefined;
        var count: usize = 0;
        const table = .{
            .{ CryptoKeyObj.USE_ENCRYPT, "encrypt" },      .{ CryptoKeyObj.USE_DECRYPT, "decrypt" },
            .{ CryptoKeyObj.USE_SIGN, "sign" },            .{ CryptoKeyObj.USE_VERIFY, "verify" },
            .{ CryptoKeyObj.USE_DERIVE_KEY, "deriveKey" }, .{ CryptoKeyObj.USE_DERIVE_BITS, "deriveBits" },
            .{ CryptoKeyObj.USE_WRAP_KEY, "wrapKey" },     .{ CryptoKeyObj.USE_UNWRAP_KEY, "unwrapKey" },
        };
        inline for (table) |row| if ((usages & row[0]) != 0) {
            items[count] = str(row[1]);
            count += 1;
        };
        return Collection.make(true, items[0..count]);
    }

    pub fn makeWebAlgorithm(k: *const CryptoKeyObj) V {
        return switch (k.algo) {
            .hmac => Collection.make(false, &.{
                str("name"),   str("HMAC"),
                str("hash"),   Collection.make(false, &.{ str("name"), str(webHashName(k.hash_algo.?)) }),
                str("length"), num(@floatFromInt(k.raw.len * 8)),
            }),
            .aes_gcm => Collection.make(
                false,
                &.{ str("name"), str("AES-GCM"), str("length"), num(@floatFromInt(k.aes_bits)) },
            ),
            .aes_cbc => Collection.make(
                false,
                &.{ str("name"), str("AES-CBC"), str("length"), num(@floatFromInt(k.aes_bits)) },
            ),
            .aes_ctr => Collection.make(
                false,
                &.{ str("name"), str("AES-CTR"), str("length"), num(@floatFromInt(k.aes_bits)) },
            ),
            .ed25519 => Collection.make(false, &.{ str("name"), str("Ed25519") }),
            .ecdsa_p256, .ecdsa_p384, .ecdh_p256, .ecdh_p384, .x25519 => NodeCryptoEc.webAlgorithm(k),
            .hkdf => Collection.make(false, &.{ str("name"), str("HKDF") }),
            .pbkdf2 => Collection.make(false, &.{ str("name"), str("PBKDF2") }),
            .ml_kem_512 => Collection.make(false, &.{ str("name"), str("ML-KEM-512") }),
            .ml_kem_768 => Collection.make(false, &.{ str("name"), str("ML-KEM-768") }),
            .ml_kem_1024 => Collection.make(false, &.{ str("name"), str("ML-KEM-1024") }),
            .rsa, .rsa_pss => WebCryptoExtra.rsaWebAlgorithm(k),
        };
    }

    pub fn keyGetProperty(k: *const CryptoKeyObj, name: []const u8) V {
        const type_name = switch (k.key_type) {
            .secret => "secret",
            .public => "public",
            .private => "private",
        };
        if (eq(u8, name, "type")) return str(type_name);
        if (!k.is_web_key) {
            if (eq(u8, name, "asymmetricKeyType")) {
                if (k.algo == .rsa) {
                    return str("rsa");
                } else if (k.algo == .rsa_pss) {
                    return str("rsa-pss");
                } else if (NodeCryptoEc.nodeAsymKeyType(k.algo)) |t| {
                    return str(t);
                } else {
                    return .undef;
                }
            }
            if (eq(u8, name, "asymmetricKeyDetails")) {
                if (comptime feat.mbedtls) {
                    if (k.algo == .rsa or k.algo == .rsa_pss) {
                        return NodeCryptoRsa.keyDetails(k);
                    }
                }
                if (k.key_type != .secret) {
                    return NodeCryptoEc.nodeAsymKeyDetails(k);
                }
                return .undef;
            }
            if (eq(u8, name, "symmetricKeySize")) {
                if (k.key_type == .secret) {
                    return Builtins.size(k.raw.len);
                }
                return .undef;
            }
            if (eq(u8, name, "export")) {
                return V.makeCall(.{ .code = keyExportFn, .arity = 0, .named = 0, .env = null });
            }
            if (eq(u8, name, "equals")) {
                return V.makeCall(.{ .code = keyEqualsFn, .arity = 1, .named = 0, .env = null });
            }
            return .undef;
        }

        if (eq(u8, name, "extractable")) return boolean(k.extractable);
        if (eq(u8, name, "algorithm")) return makeWebAlgorithm(k);
        if (eq(u8, name, "usages")) return makeUsagesArray(k.usages);
        return .undef;
    }

    pub fn keyExportFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .crypto_key) {
            return Flow.throwError("TypeError", "Illegal invocation");
        }
        return keyMethod("export", frame.receiver, frame.args);
    }

    pub fn keyEqualsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .crypto_key) {
            return Flow.throwError("TypeError", "Illegal invocation");
        }
        return keyMethod("equals", frame.receiver, frame.args);
    }

    pub fn keyMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "equals")) {
            const k = base.asCol().data.crypto_key.?;
            if (k.is_web_key) {
                return Flow.throwError("TypeError", "CryptoKey does not support equals()");
            }
            return CryptoPrime.keyEquals(k, Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "export")) {
            const k = base.asCol().data.crypto_key.?;
            if (k.is_web_key) {
                return Flow.throwError("TypeError", "CryptoKey does not support export()");
            }

            if (k.key_type == .secret)
                return BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, k.raw) catch @panic("out of memory"),
                    true,
                );
            const is_priv = k.key_type == .private;
            if (comptime feat.mbedtls) {
                if (k.algo == .rsa or k.algo == .rsa_pss) {
                    return NodeCryptoRsa.exportKeyObject(k, Builtins.arg(args, 0));
                }
            }

            const fmt = parseExportOpt(Builtins.arg(args, 0), is_priv) orelse return .undef;
            if (NodeCryptoEc.isEcOrX25519(k.algo)) {
                return NodeCryptoEc.encodeKey(k.algo, k.raw, is_priv, fmt);
            }

            return encodeEd25519Key(k.raw, is_priv, fmt);
        }
        fail("unsupported CryptoKey method");
    }
};
