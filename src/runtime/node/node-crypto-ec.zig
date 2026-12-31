// Native ECDSA (P-256/P-384) and X25519 codecs, signing/verification, ECDH, and WebCrypto helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const String = _zls.String;
const V = _zls.V;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeCryptoEc = struct {
    const eq = std.mem.eql;
    const K = CryptoKeyObj;
    const Asym = NodeCryptoAsym;
    const Sub = WebCryptoSubtle;
    const X25519 = std.crypto.dh.X25519;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;
    const EcdsaP256 = std.crypto.sign.ecdsa.Ecdsa(P256, std.crypto.hash.sha2.Sha256);
    const EcdsaP384 = std.crypto.sign.ecdsa.Ecdsa(P384, std.crypto.hash.sha2.Sha384);

    const DecodedKey = struct { algo: K.AlgoKind, raw: []u8 };
    const Tlv = struct { tag: u8, val: []const u8, rest: []const u8 };

    const alg_p256 = [_]u8{ 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07 };
    const alg_p384 = [_]u8{ 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22 };
    const alg_x25519 = [_]u8{ 0x06, 0x03, 0x2b, 0x65, 0x6e };
    const p256_spki_prefix = [_]u8{ 0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00 };
    const p384_spki_prefix = [_]u8{ 0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00 };
    const x25519_spki_prefix = [_]u8{ 0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x03, 0x21, 0x00 };
    const p256_pkcs8_prefix = [_]u8{ 0x30, 0x81, 0x87, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x6d, 0x30, 0x6b, 0x02, 0x01, 0x01, 0x04, 0x20 };
    const p256_pkcs8_mid = [_]u8{ 0xa1, 0x44, 0x03, 0x42, 0x00 };
    const p384_pkcs8_prefix = [_]u8{ 0x30, 0x81, 0xb6, 0x02, 0x01, 0x00, 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22, 0x04, 0x81, 0x9e, 0x30, 0x81, 0x9b, 0x02, 0x01, 0x01, 0x04, 0x30 };
    const p384_pkcs8_mid = [_]u8{ 0xa1, 0x64, 0x03, 0x62, 0x00 };
    const x25519_pkcs8_prefix = [_]u8{ 0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x04, 0x22, 0x04, 0x20 };

    fn readTlv(data: []const u8) ?Tlv {
        if (data.len < 2) return null;
        const b1 = data[1];
        var len: usize = 0;
        var off: usize = 2;
        if (b1 < 0x80) {
            len = b1;
        } else {
            const n = b1 & 0x7f;
            if (n == 0 or n > 2 or off + n > data.len) return null;
            for (0..n) |i| len = (len << 8) | data[off + i];
            if ((n == 1 and len < 0x80) or (n == 2 and len < 0x100)) return null;
            off += n;
        }
        if (off + len > data.len) return null;
        return .{ .tag = data[0], .val = data[off .. off + len], .rest = data[off + len ..] };
    }
    fn expectTag(data: []const u8, tag: u8) ?Tlv {
        const t = readTlv(data) orelse return null;
        return if (t.tag == tag) t else null;
    }
    fn parseNamedCurve(s: []const u8) ?K.AlgoKind {
        if (eq(u8, s, "P-256") or eq(u8, s, "prime256v1") or eq(u8, s, "secp256r1")) return .ecdsa_p256;
        if (eq(u8, s, "P-384") or eq(u8, s, "secp384r1")) return .ecdsa_p384;
        return null;
    }
    fn parseWebCurve(s: []const u8) ?K.AlgoKind {
        return if (eq(u8, s, "P-256")) .ecdsa_p256 else if (eq(u8, s, "P-384")) .ecdsa_p384 else null;
    }
    fn isP256(algo: K.AlgoKind) bool {
        return algo == .ecdsa_p256 or algo == .ecdh_p256;
    }
    fn isP384(algo: K.AlgoKind) bool {
        return algo == .ecdsa_p384 or algo == .ecdh_p384;
    }
    fn isEcdh(algo: K.AlgoKind) bool {
        return algo == .ecdh_p256 or algo == .ecdh_p384;
    }
    fn isEcOrX25519(algo: K.AlgoKind) bool {
        return isP256(algo) or isP384(algo) or algo == .x25519;
    }
    fn pubFromPrivate(algo: K.AlgoKind, raw: []const u8) []const u8 {
        return switch (algo) {
            .ecdsa_p256, .ecdh_p256 => raw[32..97],
            .ecdsa_p384, .ecdh_p384 => raw[48..145],
            .x25519, .ed25519 => raw[32..64],
            else => &.{},
        };
    }
    fn nodeAsymKeyType(algo: K.AlgoKind) ?[]const u8 {
        return switch (algo) {
            .ed25519 => "ed25519",
            .ecdsa_p256, .ecdsa_p384, .ecdh_p256, .ecdh_p384 => "ec",
            .x25519 => "x25519",
            .ml_kem_512 => "ml-kem-512",
            .ml_kem_768 => "ml-kem-768",
            .ml_kem_1024 => "ml-kem-1024",
            else => null,
        };
    }
    fn nodeAsymKeyDetails(k: *const K) V {
        return switch (k.algo) {
            .ecdsa_p256, .ecdh_p256 => Collection.make(false, &.{ str("namedCurve"), str("prime256v1") }),
            .ecdsa_p384, .ecdh_p384 => Collection.make(false, &.{ str("namedCurve"), str("secp384r1") }),
            else => Collection.make(false, &.{}),
        };
    }
    fn webAlgorithm(k: *const K) V {
        return switch (k.algo) {
            .ecdsa_p256 => Collection.make(false, &.{ str("name"), str("ECDSA"), str("namedCurve"), str("P-256") }),
            .ecdsa_p384 => Collection.make(false, &.{ str("name"), str("ECDSA"), str("namedCurve"), str("P-384") }),
            .ecdh_p256 => Collection.make(false, &.{ str("name"), str("ECDH"), str("namedCurve"), str("P-256") }),
            .ecdh_p384 => Collection.make(false, &.{ str("name"), str("ECDH"), str("namedCurve"), str("P-384") }),
            .x25519 => Collection.make(false, &.{ str("name"), str("X25519") }),
            else => Collection.make(false, &.{}),
        };
    }

    fn encodeSpki(algo: K.AlgoKind, raw: []const u8) []u8 {
        const prefix: []const u8 = if (isP256(algo)) &p256_spki_prefix else if (isP384(algo)) &p384_spki_prefix else &x25519_spki_prefix;
        const pub_len: usize = if (isP256(algo)) 65 else if (isP384(algo)) 97 else 32;
        const pub_bytes = if (raw.len == pub_len) raw else pubFromPrivate(algo, raw);
        const out = allocator.alloc(u8, prefix.len + pub_len) catch @panic("out of memory");
        @memcpy(out[0..prefix.len], prefix);
        @memcpy(out[prefix.len..], pub_bytes[0..pub_len]);
        return out;
    }
    fn encodePkcs8(algo: K.AlgoKind, raw: []const u8) []u8 {
        if (algo == .x25519) {
            const out = allocator.alloc(u8, 48) catch @panic("out of memory");
            @memcpy(out[0..16], &x25519_pkcs8_prefix);
            @memcpy(out[16..48], raw[0..32]);
            return out;
        }
        const prefix: []const u8 = if (isP256(algo)) &p256_pkcs8_prefix else &p384_pkcs8_prefix;
        const mid: []const u8 = if (isP256(algo)) &p256_pkcs8_mid else &p384_pkcs8_mid;
        const s_len: usize = if (isP256(algo)) 32 else 48;
        const p_len: usize = if (isP256(algo)) 65 else 97;
        const out = allocator.alloc(u8, prefix.len + s_len + mid.len + p_len) catch @panic("out of memory");
        @memcpy(out[0..prefix.len], prefix);
        @memcpy(out[prefix.len..][0..s_len], raw[0..s_len]);
        @memcpy(out[prefix.len + s_len ..][0..mid.len], mid);
        @memcpy(out[prefix.len + s_len + mid.len ..], raw[s_len..][0..p_len]);
        return out;
    }
    fn encodeKey(algo: K.AlgoKind, raw: []const u8, is_priv: bool, fmt: Asym.KeyFormat) V {
        const der = if (is_priv) encodePkcs8(algo, raw) else encodeSpki(algo, raw);
        if (fmt == .der) return BufferBuiltin.makeFromRaw(der, true);
        defer allocator.free(der);
        return String.adopt(Asym.encodePem(if (is_priv) "PRIVATE KEY" else "PUBLIC KEY", der));
    }

    fn normalizeSec1(algo: K.AlgoKind, bytes: []const u8) ?[]u8 {
        if (isP256(algo)) {
            const pk = EcdsaP256.PublicKey.fromSec1(bytes) catch return null;
            pk.p.rejectIdentity() catch return null;
            const s = pk.toUncompressedSec1();
            return allocator.dupe(u8, &s) catch @panic("out of memory");
        }
        const pk = EcdsaP384.PublicKey.fromSec1(bytes) catch return null;
        pk.p.rejectIdentity() catch return null;
        const s = pk.toUncompressedSec1();
        return allocator.dupe(u8, &s) catch @panic("out of memory");
    }
    fn deriveEcPublic(comptime Scheme: type, comptime Curve: type, priv: []const u8) ?[Scheme.PublicKey.uncompressed_sec1_encoded_length]u8 {
        const s_len = Scheme.SecretKey.encoded_length;
        if (priv.len != s_len) return null;
        const sc = Curve.scalar.Scalar.fromBytes(priv[0..s_len].*, .big) catch return null;
        if (sc.isZero()) return null;
        const sk = Scheme.SecretKey.fromBytes(priv[0..s_len].*) catch return null;
        const kp = Scheme.KeyPair.fromSecretKey(sk) catch return null;
        return kp.public_key.toUncompressedSec1();
    }
    fn decodeSpki(der: []const u8) ?DecodedKey {
        const seq = expectTag(der, 0x30) orelse return null;
        if (seq.rest.len != 0) return null;
        const alg = expectTag(seq.val, 0x30) orelse return null;
        const bit = expectTag(alg.rest, 0x03) orelse return null;
        if (bit.rest.len != 0 or bit.val.len < 2 or bit.val[0] != 0) return null;
        const bits = bit.val[1..];
        if (eq(u8, alg.val, &alg_x25519)) {
            if (bits.len != 32) return null;
            return .{ .algo = .x25519, .raw = allocator.dupe(u8, bits) catch @panic("out of memory") };
        }
        const algo: K.AlgoKind = if (eq(u8, alg.val, &alg_p256)) .ecdsa_p256 else if (eq(u8, alg.val, &alg_p384)) .ecdsa_p384 else return null;
        return .{ .algo = algo, .raw = normalizeSec1(algo, bits) orelse return null };
    }
    fn decodeEcPrivateSeq(comptime Scheme: type, comptime Curve: type, algo: K.AlgoKind, pk_oct: []const u8) ?DecodedKey {
        const ec_seq = expectTag(pk_oct, 0x30) orelse return null;
        if (ec_seq.rest.len != 0) return null;
        const ver = expectTag(ec_seq.val, 0x02) orelse return null;
        if (ver.val.len != 1 or ver.val[0] != 1) return null;
        const priv = expectTag(ver.rest, 0x04) orelse return null;
        const pub_sec1 = deriveEcPublic(Scheme, Curve, priv.val) orelse return null;
        var tail = priv.rest;
        while (tail.len > 0) {
            const opt = readTlv(tail) orelse return null;
            if (opt.tag == 0xa1) {
                const bit = expectTag(opt.val, 0x03) orelse return null;
                if (bit.rest.len != 0 or bit.val.len < 2 or bit.val[0] != 0) return null;
                const pk = Scheme.PublicKey.fromSec1(bit.val[1..]) catch return null;
                if (!eq(u8, &pk.toUncompressedSec1(), &pub_sec1)) return null;
            } else if (opt.tag != 0xa0) return null;
            tail = opt.rest;
        }
        const full = allocator.alloc(u8, priv.val.len + pub_sec1.len) catch @panic("out of memory");
        @memcpy(full[0..priv.val.len], priv.val);
        @memcpy(full[priv.val.len..], &pub_sec1);
        return .{ .algo = algo, .raw = full };
    }
    fn decodePkcs8(der: []const u8) ?DecodedKey {
        const seq = expectTag(der, 0x30) orelse return null;
        if (seq.rest.len != 0) return null;
        const ver = expectTag(seq.val, 0x02) orelse return null;
        if (ver.val.len != 1 or ver.val[0] != 0) return null;
        const alg = expectTag(ver.rest, 0x30) orelse return null;
        const oct = expectTag(alg.rest, 0x04) orelse return null;
        if (oct.rest.len != 0) return null;
        if (eq(u8, alg.val, &alg_x25519)) {
            const inner = expectTag(oct.val, 0x04) orelse return null;
            if (inner.rest.len != 0 or inner.val.len != 32) return null;
            const kp = X25519.KeyPair.generateDeterministic(inner.val[0..32].*) catch return null;
            const full = allocator.alloc(u8, 64) catch @panic("out of memory");
            @memcpy(full[0..32], &kp.secret_key);
            @memcpy(full[32..64], &kp.public_key);
            return .{ .algo = .x25519, .raw = full };
        }
        if (eq(u8, alg.val, &alg_p256)) return decodeEcPrivateSeq(EcdsaP256, P256, .ecdsa_p256, oct.val);
        if (eq(u8, alg.val, &alg_p384)) return decodeEcPrivateSeq(EcdsaP384, P384, .ecdsa_p384, oct.val);
        return null;
    }

    const EcPair = struct { pub_raw: []u8, priv_raw: []u8 };
    fn genEcCurve(comptime Scheme: type) EcPair {
        while (true) {
            var seed: [Scheme.KeyPair.seed_length]u8 = undefined;
            NodeCrypto.fillRandom(&seed);
            const kp = Scheme.KeyPair.generateDeterministic(seed) catch continue;
            const sk = kp.secret_key.toBytes();
            const pk = kp.public_key.toUncompressedSec1();
            const pub_raw = allocator.dupe(u8, &pk) catch @panic("out of memory");
            const priv_raw = allocator.alloc(u8, sk.len + pk.len) catch @panic("out of memory");
            @memcpy(priv_raw[0..sk.len], &sk);
            @memcpy(priv_raw[sk.len..], &pk);
            return .{ .pub_raw = pub_raw, .priv_raw = priv_raw };
        }
    }
    fn generateEcPair(algo: K.AlgoKind) EcPair {
        return if (algo == .ecdsa_p256) genEcCurve(EcdsaP256) else genEcCurve(EcdsaP384);
    }
    fn generateX25519Pair() struct { pub32: [32]u8, full64: [64]u8 } {
        while (true) {
            var seed: [32]u8 = undefined;
            NodeCrypto.fillRandom(&seed);
            const kp = X25519.KeyPair.generateDeterministic(seed) catch continue;
            var full64: [64]u8 = undefined;
            @memcpy(full64[0..32], &kp.secret_key);
            @memcpy(full64[32..64], &kp.public_key);
            return .{ .pub32 = kp.public_key, .full64 = full64 };
        }
    }
    fn generateKeyPairNode(type_str: []const u8, opts_v: V, pub_fmt: ?Asym.KeyFormat, priv_fmt: ?Asym.KeyFormat) V {
        if (std.ascii.eqlIgnoreCase(type_str, "x25519")) {
            const pair = generateX25519Pair();
            const pub_v = if (pub_fmt) |f| encodeKey(.x25519, &pair.pub32, false, f) else Collection.makeCryptoKey(K.create(false, .public, .x25519, null, 0, true, 0, &pair.pub32));
            const priv_v = if (priv_fmt) |f| encodeKey(.x25519, &pair.full64, true, f) else Collection.makeCryptoKey(K.create(false, .private, .x25519, null, 0, true, 0, &pair.full64));
            return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
        }
        if (!std.ascii.eqlIgnoreCase(type_str, "ec")) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Unsupported key type");
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const nc_v = K.objField(opts_v, "namedCurve");
        if (!nc_v.isStr()) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.namedCurve\" property must be of type string");
        const algo = parseNamedCurve(nc_v.asStr().bytes) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_CURVE", "Invalid EC curve name");
        const pair = generateEcPair(algo);
        defer allocator.free(pair.pub_raw);
        defer allocator.free(pair.priv_raw);
        const pub_v = if (pub_fmt) |f| encodeKey(algo, pair.pub_raw, false, f) else Collection.makeCryptoKey(K.create(false, .public, algo, null, 0, true, 0, pair.pub_raw));
        const priv_v = if (priv_fmt) |f| encodeKey(algo, pair.priv_raw, true, f) else Collection.makeCryptoKey(K.create(false, .private, algo, null, 0, true, 0, pair.priv_raw));
        return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
    }

    fn signWithScheme(comptime Scheme: type, priv_raw: []const u8, data: []const u8, ieee_p1363: bool) ?[]u8 {
        const s_len = Scheme.SecretKey.encoded_length;
        if (priv_raw.len < s_len) return null;
        const sk = Scheme.SecretKey.fromBytes(priv_raw[0..s_len].*) catch return null;
        const kp = Scheme.KeyPair.fromSecretKey(sk) catch return null;
        var noise: [Scheme.noise_length]u8 = undefined;
        NodeCrypto.fillRandom(&noise);
        const sig = kp.sign(data, noise) catch return null;
        if (ieee_p1363) return allocator.dupe(u8, &sig.toBytes()) catch @panic("out of memory");
        var der_buf: [Scheme.Signature.der_encoded_length_max]u8 = undefined;
        return allocator.dupe(u8, sig.toDer(&der_buf)) catch @panic("out of memory");
    }
    fn verifyWithScheme(comptime Scheme: type, pub_raw: []const u8, sig_bytes: []const u8, data: []const u8, ieee_p1363: bool) bool {
        const pk = Scheme.PublicKey.fromSec1(pub_raw) catch return false;
        const sig = if (ieee_p1363) blk: {
            if (sig_bytes.len != Scheme.Signature.encoded_length) return false;
            break :blk Scheme.Signature.fromBytes(sig_bytes[0..Scheme.Signature.encoded_length].*);
        } else Scheme.Signature.fromDer(sig_bytes) catch return false;
        sig.verify(data, pk) catch return false;
        return true;
    }
    fn signEc(algo: K.AlgoKind, hash_algo: CryptoHasher.Algo, priv_raw: []const u8, data: []const u8, ieee_p1363: bool) ?[]u8 {
        const E = std.crypto.sign.ecdsa.Ecdsa;
        const hashes = .{ .{ CryptoHasher.Algo.sha1, std.crypto.hash.Sha1 }, .{ CryptoHasher.Algo.sha256, std.crypto.hash.sha2.Sha256 }, .{ CryptoHasher.Algo.sha384, std.crypto.hash.sha2.Sha384 }, .{ CryptoHasher.Algo.sha512, std.crypto.hash.sha2.Sha512 } };
        inline for (.{ .{ K.AlgoKind.ecdsa_p256, P256 }, .{ K.AlgoKind.ecdsa_p384, P384 } }) |c| {
            if (algo == c[0]) inline for (hashes) |h| if (hash_algo == h[0]) return signWithScheme(E(c[1], h[1]), priv_raw, data, ieee_p1363);
        }
        return null;
    }
    fn verifyEc(algo: K.AlgoKind, hash_algo: CryptoHasher.Algo, pub_raw: []const u8, sig_bytes: []const u8, data: []const u8, ieee_p1363: bool) bool {
        const E = std.crypto.sign.ecdsa.Ecdsa;
        const hashes = .{ .{ CryptoHasher.Algo.sha1, std.crypto.hash.Sha1 }, .{ CryptoHasher.Algo.sha256, std.crypto.hash.sha2.Sha256 }, .{ CryptoHasher.Algo.sha384, std.crypto.hash.sha2.Sha384 }, .{ CryptoHasher.Algo.sha512, std.crypto.hash.sha2.Sha512 } };
        inline for (.{ .{ K.AlgoKind.ecdsa_p256, P256 }, .{ K.AlgoKind.ecdsa_p384, P384 } }) |c| {
            if (algo == c[0]) inline for (hashes) |h| if (hash_algo == h[0]) return verifyWithScheme(E(c[1], h[1]), pub_raw, sig_bytes, data, ieee_p1363);
        }
        return false;
    }

    fn resolveDhKey(v: V, want_priv: bool) ?DecodedKey {
        var key_obj: ?*const K = null;
        const inp = Asym.extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            if (!isEcOrX25519(k.algo)) return Asym.errNull(DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Unsupported key type for diffieHellman");
            if (want_priv) {
                if (k.key_type != .private) return Asym.errNull(DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Expected private key");
                return .{ .algo = k.algo, .raw = allocator.dupe(u8, k.raw) catch @panic("out of memory") };
            }
            const ps = if (k.key_type == .public) k.raw else pubFromPrivate(k.algo, k.raw);
            return .{ .algo = k.algo, .raw = allocator.dupe(u8, ps) catch @panic("out of memory") };
        }
        const is_pem = if (inp.fmt) |f| f == .pem else Asym.looksLikePem(inp.bytes);
        var owned_der: ?[]u8 = null;
        defer if (owned_der) |d| allocator.free(d);
        const der: []const u8 = if (is_pem) blk: {
            owned_der = Asym.decodePem(inp.bytes) orelse return Asym.errNull(DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", "Invalid PEM key");
            break :blk owned_der.?;
        } else inp.bytes;
        if (want_priv) {
            if (inp.key_type == .spki) return Asym.errNull(DecodedKey, "TypeError", "ERR_INVALID_ARG_VALUE", "Private key cannot have type 'spki'");
            return decodePkcs8(der) orelse Asym.errNull(DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", "Unsupported or invalid private key");
        }
        if (inp.key_type != .pkcs8) if (decodeSpki(der)) |dec| return dec;
        if (inp.key_type != .spki) if (decodePkcs8(der)) |dec| {
            defer allocator.free(dec.raw);
            return .{ .algo = dec.algo, .raw = allocator.dupe(u8, pubFromPrivate(dec.algo, dec.raw)) catch @panic("out of memory") };
        };
        return Asym.errNull(DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", "Unsupported or invalid public key");
    }
    fn ecdhCurve(comptime Curve: type, priv: []const u8, pub_sec1: []const u8) V {
        const pt = Curve.fromSec1(pub_sec1) catch return Flow.throwError("Error", "Invalid EC public key");
        const shared = pt.mul(priv[0..Curve.scalar.encoded_length].*, .big) catch return Flow.throwError("Error", "ECDH computation failed");
        const x = shared.affineCoordinates().x.toBytes(.big);
        return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &x) catch @panic("out of memory"), true);
    }
    fn diffieHellman(args: []const V) V {
        defer Builtins.release(args);
        const opts = Builtins.arg(args, 0);
        if (!opts.isCol() or opts.asCol().kind != .object) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const priv = resolveDhKey(K.objField(opts, "privateKey"), true) orelse return .undef;
        defer allocator.free(priv.raw);
        const pubk = resolveDhKey(K.objField(opts, "publicKey"), false) orelse return .undef;
        defer allocator.free(pubk.raw);
        if (priv.algo != pubk.algo) return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Key types do not match for diffieHellman");
        if (priv.algo == .x25519) {
            const shared = X25519.scalarmult(priv.raw[0..32].*, pubk.raw[0..32].*) catch return Flow.throwError("Error", "Diffie-Hellman computation failed");
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &shared) catch @panic("out of memory"), true);
        }
        return if (priv.algo == .ecdsa_p256) ecdhCurve(P256, priv.raw, pubk.raw) else ecdhCurve(P384, priv.raw, pubk.raw);
    }

    fn subtleGenerateKey(alg_v: V, is_ecdsa: bool, ext: bool, usages: u16) V {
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
        if ((usages & ~(K.USE_SIGN | K.USE_VERIFY)) != 0 or (usages & K.USE_SIGN) == 0) return Sub.rejectDom("SyntaxError", "Invalid key usages for ECDSA");
        const pair = generateEcPair(algo);
        defer allocator.free(pair.pub_raw);
        defer allocator.free(pair.priv_raw);
        const pub_k = Collection.makeCryptoKey(K.create(true, .public, algo, null, 0, true, usages & K.USE_VERIFY, pair.pub_raw));
        const priv_k = Collection.makeCryptoKey(K.create(true, .private, algo, null, 0, ext, usages & K.USE_SIGN, pair.priv_raw));
        return Sub.resolveProm(Collection.make(false, &.{ str("publicKey"), pub_k, str("privateKey"), priv_k }));
    }
    fn checkJwkMeta(jwk: V, ext: bool, usages: u16) ?V {
        if (!jwk.isCol() or jwk.asCol().kind != .object) return Sub.rejectType("JWK keyData must be an object");
        const j_ext = K.objField(jwk, "ext");
        if (j_ext.isBool() and !j_ext.asBool() and ext) return Sub.rejectDom("DataError", "JWK is not extractable");
        const ops_v = K.objField(jwk, "key_ops");
        if (!ops_v.isUndef()) {
            const ops = K.parseUsages(ops_v) orelse return Sub.rejectDom("DataError", "Invalid JWK key_ops");
            if ((usages & ~ops) != 0) return Sub.rejectDom("DataError", "Requested usages exceed JWK key_ops");
        }
        return null;
    }
    fn importJwkEc(jwk: V, algo: K.AlgoKind, ext: bool, usages: u16) V {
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
        if (!x_v.isStr() or !y_v.isStr()) return Sub.rejectDom("DataError", "Missing JWK x or y parameter");
        const x_b = K.decodeB64Url(x_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK x encoding");
        defer allocator.free(x_b);
        const y_b = K.decodeB64Url(y_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK y encoding");
        defer allocator.free(y_b);
        const c_len: usize = if (p256) 32 else 48;
        if (x_b.len != c_len or y_b.len != c_len) return Sub.rejectDom("DataError", "Invalid EC JWK coordinate length");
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
            if (bad_priv) return Sub.rejectDom("SyntaxError", "Invalid key usages for EC private key");
            if (!d_v.isStr()) return Sub.rejectDom("DataError", "Invalid JWK d parameter");
            const d_b = K.decodeB64Url(d_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK d encoding");
            defer allocator.free(d_b);
            const ok = if (p256) (if (deriveEcPublic(EcdsaP256, P256, d_b)) |c| eq(u8, &c, sec1) else false) else (if (deriveEcPublic(EcdsaP384, P384, d_b)) |c| eq(u8, &c, sec1) else false);
            if (!ok) return Sub.rejectDom("DataError", "JWK EC private key does not match public key");
            var full_buf: [145]u8 = undefined;
            const full = full_buf[0 .. c_len + sec1.len];
            @memcpy(full[0..c_len], d_b);
            @memcpy(full[c_len..], sec1);
            return Sub.makeKeyProm(.private, algo, null, 0, ext, usages, full);
        }
        const bad_pub = if (ecdh) usages != 0 else (usages & ~K.USE_VERIFY) != 0;
        if (bad_pub) return Sub.rejectDom("SyntaxError", "Invalid key usages for EC public key");
        return Sub.makeKeyProm(.public, algo, null, 0, ext, usages, sec1);
    }
    fn importJwkX25519(jwk: V, ext: bool, usages: u16) V {
        if (checkJwkMeta(jwk, ext, usages)) |err_p| return err_p;
        const kty = K.objField(jwk, "kty");
        const crv = K.objField(jwk, "crv");
        if (!kty.isStr() or !eq(u8, kty.asStr().bytes, "OKP") or !crv.isStr() or !eq(u8, crv.asStr().bytes, "X25519"))
            return Sub.rejectDom("DataError", "Invalid X25519 JWK");
        const j_alg = K.objField(jwk, "alg");
        if (!j_alg.isUndef() and (!j_alg.isStr() or !eq(u8, j_alg.asStr().bytes, "X25519"))) return Sub.rejectDom("DataError", "JWK alg mismatch");
        const x_v = K.objField(jwk, "x");
        if (!x_v.isStr()) return Sub.rejectDom("DataError", "Missing JWK x parameter");
        const x_b = K.decodeB64Url(x_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK x encoding");
        defer allocator.free(x_b);
        if (x_b.len != 32) return Sub.rejectDom("DataError", "Invalid X25519 public key length");
        const d_v = K.objField(jwk, "d");
        if (!d_v.isUndef()) {
            if (usages == 0 or (usages & ~(K.USE_DERIVE_KEY | K.USE_DERIVE_BITS)) != 0) return Sub.rejectDom("SyntaxError", "Invalid key usages for X25519 private key");
            if (!d_v.isStr()) return Sub.rejectDom("DataError", "Invalid JWK d parameter");
            const d_b = K.decodeB64Url(d_v.asStr().bytes) orelse return Sub.rejectDom("DataError", "Invalid JWK d encoding");
            defer allocator.free(d_b);
            if (d_b.len != 32) return Sub.rejectDom("DataError", "Invalid X25519 private key length");
            const pub_check = X25519.recoverPublicKey(d_b[0..32].*) catch return Sub.rejectDom("DataError", "Invalid X25519 private key");
            if (!eq(u8, &pub_check, x_b)) return Sub.rejectDom("DataError", "JWK public key does not match private key");
            var full64: [64]u8 = undefined;
            @memcpy(full64[0..32], d_b);
            @memcpy(full64[32..64], x_b);
            return Sub.makeKeyProm(.private, .x25519, null, 0, ext, usages, &full64);
        }
        if (usages != 0) return Sub.rejectDom("SyntaxError", "Invalid key usages for X25519 public key");
        return Sub.makeKeyProm(.public, .x25519, null, 0, ext, 0, x_b);
    }
    fn subtleImportKey(fmt: []const u8, data_v: V, alg_v: V, kind: K.AlgoKind, ext: bool, usages: u16) V {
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
            if (!pub_ok) return Sub.rejectDom("SyntaxError", "Invalid key usages for raw public key");
            if (!is_ec) {
                if (bytes.len != 32) return Sub.rejectDom("DataError", "X25519 raw public key must be 32 bytes");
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
            if (isP256(dec.algo) != isP256(algo) or isP384(dec.algo) != isP384(algo) or (dec.algo == .x25519) != (algo == .x25519)) return Sub.rejectDom("DataError", "Key algorithm mismatch");
            return Sub.makeKeyProm(.public, algo, null, 0, ext, usages, dec.raw);
        }
        if (eq(u8, fmt, "pkcs8")) {
            if (!priv_ok) return Sub.rejectDom("SyntaxError", "Invalid key usages for pkcs8");
            const dec = decodePkcs8(bytes) orelse return Sub.rejectDom("DataError", "Invalid pkcs8 key");
            defer allocator.free(dec.raw);
            if (isP256(dec.algo) != isP256(algo) or isP384(dec.algo) != isP384(algo) or (dec.algo == .x25519) != (algo == .x25519)) return Sub.rejectDom("DataError", "Key algorithm mismatch");
            return Sub.makeKeyProm(.private, algo, null, 0, ext, usages, dec.raw);
        }
        return Sub.rejectDom("NotSupportedError", "Unsupported key format");
    }
    fn subtleExportKey(fmt: []const u8, k: *const K) V {
        if (eq(u8, fmt, "raw")) {
            if (k.key_type != .public) return Sub.rejectDom("InvalidAccessError", "raw export requires a public key");
            return Sub.resolveProm(Sub.makeArrayBuffer(allocator.dupe(u8, k.raw) catch @panic("out of memory")));
        }
        if (eq(u8, fmt, "spki")) {
            if (k.key_type != .public) return Sub.rejectDom("InvalidAccessError", "spki requires a public key");
            return Sub.resolveProm(Sub.makeArrayBuffer(encodeSpki(k.algo, k.raw)));
        }
        if (eq(u8, fmt, "pkcs8")) {
            if (k.key_type != .private) return Sub.rejectDom("InvalidAccessError", "pkcs8 requires a private key");
            return Sub.resolveProm(Sub.makeArrayBuffer(encodePkcs8(k.algo, k.raw)));
        }
        if (!eq(u8, fmt, "jwk")) return Sub.rejectDom("NotSupportedError", "Unsupported key export format");
        if (k.algo == .x25519) {
            if (k.key_type == .public) return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("X25519"), str("x"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
            return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("OKP"), str("crv"), str("X25519"), str("x"), BufferBuiltin.decodeBytes(k.raw[32..64], .base64url), str("d"), BufferBuiltin.decodeBytes(k.raw[0..32], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
        }
        const crv = if (isP256(k.algo)) "P-256" else "P-384";
        const c_len: usize = if (isP256(k.algo)) 32 else 48;
        const pub_s = if (k.key_type == .public) k.raw else pubFromPrivate(k.algo, k.raw);
        const x_v = BufferBuiltin.decodeBytes(pub_s[1 .. 1 + c_len], .base64url);
        const y_v = BufferBuiltin.decodeBytes(pub_s[1 + c_len .. 1 + 2 * c_len], .base64url);
        if (k.key_type == .public) return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("EC"), str("crv"), str(crv), str("x"), x_v, str("y"), y_v, str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
        return Sub.resolveProm(Collection.make(false, &.{ str("kty"), str("EC"), str("crv"), str(crv), str("x"), x_v, str("y"), y_v, str("d"), BufferBuiltin.decodeBytes(k.raw[0..c_len], .base64url), str("ext"), boolean(k.extractable), str("key_ops"), Asym.makeUsagesArray(k.usages) }));
    }
    fn subtleSignEc(alg_v: V, k: *const K, data: []const u8) V {
        if (k.key_type != .private or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) return Sub.rejectDom("InvalidAccessError", "ECDSA sign requires an ECDSA private key");
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid ECDSA hash");
        const sig = signEc(k.algo, h, k.raw, data, true) orelse return Sub.rejectDom("OperationError", "ECDSA signing failed");
        return Sub.resolveProm(Sub.makeArrayBuffer(sig));
    }
    fn subtleVerifyEc(alg_v: V, k: *const K, sig: []const u8, data: []const u8) V {
        if (k.key_type != .public or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) return Sub.rejectDom("InvalidAccessError", "ECDSA verify requires an ECDSA public key");
        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom("NotSupportedError", "Invalid ECDSA hash");
        return Sub.resolveProm(boolean(verifyEc(k.algo, h, k.raw, sig, data, true)));
    }
    fn subtleDeriveX25519(alg_v: V, base_key: *const K, length_bits: usize, err_out: *?V) ?[]u8 {
        if (base_key.algo != .x25519 or base_key.key_type != .private or base_key.raw.len != 64)
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "X25519 derivation requires an X25519 private key"));
        const pub_k = Sub.getWebKey(K.objField(alg_v, "public")) orelse return Sub.failDerive(err_out, Sub.rejectType("X25519 public must be a CryptoKey"));
        if (pub_k.algo != .x25519 or pub_k.key_type != .public or pub_k.raw.len != 32)
            return Sub.failDerive(err_out, Sub.rejectDom("InvalidAccessError", "X25519 public must be an X25519 public key"));
        if (length_bits > 256) return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "X25519 derived length exceeds 256 bits"));
        const shared = X25519.scalarmult(base_key.raw[0..32].*, pub_k.raw[0..32].*) catch return Sub.failDerive(err_out, Sub.rejectDom("OperationError", "X25519 derivation failed"));
        const byte_len = (length_bits + 7) / 8;
        const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        if (byte_len > 0) {
            @memcpy(out, shared[0..byte_len]);
            const rem = length_bits % 8;
            if (rem != 0) out[byte_len - 1] &= ~((@as(u8, 1) << @as(u3, @intCast(8 - rem))) - 1);
        }
        return out;
    }
};
