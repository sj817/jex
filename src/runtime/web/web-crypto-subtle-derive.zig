// WebCrypto SubtleCrypto HKDF/PBKDF2/ECDH deriveBits and deriveKey helpers.
// Native WebCrypto SubtleCrypto implementation (digest, key mgmt, HMAC, Ed25519, EC, RSA, AES, KDF).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const CryptoHasher = _zls.CryptoHasher;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoSubtleDerive = struct {
    const eq = WebCryptoSubtle.eq;
    const K = WebCryptoSubtle.K;
    const resolveProm = WebCryptoSubtle.resolveProm;
    const rejectDom = WebCryptoSubtle.rejectDom;
    const rejectType = WebCryptoSubtle.rejectType;
    const makeArrayBuffer = WebCryptoSubtle.makeArrayBuffer;
    const makeKeyProm = WebCryptoSubtle.makeKeyProm;
    const getWebKey = WebCryptoSubtle.getWebKey;
    const failDerive = WebCryptoSubtle.failDerive;
    const parseHmacBitLen = WebCryptoSubtle.parseHmacBitLen;
    const aes_usages = WebCryptoSubtle.aes_usages;
    const parseAesBits = WebCryptoSubtle.parseAesBits;
    fn runHkdf(
        algo: CryptoHasher.Algo,
        ikm: []const u8,
        salt: []const u8,
        info: []const u8,
        byte_len: usize,
    ) ?[]u8 {
        const hmac = std.crypto.auth.hmac;
        const table = .{
            .{ CryptoHasher.Algo.sha1, hmac.HmacSha1 },
            .{ CryptoHasher.Algo.sha256, hmac.sha2.HmacSha256 },
            .{ CryptoHasher.Algo.sha384, hmac.sha2.HmacSha384 },
            .{ CryptoHasher.Algo.sha512, hmac.sha2.HmacSha512 },
        };
        inline for (table) |row| {
            if (algo == row[0]) {
                const Kdf = std.crypto.kdf.hkdf.Hkdf(row[1]);
                if (byte_len > 255 * Kdf.prk_length) return null;
                const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
                if (byte_len > 0) Kdf.expand(out, info, Kdf.extract(salt, ikm));
                return out;
            }
        }

        return null;
    }

    fn deriveRawBytes(alg_v: V, base_key: *const K, length_bits: usize, err_out: *?V) ?[]u8 {
        const kind = K.parseAlgoKind(alg_v) orelse return failDerive(
            err_out,
            rejectDom("NotSupportedError", "Unrecognized derivation algorithm"),
        );
        if (kind == .x25519) {
            return NodeCryptoEc.subtleDeriveX25519(alg_v, base_key, length_bits, err_out);
        }

        if (kind == .ecdh_p256) {
            const pub_k = getWebKey(K.objField(alg_v, "public")) orelse return failDerive(
                err_out,
                rejectType("ECDH public must be a CryptoKey"),
            );
            return WebCryptoExtra.ecdhDeriveRaw(base_key, pub_k, length_bits, err_out);
        }

        if (kind != .hkdf and kind != .pbkdf2) {
            return failDerive(
                err_out,
                rejectDom("NotSupportedError", "Algorithm does not support derivation"),
            );
        }

        if (base_key.algo != kind) {
            return failDerive(
                err_out,
                rejectDom("InvalidAccessError", "Key algorithm does not match derivation algorithm"),
            );
        }

        if (length_bits % 8 != 0) {
            return failDerive(
                err_out,
                rejectDom("OperationError", "Derived length must be a multiple of 8 bits"),
            );
        }

        const byte_len = length_bits / 8;
        const hash_algo = K.parseWebHash(K.objField(alg_v, "hash")) orelse return failDerive(
            err_out,
            rejectDom("NotSupportedError", "Invalid KDF hash"),
        );
        const salt = BinaryViews.extractBytes(K.objField(alg_v, "salt")) orelse return failDerive(
            err_out,
            rejectType("KDF salt must be a BufferSource"),
        );
        if (kind == .hkdf) {
            const info = BinaryViews.extractBytes(K.objField(alg_v, "info")) orelse return failDerive(
                err_out,
                rejectType("HKDF info must be a BufferSource"),
            );
            return runHkdf(hash_algo, base_key.raw, salt, info, byte_len) orelse failDerive(
                err_out,
                rejectDom("OperationError", "HKDF derived length too large"),
            );
        }

        const it_v = K.objField(alg_v, "iterations");
        if (!it_v.isNum()) {
            return failDerive(err_out, rejectType("PBKDF2 iterations must be a number"));
        }

        if (!std.math.isFinite(it_v.asNum()) or @trunc(it_v.asNum()) != it_v.asNum() or
            it_v.asNum() < 1.0 or it_v.asNum() > 2147483647.0)
            return failDerive(
                err_out,
                rejectDom("OperationError", "PBKDF2 iterations must be a positive integer"),
            );
        if (byte_len > NodeCrypto.max_bytes) {
            return failDerive(err_out, rejectDom("OperationError", "PBKDF2 derived length too large"));
        }

        const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        if (byte_len > 0) {
            NodeCrypto.runPbkdf2(hash_algo, out, base_key.raw, salt, @intFromFloat(it_v.asNum())) catch {
                allocator.free(out);
                return failDerive(err_out, rejectDom("OperationError", "PBKDF2 derivation failed"));
            };
        }

        return out;
    }

    fn deriveBits(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"baseKey\" argument must be a CryptoKey");
        if ((k.usages & K.USE_DERIVE_BITS) == 0) {
            return rejectDom("InvalidAccessError", "Key does not support deriveBits");
        }

        const len_v = Builtins.arg(args, 2);
        const alg_kind = K.parseAlgoKind(alg_v);
        const bits: usize =
            if ((len_v.isNil() or len_v.isUndef()) and (alg_kind == .x25519 or alg_kind == .ecdh_p256))
                (if (k.algo == .ecdh_p384) 384 else 256)
            else blk: {
                if (!len_v.isNum() or !std.math.isFinite(len_v.asNum()) or
                    @trunc(len_v.asNum()) != len_v.asNum() or len_v.asNum() < 0.0 or len_v.asNum() > @as(
                    f64,
                    @floatFromInt(NodeCrypto.max_bytes * 8),
                ))
                    return rejectDom("OperationError", "Invalid deriveBits length");
                break :blk @intFromFloat(len_v.asNum());
            };
        var err_p: ?V = null;
        const raw = deriveRawBytes(alg_v, k, bits, &err_p) orelse return err_p.?;
        return resolveProm(makeArrayBuffer(raw));
    }

    fn deriveKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"baseKey\" argument must be a CryptoKey");
        if ((k.usages & K.USE_DERIVE_KEY) == 0) {
            return rejectDom("InvalidAccessError", "Key does not support deriveKey");
        }

        const target_v = Builtins.arg(args, 2);
        const ext = Builtins.arg(args, 3).truthy();
        const usages = K.parseUsages(Builtins.arg(args, 4)) orelse return rejectType("Invalid keyUsages");
        const target_kind = K.parseAlgoKind(target_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized derived key algorithm",
        );
        var err_p: ?V = null;
        switch (target_kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                }

                const h = K.parseWebHash(K.objField(target_v, "hash")) orelse return rejectDom(
                    "NotSupportedError",
                    "Invalid HMAC hash",
                );
                const bits = parseHmacBitLen(target_v, h) orelse return rejectDom(
                    "OperationError",
                    "Invalid HMAC length",
                );
                const raw = deriveRawBytes(alg_v, k, bits, &err_p) orelse return err_p.?;
                defer allocator.free(raw);
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, raw);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) {
                    return rejectDom("SyntaxError", "Invalid key usages for AES");
                }

                const bits = parseAesBits(target_v) orelse return rejectDom(
                    "OperationError",
                    "AES key length must be 128, 192, or 256",
                );
                const raw = deriveRawBytes(alg_v, k, bits, &err_p) orelse return err_p.?;
                defer allocator.free(raw);
                return makeKeyProm(.secret, target_kind, null, bits, ext, usages, raw);
            },
            else => return rejectDom("NotSupportedError", "Derived key algorithm not supported"),
        }
    }
};
