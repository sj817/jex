// Native node:crypto scryptSync, hkdfSync, and getCiphers, split from node-crypto-cipher-ops.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoHasher = _zls.CryptoHasher;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoCipherOps = _zls.NodeCryptoCipherOps;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoCipherKdf = struct {
    const eq = std.mem.eql;
    const errNull = NodeCryptoCipherOps.errNull;
    const extractBytesArg = NodeCryptoCipherOps.extractBytesArg;

    pub fn parseScryptOpt(opts: *Collection, k1: []const u8, k2: ?[]const u8, default_val: u64) ?u64 {
        const s1 = opts.lookup(k1);
        const s2 = if (k2) |k| opts.lookup(k) else null;
        const has1 = s1 != null and !s1.?.*.isUndef();
        const has2 = s2 != null and !s2.?.*.isUndef();
        if (has1 and has2) {
            return errNull(u64, "RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
        }
        const v: V = if (has1)
            s1.?.*
        else if (has2)
            s2.?.*
        else
            return default_val;
        if (!v.isNum()) {
            return errNull(u64, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid scrypt option type");
        }
        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < 0.0 or x > NodeCrypto.max_safe_int)
            return errNull(u64, "RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
        return @intFromFloat(x);
    }

    pub fn scryptSync(args: []const V) V {
        defer Builtins.release(args);
        const pw = extractBytesArg(Builtins.arg(args, 0)) orelse return .undef;
        const salt = extractBytesArg(Builtins.arg(args, 1)) orelse return .undef;
        const keylen = NodeCrypto.parseRangeInt(
            Builtins.arg(args, 2),
            0.0,
            @floatFromInt(NodeCrypto.max_bytes),
            "The \"keylen\" argument must be of type number",
            "The value of \"keylen\" is out of range",
        ) orelse return .undef;
        var n_val: u64 = 16384;
        var r_val: u64 = 8;
        var p_val: u64 = 1;
        var maxmem: u64 = 32 * 1024 * 1024;
        const opts_v = Builtins.arg(args, 3);

        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            n_val = parseScryptOpt(opts_v.asCol(), "N", "cost", n_val) orelse return .undef;
            r_val = parseScryptOpt(opts_v.asCol(), "r", "blockSize", r_val) orelse return .undef;
            p_val = parseScryptOpt(opts_v.asCol(), "p", "parallelization", p_val) orelse return .undef;
            maxmem = parseScryptOpt(opts_v.asCol(), "maxmem", null, maxmem) orelse return .undef;
        }

        const valid_n = n_val > 1 and (n_val & (n_val - 1)) == 0 and n_val <= (@as(u64, 1) << 30);
        const valid_rp = r_val >= 1 and p_val >= 1 and r_val <= 0x3fffffff and
            p_val <= 0x3fffffff and (r_val * p_val) < (@as(u64, 1) << 30);

        const mem_need = @as(u128, 128) * @as(u128, n_val) * @as(u128, r_val);
        if (!valid_n or !valid_rp or mem_need > @as(u128, maxmem))
            return NodeCrypto.throwCodeError(
                "RangeError",
                "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
                "Invalid scrypt params",
            );
        const out = allocator.alloc(u8, keylen) catch @panic("out of memory");
        if (keylen > 0) {
            std.crypto.pwhash.scrypt.kdf(
                allocator,
                out,
                pw,
                salt,
                .{ .ln = @intCast(@ctz(n_val)), .r = @intCast(r_val), .p = @intCast(p_val) },
            ) catch {
                allocator.free(out);
                return NodeCrypto.throwCodeError(
                    "RangeError",
                    "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
                    "Invalid scrypt params",
                );
            };
        }

        return BufferBuiltin.makeFromRaw(out, true);
    }

    pub fn hkdfSync(args: []const V) V {
        defer Builtins.release(args);
        const dig_v = Builtins.arg(args, 0);
        if (!dig_v.isStr()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"digest\" argument must be of type string",
            );
        }

        const algo = CryptoHasher.parseAlgo(dig_v.asStr().bytes) orelse return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_CRYPTO_INVALID_DIGEST",
            "Invalid digest",
        );
        const ikm = extractBytesArg(Builtins.arg(args, 1)) orelse return .undef;
        const salt = extractBytesArg(Builtins.arg(args, 2)) orelse return .undef;
        const info = extractBytesArg(Builtins.arg(args, 3)) orelse return .undef;
        const hmac = std.crypto.auth.hmac;
        const hash = std.crypto.hash;
        const table = .{
            .{ CryptoHasher.Algo.md5, hmac.HmacMd5 },
            .{ CryptoHasher.Algo.sha1, hmac.HmacSha1 },
            .{ CryptoHasher.Algo.sha224, hmac.sha2.HmacSha224 },
            .{ CryptoHasher.Algo.sha256, hmac.sha2.HmacSha256 },
            .{ CryptoHasher.Algo.sha384, hmac.sha2.HmacSha384 },
            .{ CryptoHasher.Algo.sha512, hmac.sha2.HmacSha512 },
            .{ CryptoHasher.Algo.sha3_256, hmac.Hmac(hash.sha3.Sha3_256) },
            .{ CryptoHasher.Algo.sha3_384, hmac.Hmac(hash.sha3.Sha3_384) },
            .{ CryptoHasher.Algo.sha3_512, hmac.Hmac(hash.sha3.Sha3_512) },
            .{ CryptoHasher.Algo.blake2b512, hmac.Hmac(hash.blake2.Blake2b512) },
            .{ CryptoHasher.Algo.blake2s256, hmac.Hmac(hash.blake2.Blake2s256) },
        };
        inline for (table) |row| {
            if (algo == row[0]) {
                const Kdf = std.crypto.kdf.hkdf.Hkdf(row[1]);
                const len_v = Builtins.arg(args, 4);
                if (!len_v.isNum()) {
                    return NodeCrypto.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"keylen\" argument must be of type number",
                    );
                }

                const lx = len_v.asNum();
                if (!std.math.isFinite(lx) or @trunc(lx) != lx or lx < 0.0 or lx > @as(
                    f64,
                    @floatFromInt(255 * Kdf.prk_length),
                ))
                    return NodeCrypto.throwCodeError(
                        "RangeError",
                        "ERR_CRYPTO_INVALID_KEYLEN",
                        "Invalid key length",
                    );
                const keylen: usize = @intFromFloat(lx);
                if (keylen == 0) return Flow.throwError("Error", "Deriving bits failed");
                const out = allocator.alloc(u8, keylen) catch @panic("out of memory");
                Kdf.expand(out, info, Kdf.extract(salt, ikm));
                return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(out)));
            }
        }
        unreachable;
    }

    pub fn getCiphers(args: []const V) V {
        defer Builtins.release(args);
        var items: [CryptoCipherObj.algo_names.len]V = undefined;
        for (CryptoCipherObj.algo_names, 0..) |name, i| items[i] = str(name);
        return Collection.make(true, &items);
    }
};
