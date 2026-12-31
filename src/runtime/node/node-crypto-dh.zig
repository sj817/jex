// Native node:crypto ECDH, DiffieHellman, prime generation/checking, and KeyObject helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const CryptoEcdhObj = struct {
    const eq = std.mem.eql;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;
    const Curve = enum { p256, p384 };

    curve: Curve,
    priv: [48]u8 = @splat(0),
    has_key: bool = false,
    pub_uncomp: [97]u8 = @splat(0),

    fn errNull(comptime T: type, name: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = NodeCrypto.throwCodeError(name, code, msg);
        return null;
    }
    fn parseCurve(v: V) ?Curve {
        if (!v.isStr()) return errNull(Curve, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"curveName\" argument must be of type string");
        const s = v.asStr().bytes;
        if (eq(u8, s, "prime256v1") or eq(u8, s, "secp256r1") or eq(u8, s, "P-256")) return .p256;
        if (eq(u8, s, "secp384r1") or eq(u8, s, "P-384")) return .p384;
        return errNull(Curve, "TypeError", "ERR_CRYPTO_ECDH_INVALID_CURVE", "Invalid curve name");
    }
    fn create(args: []const V) V {
        defer Builtins.release(args);
        const curve = parseCurve(Builtins.arg(args, 0)) orelse return .undef;
        const obj = allocator.create(CryptoEcdhObj) catch @panic("out of memory");
        obj.* = .{ .curve = curve };
        return Collection.makePtr(.crypto_ecdh, "crypto_ecdh", obj);
    }
    fn clone(self: *const CryptoEcdhObj) *CryptoEcdhObj {
        const copy = allocator.create(CryptoEcdhObj) catch @panic("out of memory");
        copy.* = self.*;
        return copy;
    }
    fn deinit(self: *CryptoEcdhObj) void {
        std.crypto.secureZero(u8, &self.priv);
        allocator.destroy(self);
    }
    fn decodePointCurve(comptime C: type, raw: []const u8) ?[97]u8 {
        const pt = C.fromSec1(raw) catch return null;
        pt.rejectIdentity() catch return null;
        const sec1 = pt.toUncompressedSec1();
        var out: [97]u8 = @splat(0);
        @memcpy(out[0..sec1.len], &sec1);
        return out;
    }
    fn decodePubPoint(curve: Curve, raw: []const u8) ?[97]u8 {
        return if (curve == .p256) decodePointCurve(P256, raw) else decodePointCurve(P384, raw);
    }
    fn extractInputBytes(val_v: V, enc_v: V, owned_out: *?[]u8) ?[]const u8 {
        return NodeCryptoCipher.extractEncodedBytes(val_v, if (enc_v.isNil()) .undef else enc_v, owned_out);
    }
    fn formatOut(raw: []const u8, enc_v: V) V {
        if (enc_v.isUndef() or enc_v.isNil()) return BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
        const enc = BufferBuiltin.parseEncoding(enc_v) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
        return BufferBuiltin.decodeBytes(raw, enc);
    }
    fn formatPubKey(curve: Curve, uncomp: *const [97]u8, enc_v: V, fmt_v: V) V {
        const clen: usize = if (curve == .p256) 32 else 48;
        const ulen: usize = 1 + 2 * clen;
        if (fmt_v.isUndef() or fmt_v.isNil() or (fmt_v.isStr() and eq(u8, fmt_v.asStr().bytes, "uncompressed"))) return formatOut(uncomp[0..ulen], enc_v);
        if (fmt_v.isStr() and (eq(u8, fmt_v.asStr().bytes, "compressed") or eq(u8, fmt_v.asStr().bytes, "hybrid"))) {
            const is_comp = fmt_v.asStr().bytes[0] == 'c';
            const len: usize = if (is_comp) 1 + clen else ulen;
            var buf: [97]u8 = undefined;
            buf[0] = (if (is_comp) @as(u8, 0x02) else 0x06) + @intFromBool((uncomp[ulen - 1] & 1) != 0);
            @memcpy(buf[1..len], uncomp[1..len]);
            return formatOut(buf[0..len], enc_v);
        }
        return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_ECDH_INVALID_FORMAT", "Invalid ECDH format");
    }
    fn deriveCurve(comptime C: type, raw_priv: []const u8, out_priv: *[48]u8, out_pub: *[97]u8) bool {
        const slen = C.scalar.encoded_length;
        if (raw_priv.len == 0 or raw_priv.len > slen) return false;
        var padded: [slen]u8 = @splat(0);
        @memcpy(padded[slen - raw_priv.len .. slen], raw_priv);
        const sc = C.scalar.Scalar.fromBytes(padded, .big) catch return false;
        if (sc.isZero()) return false;
        const pt = C.basePoint.mul(padded, .big) catch return false;
        const sec1 = pt.toUncompressedSec1();
        @memcpy(out_priv[0..slen], &padded);
        @memcpy(out_pub[0..sec1.len], &sec1);
        return true;
    }
    fn deriveFromScalar(curve: Curve, raw_priv: []const u8, out_priv: *[48]u8, out_pub: *[97]u8) bool {
        return if (curve == .p256) deriveCurve(P256, raw_priv, out_priv, out_pub) else deriveCurve(P384, raw_priv, out_priv, out_pub);
    }
    fn generateKeys(self: *CryptoEcdhObj, enc_v: V, fmt_v: V) V {
        const slen: usize = if (self.curve == .p256) 32 else 48;
        var cand: [48]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &cand);
        while (true) {
            global_io.randomSecure(cand[0..slen]) catch global_io.random(cand[0..slen]);
            if (deriveFromScalar(self.curve, cand[0..slen], &self.priv, &self.pub_uncomp)) break;
        }
        self.has_key = true;
        return formatPubKey(self.curve, &self.pub_uncomp, enc_v, fmt_v);
    }
    fn computeSharedCurve(comptime C: type, priv: *const [48]u8, other_raw: []const u8, out_enc: V) V {
        const slen = C.scalar.encoded_length;
        const pt = C.fromSec1(other_raw) catch return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY", "Public key is not valid for specified curve");
        pt.rejectIdentity() catch return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY", "Public key is not valid for specified curve");
        const shared = pt.mul(priv[0..slen].*, .big) catch return Flow.throwError("Error", "ECDH computeSecret failed");
        const sec1 = shared.toUncompressedSec1();
        return formatOut(sec1[1 .. 1 + slen], out_enc);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.crypto_ecdh.?;
        if (comptime eq(u8, name, "generateKeys")) return self.generateKeys(Builtins.arg(args, 0), Builtins.arg(args, 1));
        if (comptime eq(u8, name, "getPublicKey")) {
            if (!self.has_key) return Flow.throwError("Error", "Failed to get ECDH public key");
            return formatPubKey(self.curve, &self.pub_uncomp, Builtins.arg(args, 0), Builtins.arg(args, 1));
        }
        if (comptime eq(u8, name, "getPrivateKey")) {
            if (!self.has_key) return Flow.throwError("Error", "Failed to get ECDH private key");
            return formatOut(self.priv[0..(if (self.curve == .p256) @as(usize, 32) else 48)], Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "setPrivateKey")) {
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const raw = extractInputBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
            if (!deriveFromScalar(self.curve, raw, &self.priv, &self.pub_uncomp)) return Flow.throwError("Error", "Private key is not valid for specified curve");
            self.has_key = true;
            return .undef;
        }
        if (comptime eq(u8, name, "computeSecret")) {
            if (!self.has_key) return Flow.throwError("Error", "Key has not been generated");
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const other_raw = extractInputBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
            const out_enc = Builtins.arg(args, 2);
            return if (self.curve == .p256) computeSharedCurve(P256, &self.priv, other_raw, out_enc) else computeSharedCurve(P384, &self.priv, other_raw, out_enc);
        }
        fail("unsupported ECDH method");
    }
    fn convertKey(args: []const V) V {
        defer Builtins.release(args);
        const curve = parseCurve(Builtins.arg(args, 1)) orelse return .undef;
        var owned: ?[]u8 = null;
        defer if (owned) |b| allocator.free(b);
        const raw = extractInputBytes(Builtins.arg(args, 0), Builtins.arg(args, 2), &owned) orelse return .undef;
        const uncomp = decodePubPoint(curve, raw) orelse return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY", "Failed to convert key");
        return formatPubKey(curve, &uncomp, Builtins.arg(args, 3), Builtins.arg(args, 4));
    }
    fn getProperty(name: []const u8) V {
        const methods = [_][]const u8{ "generateKeys", "getPublicKey", "getPrivateKey", "setPrivateKey", "computeSecret" };
        for (methods) |m| if (eq(u8, name, m)) fail("ECDH methods require direct calls");
        return .undef;
    }
};

