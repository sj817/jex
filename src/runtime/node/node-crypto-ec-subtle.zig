// WebCrypto SubtleCrypto EC/X25519 helpers (NodeCryptoEcSubtle).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoEcSubtle = struct {
    const P384 = NodeCryptoEc.P384;
    const EcdsaP384 = NodeCryptoEc.EcdsaP384;
    const P256 = NodeCryptoEc.P256;
    const decodePkcs8 = NodeCryptoEc.decodePkcs8;
    const pubFromPrivate = NodeCryptoEc.pubFromPrivate;
    const Asym = NodeCryptoEc.Asym;
    const EcdsaP256 = NodeCryptoEc.EcdsaP256;
    const isP384 = NodeCryptoEc.isP384;
    const decodeSpki = NodeCryptoEc.decodeSpki;
    const deriveEcPublic = NodeCryptoEc.deriveEcPublic;
    const encodePkcs8 = NodeCryptoEc.encodePkcs8;
    const generateEcPair = NodeCryptoEc.generateEcPair;
    const encodeSpki = NodeCryptoEc.encodeSpki;
    const normalizeSec1 = NodeCryptoEc.normalizeSec1;
    const parseWebCurve = NodeCryptoEc.parseWebCurve;
    const X25519 = NodeCryptoEc.X25519;
    const eq = std.mem.eql;
    const generateX25519Pair = NodeCryptoEc.generateX25519Pair;
    const isEcdh = NodeCryptoEc.isEcdh;
    const isP256 = NodeCryptoEc.isP256;
    const signEc = NodeCryptoEc.signEc;
    const verifyEc = NodeCryptoEc.verifyEc;
    const K = NodeCryptoEc.K;
    const Sub = NodeCryptoEc.Sub;
    pub fn subtleGenerateKey(alg_v: V, is_ecdsa: bool, ext: bool, usages: u16) V {
        if (!is_ecdsa) {
            if ((usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) != 0 or (usages & (K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) == 0)
                return Sub.rejectDom("SyntaxError", "Invalid key usages for X25519");
            const pair = generateX25519Pair();
            const pub_k = Collection.makeCryptoKey(K.create(true, .public, .x25519, null, 0, true, 0, &pair.pub32));
            const priv_k = Collection.makeCryptoKey(K.create(true, .private, .x25519, null, 0, ext, usages, &pair.full64));
            return Sub.resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
        }
        const nc_v = K.objField(alg_v, "namedCurve");
        const algo = (if (nc_v.isStr()) parseWebCurve(nc_v.asStr().bytes) else null) orelse return Sub.rejectDom("NotSupportedError", "Unsupported ECDSA namedCurve");
        if ((usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0 or (usages & K.USE_SIGN) == 0) {
            return Sub.rejectDom("SyntaxError", "Invalid key usages for ECDSA");
        }
        const pair = generateEcPair(algo);
        defer allocator.free(pair.pub_raw);
        defer allocator.free(pair.priv_raw);
        const pub_k = Collection.makeCryptoKey(K.create(true, .public, algo, null, 0, true, usages & K.USE_VERIFY, pair.pub_raw));
        const priv_k = Collection.makeCryptoKey(K.create(true, .private, algo, null, 0, ext, usages & K.USE_SIGN, pair.priv_raw));
        return Sub.resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
    }

    pub fn checkJwkMeta(jwk: V, ext: bool, usages: u16) ?V {
        if (!jwk.isCol() or jwk.asCol().kind != .object) {
            return Sub.rejectType("JWK keyData must be an object");
        }
        const j_ext = K.objField(jwk, "ext");
        if (j_ext.isBool() and !j_ext.asBool() and ext) {
            return Sub.rejectDom("DataError", "JWK is not extractable");
        }
        const ops_v = K.objField(jwk, "key_ops");
        if (!ops_v.isUndef()) {
            const ops = K.parseUsages(ops_v) orelse return Sub.rejectDom("DataError", "Invalid JWK key_ops");
            if ((usages & ~ops) != 0) {
                return Sub.rejectDom("DataError", "Requested usages exceed JWK key_ops");
            }
        }
        return null;
    }

    pub fn importJwkEc(jwk: V, algo: K.AlgoKind, ext: bool, usages: u16) V {
        if (checkJwkMeta(jwk, ext, usages)) |err_p| return err_p;
        const p256 = isP256(algo);
        const ecdh = isEcdh(algo);
        const kty = K.objField(jwk, "kty");
        const crv = K.objField(jwk, "crv");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "EC") or !crv.isStr() or !eq(u8, crv.asStr().bytes, if (p256) "P-256" else "P-384"))
            return Sub.rejectDom("DataError", "Invalid EC JWK");
        const j_alg = K.objField(jwk, "alg");

        if (!ecdh and !j_alg.isUndef() and (!j_alg.isStr() or !eq(u8, j_alg.asStr().bytes, if (p256) "ES256" else "ES384")))
            return Sub.rejectDom("DataError", "JWK alg mismatch");
        const x_v = K.objField(jwk, "x");
        const y_v = K.objField(jwk, "y");
        if (!x_v.isStr() or !y_v.isStr()) {
            return Sub.rejectDom("DataError", "Missing JWK x or y parameter");
        }
        const x_b = K.decodeB64Url(x_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK x encoding");

        defer allocator.free(x_b);
        const y_b = K.decodeB64Url(y_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK y encoding");
        defer allocator.free(y_b);
        const c_len: usize = if (p256) 32 else 48;
        if (x_b.len != c_len or y_b.len != c_len) {
            return Sub.rejectDom("DataError", "Invalid EC JWK coordinate length");
        }
        var sec1_buf: [97]u8 = undefined;
        const sec1 = sec1_buf[0 .. 1 + 2 * c_len];
        sec1[0] = 0x04;
        @memcpy(sec1[1 .. 1 + c_len], x_b);
        @memcpy(sec1[1 + c_len ..], y_b);
        const norm = normalizeSec1(algo, sec1) orelse return Sub.rejectDom("DataError", "Invalid EC point");

        defer allocator.free(norm);
        const d_v = K.objField(jwk, "d");
        if (!d_v.isUndef()) {
            const bad_priv = if (ecdh) (usages == 0 or (usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) != 0) else (usages == 0 or (usages & ~K.USE_SIGN) != 0);
            if (bad_priv) {
                return Sub.rejectDom("SyntaxError", "Invalid key usages for EC private key");
            }
            if (!d_v.isStr()) return Sub.rejectDom("DataError", "Invalid JWK d parameter");
            const d_b = K.decodeB64Url(d_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK d encoding");
            defer allocator.free(d_b);
            const ok = if (p256) (if (deriveEcPublic(EcdsaP256, P256, d_b)) |c| eq(u8, &c, sec1) else false) else (if (deriveEcPublic(EcdsaP384, P384, d_b)) |c| eq(u8, &c, sec1) else false);
            if (!ok) {
                return Sub.rejectDom("DataError", "JWK EC private key does not match public key");
            }
            var full_buf: [145]u8 = undefined;
            const full = full_buf[0 .. c_len + sec1.len];
            @memcpy(full[0..c_len], d_b);
            @memcpy(full[c_len..], sec1);
            return Sub.makeKeyProm(.private, algo, null, 0, ext, usages, full);
        }
        const bad_pub = if (ecdh) usages != 0 else (usages & ~K.USE_VERIFY) != 0;

        if (bad_pub) {
            return Sub.rejectDom("SyntaxError", "Invalid key usages for EC public key");
        }
        return Sub.makeKeyProm(.public, algo, null, 0, ext, usages, sec1);
    }

    pub fn importJwkX25519(jwk: V, ext: bool, usages: u16) V {
        if (checkJwkMeta(jwk, ext, usages)) |err_p| return err_p;
        const kty = K.objField(jwk, "kty");
        const crv = K.objField(jwk, "crv");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "OKP") or !crv.isStr() or !eq(u8, crv.asStr().bytes, "X25519"))
            return Sub.rejectDom("DataError", "Invalid X25519 JWK");
        const j_alg = K.objField(jwk, "alg");
        if (!j_alg.isUndef() and (!j_alg.isStr() or !eq(u8, j_alg.asStr().bytes, "X25519"))) {
            return Sub.rejectDom("DataError", "JWK alg mismatch");
        }
        const x_v = K.objField(jwk, "x");

        if (!x_v.isStr()) return Sub.rejectDom("DataError", "Missing JWK x parameter");
        const x_b = K.decodeB64Url(x_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK x encoding");
        defer allocator.free(x_b);
        if (x_b.len != 32) {
            return Sub.rejectDom("DataError", "Invalid X25519 public key length");
        }
        const d_v = K.objField(jwk, "d");
        if (!d_v.isUndef()) {
            if (usages == 0 or (usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) != 0) {
                return Sub.rejectDom("SyntaxError", "Invalid key usages for X25519 private key");
            }
            if (!d_v.isStr()) return Sub.rejectDom("DataError", "Invalid JWK d parameter");
            const d_b = K.decodeB64Url(d_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK d encoding");
            defer allocator.free(d_b);
            if (d_b.len != 32) {
                return Sub.rejectDom("DataError", "Invalid X25519 private key length");
            }
            const pub_check = X25519.recoverPublicKey(d_b[0..32].*) catch return Sub.rejectDom("DataError", "Invalid X25519 private key");
            if (!eq(u8, &pub_check, x_b)) {
                return Sub.rejectDom("DataError", "JWK public key does not match private key");
            }
            var full64: [64]u8 = undefined;
            @memcpy(full64[0..32], d_b);
            @memcpy(full64[32..64], x_b);
            return Sub.makeKeyProm(.private, .x25519, null, 0, ext, usages, &full64);
        }

        if (usages != 0) {
            return Sub.rejectDom("SyntaxError", "Invalid key usages for X25519 public key");
        }
        return Sub.makeKeyProm(.public, .x25519, null, 0, ext, 0, x_b);
    }

    pub fn subtleImportKey(fmt: []const u8, data_v: V, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16) V {
        const is_ec = kind != .x25519;
        const ecdh = isEcdh(kind);
        const algo: K.AlgoKind = if (!is_ec) .x25519 else blk: {
            const nc_v = K.objField(alg_v, "namedCurve");
            const base = (if (nc_v.isStr()) parseWebCurve(nc_v.asStr().bytes) else null) orelse return Sub.rejectDom("NotSupportedError", "Unsupported EC namedCurve");
            break :blk if (ecdh) (if (base == .ecdsa_p256) K.AlgoKind.ecdh_p256 else K.AlgoKind.ecdh_p384) else base;
        };
        if (eq(u8, fmt, "jwk")) return if (is_ec) importJwkEc(data_v, algo, ext, usages) else importJwkX25519(data_v, ext, usages);
        const bytes = BinaryViews.extractBytes(data_v) orelse return Sub.rejectType("keyData must be a BufferSource");
        const pub_ok = if (is_ec and !ecdh) (usages & ~K.USE_VERIFY) == 0 else usages == 0;
        const priv_ok = if (is_ec and !ecdh) (usages != 0 and (usages & ~K.USE_SIGN) == 0) else (usages != 0 and (usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) == 0);

        if (eq(u8, fmt, "raw")) {
            if (!pub_ok) {
                return Sub.rejectDom("SyntaxError", "Invalid key usages for raw public key");
            }
            if (!is_ec) {
                if (bytes.len != 32) {
                    return Sub.rejectDom("DataError", "X25519 raw public key must be 32 bytes");
                }
                return Sub.makeKeyProm(.public, .x25519, null, 0, ext, 0, bytes);
            }
            const sec1 = normalizeSec1(algo, bytes) orelse return Sub.rejectDom("DataError", "Invalid EC raw public key");
            defer allocator.free(sec1);
            return Sub.makeKeyProm(.public, algo, null, 0, ext, usages, sec1);
        }

        if (eq(u8, fmt, "spki")) {
            if (!pub_ok) return Sub.rejectDom("SyntaxError", "Invalid key usages for spki");
            const dec = decodeSpki(bytes) orelse return Sub.rejectDom("DataError", "Invalid spki key");
            defer allocator.free(dec.raw);
            if (isP256(dec.algo) != isP256(algo) or isP384(dec.algo) != isP384(algo) or (dec.algo == .x25519) != (algo == .x25519)) {
                return Sub.rejectDom("DataError", "Key algorithm mismatch");
            }
            return Sub.makeKeyProm(.public, algo, null, 0, ext, usages, dec.raw);
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (!priv_ok) return Sub.rejectDom("SyntaxError", "Invalid key usages for pkcs8");
            const dec = decodePkcs8(bytes) orelse return Sub.rejectDom("DataError", "Invalid pkcs8 key");
            defer allocator.free(dec.raw);
            if (isP256(dec.algo) != isP256(algo) or isP384(dec.algo) != isP384(algo) or (dec.algo == .x25519) != (algo == .x25519)) {
                return Sub.rejectDom("DataError", "Key algorithm mismatch");
            }
            return Sub.makeKeyProm(.private, algo, null, 0, ext, usages, dec.raw);
        }

        return Sub.rejectDom("NotSupportedError", "Unsupported key format");
    }

    pub fn subtleExportKey(fmt: []const u8, k: *const K) V {
        if (eq(u8, fmt, "raw")) {
            if (k.key_type != .public) {
                return Sub.rejectDom("InvalidAccessError", "raw export requires a public key");
            }
            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(u8, k.raw) catch @panic("out of memory")));
        }
        if (eq(u8, fmt, "spki")) {
            if (k.key_type != .public) {
                return Sub.rejectDom("InvalidAccessError", "spki requires a public key");
            }
            return Sub.resolveProm(Sub.makeArrayBuffer(encodeSpki(k.algo, k.raw)));
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (k.key_type != .private) {
                return Sub.rejectDom("InvalidAccessError", "pkcs8 requires a private key");
            }
            return Sub.resolveProm(Sub.makeArrayBuffer(encodePkcs8(k.algo, k.raw)));
        }
        if (!eq(u8, fmt, "jwk")) {
            return Sub.rejectDom("NotSupportedError", "Unsupported key export format");
        }

        if (k.algo == .x25519) {
            if (k.key_type == .public) {
                return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("X25519"), str("x"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
            }
            return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("X25519"), str("x"), BufferBuiltin.decodeBytes(k.raw[32..64], .base64url), str("d"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
        }
        const crv = if (isP256(k.algo)) "P-256" else "P-384";
        const c_len: usize = if (isP256(k.algo)) 32 else 48;
        const pub_s = if (k.key_type == .public) k.raw else pubFromPrivate(k.algo, k.raw);
        const x_v = BufferBuiltin.decodeBytes(pub_s[1 .. 1 + c_len], .base64url);
        const y_v = BufferBuiltin.decodeBytes(pub_s[1 + c_len .. 1 + 2 * c_len], .base64url);

        if (k.key_type == .public) {
            return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("EC"), str("crv"), str(crv), str("x"), x_v, str("y"), y_v, str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
        }
        return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("EC"), str("crv"), str(crv), str("x"), x_v, str("y"), y_v, str("d"), BufferBuiltin.decodeBytes(k.raw[0..c_len], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
    }

    pub fn subtleSignEc(alg_v: V, k: *const K, data: []const u8) V {
        if (k.key_type != .private or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) {
            return Sub.rejectDom("InvalidAccessError", "ECDSA sign requires an ECDSA private key");
        }
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid ECDSA hash");
        const sig = signEc(k.algo, h, k.raw, data, true) orelse return Sub.rejectDom("OperationError", "ECDSA signing failed");
        return Sub.resolveProm(Sub.makeArrayBuffer(sig));
    }

    pub fn subtleVerifyEc(alg_v: V, k: *const K, sig: []const u8, data: []const u8) V {
        if (k.key_type != .public or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) {
            return Sub.rejectDom("InvalidAccessError", "ECDSA verify requires an ECDSA public key");
        }
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid ECDSA hash");
        return Sub.resolveProm(boolean(verifyEc(k.algo, h, k.raw, sig, data, true)));
    }

    pub fn subtleDeriveX25519(alg_v: V, base_key: *const K, length_bits: usize, err_out: *?V) ?[]u8 {
        if (base_key.algo != .x25519 or base_key.key_type != .private or base_key.raw.len != 64)
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "X25519 derivation requires an X25519 private key"));
        const pub_k = Sub.getWebKey(K.objField(alg_v, "public")) orelse return Sub.failDerive(err_out, Sub.rejectType("X25519 public must be a CryptoKey"));
        if (pub_k.algo != .x25519 or pub_k.key_type != .public or pub_k.raw.len != 32)
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "X25519 public must be an X25519 public key"));
        if (length_bits > 256) {
            return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "X25519 derived length exceeds 256 bits"));
        }
        const shared = X25519.scalarmult(base_key.raw[0..32].*, pub_k.raw[0..32].*) catch return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "X25519 derivation failed"));
        const byte_len = (length_bits + 7) / 8;
        const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        if (byte_len > 0) {
            @memcpy(out, shared[0..byte_len]);
            const rem = length_bits % 8;
            if (rem != 0) {
                out[byte_len - 1] &= ~((@as(u8, 1) << @as(u3, @intCast(8 - rem))) - 1);
            }
        }
        return out;
    }
};
