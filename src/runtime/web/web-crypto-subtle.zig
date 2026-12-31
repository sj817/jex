// Native WebCrypto SubtleCrypto implementation (digest, key mgmt, HMAC, Ed25519, EC, RSA, AES, KDF).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoEc = _zls.NodeCryptoEc;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoSubtle = struct {
    const eq = std.mem.eql;
    const K = CryptoKeyObj;

    fn resolveProm(v: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.asCol(), v);
        return p;
    }
    fn rejectProm(err: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.asCol(), err);
        return p;
    }
    fn rejectDom(name: []const u8, msg: []const u8) V {
        const code: f64 = if (eq(u8, name, "NotSupportedError")) 9 else if (eq(u8, name, "SyntaxError")) 12 else if (eq(u8, name, "InvalidAccessError")) 15 else 0;
        return rejectProm(RtHelpers.makeDomError(name, msg, code));
    }
    fn rejectType(msg: []const u8) V {
        return rejectProm(Flow.makeNamedError("TypeError", str(msg)));
    }
    fn makeArrayBuffer(bytes: []u8) V {
        return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(bytes)));
    }
    fn makeKeyProm(kt: K.KeyType, algo: K.AlgoKind, h: ?CryptoHasher.Algo, bits: u16, ext: bool, usages: u16, raw: []const u8) V {
        return resolveProm(Collection.makeCryptoKey(K.create(true, kt, algo, h, bits, ext, usages, raw)));
    }
    fn getWebKey(v: V) ?*const K {
        if (!v.isCol() or v.asCol().kind != .crypto_key) return null;
        const k = v.asCol().data.crypto_key.?;
        return if (k.is_web_key) k else null;
    }
    const aes_usages: u16 = K.USE_ENCRYPT | K.USE_DECRYPT | K.USE_WRAP_KEY | K.USE_UNWRAP_KEY;
    fn parseAesBits(alg_v: V) ?u16 {
        const lv = K.objField(alg_v, "length");
        return if (lv.isNum() and lv.asNum() == 128.0) 128 else if (lv.isNum() and lv.asNum() == 192.0) 192 else if (lv.isNum() and lv.asNum() == 256.0) 256 else null;
    }
    fn parseHmacBitLen(alg_v: V, h: CryptoHasher.Algo) ?usize {
        const lv = K.objField(alg_v, "length");
        if (lv.isUndef()) return if (h == .sha384 or h == .sha512) 1024 else 512;
        if (!lv.isNum() or !std.math.isFinite(lv.asNum()) or @trunc(lv.asNum()) != lv.asNum()) return null;
        if (lv.asNum() < 8.0 or lv.asNum() > @as(f64, @floatFromInt(NodeCrypto.max_bytes * 8))) return null;
        const bits: usize = @intFromFloat(lv.asNum());
        return if (bits % 8 == 0) bits else null;
    }
    fn failDerive(err_out: *?V, prom: V) ?[]u8 {
        err_out.* = prom;
        return null;
    }

    fn digest(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const algo = K.parseWebHash(Builtins.arg(args, 0)) orelse return rejectDom("NotSupportedError", "Unrecognized digest algorithm");
        const data = BinaryViews.extractBytes(Builtins.arg(args, 1)) orelse return rejectType("The \"data\" argument must be a BufferSource");
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(data);
        var buf: [64]u8 = undefined;
        const len = hasher.finalizeInto(&buf);
        return resolveProm(makeArrayBuffer(allocator.dupe(u8, buf[0..len]) catch @panic("out of memory")));
    }

    fn generateKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const ext = Builtins.arg(args, 1).truthy();
        const usages = K.parseUsages(Builtins.arg(args, 2)) orelse return rejectType("Invalid keyUsages");
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| return WebCryptoExtra.rsaGenerateKey(alg_v, rk, ext, usages);
        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom("NotSupportedError", "Unrecognized algorithm");
        switch (kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return rejectDom("NotSupportedError", "Invalid HMAC hash");
                const bits = parseHmacBitLen(alg_v, h) orelse return rejectDom("OperationError", "Invalid HMAC length");
                const raw = allocator.alloc(u8, bits / 8) catch @panic("out of memory");
                defer allocator.free(raw);
                NodeCrypto.fillRandom(raw);
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, raw);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) return rejectDom("SyntaxError", "Invalid key usages for AES");
                const bits = parseAesBits(alg_v) orelse return rejectDom("OperationError", "AES key length must be 128, 192, or 256");
                var raw: [32]u8 = undefined;
                NodeCrypto.fillRandom(raw[0 .. bits / 8]);
                return makeKeyProm(.secret, kind, null, bits, ext, usages, raw[0 .. bits / 8]);
            },
            .ed25519 => {
                if ((usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0 or (usages & K.USE_SIGN) == 0)
                    return rejectDom("SyntaxError", "Invalid key usages for Ed25519");
                const pair = NodeCryptoAsym.ed25519Generate();
                const pub_k = Collection.makeCryptoKey(K.create(true, .public, .ed25519, null, 0, true, usages & K.USE_VERIFY, &pair.pub32));
                const priv_k = Collection.makeCryptoKey(K.create(true, .private, .ed25519, null, 0, ext, usages & K.USE_SIGN, &pair.full64));
                return resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
            },
            .ecdsa_p256, .ecdsa_p384 => return NodeCryptoEc.subtleGenerateKey(alg_v, true, ext, usages),
            .ecdh_p256, .ecdh_p384 => {
                const nc_v = K.objField(alg_v, "namedCurve");
                if (!nc_v.isStr()) return rejectDom("NotSupportedError", "Unsupported ECDH namedCurve");
                return WebCryptoExtra.ecdhGenerateKey(nc_v.asStr().bytes, ext, usages);
            },
            .x25519 => return NodeCryptoEc.subtleGenerateKey(alg_v, false, ext, usages),
            .hkdf, .pbkdf2, .ml_kem_512, .ml_kem_768, .ml_kem_1024, .rsa, .rsa_pss => return rejectDom("NotSupportedError", "generateKey is not supported for this algorithm"),
        }
    }

    fn importRaw(bytes: []const u8, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16, jwk_alg: V) V {
        switch (kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                if (bytes.len == 0) return rejectDom("DataError", "HMAC key must not be empty");
                const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return rejectDom("NotSupportedError", "Invalid HMAC hash");
                const lv = K.objField(alg_v, "length");
                if (!lv.isUndef() and (!lv.isNum() or lv.asNum() != @as(f64, @floatFromInt(bytes.len * 8))))
                    return rejectDom("DataError", "HMAC key length mismatch");
                if (!jwk_alg.isUndef() and (!jwk_alg.isStr() or !eq(u8, jwk_alg.asStr().bytes, K.jwkAlgName(.hmac, h, 0) orelse "")))
                    return rejectDom("DataError", "JWK alg mismatch");
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, bytes);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) return rejectDom("SyntaxError", "Invalid key usages for AES");
                if (bytes.len != 16 and bytes.len != 24 and bytes.len != 32) return rejectDom("DataError", "AES key must be 128, 192, or 256 bits");
                const bits: u16 = @intCast(bytes.len * 8);
                if (!jwk_alg.isUndef() and (!jwk_alg.isStr() or !eq(u8, jwk_alg.asStr().bytes, K.jwkAlgName(kind, null, bits) orelse "")))
                    return rejectDom("DataError", "JWK alg mismatch");
                return makeKeyProm(.secret, kind, null, bits, ext, usages, bytes);
            },
            .hkdf, .pbkdf2 => {
                if (ext) return rejectDom("SyntaxError", "Key cannot be extractable");
                if (usages == 0 or (usages & ~(K.USE_DERIVE_BITS | K.USE_DERIVE_KEY)) != 0) return rejectDom("SyntaxError", "Invalid key usages for KDF");
                return makeKeyProm(.secret, kind, null, 0, false, usages, bytes);
            },
            .ed25519 => {
                if ((usages & ~K.USE_VERIFY) != 0) return rejectDom("SyntaxError", "Invalid key usages for Ed25519 public key");
                if (bytes.len != 32) return rejectDom("DataError", "Ed25519 raw public key must be 32 bytes");
                return makeKeyProm(.public, .ed25519, null, 0, ext, usages, bytes);
            },
            .ecdsa_p256, .ecdsa_p384, .ecdh_p256, .ecdh_p384, .x25519, .ml_kem_512, .ml_kem_768, .ml_kem_1024, .rsa, .rsa_pss => unreachable,
        }
    }

    fn importJwkEd25519(jwk: V, ext: bool, usages: u16) V {
        const kty = K.objField(jwk, "kty");
        const crv = K.objField(jwk, "crv");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "OKP") or !crv.isStr() or !eq(u8, crv.asStr().bytes, "Ed25519"))
            return rejectDom("DataError", "Invalid Ed25519 JWK");
        const j_alg = K.objField(jwk, "alg");
        if (!j_alg.isUndef() and (!j_alg.isStr() or (!eq(u8, j_alg.asStr().bytes, "Ed25519") and !eq(u8, j_alg.asStr().bytes, "EdDSA"))))
            return rejectDom("DataError", "JWK alg mismatch");
        const x_v = K.objField(jwk, "x");
        if (!x_v.isStr()) return rejectDom("DataError", "Missing JWK x parameter");
        const x_bytes = K.decodeB64Url(x_v.asStr().bytes) orelse return rejectDom("DataError", "Invalid JWK x encoding");
        defer allocator.free(x_bytes);
        if (x_bytes.len != 32) return rejectDom("DataError", "Invalid Ed25519 public key length");
        const d_v = K.objField(jwk, "d");
        if (!d_v.isUndef()) {
            if (usages == 0 or (usages & ~K.USE_SIGN) != 0) return rejectDom("SyntaxError", "Invalid key usages for Ed25519 private key");
            if (!d_v.isStr()) return rejectDom("DataError", "Invalid JWK d parameter");
            const d_bytes = K.decodeB64Url(d_v.asStr().bytes) orelse return rejectDom("DataError", "Invalid JWK d encoding");
            defer allocator.free(d_bytes);
            if (d_bytes.len != 32) return rejectDom("DataError", "Invalid Ed25519 private key length");
            const kp = std.crypto.sign.Ed25519.KeyPair.generateDeterministic(d_bytes[0..32].*) catch return rejectDom("DataError", "Invalid Ed25519 seed");
            const pub_check = kp.public_key.toBytes();
            if (!eq(u8, &pub_check, x_bytes)) return rejectDom("DataError", "JWK public key does not match private key");
            const full64 = kp.secret_key.toBytes();
            return makeKeyProm(.private, .ed25519, null, 0, ext, usages, &full64);
        }
        if ((usages & ~K.USE_VERIFY) != 0) return rejectDom("SyntaxError", "Invalid key usages for Ed25519 public key");
        return makeKeyProm(.public, .ed25519, null, 0, ext, usages, x_bytes);
    }

    fn importJwk(jwk: V, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16) V {
        if (!jwk.isCol() or jwk.asCol().kind != .object) return rejectType("JWK keyData must be an object");
        const j_ext = K.objField(jwk, "ext");
        if (j_ext.isBool() and !j_ext.asBool() and ext) return rejectDom("DataError", "JWK is not extractable");
        const ops_v = K.objField(jwk, "key_ops");
        if (!ops_v.isUndef()) {
            const ops = K.parseUsages(ops_v) orelse return rejectDom("DataError", "Invalid JWK key_ops");
            if ((usages & ~ops) != 0) return rejectDom("DataError", "Requested usages exceed JWK key_ops");
        }
        if (kind == .ed25519) return importJwkEd25519(jwk, ext, usages);
        if (kind == .hkdf or kind == .pbkdf2) return rejectDom("NotSupportedError", "JWK not supported for KDF");
        const kty = K.objField(jwk, "kty");
        const k_v = K.objField(jwk, "k");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "oct") or !k_v.isStr()) return rejectDom("DataError", "Invalid symmetric JWK");
        const raw = K.decodeB64Url(k_v.asStr().bytes) orelse return rejectDom("DataError", "Invalid JWK k encoding");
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
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| return WebCryptoExtra.rsaImportKey(fmt_v.asStr().bytes, data_v, alg_v, rk, ext, usages);
        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom("NotSupportedError", "Unrecognized algorithm");
        const fmt = fmt_v.asStr().bytes;
        if (NodeCryptoEc.isEcOrX25519(kind)) return NodeCryptoEc.subtleImportKey(fmt, data_v, alg_v, kind, ext, usages);
        if (eq(u8, fmt, "jwk")) return importJwk(data_v, alg_v, kind, ext, usages);
        const bytes = BinaryViews.extractBytes(data_v) orelse return rejectType("keyData must be a BufferSource");
        if (eq(u8, fmt, "raw")) return importRaw(bytes, alg_v, kind, ext, usages, .undef);
        if (eq(u8, fmt, "spki")) {
            if (kind != .ed25519) return rejectDom("NotSupportedError", "spki only supported for Ed25519");
            if ((usages & ~K.USE_VERIFY) != 0) return rejectDom("SyntaxError", "Invalid key usages for spki");
            const pub32 = NodeCryptoAsym.decodeEd25519Spki(bytes) orelse return rejectDom("DataError", "Invalid Ed25519 spki key");
            return makeKeyProm(.public, .ed25519, null, 0, ext, usages, &pub32);
        }
        if (eq(u8, fmt, "pkcs8")) {
            if (kind != .ed25519) return rejectDom("NotSupportedError", "pkcs8 only supported for Ed25519");
            if (usages == 0 or (usages & ~K.USE_SIGN) != 0) return rejectDom("SyntaxError", "Invalid key usages for pkcs8");
            const full64 = NodeCryptoAsym.decodeEd25519Pkcs8(bytes) orelse return rejectDom("DataError", "Invalid Ed25519 pkcs8 key");
            return makeKeyProm(.private, .ed25519, null, 0, ext, usages, &full64);
        }
        return rejectDom("NotSupportedError", "Unsupported key format");
    }

    fn exportJwk(k: *const K) V {
        const alg_s = K.jwkAlgName(k.algo, k.hash_algo, k.aes_bits) orelse return rejectDom("NotSupportedError", "JWK export not supported");
        if (k.algo == .ed25519) {
            if (k.key_type == .public) {
                return resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("Ed25519"), str("alg"), str(alg_s), str("x"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages) }));
            }
            return resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("Ed25519"), str("alg"), str(alg_s), str("x"), BufferBuiltin.decodeBytes(k.raw[32..64], .base64url), str("d"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages) }));
        }
        return resolveProm(Collection.make(false, &.{ str("kty"), str("oct"), str("k"), BufferBuiltin.decodeBytes(k.raw, .base64url), str("alg"), str(alg_s), str("ext"), boolean(k.extractable), str("key_ops"), NodeCryptoAsym.makeUsagesArray(k.usages) }));
    }

    fn exportKey(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const fmt_v = Builtins.arg(args, 0);
        if (!fmt_v.isStr()) return rejectType("The \"format\" argument must be a string");
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"key\" argument must be a CryptoKey");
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
            if (k.algo != .ed25519 or k.key_type != .public) return rejectDom("InvalidAccessError", "spki requires a public Ed25519 key");
            return resolveProm(makeArrayBuffer(NodeCryptoAsym.encodeEd25519Spki(k.raw[0..32].*)));
        }
        if (eq(u8, fmt, "pkcs8")) {
            if (k.algo != .ed25519 or k.key_type != .private) return rejectDom("InvalidAccessError", "pkcs8 requires a private Ed25519 key");
            return resolveProm(makeArrayBuffer(NodeCryptoAsym.encodeEd25519Pkcs8(k.raw[0..32].*)));
        }
        return rejectDom("NotSupportedError", "Unsupported key export format");
    }

    fn computeHmac(algo: CryptoHasher.Algo, key_bytes: []const u8, data: []const u8, out: *[64]u8) usize {
        const h = CryptoHasher.initHmac(algo, key_bytes);
        defer h.deinit();
        h.updateBytes(data);
        return h.finalizeInto(out);
    }

    fn sign(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| return WebCryptoExtra.rsaSign(alg_v, rk, Builtins.arg(args, 1), Builtins.arg(args, 2));
        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom("NotSupportedError", "Unrecognized sign algorithm");
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"key\" argument must be a CryptoKey");
        const is_ec = kind == .ecdsa_p256;
        const alg_ok = if (is_ec) (k.algo == .ecdsa_p256 or k.algo == .ecdsa_p384) else k.algo == kind;
        if (!alg_ok or (k.usages & K.USE_SIGN) == 0) return rejectDom("InvalidAccessError", "Key does not support sign");
        const data = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse return rejectType("data must be a BufferSource");
        if (kind == .hmac) {
            var mac: [64]u8 = undefined;
            const len = computeHmac(k.hash_algo.?, k.raw, data, &mac);
            return resolveProm(makeArrayBuffer(allocator.dupe(u8, mac[0..len]) catch @panic("out of memory")));
        }
        if (kind == .ed25519) {
            if (k.key_type != .private or k.raw.len != 64) return rejectDom("InvalidAccessError", "Ed25519 sign requires a private key");
            const sig = NodeCryptoAsym.ed25519Sign(k.raw[0..64].*, data) orelse return rejectDom("OperationError", "Ed25519 signing failed");
            return resolveProm(makeArrayBuffer(allocator.dupe(u8, &sig) catch @panic("out of memory")));
        }
        if (is_ec) return NodeCryptoEc.subtleSignEc(alg_v, k, data);
        return rejectDom("NotSupportedError", "Algorithm does not support sign");
    }

    fn verify(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| return WebCryptoExtra.rsaVerify(alg_v, rk, Builtins.arg(args, 1), Builtins.arg(args, 2), Builtins.arg(args, 3));
        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom("NotSupportedError", "Unrecognized verify algorithm");
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"key\" argument must be a CryptoKey");
        const is_ec = kind == .ecdsa_p256;
        const alg_ok = if (is_ec) (k.algo == .ecdsa_p256 or k.algo == .ecdsa_p384) else k.algo == kind;
        if (!alg_ok or (k.usages & K.USE_VERIFY) == 0) return rejectDom("InvalidAccessError", "Key does not support verify");
        const sig = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse return rejectType("signature must be a BufferSource");
        const data = BinaryViews.extractBytes(Builtins.arg(args, 3)) orelse return rejectType("data must be a BufferSource");
        if (kind == .hmac) {
            var mac: [64]u8 = undefined;
            const len = computeHmac(k.hash_algo.?, k.raw, data, &mac);
            return resolveProm(boolean(sig.len == len and std.crypto.timing_safe.compare(u8, mac[0..len], sig, .big) == .eq));
        }
        if (kind == .ed25519) {
            if (k.key_type != .public or k.raw.len != 32) return rejectDom("InvalidAccessError", "Ed25519 verify requires a public key");
            return resolveProm(boolean(NodeCryptoAsym.ed25519Verify(k.raw[0..32].*, sig, data)));
        }
        if (is_ec) return NodeCryptoEc.subtleVerifyEc(alg_v, k, sig, data);
        return rejectDom("NotSupportedError", "Algorithm does not support verify");
    }

    fn incCtrBits(ctr: *[16]u8, bits: u8) void {
        const val = std.mem.readInt(u128, ctr, .big);
        const next: u128 = if (bits == 128) val +% 1 else blk: {
            const mask: u128 = (@as(u128, 1) << @as(u7, @intCast(bits))) - 1;
            break :blk (val & ~mask) | ((val +% 1) & mask);
        };
        std.mem.writeInt(u128, ctr, next, .big);
    }

    fn cryptGcm(alg_v: V, k: *const K, data: []const u8, comptime is_dec: bool) V {
        const iv = BinaryViews.extractBytes(K.objField(alg_v, "iv")) orelse return rejectType("AES-GCM iv must be a BufferSource");
        if (iv.len == 0 or iv.len > 65536) return rejectDom("OperationError", "Invalid AES-GCM IV length");
        const aad_v = K.objField(alg_v, "additionalData");
        const aad: []const u8 = if (aad_v.isUndef()) &.{} else BinaryViews.extractBytes(aad_v) orelse return rejectType("AES-GCM additionalData must be a BufferSource");
        const tl_v = K.objField(alg_v, "tagLength");
        const tag_bits: usize = if (tl_v.isUndef()) 128 else blk: {
            if (!tl_v.isNum()) return rejectType("AES-GCM tagLength must be a number");
            const x = tl_v.asNum();
            if (x == 32 or x == 64 or x == 96 or x == 104 or x == 112 or x == 120 or x == 128) break :blk @intFromFloat(x);
            return rejectDom("OperationError", "Invalid AES-GCM tagLength");
        };
        const tag_len = tag_bits / 8;
        const gcm_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128) .aes_128_gcm else if (k.aes_bits == 192) .aes_192_gcm else .aes_256_gcm;
        const c = CryptoCipherObj.init(gcm_alg, is_dec, k.raw, iv, tag_len, true);
        defer c.deinit();
        if (aad.len > 0) {
            c.aead.gcm.ghash.update(aad);
            c.aad_len += aad.len;
        }
        if (!is_dec) {
            const ct = c.updateBytes(data);
            defer allocator.free(ct);
            const tag = c.finalizeAeadTag();
            const out = allocator.alloc(u8, ct.len + tag_len) catch @panic("out of memory");
            @memcpy(out[0..ct.len], ct);
            @memcpy(out[ct.len..], tag[0..tag_len]);
            return resolveProm(makeArrayBuffer(out));
        }
        if (data.len < tag_len) return rejectDom("OperationError", "AES-GCM ciphertext too short");
        const ct_len = data.len - tag_len;
        const pt = c.updateBytes(data[0..ct_len]);
        const computed = c.finalizeAeadTag();
        var given: [16]u8 = @splat(0);
        @memcpy(given[0..tag_len], data[ct_len..]);
        if (!NodeCryptoCipher.tagsEqual(computed, given, tag_len)) {
            allocator.free(pt);
            return rejectDom("OperationError", "AES-GCM authentication failed");
        }
        return resolveProm(makeArrayBuffer(pt));
    }

    fn cryptCbc(alg_v: V, k: *const K, data: []const u8, comptime is_dec: bool) V {
        const iv = BinaryViews.extractBytes(K.objField(alg_v, "iv")) orelse return rejectType("AES-CBC iv must be a BufferSource");
        if (iv.len != 16) return rejectDom("OperationError", "AES-CBC iv must be 16 bytes");
        const cbc_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128) .aes_128_cbc else if (k.aes_bits == 192) .aes_192_cbc else .aes_256_cbc;
        const c = CryptoCipherObj.init(cbc_alg, is_dec, k.raw, iv, 0, false);
        defer c.deinit();
        if (!is_dec) {
            const body = c.updateBytes(data);
            defer allocator.free(body);
            const pad: u8 = @intCast(16 - c.block_len);
            @memset(c.block_buf[c.block_len..16], pad);
            var tail: [16]u8 = undefined;
            c.processBlock(&tail, &c.block_buf);
            const out = allocator.alloc(u8, body.len + 16) catch @panic("out of memory");
            @memcpy(out[0..body.len], body);
            @memcpy(out[body.len..], &tail);
            return resolveProm(makeArrayBuffer(out));
        }
        if (data.len == 0 or data.len % 16 != 0) return rejectDom("OperationError", "Invalid AES-CBC ciphertext length");
        const body = c.updateBytes(data);
        defer allocator.free(body);
        var plain: [16]u8 = undefined;
        c.processBlock(&plain, &c.block_buf);
        const pad = plain[15];
        if (pad == 0 or pad > 16) return rejectDom("OperationError", "AES-CBC bad padding");
        for (plain[16 - pad .. 16]) |b| if (b != pad) return rejectDom("OperationError", "AES-CBC bad padding");
        const keep = 16 - pad;
        const out = allocator.alloc(u8, body.len + keep) catch @panic("out of memory");
        @memcpy(out[0..body.len], body);
        @memcpy(out[body.len..], plain[0..keep]);
        return resolveProm(makeArrayBuffer(out));
    }

    fn cryptCtr(alg_v: V, k: *const K, data: []const u8) V {
        const counter = BinaryViews.extractBytes(K.objField(alg_v, "counter")) orelse return rejectType("AES-CTR counter must be a BufferSource");
        if (counter.len != 16) return rejectDom("OperationError", "AES-CTR counter must be 16 bytes");
        const lv = K.objField(alg_v, "length");
        if (!lv.isNum()) return rejectType("AES-CTR length must be a number");
        if (!std.math.isFinite(lv.asNum()) or @trunc(lv.asNum()) != lv.asNum() or lv.asNum() < 1.0 or lv.asNum() > 128.0)
            return rejectDom("OperationError", "AES-CTR length must be between 1 and 128");
        const bits: u8 = @intFromFloat(lv.asNum());
        const blocks: u128 = (@as(u128, data.len) + 15) / 16;
        if (bits < 128 and blocks > (@as(u128, 1) << @as(u7, @intCast(bits))))
            return rejectDom("OperationError", "AES-CTR counter length too short for data");
        const ctr_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128) .aes_128_ctr else if (k.aes_bits == 192) .aes_192_ctr else .aes_256_ctr;
        const c = CryptoCipherObj.init(ctr_alg, false, k.raw, counter, 0, false);
        defer c.deinit();
        var ctr: [16]u8 = counter[0..16].*;
        const out = allocator.alloc(u8, data.len) catch @panic("out of memory");
        var pos: usize = 0;
        while (pos < data.len) {
            var ks: [16]u8 = undefined;
            c.aesBlock(&ks, &ctr);
            incCtrBits(&ctr, bits);
            const chunk = @min(16, data.len - pos);
            for (0..chunk) |j| out[pos + j] = data[pos + j] ^ ks[j];
            pos += chunk;
        }
        return resolveProm(makeArrayBuffer(out));
    }

    fn cryptAes(args: []const V, comptime is_dec: bool) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| return WebCryptoExtra.rsaCrypt(alg_v, rk, Builtins.arg(args, 1), Builtins.arg(args, 2), is_dec);
        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom("NotSupportedError", "Unrecognized cipher algorithm");
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"key\" argument must be a CryptoKey");
        const req = if (is_dec) K.USE_DECRYPT else K.USE_ENCRYPT;
        if (k.algo != kind or (k.usages & req) == 0) return rejectDom("InvalidAccessError", "Key does not support this cipher operation");
        const data = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse return rejectType("data must be a BufferSource");
        return switch (kind) {
            .aes_gcm => cryptGcm(alg_v, k, data, is_dec),
            .aes_cbc => cryptCbc(alg_v, k, data, is_dec),
            .aes_ctr => cryptCtr(alg_v, k, data),
            else => rejectDom("NotSupportedError", "Algorithm does not support encrypt/decrypt"),
        };
    }

    fn encrypt(args: []const V) V {
        return cryptAes(args, false);
    }
    fn decrypt(args: []const V) V {
        return cryptAes(args, true);
    }

    fn runHkdf(algo: CryptoHasher.Algo, ikm: []const u8, salt: []const u8, info: []const u8, byte_len: usize) ?[]u8 {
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
        const kind = K.parseAlgoKind(alg_v) orelse return failDerive(err_out, rejectDom("NotSupportedError", "Unrecognized derivation algorithm"));
        if (kind == .x25519) return NodeCryptoEc.subtleDeriveX25519(alg_v, base_key, length_bits, err_out);
        if (kind == .ecdh_p256) {
            const pub_k = getWebKey(K.objField(alg_v, "public")) orelse return failDerive(err_out, rejectType("ECDH public must be a CryptoKey"));
            return WebCryptoExtra.ecdhDeriveRaw(base_key, pub_k, length_bits, err_out);
        }
        if (kind != .hkdf and kind != .pbkdf2) return failDerive(err_out, rejectDom("NotSupportedError", "Algorithm does not support derivation"));
        if (base_key.algo != kind) return failDerive(err_out, rejectDom("InvalidAccessError", "Key algorithm does not match derivation algorithm"));
        if (length_bits % 8 != 0) return failDerive(err_out, rejectDom("OperationError", "Derived length must be a multiple of 8 bits"));
        const byte_len = length_bits / 8;
        const hash_algo = K.parseWebHash(K.objField(alg_v, "hash")) orelse return failDerive(err_out, rejectDom("NotSupportedError", "Invalid KDF hash"));
        const salt = BinaryViews.extractBytes(K.objField(alg_v, "salt")) orelse return failDerive(err_out, rejectType("KDF salt must be a BufferSource"));
        if (kind == .hkdf) {
            const info = BinaryViews.extractBytes(K.objField(alg_v, "info")) orelse return failDerive(err_out, rejectType("HKDF info must be a BufferSource"));
            return runHkdf(hash_algo, base_key.raw, salt, info, byte_len) orelse failDerive(err_out, rejectDom("OperationError", "HKDF derived length too large"));
        }
        const it_v = K.objField(alg_v, "iterations");
        if (!it_v.isNum()) return failDerive(err_out, rejectType("PBKDF2 iterations must be a number"));
        if (!std.math.isFinite(it_v.asNum()) or @trunc(it_v.asNum()) != it_v.asNum() or it_v.asNum() < 1.0 or it_v.asNum() > 2147483647.0)
            return failDerive(err_out, rejectDom("OperationError", "PBKDF2 iterations must be a positive integer"));
        if (byte_len > NodeCrypto.max_bytes) return failDerive(err_out, rejectDom("OperationError", "PBKDF2 derived length too large"));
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
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"baseKey\" argument must be a CryptoKey");
        if ((k.usages & K.USE_DERIVE_BITS) == 0) return rejectDom("InvalidAccessError", "Key does not support deriveBits");
        const len_v = Builtins.arg(args, 2);
        const alg_kind = K.parseAlgoKind(alg_v);
        const bits: usize = if ((len_v.isNil() or len_v.isUndef()) and (alg_kind == .x25519 or alg_kind == .ecdh_p256))
            (if (k.algo == .ecdh_p384) 384 else 256)
        else blk: {
            if (!len_v.isNum() or !std.math.isFinite(len_v.asNum()) or @trunc(len_v.asNum()) != len_v.asNum() or len_v.asNum() < 0.0 or len_v.asNum() > @as(f64, @floatFromInt(NodeCrypto.max_bytes * 8)))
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
        const k = getWebKey(Builtins.arg(args, 1)) orelse return rejectType("The \"baseKey\" argument must be a CryptoKey");
        if ((k.usages & K.USE_DERIVE_KEY) == 0) return rejectDom("InvalidAccessError", "Key does not support deriveKey");
        const target_v = Builtins.arg(args, 2);
        const ext = Builtins.arg(args, 3).truthy();
        const usages = K.parseUsages(Builtins.arg(args, 4)) orelse return rejectType("Invalid keyUsages");
        const target_kind = K.parseAlgoKind(target_v) orelse return rejectDom("NotSupportedError", "Unrecognized derived key algorithm");
        var err_p: ?V = null;
        switch (target_kind) {
            .hmac => {
                if (usages == 0 or (usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0) return rejectDom("SyntaxError", "Invalid key usages for HMAC");
                const h = K.parseWebHash(K.objField(target_v, "hash")) orelse return rejectDom("NotSupportedError", "Invalid HMAC hash");
                const bits = parseHmacBitLen(target_v, h) orelse return rejectDom("OperationError", "Invalid HMAC length");
                const raw = deriveRawBytes(alg_v, k, bits, &err_p) orelse return err_p.?;
                defer allocator.free(raw);
                return makeKeyProm(.secret, .hmac, h, 0, ext, usages, raw);
            },
            .aes_gcm, .aes_cbc, .aes_ctr => {
                if (usages == 0 or (usages & ~aes_usages) != 0) return rejectDom("SyntaxError", "Invalid key usages for AES");
                const bits = parseAesBits(target_v) orelse return rejectDom("OperationError", "AES key length must be 128, 192, or 256");
                const raw = deriveRawBytes(alg_v, k, bits, &err_p) orelse return err_p.?;
                defer allocator.free(raw);
                return makeKeyProm(.secret, target_kind, null, bits, ext, usages, raw);
            },
            else => return rejectDom("NotSupportedError", "Derived key algorithm not supported"),
        }
    }
};