pub const CryptoDhObj = struct {
    const eq = std.mem.eql;
    const Big = std.math.big.int.Managed;
    const Limb = std.math.big.Limb;

    const modp_base = "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a63";
    const modp_mid = modp_base ++ "7ed6b0bff5cb6f406b7edee386bfb5a899fa5ae9f24117c4b1fe649286651ece";
    const modp_ext = modp_mid ++ "45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca";
    const modp1_hex = modp_base ++ "a3620ffffffffffffffff";
    const modp2_hex = modp_mid ++ "65381ffffffffffffffff";
    const modp5_hex = modp_ext ++ "237327ffffffffffffffff";
    const modp14_hex = modp_ext ++ "18217c32905e462e36ce3be39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa051015728e5a8aacaa68ffffffffffffffff";

    prime: []u8,
    gen: []u8,
    priv: ?[]u8 = null,
    pub_key: ?[]u8 = null,

    fn bigZero() Big {
        return Big.init(allocator) catch @panic("out of memory");
    }
    fn bigSet(val: anytype) Big {
        return Big.initSet(allocator, val) catch @panic("out of memory");
    }
    fn bigFromBeBytes(bytes: []const u8) Big {
        var trimmed = bytes;
        while (trimmed.len > 0 and trimmed[0] == 0) trimmed = trimmed[1..];
        if (trimmed.len == 0) return bigSet(@as(u64, 0));
        const limb_bytes = @sizeOf(Limb);
        const n_limbs = (trimmed.len + limb_bytes - 1) / limb_bytes;
        var res = Big.initCapacity(allocator, n_limbs) catch @panic("out of memory");
        @memset(res.limbs[0..n_limbs], 0);
        for (0..trimmed.len) |i| {
            const sh: std.math.Log2Int(Limb) = @intCast((i % limb_bytes) * 8);
            res.limbs[i / limb_bytes] |= @as(Limb, trimmed[trimmed.len - 1 - i]) << sh;
        }
        res.setMetadata(true, n_limbs);
        res.normalize(n_limbs);
        return res;
    }
    fn bigToBeBytes(m: *const Big, min_len: usize) []u8 {
        const bits = m.bitCountAbs();
        const out_len = @max(min_len, if (bits == 0) @as(usize, 1) else (bits + 7) / 8);
        const out = allocator.alloc(u8, out_len) catch @panic("out of memory");
        @memset(out, 0);
        const mc = m.toConst();
        const limb_bytes = @sizeOf(Limb);
        for (0..@min(out_len, mc.limbs.len * limb_bytes)) |i| {
            const sh: std.math.Log2Int(Limb) = @intCast((i % limb_bytes) * 8);
            out[out_len - 1 - i] = @truncate(mc.limbs[i / limb_bytes] >> sh);
        }
        return out;
    }
    fn modPowManaged(base_m: *const Big, exp_m: *const Big, mod_m: *const Big) Big {
        if (mod_m.toConst().orderAgainstScalar(1) != .gt) return bigSet(@as(u64, 0));
        var result = bigSet(@as(u64, 1));
        var q = bigZero();
        defer q.deinit();
        var cur = bigZero();
        defer cur.deinit();
        var tmp = bigZero();
        defer tmp.deinit();
        q.divTrunc(&cur, base_m, mod_m) catch @panic("out of memory");
        const ebits = exp_m.bitCountAbs();
        const ec = exp_m.toConst();
        const limb_bits = @bitSizeOf(Limb);
        for (0..ebits) |bit_i| {
            const bit_sh: std.math.Log2Int(Limb) = @intCast(bit_i % limb_bits);
            if (((ec.limbs[bit_i / limb_bits] >> bit_sh) & 1) != 0) {
                tmp.mul(&result, &cur) catch @panic("out of memory");
                q.divTrunc(&result, &tmp, mod_m) catch @panic("out of memory");
            }
            if (bit_i + 1 < ebits) {
                tmp.sqr(&cur) catch @panic("out of memory");
                q.divTrunc(&cur, &tmp, mod_m) catch @panic("out of memory");
            }
        }
        return result;
    }
    fn modPow(base_b: []const u8, exp_b: []const u8, mod_b: []const u8) []u8 {
        var bm = bigFromBeBytes(base_b);
        defer bm.deinit();
        var em = bigFromBeBytes(exp_b);
        defer em.deinit();
        var mm = bigFromBeBytes(mod_b);
        defer mm.deinit();
        var res = modPowManaged(&bm, &em, &mm);
        defer res.deinit();
        return bigToBeBytes(&res, mod_b.len);
    }
    fn allocObj(prime_owned: []u8, gen_owned: []u8) V {
        const obj = allocator.create(CryptoDhObj) catch @panic("out of memory");
        obj.* = .{ .prime = prime_owned, .gen = gen_owned };
        return Collection.makePtr(.crypto_dh, "crypto_dh", obj);
    }
    fn parseGenerator(gen_v: V, enc_v: V) ?[]u8 {
        if (gen_v.isUndef() or gen_v.isNil()) return allocator.dupe(u8, &[_]u8{2}) catch @panic("out of memory");
        if (gen_v.isNum()) {
            const n = gen_v.asNum();
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 1.0 or n > NodeCrypto.max_safe_int)
                return CryptoEcdhObj.errNull([]u8, "RangeError", "ERR_OUT_OF_RANGE", "Invalid generator");
            var g = bigSet(@as(u64, @intFromFloat(n)));
            defer g.deinit();
            return bigToBeBytes(&g, 1);
        }
        var owned: ?[]u8 = null;
        const raw = CryptoEcdhObj.extractInputBytes(gen_v, enc_v, &owned) orelse return null;
        return owned orelse (allocator.dupe(u8, raw) catch @panic("out of memory"));
    }
    fn createDiffieHellman(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first.isNum()) {
            const bits = NodeCrypto.parseRangeInt(first, 2.0, 8192.0, "The \"primeLength\" argument must be of type number", "Prime length must be >= 2") orelse return .undef;
            const gen = parseGenerator(Builtins.arg(args, 1), Builtins.arg(args, 2)) orelse return .undef;
            return allocObj(CryptoPrime.generatePrimeBytes(bits, false), gen);
        }
        const is_str = first.isStr();
        const skip_enc = !is_str and (Builtins.arg(args, 1).isUndef() or Builtins.arg(args, 1).isNil()) and args.len >= 3;
        const gen_idx: usize = if (is_str or skip_enc) 2 else 1;
        var owned_p: ?[]u8 = null;
        const raw_p = CryptoEcdhObj.extractInputBytes(first, if (is_str) Builtins.arg(args, 1) else .undef, &owned_p) orelse return .undef;
        const prime = owned_p orelse (allocator.dupe(u8, raw_p) catch @panic("out of memory"));
        if (prime.len == 0) {
            allocator.free(prime);
            return NodeCrypto.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Prime cannot be empty");
        }
        const gen = parseGenerator(Builtins.arg(args, gen_idx), Builtins.arg(args, gen_idx + 1)) orelse {
            allocator.free(prime);
            return .undef;
        };
        return allocObj(prime, gen);
    }
    fn getDiffieHellman(args: []const V) V {
        defer Builtins.release(args);
        const grp = Builtins.arg(args, 0);
        if (!grp.isStr()) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"groupName\" argument must be of type string");
        const hex: []const u8 = if (eq(u8, grp.asStr().bytes, "modp1")) modp1_hex else if (eq(u8, grp.asStr().bytes, "modp2")) modp2_hex else if (eq(u8, grp.asStr().bytes, "modp5")) modp5_hex else if (eq(u8, grp.asStr().bytes, "modp14")) modp14_hex else return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_UNKNOWN_DH_GROUP", "Unknown group");
        return allocObj(BufferBuiltin.encodeString(hex, .hex), allocator.dupe(u8, &[_]u8{2}) catch @panic("out of memory"));
    }
    fn clone(self: *const CryptoDhObj) *CryptoDhObj {
        const copy = allocator.create(CryptoDhObj) catch @panic("out of memory");
        copy.* = .{
            .prime = allocator.dupe(u8, self.prime) catch @panic("out of memory"),
            .gen = allocator.dupe(u8, self.gen) catch @panic("out of memory"),
            .priv = if (self.priv) |p| allocator.dupe(u8, p) catch @panic("out of memory") else null,
            .pub_key = if (self.pub_key) |pk| allocator.dupe(u8, pk) catch @panic("out of memory") else null,
        };
        return copy;
    }
    fn freeSecret(buf: []u8) void {
        std.crypto.secureZero(u8, buf);
        allocator.free(buf);
    }
    fn deinit(self: *CryptoDhObj) void {
        allocator.free(self.prime);
        allocator.free(self.gen);
        if (self.priv) |p| freeSecret(p);
        if (self.pub_key) |pk| allocator.free(pk);
        allocator.destroy(self);
    }
    fn setOwnedBuf(slot: *?[]u8, new_buf: []u8, zero_old: bool) void {
        if (slot.*) |old| if (zero_old) freeSecret(old) else allocator.free(old);
        slot.* = new_buf;
    }
    fn generateKeys(self: *CryptoDhObj, enc_v: V) V {
        const raw_rand = allocator.alloc(u8, self.prime.len) catch @panic("out of memory");
        defer freeSecret(raw_rand);
        NodeCrypto.fillRandom(raw_rand);
        var pm = bigFromBeBytes(self.prime);
        defer pm.deinit();
        var priv_m = bigSet(@as(u64, 1));
        defer priv_m.deinit();
        if (pm.toConst().orderAgainstScalar(3) == .gt) {
            var span = bigZero();
            defer span.deinit();
            span.addScalar(&pm, @as(i32, -3)) catch @panic("out of memory");
            var rm = bigFromBeBytes(raw_rand);
            defer rm.deinit();
            var q = bigZero();
            defer q.deinit();
            q.divTrunc(&priv_m, &rm, &span) catch @panic("out of memory");
            priv_m.addScalar(&priv_m, @as(i32, 2)) catch @panic("out of memory");
        }
        const priv_b = bigToBeBytes(&priv_m, self.prime.len);
        const pub_b = modPow(self.gen, priv_b, self.prime);
        setOwnedBuf(&self.priv, priv_b, true);
        setOwnedBuf(&self.pub_key, pub_b, false);
        return CryptoEcdhObj.formatOut(self.pub_key.?, enc_v);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.crypto_dh.?;
        if (comptime eq(u8, name, "generateKeys")) return self.generateKeys(Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getPrime")) return CryptoEcdhObj.formatOut(self.prime, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getGenerator")) return CryptoEcdhObj.formatOut(self.gen, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getPublicKey")) return if (self.pub_key) |pk| CryptoEcdhObj.formatOut(pk, Builtins.arg(args, 0)) else Flow.throwError("Error", "No public key - did you forget to generate one?");
        if (comptime eq(u8, name, "getPrivateKey")) return if (self.priv) |pr| CryptoEcdhObj.formatOut(pr, Builtins.arg(args, 0)) else Flow.throwError("Error", "No private key - did you forget to generate one?");
        if (comptime eq(u8, name, "setPublicKey") or eq(u8, name, "setPrivateKey")) {
            var owned: ?[]u8 = null;
            const raw = CryptoEcdhObj.extractInputBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
            const dup = owned orelse (allocator.dupe(u8, raw) catch @panic("out of memory"));
            if (comptime eq(u8, name, "setPublicKey")) setOwnedBuf(&self.pub_key, dup, false) else setOwnedBuf(&self.priv, dup, true);
            return .undef;
        }
        if (comptime eq(u8, name, "computeSecret")) {
            const pr = self.priv orelse return Flow.throwError("Error", "No private key - did you forget to generate one?");
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const other = CryptoEcdhObj.extractInputBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
            const sec = modPow(other, pr, self.prime);
            defer freeSecret(sec);
            return CryptoEcdhObj.formatOut(sec, Builtins.arg(args, 2));
        }
        fail("unsupported DiffieHellman method");
    }
    fn getProperty(name: []const u8) V {
        if (eq(u8, name, "verifyError")) return num(0);
        const methods = [_][]const u8{ "generateKeys", "getPrime", "getGenerator", "getPublicKey", "getPrivateKey", "setPublicKey", "setPrivateKey", "computeSecret" };
        for (methods) |m| if (eq(u8, name, m)) fail("DiffieHellman methods require direct calls");
        return .undef;
    }
};

