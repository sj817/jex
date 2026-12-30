// Native node:crypto module built-in implementation.
const CryptoHasher = struct {
    const Algo = enum {
        md5,
        sha1,
        sha224,
        sha256,
        sha384,
        sha512,
        sha3_256,
        sha3_384,
        sha3_512,
        blake2b512,
        blake2s256,
    };

    const State = union(enum) {
        hash_md5: std.crypto.hash.Md5,
        hash_sha1: std.crypto.hash.Sha1,
        hash_sha224: std.crypto.hash.sha2.Sha224,
        hash_sha256: std.crypto.hash.sha2.Sha256,
        hash_sha384: std.crypto.hash.sha2.Sha384,
        hash_sha512: std.crypto.hash.sha2.Sha512,
        hash_sha3_256: std.crypto.hash.sha3.Sha3_256,
        hash_sha3_384: std.crypto.hash.sha3.Sha3_384,
        hash_sha3_512: std.crypto.hash.sha3.Sha3_512,
        hash_blake2b512: std.crypto.hash.blake2.Blake2b512,
        hash_blake2s256: std.crypto.hash.blake2.Blake2s256,
        hmac_md5: std.crypto.auth.hmac.HmacMd5,
        hmac_sha1: std.crypto.auth.hmac.HmacSha1,
        hmac_sha224: std.crypto.auth.hmac.sha2.HmacSha224,
        hmac_sha256: std.crypto.auth.hmac.sha2.HmacSha256,
        hmac_sha384: std.crypto.auth.hmac.sha2.HmacSha384,
        hmac_sha512: std.crypto.auth.hmac.sha2.HmacSha512,
        hmac_sha3_256: std.crypto.auth.hmac.Hmac(std.crypto.hash.sha3.Sha3_256),
        hmac_sha3_384: std.crypto.auth.hmac.Hmac(std.crypto.hash.sha3.Sha3_384),
        hmac_sha3_512: std.crypto.auth.hmac.Hmac(std.crypto.hash.sha3.Sha3_512),
        hmac_blake2b512: std.crypto.auth.hmac.Hmac(std.crypto.hash.blake2.Blake2b512),
        hmac_blake2s256: std.crypto.auth.hmac.Hmac(std.crypto.hash.blake2.Blake2s256),
    };

    finalized: bool = false,
    is_hmac: bool = false,
    state: State,

    fn parseAlgo(raw: []const u8) ?Algo {
        var lower_buf: [16]u8 = undefined;
        if (raw.len > lower_buf.len) return null;
        const low = std.ascii.lowerString(lower_buf[0..raw.len], raw);
        const eq = std.mem.eql;
        if (eq(u8, low, "md5")) return .md5;
        if (eq(u8, low, "sha1") or eq(u8, low, "sha-1")) return .sha1;
        if (eq(u8, low, "sha224") or eq(u8, low, "sha-224")) return .sha224;
        if (eq(u8, low, "sha256") or eq(u8, low, "sha-256")) return .sha256;
        if (eq(u8, low, "sha384") or eq(u8, low, "sha-384")) return .sha384;
        if (eq(u8, low, "sha512") or eq(u8, low, "sha-512")) return .sha512;
        if (eq(u8, low, "sha3-256")) return .sha3_256;
        if (eq(u8, low, "sha3-384")) return .sha3_384;
        if (eq(u8, low, "sha3-512")) return .sha3_512;
        if (eq(u8, low, "blake2b512")) return .blake2b512;
        if (eq(u8, low, "blake2s256")) return .blake2s256;
        return null;
    }

    fn initHashValue(algo: Algo) CryptoHasher {
        const hash = std.crypto.hash;
        const state: State = switch (algo) {
            .md5 => .{ .hash_md5 = hash.Md5.init(.{}) },
            .sha1 => .{ .hash_sha1 = hash.Sha1.init(.{}) },
            .sha224 => .{ .hash_sha224 = hash.sha2.Sha224.init(.{}) },
            .sha256 => .{ .hash_sha256 = hash.sha2.Sha256.init(.{}) },
            .sha384 => .{ .hash_sha384 = hash.sha2.Sha384.init(.{}) },
            .sha512 => .{ .hash_sha512 = hash.sha2.Sha512.init(.{}) },
            .sha3_256 => .{ .hash_sha3_256 = hash.sha3.Sha3_256.init(.{}) },
            .sha3_384 => .{ .hash_sha3_384 = hash.sha3.Sha3_384.init(.{}) },
            .sha3_512 => .{ .hash_sha3_512 = hash.sha3.Sha3_512.init(.{}) },
            .blake2b512 => .{ .hash_blake2b512 = hash.blake2.Blake2b512.init(.{}) },
            .blake2s256 => .{ .hash_blake2s256 = hash.blake2.Blake2s256.init(.{}) },
        };
        return .{ .is_hmac = false, .state = state };
    }

    fn initHash(algo: Algo) *CryptoHasher {
        const h = allocator.create(CryptoHasher) catch @panic("out of memory");
        h.* = initHashValue(algo);
        return h;
    }

    fn initHmac(algo: Algo, key: []const u8) *CryptoHasher {
        const hmac = std.crypto.auth.hmac;
        const hash = std.crypto.hash;
        const state: State = switch (algo) {
            .md5 => .{ .hmac_md5 = hmac.HmacMd5.init(key) },
            .sha1 => .{ .hmac_sha1 = hmac.HmacSha1.init(key) },
            .sha224 => .{ .hmac_sha224 = hmac.sha2.HmacSha224.init(key) },
            .sha256 => .{ .hmac_sha256 = hmac.sha2.HmacSha256.init(key) },
            .sha384 => .{ .hmac_sha384 = hmac.sha2.HmacSha384.init(key) },
            .sha512 => .{ .hmac_sha512 = hmac.sha2.HmacSha512.init(key) },
            .sha3_256 => .{ .hmac_sha3_256 = hmac.Hmac(hash.sha3.Sha3_256).init(key) },
            .sha3_384 => .{ .hmac_sha3_384 = hmac.Hmac(hash.sha3.Sha3_384).init(key) },
            .sha3_512 => .{ .hmac_sha3_512 = hmac.Hmac(hash.sha3.Sha3_512).init(key) },
            .blake2b512 => .{ .hmac_blake2b512 = hmac.Hmac(hash.blake2.Blake2b512).init(key) },
            .blake2s256 => .{ .hmac_blake2s256 = hmac.Hmac(hash.blake2.Blake2s256).init(key) },
        };
        const h = allocator.create(CryptoHasher) catch @panic("out of memory");
        h.* = .{ .is_hmac = true, .state = state };
        return h;
    }

    fn deinit(self: *CryptoHasher) void {
        allocator.destroy(self);
    }

    fn clone(self: *const CryptoHasher) *CryptoHasher {
        const copy = allocator.create(CryptoHasher) catch @panic("out of memory");
        copy.* = self.*;
        return copy;
    }

    fn updateBytes(self: *CryptoHasher, data: []const u8) void {
        switch (self.state) {
            inline else => |*h| h.update(data),
        }
    }

    fn finalizeInto(self: *CryptoHasher, out: *[64]u8) usize {
        switch (self.state) {
            inline else => |*h| {
                const T = @TypeOf(h.*);
                const len = if (@hasDecl(T, "digest_length")) T.digest_length else T.mac_length;
                h.final(out[0..len]);
                return len;
            },
        }
    }
};

