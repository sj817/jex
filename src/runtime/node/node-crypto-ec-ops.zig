// Native node:crypto EC sign, verify, and Diffie-Hellman ops, split from node-crypto-ec.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoEcSubtle = _zls.NodeCryptoEcSubtle;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoEcOps = struct {
    const isEcOrX25519 = NodeCryptoEc.isEcOrX25519;
    const eq = std.mem.eql;
    const K = CryptoKeyObj;
    const Asym = NodeCryptoAsym;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;
    const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;
    const EcdsaP384 = std.crypto.sign.ecdsa.EcdsaP384Sha384;
    const X25519 = std.crypto.dh.X25519;
    const DecodedKey = NodeCryptoEc.DecodedKey;
    const isP256 = NodeCryptoEc.isP256;
    const isP384 = NodeCryptoEc.isP384;
    const isEcdh = NodeCryptoEc.isEcdh;
    const deriveEcPublic = NodeCryptoEc.deriveEcPublic;
    const decodeSpki = NodeCryptoEc.decodeSpki;
    const decodePkcs8 = NodeCryptoEc.decodePkcs8;
    const normalizeSec1 = NodeCryptoEc.normalizeSec1;
    const pubFromPrivate = NodeCryptoEc.pubFromPrivate;
    const parseNamedCurve = NodeCryptoEc.parseNamedCurve;

    pub fn signWithScheme(
        comptime Scheme: type,
        priv_raw: []const u8,
        data: []const u8,
        ieee_p1363: bool,
    ) ?[]u8 {
        const s_len = Scheme.SecretKey.encoded_length;
        if (priv_raw.len < s_len) return null;
        const sk = Scheme.SecretKey.fromBytes(priv_raw[0..s_len].*) catch return null;
        const kp = Scheme.KeyPair.fromSecretKey(sk) catch return null;
        var noise: [Scheme.noise_length]u8 = undefined;
        NodeCrypto.fillRandom(&noise);
        const sig = kp.sign(data, noise) catch return null;
        if (ieee_p1363) {
            return allocator.dupe(u8, &sig.toBytes()) catch @panic("out of memory");
        }
        var der_buf: [Scheme.Signature.der_encoded_length_max]u8 = undefined;
        return allocator.dupe(u8, sig.toDer(&der_buf)) catch @panic("out of memory");
    }

    pub fn verifyWithScheme(
        comptime Scheme: type,
        pub_raw: []const u8,
        sig_bytes: []const u8,
        data: []const u8,
        ieee_p1363: bool,
    ) bool {
        const pk = Scheme.PublicKey.fromSec1(pub_raw) catch return false;
        const sig = if (ieee_p1363) blk: {
            if (sig_bytes.len != Scheme.Signature.encoded_length) return false;
            break :blk Scheme.Signature.fromBytes(sig_bytes[0..Scheme.Signature.encoded_length].*);
        } else Scheme.Signature.fromDer(sig_bytes) catch return false;
        sig.verify(data, pk) catch return false;
        return true;
    }

    pub fn signEc(
        algo: K.AlgoKind,
        hash_algo: CryptoHasher.Algo,
        priv_raw: []const u8,
        data: []const u8,
        ieee_p1363: bool,
    ) ?[]u8 {
        const E = std.crypto.sign.ecdsa.Ecdsa;
        const hashes = .{
            .{ CryptoHasher.Algo.sha1, std.crypto.hash.Sha1 },
            .{ CryptoHasher.Algo.sha256, std.crypto.hash.sha2.Sha256 },
            .{ CryptoHasher.Algo.sha384, std.crypto.hash.sha2.Sha384 },
            .{ CryptoHasher.Algo.sha512, std.crypto.hash.sha2.Sha512 },
        };
        inline for (.{ .{ K.AlgoKind.ecdsa_p256, P256 }, .{ K.AlgoKind.ecdsa_p384, P384 } }) |c| {
            if (algo == c[0]) {
                inline for (hashes) |h| if (hash_algo == h[0]) return signWithScheme(
                    E(c[1], h[1]),
                    priv_raw,
                    data,
                    ieee_p1363,
                );
            }
        }
        return null;
    }

    pub fn verifyEc(
        algo: K.AlgoKind,
        hash_algo: CryptoHasher.Algo,
        pub_raw: []const u8,
        sig_bytes: []const u8,
        data: []const u8,
        ieee_p1363: bool,
    ) bool {
        const E = std.crypto.sign.ecdsa.Ecdsa;
        const hashes = .{
            .{ CryptoHasher.Algo.sha1, std.crypto.hash.Sha1 },
            .{ CryptoHasher.Algo.sha256, std.crypto.hash.sha2.Sha256 },
            .{ CryptoHasher.Algo.sha384, std.crypto.hash.sha2.Sha384 },
            .{ CryptoHasher.Algo.sha512, std.crypto.hash.sha2.Sha512 },
        };
        inline for (.{ .{ K.AlgoKind.ecdsa_p256, P256 }, .{ K.AlgoKind.ecdsa_p384, P384 } }) |c| {
            if (algo == c[0]) {
                inline for (hashes) |h| if (hash_algo == h[0]) return verifyWithScheme(
                    E(c[1], h[1]),
                    pub_raw,
                    sig_bytes,
                    data,
                    ieee_p1363,
                );
            }
        }
        return false;
    }

    pub fn resolveDhKey(v: V, want_priv: bool) ?DecodedKey {
        var key_obj: ?*const K = null;
        const inp = Asym.extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            if (!isEcOrX25519(k.algo)) {
                return Asym.errNull(
                    DecodedKey,
                    "TypeError",
                    "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                    "Unsupported key type for diffieHellman",
                );
            }
            if (want_priv) {
                if (k.key_type != .private) {
                    return Asym.errNull(
                        DecodedKey,
                        "TypeError",
                        "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                        "Expected private key",
                    );
                }
                return .{ .algo = k.algo, .raw = allocator.dupe(u8, k.raw) catch @panic("out of memory") };
            }
            const ps = if (k.key_type == .public)
                k.raw
            else
                pubFromPrivate(k.algo, k.raw);
            return .{ .algo = k.algo, .raw = allocator.dupe(u8, ps) catch @panic("out of memory") };
        }
        const is_pem = if (inp.fmt) |f| f == .pem else Asym.looksLikePem(inp.bytes);
        var owned_der: ?[]u8 = null;

        defer if (owned_der) |d| allocator.free(d);
        const der: []const u8 = if (is_pem) blk: {
            owned_der = Asym.decodePem(inp.bytes) orelse return Asym.errNull(
                DecodedKey,
                "Error",
                "ERR_OSSL_UNSUPPORTED",
                "Invalid PEM key",
            );
            break :blk owned_der.?;
        } else inp.bytes;
        if (want_priv) {
            if (inp.key_type == .spki) {
                return Asym.errNull(
                    DecodedKey,
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "Private key cannot have type 'spki'",
                );
            }
            return decodePkcs8(der) orelse Asym.errNull(
                DecodedKey,
                "Error",
                "ERR_OSSL_UNSUPPORTED",
                "Unsupported or invalid private key",
            );
        }

        if (inp.key_type != .pkcs8) {
            if (decodeSpki(der)) |dec| {
                return dec;
            }
        }

        if (inp.key_type != .spki)
            if (decodePkcs8(der)) |dec| {
                defer allocator.free(dec.raw);
                return .{ .algo = dec.algo, .raw = allocator.dupe(
                    u8,
                    pubFromPrivate(dec.algo, dec.raw),
                ) catch @panic("out of memory") };
            };

        return Asym.errNull(
            DecodedKey,
            "Error",
            "ERR_OSSL_UNSUPPORTED",
            "Unsupported or invalid public key",
        );
    }

    pub fn ecdhCurve(comptime Curve: type, priv: []const u8, pub_sec1: []const u8) V {
        const pt = Curve.fromSec1(pub_sec1) catch return Flow.throwError("Error", "Invalid EC public key");
        const shared = pt.mul(
            priv[0..Curve.scalar.encoded_length].*,
            .big,
        ) catch return Flow.throwError("Error", "ECDH computation failed");
        const x = shared.affineCoordinates().x.toBytes(.big);
        return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &x) catch @panic("out of memory"), true);
    }

    pub fn diffieHellman(args: []const V) V {
        defer Builtins.release(args);
        const opts = Builtins.arg(args, 0);
        if (!opts.isCol() or opts.asCol().kind != .object) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }

        const priv = resolveDhKey(K.objField(opts, "privateKey"), true) orelse return .undef;
        defer allocator.free(priv.raw);
        const pubk = resolveDhKey(K.objField(opts, "publicKey"), false) orelse return .undef;
        defer allocator.free(pubk.raw);
        if (priv.algo != pubk.algo) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Key types do not match for diffieHellman",
            );
        }

        if (priv.algo == .x25519) {
            const shared = X25519.scalarmult(priv.raw[0..32].*, pubk.raw[0..32].*) catch
                return Flow.throwError(
                    "Error",
                    "Diffie-Hellman computation failed",
                );
            return BufferBuiltin.makeFromRaw(
                allocator.dupe(u8, &shared) catch @panic("out of memory"),
                true,
            );
        }

        if (priv.algo == .ecdsa_p256) {
            return ecdhCurve(P256, priv.raw, pubk.raw);
        }

        return ecdhCurve(P384, priv.raw, pubk.raw);
    }

    const subtleGenerateKey = NodeCryptoEcSubtle.subtleGenerateKey;
    const checkJwkMeta = NodeCryptoEcSubtle.checkJwkMeta;
    const importJwkEc = NodeCryptoEcSubtle.importJwkEc;
    const importJwkX25519 = NodeCryptoEcSubtle.importJwkX25519;
    const subtleImportKey = NodeCryptoEcSubtle.subtleImportKey;
    const subtleExportKey = NodeCryptoEcSubtle.subtleExportKey;
    const subtleSignEc = NodeCryptoEcSubtle.subtleSignEc;
    const subtleVerifyEc = NodeCryptoEcSubtle.subtleVerifyEc;
    const subtleDeriveX25519 = NodeCryptoEcSubtle.subtleDeriveX25519;
};