pub const CryptoPrime = struct {
    const Big = std.math.big.int.Managed;
    const Limb = std.math.big.Limb;
    const small_primes = [_]u64{ 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83, 89, 97, 101, 103, 107, 109, 113, 127 };

    fn modSmallPrime(n: *const Big, p: u64) u64 {
        const nc = n.toConst();
        var rem: u128 = 0;
        var idx = nc.limbs.len;
        while (idx > 0) {
            idx -= 1;
            rem = ((rem << @bitSizeOf(Limb)) | nc.limbs[idx]) % p;
        }
        return @intCast(rem);
    }
    fn trailingZeros(n: *const Big) usize {
        var tz: usize = 0;
        for (n.toConst().limbs) |limb| {
            if (limb == 0) tz += @bitSizeOf(Limb) else return tz + @ctz(limb);
        }
        return tz;
    }
    fn millerRabinWitness(n: *const Big, n_minus_1: *const Big, d: *const Big, shift_s: usize, span: *const Big, rand_buf: []u8) bool {
        NodeCrypto.fillRandom(rand_buf);
        var rm = CryptoDhObj.bigFromBeBytes(rand_buf);
        defer rm.deinit();
        var q = CryptoDhObj.bigZero();
        defer q.deinit();
        var base_a = CryptoDhObj.bigZero();
        defer base_a.deinit();
        q.divTrunc(&base_a, &rm, span) catch @panic("out of memory");
        base_a.addScalar(&base_a, @as(i32, 2)) catch @panic("out of memory");
        var x = CryptoDhObj.modPowManaged(&base_a, d, n);
        defer x.deinit();
        if (x.toConst().orderAgainstScalar(1) == .eq or x.order(n_minus_1.*) == .eq) return true;
        var sq = CryptoDhObj.bigZero();
        defer sq.deinit();
        for (1..shift_s) |_| {
            sq.sqr(&x) catch @panic("out of memory");
            q.divTrunc(&x, &sq, n) catch @panic("out of memory");
            if (x.order(n_minus_1.*) == .eq) return true;
            if (x.toConst().orderAgainstScalar(1) == .eq) return false;
        }
        return false;
    }
    fn checkPrimeManaged(n: *const Big, rounds: usize) bool {
        if (!n.isPositive() or n.toConst().orderAgainstScalar(2) == .lt) return false;
        if (n.toConst().orderAgainstScalar(2) == .eq or n.toConst().orderAgainstScalar(3) == .eq) return true;
        if (n.isEven()) return false;
        const nc = n.toConst();
        for (small_primes) |sp| if (modSmallPrime(n, sp) == 0) return nc.limbs.len == 1 and nc.limbs[0] == sp;
        var n_minus_1 = CryptoDhObj.bigZero();
        defer n_minus_1.deinit();
        n_minus_1.addScalar(n, @as(i32, -1)) catch @panic("out of memory");
        const shift_s = trailingZeros(&n_minus_1);
        var d = CryptoDhObj.bigZero();
        defer d.deinit();
        d.shiftRight(&n_minus_1, shift_s) catch @panic("out of memory");
        var span = CryptoDhObj.bigZero();
        defer span.deinit();
        span.addScalar(n, @as(i32, -3)) catch @panic("out of memory");
        const rand_buf = allocator.alloc(u8, (n.bitCountAbs() + 7) / 8) catch @panic("out of memory");
        defer allocator.free(rand_buf);
        for (0..(if (rounds == 0) 16 else rounds)) |_| if (!millerRabinWitness(n, &n_minus_1, &d, shift_s, &span, rand_buf)) return false;
        return true;
    }
    fn generatePrimeBytes(bits: usize, safe: bool) []u8 {
        const byte_len = (bits + 7) / 8;
        const buf = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        const top_mask: u8 = @as(u8, 1) << @as(u3, @intCast((bits - 1) % 8));
        const clear_mask: u8 = @truncate((@as(u16, 1) << @as(u4, @intCast(((bits - 1) % 8) + 1))) - 1);
        while (true) {
            NodeCrypto.fillRandom(buf);
            buf[0] = (buf[0] & clear_mask) | top_mask;
            buf[byte_len - 1] |= if (safe and bits >= 4) @as(u8, 3) else @as(u8, 1);
            var cand = CryptoDhObj.bigFromBeBytes(buf);
            defer cand.deinit();
            if (!safe) {
                if (checkPrimeManaged(&cand, 20)) return buf;
                continue;
            }
            var sophie = CryptoDhObj.bigZero();
            defer sophie.deinit();
            sophie.shiftRight(&cand, 1) catch @panic("out of memory");
            if (checkPrimeManaged(&sophie, 20) and checkPrimeManaged(&cand, 20)) return buf;
        }
    }
    fn readOptBool(opts: V, key: []const u8, out: *bool) bool {
        const fv = CryptoKeyObj.objField(opts, key);
        if (fv.isUndef()) return true;
        if (!fv.isBool()) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "Option property must be of type boolean");
            return false;
        }
        out.* = fv.asBool();
        return true;
    }
    fn checkPrimeSync(args: []const V) V {
        defer Builtins.release(args);
        var checks: usize = 16;
        const opts = Builtins.arg(args, 1);
        if (!opts.isUndef() and !opts.isNil()) {
            if (!opts.isCol() or opts.asCol().kind != .object) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            const cv = CryptoKeyObj.objField(opts, "checks");
            if (!cv.isUndef()) {
                checks = NodeCrypto.parseRangeInt(cv, 0.0, 2147483647.0, "The \"options.checks\" property must be of type number", "Invalid checks value") orelse return .undef;
                if (checks == 0) checks = 16;
            }
        }
        const cand_v = Builtins.arg(args, 0);
        if (comptime feat.bigint) if (BigIntBuiltin.isBigInt(cand_v)) {
            const bv = &cand_v.asCol().data.bigint.?.val;
            if (!bv.isPositive() and !bv.eqlZero()) return NodeCrypto.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Candidate cannot be negative");
            return boolean(checkPrimeManaged(bv, checks));
        };
        const bytes = BinaryViews.extractBytes(cand_v) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"candidate\" argument must be a BigInt, Buffer, TypedArray, DataView, or ArrayBuffer");
        var big_val = CryptoDhObj.bigFromBeBytes(bytes);
        defer big_val.deinit();
        return boolean(checkPrimeManaged(&big_val, checks));
    }
    fn generatePrimeSync(args: []const V) V {
        defer Builtins.release(args);
        const size = NodeCrypto.parseRangeInt(Builtins.arg(args, 0), 2.0, 8192.0, "The \"size\" argument must be of type number", "The value of \"size\" is out of range") orelse return .undef;
        var want_bigint = false;
        var safe = false;
        const opts = Builtins.arg(args, 1);
        if (!opts.isUndef() and !opts.isNil()) {
            if (!opts.isCol() or opts.asCol().kind != .object) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            if (!readOptBool(opts, "bigint", &want_bigint) or !readOptBool(opts, "safe", &safe)) return .undef;
        }
        if (safe and size < 3) return NodeCrypto.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Safe prime size must be at least 3 bits");
        const bytes = generatePrimeBytes(size, safe);
        if (want_bigint) {
            defer allocator.free(bytes);
            if (comptime feat.bigint) return BigIntBuiltin.make(BigIntObj.createManaged(CryptoDhObj.bigFromBeBytes(bytes)));
            fail("generatePrimeSync bigint option requires BigInt support");
        }
        return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(bytes)));
    }
    fn keyObjectFrom(args: []const V) V {
        defer Builtins.release(args);
        const key_v = Builtins.arg(args, 0);
        if (!key_v.isCol() or key_v.asCol().kind != .crypto_key or !key_v.asCol().data.crypto_key.?.is_web_key)
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"key\" argument must be an instance of CryptoKey");
        const src = key_v.asCol().data.crypto_key.?;
        return Collection.makeCryptoKey(CryptoKeyObj.create(false, src.key_type, src.algo, src.hash_algo, src.aes_bits, src.extractable, src.usages, src.raw));
    }
    fn sameAsymAlgo(a: CryptoKeyObj.AlgoKind, b: CryptoKeyObj.AlgoKind) bool {
        if (a == b) return true;
        if (NodeCryptoEc.isP256(a) and NodeCryptoEc.isP256(b)) return true;
        if (NodeCryptoEc.isP384(a) and NodeCryptoEc.isP384(b)) return true;
        return false;
    }
    fn keyEquals(self: *const CryptoKeyObj, other_v: V) V {
        if (!other_v.isCol() or other_v.asCol().kind != .crypto_key)
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"otherKeyObject\" argument must be an instance of KeyObject");
        const other = other_v.asCol().data.crypto_key.?;
        if (self.key_type != other.key_type or self.raw.len != other.raw.len) return boolean(false);
        if (self.key_type != .secret and !sameAsymAlgo(self.algo, other.algo)) return boolean(false);
        var diff: u8 = 0;
        for (self.raw, other.raw) |lhs, rhs| diff |= lhs ^ rhs;
        return boolean(diff == 0);
    }
};
