// Native node:crypto RSA and RSA-PSS support backed by Mbed-TLS (gated by feat.mbedtls).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsaExport = _zls.NodeCryptoRsaExport;
const NodeCryptoRsaOps = _zls.NodeCryptoRsaOps;
const NodeCryptoRsaRaw = _zls.NodeCryptoRsaRaw;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoRsa = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;
    const empty_byte: [1]u8 = .{0};

    pub const RSA_PKCS1_PADDING: c_int = 1;
    pub const RSA_PKCS1_OAEP_PADDING: c_int = 4;
    pub const RSA_PKCS1_PSS_PADDING: c_int = 6;

    const RsaExportOpt = struct { is_pem: bool, is_pkcs1: bool };

    pub const RsaSignOpt = struct { is_pss: bool, salt_len: c_int };

    pub const RsaCryptOpt = struct { padding: c_int, oaep_md_id: c_int, label: []const u8 };

    pub const CryptMode = enum { pub_enc, priv_dec, priv_enc, pub_dec };

    pub const RsaKeyPairRaw = struct { spki: []u8, pkcs8: []u8, bits: u16, exp: u64 };

    pub const RsaParsedKey = struct { der: []u8, bits: u16, exp: u64 };

    pub extern "c" fn jex_mb_free(p: ?*anyopaque) void;
    pub extern "c" fn jex_rsa_keygen(
        bits: c_int,
        exponent: c_int,
        pkcs8_out: *?[*]u8,
        pkcs8_len: *usize,
        spki_out: *?[*]u8,
        spki_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_parse_pub(
        in_ptr: [*]const u8,
        in_len: usize,
        is_pem: c_int,
        spki_out: *?[*]u8,
        spki_len: *usize,
        bits_out: *c_int,
        exp_out: *u64,
    ) c_int;
    pub extern "c" fn jex_rsa_parse_priv(
        in_ptr: [*]const u8,
        in_len: usize,
        is_pem: c_int,
        pkcs8_out: *?[*]u8,
        pkcs8_len: *usize,
        spki_out: ?*?[*]u8,
        spki_len: ?*usize,
        bits_out: *c_int,
        exp_out: *u64,
    ) c_int;
    pub extern "c" fn jex_rsa_export(
        der: [*]const u8,
        der_len: usize,
        is_priv: c_int,
        is_pkcs1: c_int,
        is_pem: c_int,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_sign(
        priv_der: [*]const u8,
        priv_len: usize,
        md_id: c_int,
        is_pss: c_int,
        salt_len: c_int,
        hash: [*]const u8,
        hash_len: usize,
        sig_out: *?[*]u8,
        sig_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_verify(
        pub_der: [*]const u8,
        pub_len: usize,
        is_priv: c_int,
        md_id: c_int,
        is_pss: c_int,
        salt_len: c_int,
        hash: [*]const u8,
        hash_len: usize,
        sig: [*]const u8,
        sig_len: usize,
    ) c_int;
    pub extern "c" fn jex_rsa_pub_encrypt(
        der: [*]const u8,
        der_len: usize,
        is_priv: c_int,
        padding: c_int,
        oaep_md_id: c_int,
        label: ?[*]const u8,
        label_len: usize,
        in_ptr: [*]const u8,
        in_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_priv_decrypt(
        priv_der: [*]const u8,
        priv_len: usize,
        padding: c_int,
        oaep_md_id: c_int,
        label: ?[*]const u8,
        label_len: usize,
        in_ptr: [*]const u8,
        in_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_priv_encrypt(
        priv_der: [*]const u8,
        priv_len: usize,
        in_ptr: [*]const u8,
        in_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;
    pub extern "c" fn jex_rsa_pub_decrypt(
        der: [*]const u8,
        der_len: usize,
        is_priv: c_int,
        in_ptr: [*]const u8,
        in_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;

    pub fn mbFree(ptr: ?[*]u8) void {
        if (ptr) |p| jex_mb_free(@ptrCast(p));
    }

    pub fn mbFreeZero(ptr: ?[*]u8, len: usize, zero: bool) void {
        if (ptr) |p| {
            if (zero and len > 0) std.crypto.secureZero(u8, p[0..len]);
            jex_mb_free(@ptrCast(p));
        }
    }

    pub fn cPtr(bytes: []const u8) [*]const u8 {
        if (bytes.len == 0) {
            return &empty_byte;
        }
        return bytes.ptr;
    }

    pub fn mdIdForAlgo(algo: CryptoHasher.Algo) ?c_int {
        return switch (algo) {
            .sha1 => 1,
            .sha256 => 2,
            .sha384 => 3,
            .sha512 => 4,
            .sha224 => 5,
            else => null,
        };
    }

    pub fn parseDigestAlgo(raw: []const u8) ?CryptoHasher.Algo {
        var trimmed = raw;
        if (trimmed.len >= 4 and eqlCI(trimmed[0..4], "rsa-")) trimmed = trimmed[4..];
        if (trimmed.len > 17 and eqlCI(trimmed[trimmed.len - 17 ..], "withrsaencryption")) {
            trimmed = trimmed[0 .. trimmed.len - 17];
        }
        const algo = CryptoHasher.parseAlgo(trimmed) orelse return null;
        if (mdIdForAlgo(algo) != null) {
            return algo;
        }
        return null;
    }

    pub fn hashData(algo: CryptoHasher.Algo, data: []const u8, out: *[64]u8) usize {
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(data);
        return hasher.finalizeInto(out);
    }

    fn makeRsaKey(
        kt: CryptoKeyObj.KeyType,
        algo: CryptoKeyObj.AlgoKind,
        raw: []const u8,
        bits: c_int,
        exp: u64,
    ) *CryptoKeyObj {
        const k = CryptoKeyObj.create(false, kt, algo, null, 0, true, 0, raw);
        k.rsa_bits = if (bits > 0 and bits <= 65535) @intCast(bits) else 0;
        k.rsa_exp = exp;
        return k;
    }

    pub fn keyDetails(k: *const CryptoKeyObj) V {
        const exp_v: V = if (comptime feat.bigint)
            BigIntBuiltin.fromU64V(k.rsa_exp)
        else
            num(@floatFromInt(k.rsa_exp));
        return Collection.make(
            false,
            &.{ str("modulusLength"), num(@floatFromInt(k.rsa_bits)), str("publicExponent"), exp_v },
        );
    }

    pub fn parsePublicDerToKeyObj(der: []const u8) ?*CryptoKeyObj {
        if (der.len == 0) return null;
        var spki_ptr: ?[*]u8 = null;
        var spki_len: usize = 0;
        var bits: c_int = 0;
        var exp: u64 = 65537;
        defer mbFree(spki_ptr);
        const rc = jex_rsa_parse_pub(der.ptr, der.len, 0, &spki_ptr, &spki_len, &bits, &exp);
        if (rc != 0 or spki_ptr == null) return null;
        return makeRsaKey(.public, .rsa, spki_ptr.?[0..spki_len], bits, exp);
    }

    pub fn makeKeyObject(
        kt: CryptoKeyObj.KeyType,
        algo: CryptoKeyObj.AlgoKind,
        canonical_der: []const u8,
    ) V {
        var bits: c_int = 0;
        var exp: u64 = 65537;
        if (kt == .private) {
            var p8: ?[*]u8 = null;
            var p8_len: usize = 0;
            defer mbFree(p8);
            if (jex_rsa_parse_priv(
                cPtr(canonical_der),
                canonical_der.len,
                0,
                &p8,
                &p8_len,
                null,
                null,
                &bits,
                &exp,
            ) != 0) {
                return NodeCrypto.throwCodeError(
                    "Error",
                    "ERR_OSSL_UNSUPPORTED",
                    "Invalid RSA private key",
                );
            }
        } else {
            var spki: ?[*]u8 = null;
            var spki_len: usize = 0;
            defer mbFree(spki);
            if (jex_rsa_parse_pub(
                cPtr(canonical_der),
                canonical_der.len,
                0,
                &spki,
                &spki_len,
                &bits,
                &exp,
            ) != 0) {
                return NodeCrypto.throwCodeError("Error", "ERR_OSSL_UNSUPPORTED", "Invalid RSA public key");
            }
        }
        return Collection.makeCryptoKey(makeRsaKey(kt, algo, canonical_der, bits, exp));
    }

    pub fn decodedPubFromKeyObj(k: *const CryptoKeyObj) ?NodeCryptoEc.DecodedKey {
        if (k.key_type == .public) {
            return .{ .algo = k.algo, .raw = allocator.dupe(u8, k.raw) catch @panic("out of memory") };
        }
        if (k.key_type != .private) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Expected asymmetric key object",
            );
            return null;
        }
        var p8: ?[*]u8 = null;
        var p8_len: usize = 0;
        var spki: ?[*]u8 = null;
        var spki_len: usize = 0;
        var bits: c_int = 0;
        var exp: u64 = 65537;
        defer mbFree(p8);
        defer mbFree(spki);
        const rc = jex_rsa_parse_priv(
            cPtr(k.raw),
            k.raw.len,
            0,
            &p8,
            &p8_len,
            &spki,
            &spki_len,
            &bits,
            &exp,
        );
        if (rc != 0 or spki == null) {
            _ = Flow.throwError("Error", "Failed to derive RSA public key");
            return null;
        }
        return .{
            .algo = k.algo,
            .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory"),
        };
    }

    pub fn decodePrivate(bytes: []const u8, is_pem: bool) ?NodeCryptoEc.DecodedKey {
        if (bytes.len == 0) return null;
        var p8: ?[*]u8 = null;
        var p8_len: usize = 0;
        var bits: c_int = 0;
        var exp: u64 = 65537;
        defer mbFree(p8);
        const rc = jex_rsa_parse_priv(
            bytes.ptr,
            bytes.len,
            if (is_pem) 1 else 0,
            &p8,
            &p8_len,
            null,
            null,
            &bits,
            &exp,
        );
        if (rc != 0 or p8 == null) return null;
        return .{ .algo = .rsa, .raw = allocator.dupe(u8, p8.?[0..p8_len]) catch @panic("out of memory") };
    }

    pub fn decodePublic(
        bytes: []const u8,
        is_pem: bool,
        key_type: NodeCryptoAsym.KeyInputType,
    ) ?NodeCryptoEc.DecodedKey {
        if (bytes.len == 0) return null;
        const pem_flag: c_int = if (is_pem) 1 else 0;
        if (key_type != .pkcs8) {
            var spki: ?[*]u8 = null;
            var spki_len: usize = 0;
            var bits: c_int = 0;
            var exp: u64 = 65537;
            defer mbFree(spki);
            const rc = jex_rsa_parse_pub(bytes.ptr, bytes.len, pem_flag, &spki, &spki_len, &bits, &exp);
            if (rc == 0 and spki != null) {
                return .{
                    .algo = .rsa,
                    .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory"),
                };
            }
        }

        if (key_type != .spki) {
            var p8: ?[*]u8 = null;
            var p8_len: usize = 0;
            var spki: ?[*]u8 = null;
            var spki_len: usize = 0;
            var bits: c_int = 0;
            var exp: u64 = 65537;
            defer mbFree(p8);
            defer mbFree(spki);
            const rc = jex_rsa_parse_priv(
                bytes.ptr,
                bytes.len,
                pem_flag,
                &p8,
                &p8_len,
                &spki,
                &spki_len,
                &bits,
                &exp,
            );
            if (rc == 0 and spki != null) {
                return .{
                    .algo = .rsa,
                    .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory"),
                };
            }
        }

        return null;
    }

    const parseRsaExportOpt = NodeCryptoRsaExport.parseRsaExportOpt;
    const exportDer = NodeCryptoRsaExport.exportDer;
    pub const exportKeyObject = NodeCryptoRsaExport.exportKeyObject;
    pub const parseIntOpt = NodeCryptoRsaExport.parseIntOpt;
    const parseKeygenExponent = NodeCryptoRsaExport.parseKeygenExponent;
    pub const generateKeyPairSync = NodeCryptoRsaExport.generateKeyPairSync;
    pub const exportPkcs1Raw = NodeCryptoRsaRaw.exportPkcs1Raw;
    pub const keygenRaw = NodeCryptoRsaRaw.keygenRaw;
    pub const oaepCryptRaw = NodeCryptoRsaRaw.oaepCryptRaw;
    pub const parseDerRaw = NodeCryptoRsaRaw.parseDerRaw;
    pub const privateDecrypt = NodeCryptoRsaOps.privateDecrypt;
    pub const privateEncrypt = NodeCryptoRsaOps.privateEncrypt;
    pub const publicDecrypt = NodeCryptoRsaOps.publicDecrypt;
    pub const publicEncrypt = NodeCryptoRsaOps.publicEncrypt;
    pub const signBytes = NodeCryptoRsaOps.signBytes;
    pub const signRaw = NodeCryptoRsaOps.signRaw;
    pub const verifyBytes = NodeCryptoRsaOps.verifyBytes;
    pub const verifyRaw = NodeCryptoRsaOps.verifyRaw;
    pub const signOneShot = NodeCryptoRsaOps.signOneShot;
    pub const verifyOneShot = NodeCryptoRsaOps.verifyOneShot;
};
