// Native node:crypto Cipheriv, Decipheriv, scryptSync, hkdfSync, and getCiphers built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Aes192 = _zls.Aes192;
const NodeCryptoCipherOps = _zls.NodeCryptoCipherOps;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CryptoCipherObj = struct {
    const Aes128 = std.crypto.core.aes.Aes128;
    const Aes256 = std.crypto.core.aes.Aes256;
    const Ghash = std.crypto.onetimeauth.Ghash;
    const Poly1305 = std.crypto.onetimeauth.Poly1305;
    const ChaCha = std.crypto.stream.chacha.ChaCha20IETF;

    const Algo = enum {
        aes_128_cbc,
        aes_128_ctr,
        aes_128_ecb,
        aes_128_gcm,
        aes_192_cbc,
        aes_192_ctr,
        aes_192_ecb,
        aes_192_gcm,
        aes_256_cbc,
        aes_256_ctr,
        aes_256_ecb,
        aes_256_gcm,
        chacha20_poly1305,
    };

    const Mode = enum { cbc, ctr, ecb, gcm, chacha };
    const algo_names = [_][]const u8{
        "aes-128-cbc",       "aes-128-ctr", "aes-128-ecb", "aes-128-gcm",
        "aes-192-cbc",       "aes-192-ctr", "aes-192-ecb", "aes-192-gcm",
        "aes-256-cbc",       "aes-256-ctr", "aes-256-ecb", "aes-256-gcm",
        "chacha20-poly1305",
    };

    const KeyState = union(enum) {
        aes128_enc: std.crypto.core.aes.AesEncryptCtx(Aes128),
        aes128_dec: std.crypto.core.aes.AesDecryptCtx(Aes128),
        aes192_enc: Aes192.EncCtx,
        aes192_dec: Aes192.DecCtx,
        aes256_enc: std.crypto.core.aes.AesEncryptCtx(Aes256),
        aes256_dec: std.crypto.core.aes.AesDecryptCtx(Aes256),
        chacha: struct { key: [32]u8, nonce: [12]u8, counter: u32 },
    };

    const AeadState = union(enum) {
        none,
        gcm: struct { ghash: Ghash, tag_mask: [16]u8 },
        poly: Poly1305,
    };

    mode: Mode,
    is_decipher: bool,
    auto_padding: bool = true,
    finalized: bool = false,
    has_updated: bool = false,
    aad_finalized: bool = false,
    explicit_tag_len: bool = false,
    has_auth_tag: bool = false,
    auth_tag_len: usize = 16,
    auth_tag: [16]u8 = @splat(0),
    aad_len: u64 = 0,
    ct_len: u64 = 0,
    iv: [16]u8 = @splat(0),
    block_buf: [16]u8 = @splat(0),
    block_len: usize = 0,
    keystream: [64]u8 = @splat(0),
    ks_pos: usize = 64,
    key_state: KeyState,
    aead: AeadState = .none,

    fn parseAlgo(raw: []const u8) ?Algo {
        var lower_buf: [24]u8 = undefined;
        if (raw.len > lower_buf.len) return null;
        const low = std.ascii.lowerString(lower_buf[0..raw.len], raw);
        for (algo_names, 0..) |name, i| if (std.mem.eql(u8, low, name)) return @enumFromInt(i);
        return null;
    }

    fn algoMode(algo: Algo) Mode {
        return switch (algo) {
            .aes_128_cbc, .aes_192_cbc, .aes_256_cbc => .cbc,
            .aes_128_ctr, .aes_192_ctr, .aes_256_ctr => .ctr,
            .aes_128_ecb, .aes_192_ecb, .aes_256_ecb => .ecb,
            .aes_128_gcm, .aes_192_gcm, .aes_256_gcm => .gcm,
            .chacha20_poly1305 => .chacha,
        };
    }

    fn algoKeyLen(algo: Algo) usize {
        return switch (algo) {
            .aes_128_cbc, .aes_128_ctr, .aes_128_ecb, .aes_128_gcm => 16,
            .aes_192_cbc, .aes_192_ctr, .aes_192_ecb, .aes_192_gcm => 24,
            else => 32,
        };
    }

    fn isAeadMode(m: Mode) bool {
        return m == .gcm or m == .chacha;
    }

    fn isBlockMode(m: Mode) bool {
        return m == .cbc or m == .ecb;
    }

    fn incCounter(ctr: *[16]u8, comptime ctr32: bool) void {
        if (ctr32) {
            std.mem.writeInt(u32, ctr[12..16], std.mem.readInt(u32, ctr[12..16], .big) +% 1, .big);
        } else {
            std.mem.writeInt(u128, ctr, std.mem.readInt(u128, ctr, .big) +% 1, .big);
        }
    }

    fn aesBlock(self: *const CryptoCipherObj, dst: *[16]u8, src: *const [16]u8) void {
        switch (self.key_state) {
            .aes128_enc => |ctx| ctx.encrypt(dst, src),
            .aes192_enc => |ctx| ctx.encrypt(dst, src),
            .aes256_enc => |ctx| ctx.encrypt(dst, src),
            .aes128_dec => |ctx| ctx.decrypt(dst, src),
            .aes192_dec => |ctx| ctx.decrypt(dst, src),
            .aes256_dec => |ctx| ctx.decrypt(dst, src),
            .chacha => unreachable,
        }
    }

    fn init(
        algo: Algo,
        is_decipher: bool,
        key: []const u8,
        iv_bytes: []const u8,
        tag_len: usize,
        explicit_tag: bool,
    ) *CryptoCipherObj {
        const m = algoMode(algo);
        const ks: KeyState = switch (algo) {
            .chacha20_poly1305 => .{
                .chacha = .{
                    .key = key[0..32].*,
                    .nonce = iv_bytes[0..12].*,
                    .counter = 1,
                },
            },
            .aes_128_cbc, .aes_128_ecb => if (is_decipher)
                .{ .aes128_dec = Aes128.initDec(key[0..16].*) }
            else
                .{ .aes128_enc = Aes128.initEnc(key[0..16].*) },
            .aes_192_cbc, .aes_192_ecb => if (is_decipher)
                .{ .aes192_dec = Aes192.DecCtx.init(key[0..24].*) }
            else
                .{ .aes192_enc = Aes192.EncCtx.init(key[0..24].*) },
            .aes_256_cbc, .aes_256_ecb => if (is_decipher)
                .{ .aes256_dec = Aes256.initDec(key[0..32].*) }
            else
                .{ .aes256_enc = Aes256.initEnc(key[0..32].*) },
            .aes_128_ctr, .aes_128_gcm => .{ .aes128_enc = Aes128.initEnc(key[0..16].*) },
            .aes_192_ctr, .aes_192_gcm => .{ .aes192_enc = Aes192.EncCtx.init(key[0..24].*) },
            .aes_256_ctr, .aes_256_gcm => .{ .aes256_enc = Aes256.initEnc(key[0..32].*) },
        };
        const obj = allocator.create(CryptoCipherObj) catch @panic("out of memory");
        obj.* = .{
            .mode = m,
            .is_decipher = is_decipher,
            .explicit_tag_len = explicit_tag,
            .auth_tag_len = tag_len,
            .key_state = ks,
            .ks_pos = if (m == .chacha) 64 else 16,
        };

        if (m == .cbc or m == .ctr) {
            obj.iv = iv_bytes[0..16].*;
        } else if (m == .gcm) {
            obj.initGcm(iv_bytes);
        } else if (m == .chacha) {
            var otk: [32]u8 = undefined;
            ChaCha.stream(&otk, 0, key[0..32].*, iv_bytes[0..12].*);
            obj.aead = .{ .poly = Poly1305.init(&otk) };
            std.crypto.secureZero(u8, &otk);
        }

        return obj;
    }

    fn initGcm(self: *CryptoCipherObj, iv_bytes: []const u8) void {
        const zeros = [_]u8{0} ** 16;
        var h: [16]u8 = undefined;
        self.aesBlock(&h, &zeros);
        var j0: [16]u8 = @splat(0);
        if (iv_bytes.len == 12) {
            @memcpy(j0[0..12], iv_bytes);
            j0[15] = 1;
        } else {
            var iv_gh = Ghash.init(&h);
            iv_gh.update(iv_bytes);
            iv_gh.pad();
            var len_blk: [16]u8 = @splat(0);
            std.mem.writeInt(u64, len_blk[8..16], @as(u64, iv_bytes.len) * 8, .big);
            iv_gh.update(&len_blk);
            iv_gh.final(&j0);
        }
        var mask: [16]u8 = undefined;
        self.aesBlock(&mask, &j0);
        self.iv = j0;
        incCounter(&self.iv, true);
        self.aead = .{ .gcm = .{ .ghash = Ghash.init(&h), .tag_mask = mask } };
    }

    fn deinit(self: *CryptoCipherObj) void {
        allocator.destroy(self);
    }

    fn finishAad(self: *CryptoCipherObj) void {
        if (self.aad_finalized) return;
        self.aad_finalized = true;
        switch (self.aead) {
            .gcm => |*g| g.ghash.pad(),
            .poly => |*p| p.pad(),
            .none => {},
        }
    }

    fn processBlock(self: *CryptoCipherObj, out_blk: *[16]u8, in_blk: *const [16]u8) void {
        if (self.is_decipher) {
            var tmp: [16]u8 = undefined;
            self.aesBlock(&tmp, in_blk);
            if (self.mode == .cbc) {
                for (0..16) |i| out_blk[i] = tmp[i] ^ self.iv[i];
                self.iv = in_blk.*;
            } else out_blk.* = tmp;
        } else {
            var tmp: [16]u8 = in_blk.*;
            if (self.mode == .cbc) for (0..16) |i| {
                tmp[i] ^= self.iv[i];
            };
            self.aesBlock(out_blk, &tmp);
            if (self.mode == .cbc) self.iv = out_blk.*;
        }
    }

    fn xorAesCtr(self: *CryptoCipherObj, dst: []u8, src: []const u8, comptime ctr32: bool) void {
        for (src, 0..) |b, i| {
            if (self.ks_pos == 16) {
                self.aesBlock(self.keystream[0..16], &self.iv);
                incCounter(&self.iv, ctr32);
                self.ks_pos = 0;
            }
            dst[i] = b ^ self.keystream[self.ks_pos];
            self.ks_pos += 1;
        }
    }

    fn xorChaCha(self: *CryptoCipherObj, dst: []u8, src: []const u8) void {
        const ch = &self.key_state.chacha;
        for (src, 0..) |b, i| {
            if (self.ks_pos == 64) {
                ChaCha.stream(&self.keystream, ch.counter, ch.key, ch.nonce);
                ch.counter +%= 1;
                self.ks_pos = 0;
            }
            dst[i] = b ^ self.keystream[self.ks_pos];
            self.ks_pos += 1;
        }
    }

    fn flushBufferedBlock(self: *CryptoCipherObj, out: *std.ArrayList(u8)) void {
        var blk: [16]u8 = undefined;
        self.processBlock(&blk, &self.block_buf);
        out.appendSlice(allocator, &blk) catch @panic("out of memory");
        self.block_len = 0;
    }

    fn updateBlock(self: *CryptoCipherObj, input: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const hold_last = self.is_decipher and self.auto_padding;
        var pos: usize = 0;
        while (pos < input.len) {
            if (self.block_len == 16) self.flushBufferedBlock(&out);
            const take = @min(16 - self.block_len, input.len - pos);
            @memcpy(self.block_buf[self.block_len..][0..take], input[pos..][0..take]);
            self.block_len += take;
            pos += take;
            if (!hold_last and self.block_len == 16) self.flushBufferedBlock(&out);
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn updateBytes(self: *CryptoCipherObj, input: []const u8) []u8 {
        self.has_updated = true;
        if (isBlockMode(self.mode)) return self.updateBlock(input);
        const out = allocator.alloc(u8, input.len) catch @panic("out of memory");
        if (self.mode == .ctr) {
            self.xorAesCtr(out, input, false);
            return out;
        }
        self.finishAad();
        if (self.mode == .gcm) {
            self.xorAesCtr(out, input, true);
            self.aead.gcm.ghash.update(if (self.is_decipher) input else out);
        } else {
            self.xorChaCha(out, input);
            self.aead.poly.update(if (self.is_decipher) input else out);
        }
        self.ct_len += input.len;
        return out;
    }

    fn finalizeAeadTag(self: *CryptoCipherObj) [16]u8 {
        self.finishAad();
        var tag: [16]u8 = undefined;
        var lens: [16]u8 = undefined;
        switch (self.aead) {
            .gcm => |*g| {
                g.ghash.pad();
                std.mem.writeInt(u64, lens[0..8], self.aad_len * 8, .big);
                std.mem.writeInt(u64, lens[8..16], self.ct_len * 8, .big);
                g.ghash.update(&lens);
                g.ghash.final(&tag);
                for (0..16) |i| tag[i] ^= g.tag_mask[i];
            },
            .poly => |*p| {
                p.pad();
                std.mem.writeInt(u64, lens[0..8], self.aad_len, .little);
                std.mem.writeInt(u64, lens[8..16], self.ct_len, .little);
                p.update(&lens);
                p.final(&tag);
            },
            .none => unreachable,
        }
        return tag;
    }
};

pub const NodeCryptoCipher = NodeCryptoCipherOps;
