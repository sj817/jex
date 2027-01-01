// Native node:crypto hash/HMAC object helpers (CryptoHasherOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CryptoHasher = _zls.CryptoHasher;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CryptoHasherOps = struct {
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
    pooled_slot: i8 = -1,
    state: State,

    var pool: [8]CryptoHasher = undefined;
    var pool_mask: u8 = 0;

    inline fn allocSlot() *CryptoHasher {
        if (pool_mask != 0xff) {
            const idx: u3 = @intCast(@ctz(~pool_mask));
            pool_mask |= @as(u8, 1) << idx;
            const h = &pool[idx];
            h.pooled_slot = @intCast(idx);
            return h;
        }
        const h = allocator.create(CryptoHasher) catch @panic("out of memory");
        h.pooled_slot = -1;
        return h;
    }

    fn parseAlgo(raw: []const u8) ?Algo {
        const eq = std.mem.eql;
        switch (raw.len) {
            3 => if (eq(u8, raw, "md5")) return .md5,
            4 => if (eq(u8, raw, "sha1")) return .sha1,
            6 => {
                if (eq(u8, raw, "sha256")) return .sha256;
                if (eq(u8, raw, "sha512")) return .sha512;
                if (eq(u8, raw, "sha384")) return .sha384;
                if (eq(u8, raw, "sha224")) return .sha224;
            },
            else => {},
        }
        var lower_buf: [16]u8 = undefined;

        if (raw.len > lower_buf.len) return null;
        const low = std.ascii.lowerString(lower_buf[0..raw.len], raw);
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
        const hash = std.crypto.hash;
        const h = allocSlot();
        h.finalized = false;
        h.is_hmac = false;
        switch (algo) {
            .sha256 => h.state = .{ .hash_sha256 = hash.sha2.Sha256.init(.{}) },
            .md5 => h.state = .{ .hash_md5 = hash.Md5.init(.{}) },
            .sha1 => h.state = .{ .hash_sha1 = hash.Sha1.init(.{}) },
            .sha224 => h.state = .{ .hash_sha224 = hash.sha2.Sha224.init(.{}) },
            .sha384 => h.state = .{ .hash_sha384 = hash.sha2.Sha384.init(.{}) },
            .sha512 => h.state = .{ .hash_sha512 = hash.sha2.Sha512.init(.{}) },
            .sha3_256 => h.state = .{ .hash_sha3_256 = hash.sha3.Sha3_256.init(.{}) },
            .sha3_384 => h.state = .{ .hash_sha3_384 = hash.sha3.Sha3_384.init(.{}) },
            .sha3_512 => h.state = .{ .hash_sha3_512 = hash.sha3.Sha3_512.init(.{}) },
            .blake2b512 => h.state = .{ .hash_blake2b512 = hash.blake2.Blake2b512.init(.{}) },
            .blake2s256 => h.state = .{ .hash_blake2s256 = hash.blake2.Blake2s256.init(.{}) },
        }
        return h;
    }

    fn initHmac(algo: Algo, key: []const u8) *CryptoHasher {
        const hmac = std.crypto.auth.hmac;
        const hash = std.crypto.hash;
        const h = allocSlot();
        h.finalized = false;
        h.is_hmac = true;
        switch (algo) {
            .sha256 => h.state = .{ .hmac_sha256 = hmac.sha2.HmacSha256.init(key) },
            .md5 => h.state = .{ .hmac_md5 = hmac.HmacMd5.init(key) },
            .sha1 => h.state = .{ .hmac_sha1 = hmac.HmacSha1.init(key) },
            .sha224 => h.state = .{ .hmac_sha224 = hmac.sha2.HmacSha224.init(key) },
            .sha384 => h.state = .{ .hmac_sha384 = hmac.sha2.HmacSha384.init(key) },
            .sha512 => h.state = .{ .hmac_sha512 = hmac.sha2.HmacSha512.init(key) },
            .sha3_256 => h.state = .{ .hmac_sha3_256 = hmac.Hmac(hash.sha3.Sha3_256).init(key) },
            .sha3_384 => h.state = .{ .hmac_sha3_384 = hmac.Hmac(hash.sha3.Sha3_384).init(key) },
            .sha3_512 => h.state = .{ .hmac_sha3_512 = hmac.Hmac(hash.sha3.Sha3_512).init(key) },
            .blake2b512 => h.state = .{ .hmac_blake2b512 = hmac.Hmac(hash.blake2.Blake2b512).init(key) },
            .blake2s256 => h.state = .{ .hmac_blake2s256 = hmac.Hmac(hash.blake2.Blake2s256).init(key) },
        }
        return h;
    }

    fn deinit(self: *CryptoHasher) void {
        if (self.pooled_slot >= 0) {
            pool_mask &= ~(@as(u8, 1) << @intCast(self.pooled_slot));
            return;
        }
        allocator.destroy(self);
    }

    fn clone(self: *const CryptoHasher) *CryptoHasher {
        const copy = allocSlot();
        const slot = copy.pooled_slot;
        copy.* = self.*;
        copy.pooled_slot = slot;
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
                const len = if (@hasDecl(T, "digest_length"))
                    T.digest_length
                else
                    T.mac_length;
                h.final(out[0..len]);
                return len;
            },
        }
    }
};