const NodeCrypto = struct {
    const eq = std.mem.eql;
    const max_bytes: usize = 64 * 1024 * 1024;
    const max_safe_int: f64 = 9007199254740991.0;
    const max_random_range: u64 = 281474976710655;

    const OutputEncoding = union(enum) {
        buffer,
        text: BufferEncoding,
    };

    fn throwCodeError(name: []const u8, code: []const u8, msg: []const u8) V {
        const value = Collection.make(false, &.{
            str("name"),    str(name),
            str("message"), str(msg),
            str("code"),    str(code),
        });
        value.collection.is_error = true;
        pending = value;
        return .undef;
    }

    fn fillRandom(buf: []u8) void {
        if (buf.len == 0) return;
        global_io.randomSecure(buf) catch global_io.random(buf);
    }

    fn parseOutputEncoding(v: V, default_hex: bool) ?OutputEncoding {
        if (v == .undef) return if (default_hex) .{ .text = .hex } else .buffer;
        if (v != .str) return null;
        if (std.ascii.eqlIgnoreCase(v.str.bytes, "buffer")) return .buffer;
        const enc = BufferBuiltin.parseEncoding(v) orelse return null;
        return .{ .text = enc };
    }

    fn formatDigest(digest: []const u8, out_enc: OutputEncoding) V {
        return switch (out_enc) {
            .buffer => BufferBuiltin.makeFromRaw(allocator.dupe(u8, digest) catch @panic("out of memory"), true),
            .text => |enc| BufferBuiltin.decodeBytes(digest, enc),
        };
    }

    fn extractBytes(v: V, msg: []const u8) ?[]const u8 {
        if (v == .str) return v.str.bytes;
        if (v == .collection and v.collection.kind == .bytes) return v.collection.data.bytes.?.slice();
        _ = throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return null;
    }

    fn parseSafeInt(v: V, msg: []const u8) ?i64 {
        if (v != .num) {
            _ = throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
            return null;
        }
        const x = v.num;
        if (!std.math.isFinite(x) or @trunc(x) != x or x < -max_safe_int or x > max_safe_int) {
            _ = throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
            return null;
        }
        return @intFromFloat(x);
    }

    fn parseRangeInt(v: V, min: f64, max: f64, type_msg: []const u8, range_msg: []const u8) ?usize {
        if (v != .num) {
            _ = throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", type_msg);
            return null;
        }
        const x = v.num;
        if (!std.math.isFinite(x) or @trunc(x) != x or x < min or x > max) {
            _ = throwCodeError("RangeError", "ERR_OUT_OF_RANGE", range_msg);
            return null;
        }
        return @intFromFloat(x);
    }

    fn runPbkdf2(algo: CryptoHasher.Algo, out: []u8, password: []const u8, salt: []const u8, rounds: u32) !void {
        const pbkdf2 = std.crypto.pwhash.pbkdf2;
        const hmac = std.crypto.auth.hmac;
        const hash = std.crypto.hash;
        switch (algo) {
            .md5 => try pbkdf2(out, password, salt, rounds, hmac.HmacMd5),
            .sha1 => try pbkdf2(out, password, salt, rounds, hmac.HmacSha1),
            .sha224 => try pbkdf2(out, password, salt, rounds, hmac.sha2.HmacSha224),
            .sha256 => try pbkdf2(out, password, salt, rounds, hmac.sha2.HmacSha256),
            .sha384 => try pbkdf2(out, password, salt, rounds, hmac.sha2.HmacSha384),
            .sha512 => try pbkdf2(out, password, salt, rounds, hmac.sha2.HmacSha512),
            .sha3_256 => try pbkdf2(out, password, salt, rounds, hmac.Hmac(hash.sha3.Sha3_256)),
            .sha3_384 => try pbkdf2(out, password, salt, rounds, hmac.Hmac(hash.sha3.Sha3_384)),
            .sha3_512 => try pbkdf2(out, password, salt, rounds, hmac.Hmac(hash.sha3.Sha3_512)),
            .blake2b512 => try pbkdf2(out, password, salt, rounds, hmac.Hmac(hash.blake2.Blake2b512)),
            .blake2s256 => try pbkdf2(out, password, salt, rounds, hmac.Hmac(hash.blake2.Blake2s256)),
        }
    }

    fn getProperty(h: *const CryptoHasher, name: []const u8) V {
        if (eq(u8, name, "update") or eq(u8, name, "digest")) fail("crypto methods require direct calls");
        if (!h.is_hmac and eq(u8, name, "copy")) fail("crypto methods require direct calls");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "update")) {
            const h = base.collection.data.crypto_hash.?;
            if (h.finalized) return throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
            const data_arg = Builtins.arg(args, 0);
            if (data_arg == .collection and data_arg.collection.kind == .bytes) {
                h.updateBytes(data_arg.collection.data.bytes.?.slice());
                return base.read();
            }
            if (data_arg == .str) {
                const enc_arg = Builtins.arg(args, 1);
                if (enc_arg != .undef and enc_arg != .str)
                    return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"encoding\" argument must be of type string");
                const enc = BufferBuiltin.parseEncoding(enc_arg) orelse
                    return throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                if (enc == .utf8) {
                    h.updateBytes(data_arg.str.bytes);
                } else {
                    const bytes = BufferBuiltin.encodeString(data_arg.str.bytes, enc);
                    defer allocator.free(bytes);
                    h.updateBytes(bytes);
                }
                return base.read();
            }
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"data\" argument must be of type string or an instance of Buffer or Uint8Array");
        } else if (comptime eq(u8, name, "digest")) {
            const h = base.collection.data.crypto_hash.?;
            if (h.finalized) return throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
            const out_enc = parseOutputEncoding(Builtins.arg(args, 0), false) orelse
                return throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            h.finalized = true;
            var buf: [64]u8 = undefined;
            const len = h.finalizeInto(&buf);
            return formatDigest(buf[0..len], out_enc);
        } else if (comptime eq(u8, name, "copy")) {
            const h = base.collection.data.crypto_hash.?;
            if (h.is_hmac) return throwCodeError("TypeError", "ERR_INVALID_STATE", "hmac.copy is not a function");
            if (h.finalized) return throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
            return Collection.makeCryptoHash(h.clone());
        } else {
            fail("unsupported crypto method");
        }
    }

    fn createHash(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (alg_v != .str)
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"algorithm\" argument must be of type string");
        const algo = CryptoHasher.parseAlgo(alg_v.str.bytes) orelse
            return Flow.throwError("Error", "Digest method not supported");
        return Collection.makeCryptoHash(CryptoHasher.initHash(algo));
    }

    fn createHmac(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (alg_v != .str)
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"algorithm\" argument must be of type string");
        const key_v = Builtins.arg(args, 1);
        const key_bytes: []const u8 = blk: {
            if (comptime feat.crypto_asym) if (key_v == .collection and key_v.collection.kind == .crypto_key and key_v.collection.data.crypto_key.?.key_type == .secret)
                break :blk key_v.collection.data.crypto_key.?.raw;
            break :blk extractBytes(key_v, "The \"key\" argument must be of type string or an instance of Buffer or Uint8Array") orelse return .undef;
        };
        const algo = CryptoHasher.parseAlgo(alg_v.str.bytes) orelse
            return throwCodeError("TypeError", "ERR_CRYPTO_INVALID_DIGEST", "Invalid digest");
        return Collection.makeCryptoHash(CryptoHasher.initHmac(algo, key_bytes));
    }

    fn oneShotHash(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (alg_v != .str)
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"algorithm\" argument must be of type string");
        const algo = CryptoHasher.parseAlgo(alg_v.str.bytes) orelse
            return Flow.throwError("Error", "Digest method not supported");
        const data_bytes = extractBytes(
            Builtins.arg(args, 1),
            "The \"data\" argument must be of type string or an instance of Buffer or Uint8Array",
        ) orelse return .undef;
        const out_enc = parseOutputEncoding(Builtins.arg(args, 2), true) orelse
            return throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'outputEncoding' is invalid");
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(data_bytes);
        var buf: [64]u8 = undefined;
        const len = hasher.finalizeInto(&buf);
        return formatDigest(buf[0..len], out_enc);
    }

    fn randomBytes(args: []const V) V {
        defer Builtins.release(args);
        const len = parseRangeInt(
            Builtins.arg(args, 0),
            0.0,
            @floatFromInt(max_bytes),
            "The \"size\" argument must be of type number",
            "The value of \"size\" is out of range",
        ) orelse return .undef;
        const bytes = allocator.alloc(u8, len) catch @panic("out of memory");
        fillRandom(bytes);
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn randomInt(args: []const V) V {
        defer Builtins.release(args);
        const has_two = args.len >= 2 and args[1] != .undef;
        const min: i64 = if (has_two)
            parseSafeInt(args[0], "The \"min\" argument must be a safe integer") orelse return .undef
        else
            0;
        const max_v = if (has_two) args[1] else Builtins.arg(args, 0);
        const max = parseSafeInt(max_v, "The \"max\" argument must be a safe integer") orelse return .undef;
        if (max <= min)
            return throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"max\" must be greater than \"min\"");
        const diff: u128 = @intCast(@as(i128, max) - @as(i128, min));
        if (diff > max_random_range)
            return throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"max - min\" is out of range");
        const range: u64 = @intCast(diff);
        if (range == 1) return num(@floatFromInt(min));
        const threshold: u64 = (@as(u64, 0) -% range) % range;
        while (true) {
            var raw: [8]u8 = undefined;
            fillRandom(&raw);
            const x = std.mem.readInt(u64, &raw, .little);
            if (x >= threshold) {
                const offset: i64 = @intCast(x % range);
                return num(@floatFromInt(min + offset));
            }
        }
    }

    fn randomUUID(args: []const V) V {
        defer Builtins.release(args);
        var bytes: [16]u8 = undefined;
        fillRandom(&bytes);
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        const hex = "0123456789abcdef";
        const out = allocator.alloc(u8, 36) catch @panic("out of memory");
        var pos: usize = 0;
        for (bytes, 0..) |b, i| {
            if (i == 4 or i == 6 or i == 8 or i == 10) {
                out[pos] = '-';
                pos += 1;
            }
            out[pos] = hex[b >> 4];
            out[pos + 1] = hex[b & 0x0f];
            pos += 2;
        }
        return String.adopt(out);
    }

    fn timingSafeEqual(args: []const V) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if (a != .collection or a.collection.kind != .bytes or b != .collection or b.collection.kind != .bytes)
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"buf1\" and \"buf2\" arguments must be instances of Buffer or Uint8Array");
        const sa = a.collection.data.bytes.?.slice();
        const sb = b.collection.data.bytes.?.slice();
        if (sa.len != sb.len)
            return throwCodeError("RangeError", "ERR_CRYPTO_TIMING_SAFE_EQUAL_LENGTH", "Input buffers must have the same byte length");
        return boolean(std.crypto.timing_safe.compare(u8, sa, sb, .big) == .eq);
    }

    fn pbkdf2Sync(args: []const V) V {
        defer Builtins.release(args);
        const password = extractBytes(
            Builtins.arg(args, 0),
            "The \"password\" argument must be of type string or an instance of Buffer or Uint8Array",
        ) orelse return .undef;
        const salt = extractBytes(
            Builtins.arg(args, 1),
            "The \"salt\" argument must be of type string or an instance of Buffer or Uint8Array",
        ) orelse return .undef;
        const iterations = parseRangeInt(
            Builtins.arg(args, 2),
            1.0,
            2147483647.0,
            "The \"iterations\" argument must be of type number",
            "The value of \"iterations\" is out of range",
        ) orelse return .undef;
        const keylen = parseRangeInt(
            Builtins.arg(args, 3),
            0.0,
            @floatFromInt(max_bytes),
            "The \"keylen\" argument must be of type number",
            "The value of \"keylen\" is out of range",
        ) orelse return .undef;
        const digest_v = Builtins.arg(args, 4);
        if (digest_v != .str)
            return throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"digest\" argument must be of type string");
        const algo = CryptoHasher.parseAlgo(digest_v.str.bytes) orelse
            return throwCodeError("TypeError", "ERR_CRYPTO_INVALID_DIGEST", "Invalid digest");
        const out = allocator.alloc(u8, keylen) catch @panic("out of memory");
        if (keylen > 0) {
            runPbkdf2(algo, out, password, salt, @intCast(iterations)) catch {
                allocator.free(out);
                return throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "PBKDF2 key derivation failed");
            };
        }
        return BufferBuiltin.makeFromRaw(out, true);
    }

    fn getHashes(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(true, &.{
            str("blake2b512"),
            str("blake2s256"),
            str("md5"),
            str("sha1"),
            str("sha224"),
            str("sha256"),
            str("sha3-256"),
            str("sha3-384"),
            str("sha3-512"),
            str("sha384"),
            str("sha512"),
        });
    }
};
