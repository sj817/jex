// Native node:crypto EC/X25519 key codecs, generation, signing, and ECDH.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEcSubtle = _zls.NodeCryptoEcSubtle;
const String = _zls.String;
const V = _zls.V;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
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
        if (eq(u8, s, "P-256") or eq(u8, s, "prime256v1") or eq(u8, s, "secp256r1")) {
            return .ecdsa_p256;
        }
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
        if (eq(u8, alg.val, &alg_p256)) {
            return decodeEcPrivateSeq(EcdsaP256, P256, .ecdsa_p256, oct.val);
        }
        if (eq(u8, alg.val, &alg_p384)) {
            return decodeEcPrivateSeq(EcdsaP384, P384, .ecdsa_p384, oct.val);
        }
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
        if (!std.ascii.eqlIgnoreCase(type_str, "ec")) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Unsupported key type");
        }
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        const nc_v = K.objField(opts_v, "namedCurve");
        if (!nc_v.isStr()) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.namedCurve\" property must be of type string");
        }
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
        if (ieee_p1363) {
            return allocator.dupe(u8, &sig.toBytes()) catch @panic("out of memory");
        }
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
            if (algo == c[0]) {
                inline for (hashes) |h| if (hash_algo == h[0]) return signWithScheme(E(c[1], h[1]), priv_raw, data, ieee_p1363);
            }
        }
        return null;
    }

    fn verifyEc(algo: K.AlgoKind, hash_algo: CryptoHasher.Algo, pub_raw: []const u8, sig_bytes: []const u8, data: []const u8, ieee_p1363: bool) bool {
        const E = std.crypto.sign.ecdsa.Ecdsa;
        const hashes = .{ .{ CryptoHasher.Algo.sha1, std.crypto.hash.Sha1 }, .{ CryptoHasher.Algo.sha256, std.crypto.hash.sha2.Sha256 }, .{ CryptoHasher.Algo.sha384, std.crypto.hash.sha2.Sha384 }, .{ CryptoHasher.Algo.sha512, std.crypto.hash.sha2.Sha512 } };
        inline for (.{ .{ K.AlgoKind.ecdsa_p256, P256 }, .{ K.AlgoKind.ecdsa_p384, P384 } }) |c| {
            if (algo == c[0]) {
                inline for (hashes) |h| if (hash_algo == h[0]) return verifyWithScheme(E(c[1], h[1]), pub_raw, sig_bytes, data, ieee_p1363);
            }
        }
        return false;
    }

    fn resolveDhKey(v: V, want_priv: bool) ?DecodedKey {
        var key_obj: ?*const K = null;
        const inp = Asym.extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            if (!isEcOrX25519(k.algo)) {
                return Asym.errNull(DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Unsupported key type for diffieHellman");
            }
            if (want_priv) {
                if (k.key_type != .private) {
                    return Asym.errNull(DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Expected private key");
                }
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
            if (inp.key_type == .spki) {
                return Asym.errNull(DecodedKey, "TypeError", "ERR_INVALID_ARG_VALUE", "Private key cannot have type 'spki'");
            }
            return decodePkcs8(der) orelse Asym.errNull(DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", "Unsupported or invalid private key");
        }

        if (inp.key_type != .pkcs8) {
            if (decodeSpki(der)) |dec| {
                return dec;
            }
        }
        if (inp.key_type != .spki)
            if (decodePkcs8(der)) |dec| {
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
        if (!opts.isCol() or opts.asCol().kind != .object) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        const priv = resolveDhKey(K.objField(opts, "privateKey"), true) orelse return .undef;
        defer allocator.free(priv.raw);
        const pubk = resolveDhKey(K.objField(opts, "publicKey"), false) orelse return .undef;
        defer allocator.free(pubk.raw);
        if (priv.algo != pubk.algo) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Key types do not match for diffieHellman");
        }
        if (priv.algo == .x25519) {
            const shared = X25519.scalarmult(priv.raw[0..32].*, pubk.raw[0..32].*) catch return Flow.throwError("Error", "Diffie-Hellman computation failed");
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &shared) catch @panic("out of memory"), true);
        }
        return if (priv.algo == .ecdsa_p256) ecdhCurve(P256, priv.raw, pubk.raw) else ecdhCurve(P384, priv.raw, pubk.raw);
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
