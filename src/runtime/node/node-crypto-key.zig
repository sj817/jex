// Native CryptoKeyObj metadata, algorithm/usage parsers, and JWK helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CryptoHasher = _zls.CryptoHasher;
const Iterator = _zls.Iterator;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CryptoKeyObj = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;

    const KeyType = enum { secret, public, private };

    const AlgoKind = enum {
        hmac,
        aes_gcm,
        aes_cbc,
        aes_ctr,
        hkdf,
        pbkdf2,
        ed25519,
        ecdsa_p256,
        ecdsa_p384,
        ecdh_p256,
        ecdh_p384,
        x25519,
        ml_kem_512,
        ml_kem_768,
        ml_kem_1024,
        rsa,
        rsa_pss,
    };

    const USE_ENCRYPT: u16 = 1;
    const USE_DECRYPT: u16 = 2;
    const USE_SIGN: u16 = 4;
    const USE_VERIFY: u16 = 8;
    const USE_DERIVE_BITS: u16 = 16;
    const USE_DERIVE_KEY: u16 = 32;
    const USE_WRAP_KEY: u16 = 64;
    const USE_UNWRAP_KEY: u16 = 128;

    is_web_key: bool,
    key_type: KeyType,
    algo: AlgoKind,
    hash_algo: ?CryptoHasher.Algo = null,
    aes_bits: u16 = 0,
    rsa_bits: u16 = 0,
    rsa_exp: u64 = 65537,
    extractable: bool = true,
    usages: u16 = 0,
    raw: []u8,

    fn create(
        is_web_key: bool,
        key_type: KeyType,
        algo: AlgoKind,
        hash_algo: ?CryptoHasher.Algo,
        aes_bits: u16,
        extractable: bool,
        usages: u16,
        raw_bytes: []const u8,
    ) *CryptoKeyObj {
        const obj = allocator.create(CryptoKeyObj) catch @panic("out of memory");
        obj.* = .{
            .is_web_key = is_web_key,
            .key_type = key_type,
            .algo = algo,
            .hash_algo = hash_algo,
            .aes_bits = aes_bits,
            .extractable = extractable,
            .usages = usages,
            .raw = allocator.dupe(u8, raw_bytes) catch @panic("out of memory"),
        };
        return obj;
    }

    fn clone(self: *const CryptoKeyObj) *CryptoKeyObj {
        const copy = create(
            self.is_web_key,
            self.key_type,
            self.algo,
            self.hash_algo,
            self.aes_bits,
            self.extractable,
            self.usages,
            self.raw,
        );
        copy.rsa_bits = self.rsa_bits;
        copy.rsa_exp = self.rsa_exp;
        return copy;
    }

    fn deinit(self: *CryptoKeyObj) void {
        if (self.raw.len > 0) std.crypto.secureZero(u8, self.raw);
        allocator.free(self.raw);
        allocator.destroy(self);
    }

    fn objField(v: V, key: []const u8) V {
        if (v.isCol() and v.asCol().kind == .object) {
            if (v.asCol().lookup(key)) |slot| return slot.*;
        }
        return .undef;
    }

    fn algName(v: V) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        const n = objField(v, "name");
        if (n.isStr()) {
            return n.asStr().bytes;
        }
        return null;
    }

    fn parseWebHash(v: V) ?CryptoHasher.Algo {
        const name = algName(v) orelse return null;
        if (eqlCI(name, "SHA-1")) return .sha1;
        if (eqlCI(name, "SHA-256")) return .sha256;
        if (eqlCI(name, "SHA-384")) return .sha384;
        if (eqlCI(name, "SHA-512")) return .sha512;
        return null;
    }

    fn parseAlgoKind(v: V) ?AlgoKind {
        const name = algName(v) orelse return null;
        if (eqlCI(name, "HMAC")) return .hmac;
        if (eqlCI(name, "AES-GCM")) return .aes_gcm;
        if (eqlCI(name, "AES-CBC")) return .aes_cbc;
        if (eqlCI(name, "AES-CTR")) return .aes_ctr;
        if (eqlCI(name, "HKDF")) return .hkdf;
        if (eqlCI(name, "PBKDF2")) return .pbkdf2;
        if (eqlCI(name, "Ed25519")) return .ed25519;
        if (eqlCI(name, "ECDSA")) return .ecdsa_p256;
        if (eqlCI(name, "ECDH")) return .ecdh_p256;
        if (eqlCI(name, "X25519")) return .x25519;
        return null;
    }

    fn parseUsages(v: V) ?u16 {
        if (v.isStr() or !Iterator.canIterate(v)) return null;
        var iter = Iterator.initBorrowed(v);
        defer iter.deinit();
        var mask: u16 = 0;
        while (iter.next()) |item| {
            defer item.drop();
            if (!item.isStr()) return null;
            const s = item.asStr().bytes;
            if (eq(u8, s, "encrypt")) {
                mask |= USE_ENCRYPT;
            } else if (eq(u8, s, "decrypt")) {
                mask |= USE_DECRYPT;
            } else if (eq(u8, s, "sign")) {
                mask |= USE_SIGN;
            } else if (eq(u8, s, "verify")) {
                mask |= USE_VERIFY;
            } else if (eq(u8, s, "deriveBits")) {
                mask |= USE_DERIVE_BITS;
            } else if (eq(u8, s, "deriveKey")) {
                mask |= USE_DERIVE_KEY;
            } else if (eq(u8, s, "wrapKey")) {
                mask |= USE_WRAP_KEY;
            } else if (eq(u8, s, "unwrapKey")) {
                mask |= USE_UNWRAP_KEY;
            } else {
                return null;
            }
        }
        return mask;
    }

    fn jwkAlgName(algo: AlgoKind, hash_algo: ?CryptoHasher.Algo, aes_bits: u16) ?[]const u8 {
        return switch (algo) {
            .hmac => switch (hash_algo orelse return null) {
                .sha1 => "HS1",
                .sha256 => "HS256",
                .sha384 => "HS384",
                .sha512 => "HS512",
                else => null,
            },
            .aes_gcm => if (aes_bits == 128)
                "A128GCM"
            else if (aes_bits == 192)
                "A192GCM"
            else if (aes_bits == 256)
                "A256GCM"
            else
                null,
            .aes_cbc => if (aes_bits == 128)
                "A128CBC"
            else if (aes_bits == 192)
                "A192CBC"
            else if (aes_bits == 256)
                "A256CBC"
            else
                null,
            .aes_ctr => if (aes_bits == 128)
                "A128CTR"
            else if (aes_bits == 192)
                "A192CTR"
            else if (aes_bits == 256)
                "A256CTR"
            else
                null,
            .ed25519 => "Ed25519",
            else => null,
        };
    }

    fn decodeB64Url(s: []const u8) ?[]u8 {
        const len = std.base64.url_safe_no_pad.Decoder.calcSizeForSlice(s) catch return null;
        const out = allocator.alloc(u8, len) catch @panic("out of memory");
        std.base64.url_safe_no_pad.Decoder.decode(out, s) catch {
            allocator.free(out);
            return null;
        };
        return out;
    }
};
