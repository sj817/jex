// Classic finite-field Diffie-Hellman (CryptoDhObj), split from node-crypto-dh.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const CryptoPrimeOps = _zls.CryptoPrimeOps;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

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
        const byte_len: usize = if (bits == 0) 1 else (bits + 7) / 8;
        const out_len = @max(min_len, byte_len);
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
        if (gen_v.isUndef() or gen_v.isNil()) {
            return allocator.dupe(u8, &[_]u8{2}) catch @panic("out of memory");
        }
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
            const bits = NodeCrypto.parseRangeInt(
                first,
                2.0,
                8192.0,
                "The \"primeLength\" argument must be of type number",
                "Prime length must be >= 2",
            ) orelse return .undef;
            const gen = parseGenerator(Builtins.arg(args, 1), Builtins.arg(args, 2)) orelse return .undef;
            return allocObj(CryptoPrime.generatePrimeBytes(bits, false), gen);
        }
        const is_str = first.isStr();
        const arg1 = Builtins.arg(args, 1);
        const skip_enc = !is_str and (arg1.isUndef() or arg1.isNil()) and args.len >= 3;
        const gen_idx: usize = if (is_str or skip_enc) 2 else 1;
        var owned_p: ?[]u8 = null;
        const raw_p = CryptoEcdhObj.extractInputBytes(
            first,
            if (is_str) Builtins.arg(args, 1) else .undef,
            &owned_p,
        ) orelse return .undef;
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
        if (!grp.isStr()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"groupName\" argument must be of type string",
            );
        }
        const gname = grp.asStr().bytes;
        const hex: []const u8 = if (eq(u8, gname, "modp1"))
            modp1_hex
        else if (eq(u8, gname, "modp2"))
            modp2_hex
        else if (eq(u8, gname, "modp5"))
            modp5_hex
        else if (eq(u8, gname, "modp14"))
            modp14_hex
        else
            return NodeCrypto.throwCodeError(
                "Error",
                "ERR_CRYPTO_UNKNOWN_DH_GROUP",
                "Unknown group",
            );
        return allocObj(
            BufferBuiltin.encodeString(hex, .hex),
            allocator.dupe(u8, &[_]u8{2}) catch @panic("out of memory"),
        );
    }

    fn clone(self: *const CryptoDhObj) *CryptoDhObj {
        const copy = allocator.create(CryptoDhObj) catch @panic("out of memory");
        copy.* = .{
            .prime = allocator.dupe(u8, self.prime) catch @panic("out of memory"),
            .gen = allocator.dupe(u8, self.gen) catch @panic("out of memory"),
            .priv = if (self.priv) |p|
                allocator.dupe(u8, p) catch @panic("out of memory")
            else
                null,
            .pub_key = if (self.pub_key) |pk|
                allocator.dupe(u8, pk) catch @panic("out of memory")
            else
                null,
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
        if (slot.*) |old| {
            if (zero_old) {
                freeSecret(old);
            } else {
                allocator.free(old);
            }
        }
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
        if (comptime eq(u8, name, "generateKeys")) {
            return self.generateKeys(Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "getPrime")) {
            return CryptoEcdhObj.formatOut(self.prime, Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "getGenerator")) {
            return CryptoEcdhObj.formatOut(self.gen, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "getPublicKey")) {
            if (self.pub_key) |pk| {
                return CryptoEcdhObj.formatOut(pk, Builtins.arg(args, 0));
            }
            return Flow.throwError("Error", "No public key - did you forget to generate one?");
        }
        if (comptime eq(u8, name, "getPrivateKey")) {
            if (self.priv) |pr| {
                return CryptoEcdhObj.formatOut(pr, Builtins.arg(args, 0));
            }
            return Flow.throwError("Error", "No private key - did you forget to generate one?");
        }
        if (comptime eq(u8, name, "setPublicKey") or eq(u8, name, "setPrivateKey")) {
            var owned: ?[]u8 = null;
            const raw = CryptoEcdhObj.extractInputBytes(
                Builtins.arg(args, 0),
                Builtins.arg(args, 1),
                &owned,
            ) orelse return .undef;
            const dup = owned orelse (allocator.dupe(u8, raw) catch @panic("out of memory"));
            if (comptime eq(u8, name, "setPublicKey")) {
                setOwnedBuf(&self.pub_key, dup, false);
            } else {
                setOwnedBuf(&self.priv, dup, true);
            }
            return .undef;
        }

        if (comptime eq(u8, name, "computeSecret")) {
            const pr = self.priv orelse return Flow.throwError(
                "Error",
                "No private key - did you forget to generate one?",
            );
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const other = CryptoEcdhObj.extractInputBytes(
                Builtins.arg(args, 0),
                Builtins.arg(args, 1),
                &owned,
            ) orelse return .undef;
            const sec = modPow(other, pr, self.prime);
            defer freeSecret(sec);
            return CryptoEcdhObj.formatOut(sec, Builtins.arg(args, 2));
        }
        fail("unsupported DiffieHellman method");
    }

    fn getProperty(name: []const u8) V {
        if (eq(u8, name, "verifyError")) return num(0);
        const methods = [_][]const u8{
            "generateKeys",  "getPrime",     "getGenerator",  "getPublicKey", //
            "getPrivateKey", "setPublicKey", "setPrivateKey", "computeSecret",
        };
        for (methods) |m| if (eq(u8, name, m)) fail("DiffieHellman methods require direct calls");
        return .undef;
    }
};

pub const CryptoPrime = CryptoPrimeOps;
