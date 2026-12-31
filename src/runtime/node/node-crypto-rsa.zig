// Native node:crypto RSA and RSA-PSS support backed by Mbed-TLS (gated by feat.mbedtls).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsaOps = _zls.NodeCryptoRsaOps;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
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
    pub extern "c" fn jex_rsa_keygen(bits: c_int, exponent: c_int, pkcs8_out: *?[*]u8, pkcs8_len: *usize, spki_out: *?[*]u8, spki_len: *usize) c_int;
    pub extern "c" fn jex_rsa_parse_pub(in_ptr: [*]const u8, in_len: usize, is_pem: c_int, spki_out: *?[*]u8, spki_len: *usize, bits_out: *c_int, exp_out: *u64) c_int;
    pub extern "c" fn jex_rsa_parse_priv(in_ptr: [*]const u8, in_len: usize, is_pem: c_int, pkcs8_out: *?[*]u8, pkcs8_len: *usize, spki_out: ?*?[*]u8, spki_len: ?*usize, bits_out: *c_int, exp_out: *u64) c_int;
    pub extern "c" fn jex_rsa_export(der: [*]const u8, der_len: usize, is_priv: c_int, is_pkcs1: c_int, is_pem: c_int, out: *?[*]u8, out_len: *usize) c_int;
    pub extern "c" fn jex_rsa_sign(priv_der: [*]const u8, priv_len: usize, md_id: c_int, is_pss: c_int, salt_len: c_int, hash: [*]const u8, hash_len: usize, sig_out: *?[*]u8, sig_len: *usize) c_int;
    pub extern "c" fn jex_rsa_verify(pub_der: [*]const u8, pub_len: usize, is_priv: c_int, md_id: c_int, is_pss: c_int, salt_len: c_int, hash: [*]const u8, hash_len: usize, sig: [*]const u8, sig_len: usize) c_int;
    pub extern "c" fn jex_rsa_pub_encrypt(der: [*]const u8, der_len: usize, is_priv: c_int, padding: c_int, oaep_md_id: c_int, label: ?[*]const u8, label_len: usize, in_ptr: [*]const u8, in_len: usize, out: *?[*]u8, out_len: *usize) c_int;
    pub extern "c" fn jex_rsa_priv_decrypt(priv_der: [*]const u8, priv_len: usize, padding: c_int, oaep_md_id: c_int, label: ?[*]const u8, label_len: usize, in_ptr: [*]const u8, in_len: usize, out: *?[*]u8, out_len: *usize) c_int;
    pub extern "c" fn jex_rsa_priv_encrypt(priv_der: [*]const u8, priv_len: usize, in_ptr: [*]const u8, in_len: usize, out: *?[*]u8, out_len: *usize) c_int;
    pub extern "c" fn jex_rsa_pub_decrypt(der: [*]const u8, der_len: usize, is_priv: c_int, in_ptr: [*]const u8, in_len: usize, out: *?[*]u8, out_len: *usize) c_int;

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
        return if (bytes.len == 0) &empty_byte else bytes.ptr;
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
        return if (mdIdForAlgo(algo) != null) algo else null;
    }

    pub fn hashData(algo: CryptoHasher.Algo, data: []const u8, out: *[64]u8) usize {
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(data);
        return hasher.finalizeInto(out);
    }

    fn makeRsaKey(kt: CryptoKeyObj.KeyType, algo: CryptoKeyObj.AlgoKind, raw: []const u8, bits: c_int, exp: u64) *CryptoKeyObj {
        const k = CryptoKeyObj.create(false, kt, algo, null, 0, true, 0, raw);
        k.rsa_bits = if (bits > 0 and bits <= 65535) @intCast(bits) else 0;
        k.rsa_exp = exp;
        return k;
    }

    pub fn keyDetails(k: *const CryptoKeyObj) V {
        const exp_v: V = if (comptime feat.bigint) BigIntBuiltin.fromU64V(k.rsa_exp) else num(@floatFromInt(k.rsa_exp));
        return Collection.make(false, &.{ str("modulusLength"), num(@floatFromInt(k.rsa_bits)), str("publicExponent"), exp_v });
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

    pub fn makeKeyObject(kt: CryptoKeyObj.KeyType, algo: CryptoKeyObj.AlgoKind, canonical_der: []const u8) V {
        var bits: c_int = 0;
        var exp: u64 = 65537;
        if (kt == .private) {
            var p8: ?[*]u8 = null;
            var p8_len: usize = 0;
            defer mbFree(p8);
            if (jex_rsa_parse_priv(cPtr(canonical_der), canonical_der.len, 0, &p8, &p8_len, null, null, &bits, &exp) != 0) {
                return NodeCrypto.throwCodeError("Error", "ERR_OSSL_UNSUPPORTED", "Invalid RSA private key");
            }
        } else {
            var spki: ?[*]u8 = null;
            var spki_len: usize = 0;
            defer mbFree(spki);
            if (jex_rsa_parse_pub(cPtr(canonical_der), canonical_der.len, 0, &spki, &spki_len, &bits, &exp) != 0) {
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
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Expected asymmetric key object");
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
        const rc = jex_rsa_parse_priv(cPtr(k.raw), k.raw.len, 0, &p8, &p8_len, &spki, &spki_len, &bits, &exp);
        if (rc != 0 or spki == null) {
            _ = Flow.throwError("Error", "Failed to derive RSA public key");
            return null;
        }
        return .{ .algo = k.algo, .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory") };
    }

    pub fn decodePrivate(bytes: []const u8, is_pem: bool) ?NodeCryptoEc.DecodedKey {
        if (bytes.len == 0) return null;
        var p8: ?[*]u8 = null;
        var p8_len: usize = 0;
        var bits: c_int = 0;
        var exp: u64 = 65537;
        defer mbFree(p8);
        const rc = jex_rsa_parse_priv(bytes.ptr, bytes.len, if (is_pem) 1 else 0, &p8, &p8_len, null, null, &bits, &exp);
        if (rc != 0 or p8 == null) return null;
        return .{ .algo = .rsa, .raw = allocator.dupe(u8, p8.?[0..p8_len]) catch @panic("out of memory") };
    }

    pub fn decodePublic(bytes: []const u8, is_pem: bool, key_type: NodeCryptoAsym.KeyInputType) ?NodeCryptoEc.DecodedKey {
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
                return .{ .algo = .rsa, .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory") };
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
            const rc = jex_rsa_parse_priv(bytes.ptr, bytes.len, pem_flag, &p8, &p8_len, &spki, &spki_len, &bits, &exp);
            if (rc == 0 and spki != null) {
                return .{ .algo = .rsa, .raw = allocator.dupe(u8, spki.?[0..spki_len]) catch @panic("out of memory") };
            }
        }

        return null;
    }

    fn parseRsaExportOpt(opt_v: V, is_priv: bool) ?RsaExportOpt {
        if (!opt_v.isCol() or opt_v.asCol().kind != .object) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            return null;
        }
        const obj = opt_v.asCol();
        const fmt = NodeCryptoAsym.parseFormatField(if (obj.lookup("format")) |s| s.* else .undef) orelse return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        if (!type_v.isStr()) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");
            return null;
        }
        const ts = type_v.asStr().bytes;
        const expected: []const u8 = if (is_priv) "pkcs8" else "spki";
        const is_pkcs1 = if (eq(u8, ts, "pkcs1")) true else if (eq(u8, ts, expected)) false else {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");
            return null;
        };
        return .{ .is_pem = fmt == .pem, .is_pkcs1 = is_pkcs1 };
    }

    fn exportDer(der: []const u8, is_priv: bool, is_pkcs1: bool, is_pem: bool) V {
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        defer mbFreeZero(out_ptr, out_len, is_priv);
        const rc = jex_rsa_export(cPtr(der), der.len, if (is_priv) 1 else 0, if (is_pkcs1) 1 else 0, if (is_pem) 1 else 0, &out_ptr, &out_len);
        if (rc != 0 or out_ptr == null) {
            return Flow.throwError("Error", "RSA key export failed");
        }
        const dup = allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
        return if (is_pem) String.adopt(dup) else BufferBuiltin.makeFromRaw(dup, true);
    }

    pub fn exportKeyObject(k: *const CryptoKeyObj, opt_v: V) V {
        const is_priv = k.key_type == .private;
        const enc = parseRsaExportOpt(opt_v, is_priv) orelse return .undef;
        return exportDer(k.raw, is_priv, enc.is_pkcs1, enc.is_pem);
    }

    pub fn parseIntOpt(v: V, min_v: f64, max_v: f64, type_msg: []const u8, range_msg: []const u8) ?c_int {
        if (!v.isNum()) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", type_msg);
            return null;
        }
        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < min_v or x > max_v) {
            _ = NodeCrypto.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", range_msg);
            return null;
        }
        return @intFromFloat(x);
    }

    fn parseKeygenExponent(opts_v: V) ?u64 {
        const exp_v = CryptoKeyObj.objField(opts_v, "publicExponent");
        if (exp_v.isUndef()) return 65537;
        const ev = parseIntOpt(exp_v, 3.0, 2147483647.0, "The \"options.publicExponent\" property must be of type number", "The value of \"options.publicExponent\" is out of range") orelse return null;
        const exp_u: u64 = @intCast(ev);
        if ((exp_u & 1) == 0) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The \"options.publicExponent\" property must be an odd integer >= 3");
            return null;
        }
        return exp_u;
    }

    pub fn generateKeyPairSync(type_str: []const u8, opts_v: V) V {
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        const bits = parseIntOpt(CryptoKeyObj.objField(opts_v, "modulusLength"), 512.0, 8192.0, "The \"options.modulusLength\" property must be of type number", "The value of \"options.modulusLength\" is out of range") orelse return .undef;
        const exp_u = parseKeygenExponent(opts_v) orelse return .undef;
        var pub_enc: ?RsaExportOpt = null;
        var priv_enc: ?RsaExportOpt = null;
        if (opts_v.asCol().lookup("publicKeyEncoding")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                pub_enc = parseRsaExportOpt(s.*, false) orelse return .undef;
            }
        }

        if (opts_v.asCol().lookup("privateKeyEncoding")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                priv_enc = parseRsaExportOpt(s.*, true) orelse return .undef;
            }
        }
        var pkcs8_ptr: ?[*]u8 = null;
        var pkcs8_len: usize = 0;
        var spki_ptr: ?[*]u8 = null;
        var spki_len: usize = 0;

        defer mbFreeZero(pkcs8_ptr, pkcs8_len, true);
        defer mbFree(spki_ptr);
        const rc = jex_rsa_keygen(bits, @intCast(exp_u), &pkcs8_ptr, &pkcs8_len, &spki_ptr, &spki_len);
        if (rc != 0 or pkcs8_ptr == null or spki_ptr == null) {
            return Flow.throwError("Error", "RSA key generation failed");
        }
        const algo: CryptoKeyObj.AlgoKind = if (eqlCI(type_str, "rsa-pss")) .rsa_pss else .rsa;
        const spki = spki_ptr.?[0..spki_len];
        const pkcs8 = pkcs8_ptr.?[0..pkcs8_len];
        const pub_v = if (pub_enc) |pe| exportDer(spki, false, pe.is_pkcs1, pe.is_pem) else Collection.makeCryptoKey(makeRsaKey(.public, algo, spki, bits, exp_u));

        if (pending != null) return .undef;
        const priv_v = if (priv_enc) |pe| exportDer(pkcs8, true, pe.is_pkcs1, pe.is_pem) else Collection.makeCryptoKey(makeRsaKey(.private, algo, pkcs8, bits, exp_u));
        if (pending != null) {
            pub_v.drop();
            return .undef;
        }
        return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
    }

    const parseSignOpt = NodeCryptoRsaOps.parseSignOpt;
    pub const signRaw = NodeCryptoRsaOps.signRaw;
    pub const signBytes = NodeCryptoRsaOps.signBytes;
    pub const verifyRaw = NodeCryptoRsaOps.verifyRaw;
    pub const verifyBytes = NodeCryptoRsaOps.verifyBytes;
    pub const signOneShot = NodeCryptoRsaOps.signOneShot;
    pub const verifyOneShot = NodeCryptoRsaOps.verifyOneShot;
    const parseOaepOpts = NodeCryptoRsaOps.parseOaepOpts;
    const parsePkcs1OnlyPadding = NodeCryptoRsaOps.parsePkcs1OnlyPadding;
    const runCrypt = NodeCryptoRsaOps.runCrypt;
    pub const publicEncrypt = NodeCryptoRsaOps.publicEncrypt;
    pub const privateDecrypt = NodeCryptoRsaOps.privateDecrypt;
    pub const privateEncrypt = NodeCryptoRsaOps.privateEncrypt;
    pub const publicDecrypt = NodeCryptoRsaOps.publicDecrypt;
    pub const keygenRaw = NodeCryptoRsaOps.keygenRaw;
    pub const parseDerRaw = NodeCryptoRsaOps.parseDerRaw;
    pub const exportPkcs1Raw = NodeCryptoRsaOps.exportPkcs1Raw;
    pub const oaepCryptRaw = NodeCryptoRsaOps.oaepCryptRaw;
};
