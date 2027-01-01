// Native node:crypto prime generation and primality checks (CryptoPrimeOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CryptoPrimeOps = struct {
    const Big = std.math.big.int.Managed;
    const Limb = std.math.big.Limb;
    const small_primes = [_]u64{
        3,  5,  7,  11, 13,  17,  19,  23,  29,  31,
        37, 41, 43, 47, 53,  59,  61,  67,  71,  73,
        79, 83, 89, 97, 101, 103, 107, 109, 113, 127,
    };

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

    fn millerRabinWitness(
        n: *const Big,
        n_minus_1: *const Big,
        d: *const Big,
        shift_s: usize,
        span: *const Big,
        rand_buf: []u8,
    ) bool {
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
        if (x.toConst().orderAgainstScalar(1) == .eq or x.order(n_minus_1.*) == .eq) {
            return true;
        }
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
        if (n.toConst().orderAgainstScalar(2) == .eq or n.toConst().orderAgainstScalar(3) == .eq) {
            return true;
        }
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
        const iters = if (rounds == 0) 16 else rounds;
        for (0..iters) |_| {
            if (!millerRabinWitness(
                n,
                &n_minus_1,
                &d,
                shift_s,
                &span,
                rand_buf,
            )) return false;
        }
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
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "Option property must be of type boolean",
            );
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
            if (!opts.isCol() or opts.asCol().kind != .object) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            const cv = CryptoKeyObj.objField(opts, "checks");
            if (!cv.isUndef()) {
                checks = NodeCrypto.parseRangeInt(
                    cv,
                    0.0,
                    2147483647.0,
                    "The \"options.checks\" property must be of type number",
                    "Invalid checks value",
                ) orelse return .undef;
                if (checks == 0) checks = 16;
            }
        }
        const cand_v = Builtins.arg(args, 0);

        if (comptime feat.bigint) {
            if (BigIntBuiltin.isBigInt(cand_v)) {
                const bv = &cand_v.asCol().data.bigint.?.val;
                if (!bv.isPositive() and !bv.eqlZero()) {
                    return NodeCrypto.throwCodeError(
                        "RangeError",
                        "ERR_OUT_OF_RANGE",
                        "Candidate cannot be negative",
                    );
                }
                return boolean(checkPrimeManaged(bv, checks));
            }
        }
        const bytes = BinaryViews.extractBytes(cand_v) orelse return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"candidate\" argument must be a BigInt, Buffer, TypedArray, DataView, or ArrayBuffer",
        );
        var big_val = CryptoDhObj.bigFromBeBytes(bytes);

        defer big_val.deinit();
        return boolean(checkPrimeManaged(&big_val, checks));
    }

    fn generatePrimeSync(args: []const V) V {
        defer Builtins.release(args);
        const size = NodeCrypto.parseRangeInt(
            Builtins.arg(args, 0),
            2.0,
            8192.0,
            "The \"size\" argument must be of type number",
            "The value of \"size\" is out of range",
        ) orelse return .undef;
        var want_bigint = false;
        var safe = false;
        const opts = Builtins.arg(args, 1);
        if (!opts.isUndef() and !opts.isNil()) {
            if (!opts.isCol() or opts.asCol().kind != .object) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            if (!readOptBool(opts, "bigint", &want_bigint) or !readOptBool(opts, "safe", &safe)) {
                return .undef;
            }
        }

        if (safe and size < 3) {
            return NodeCrypto.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "Safe prime size must be at least 3 bits",
            );
        }
        const bytes = generatePrimeBytes(size, safe);
        if (want_bigint) {
            defer allocator.free(bytes);
            if (comptime feat.bigint) {
                return BigIntBuiltin.make(BigIntObj.createManaged(CryptoDhObj.bigFromBeBytes(bytes)));
            }
            fail("generatePrimeSync bigint option requires BigInt support");
        }

        return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(bytes)));
    }

    fn keyObjectFrom(args: []const V) V {
        defer Builtins.release(args);
        const key_v = Builtins.arg(args, 0);
        if (!key_v.isCol() or key_v.asCol().kind != .crypto_key or
            !key_v.asCol().data.crypto_key.?.is_web_key)
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"key\" argument must be an instance of CryptoKey",
            );
        const src = key_v.asCol().data.crypto_key.?;
        return Collection.makeCryptoKey(CryptoKeyObj.create(
            false,
            src.key_type,
            src.algo,
            src.hash_algo,
            src.aes_bits,
            src.extractable,
            src.usages,
            src.raw,
        ));
    }

    fn sameAsymAlgo(a: CryptoKeyObj.AlgoKind, b: CryptoKeyObj.AlgoKind) bool {
        if (a == b) return true;
        if (NodeCryptoEc.isP256(a) and NodeCryptoEc.isP256(b)) return true;
        if (NodeCryptoEc.isP384(a) and NodeCryptoEc.isP384(b)) return true;
        return false;
    }

    fn keyEquals(self: *const CryptoKeyObj, other_v: V) V {
        if (!other_v.isCol() or other_v.asCol().kind != .crypto_key)
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"otherKeyObject\" argument must be an instance of KeyObject",
            );
        const other = other_v.asCol().data.crypto_key.?;
        if (self.key_type != other.key_type or self.raw.len != other.raw.len) {
            return boolean(false);
        }

        if (self.key_type != .secret and !sameAsymAlgo(self.algo, other.algo)) {
            return boolean(false);
        }

        var diff: u8 = 0;
        for (self.raw, other.raw) |lhs, rhs| diff |= lhs ^ rhs;
        return boolean(diff == 0);
    }
};
