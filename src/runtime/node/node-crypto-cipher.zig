// Native node:crypto Cipheriv, Decipheriv, scryptSync, hkdfSync, and getCiphers built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Aes192 = _zls.Aes192;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const CryptoCipherObj = struct {
    const Aes128 = std.crypto.core.aes.Aes128;
    const Aes256 = std.crypto.core.aes.Aes256;
    const Ghash = std.crypto.onetimeauth.Ghash;
    const Poly1305 = std.crypto.onetimeauth.Poly1305;
    const ChaCha = std.crypto.stream.chacha.ChaCha20IETF;

    const Algo = enum { aes_128_cbc, aes_128_ctr, aes_128_ecb, aes_128_gcm, aes_192_cbc, aes_192_ctr, aes_192_ecb, aes_192_gcm, aes_256_cbc, aes_256_ctr, aes_256_ecb, aes_256_gcm, chacha20_poly1305 };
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
    fn init(algo: Algo, is_decipher: bool, key: []const u8, iv_bytes: []const u8, tag_len: usize, explicit_tag: bool) *CryptoCipherObj {
        const m = algoMode(algo);
        const ks: KeyState = switch (algo) {
            .chacha20_poly1305 => .{ .chacha = .{ .key = key[0..32].*, .nonce = iv_bytes[0..12].*, .counter = 1 } },
            .aes_128_cbc, .aes_128_ecb => if (is_decipher) .{ .aes128_dec = Aes128.initDec(key[0..16].*) } else .{ .aes128_enc = Aes128.initEnc(key[0..16].*) },
            .aes_192_cbc, .aes_192_ecb => if (is_decipher) .{ .aes192_dec = Aes192.DecCtx.init(key[0..24].*) } else .{ .aes192_enc = Aes192.EncCtx.init(key[0..24].*) },
            .aes_256_cbc, .aes_256_ecb => if (is_decipher) .{ .aes256_dec = Aes256.initDec(key[0..32].*) } else .{ .aes256_enc = Aes256.initEnc(key[0..32].*) },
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

pub const NodeCryptoCipher = struct {
    const eq = std.mem.eql;
    const buf_msg = "Argument must be of type string or an instance of Buffer, TypedArray, DataView, or ArrayBuffer";
    const TagOpt = struct { len: usize, explicit: bool };

    fn errNull(comptime T: type, name: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = NodeCrypto.throwCodeError(name, code, msg);
        return null;
    }
    fn extractBytesArg(v: V) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        if (BinaryViews.extractBytes(v)) |bytes| return bytes;
        return errNull([]const u8, "TypeError", "ERR_INVALID_ARG_TYPE", buf_msg);
    }
    fn extractEncodedBytes(val_v: V, enc_v: V, owned_out: *?[]u8) ?[]const u8 {
        if (BinaryViews.extractBytes(val_v)) |bytes| return bytes;
        if (val_v.isStr()) {
            if (!enc_v.isUndef() and !enc_v.isStr()) return errNull([]const u8, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"encoding\" argument must be of type string");
            const enc = BufferBuiltin.parseEncoding(enc_v) orelse return errNull([]const u8, "TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            if (enc == .utf8) return val_v.asStr().bytes;
            owned_out.* = BufferBuiltin.encodeString(val_v.asStr().bytes, enc);
            return owned_out.*.?;
        }
        return errNull([]const u8, "TypeError", "ERR_INVALID_ARG_TYPE", buf_msg);
    }
    fn formatOwned(bytes: []u8, out_enc: NodeCrypto.OutputEncoding) V {
        return switch (out_enc) {
            .buffer => BufferBuiltin.makeFromRaw(bytes, true),
            .text => |enc| blk: {
                defer allocator.free(bytes);
                break :blk BufferBuiltin.decodeBytes(bytes, enc);
            },
        };
    }
    fn emptyOutput(out_enc: NodeCrypto.OutputEncoding) V {
        return formatOwned(allocator.alloc(u8, 0) catch @panic("out of memory"), out_enc);
    }
    fn tagsEqual(a: [16]u8, b: [16]u8, len: usize) bool {
        var ma: [16]u8 = @splat(0);
        var mb: [16]u8 = @splat(0);
        @memcpy(ma[0..len], a[0..len]);
        @memcpy(mb[0..len], b[0..len]);
        return std.crypto.timing_safe.eql([16]u8, ma, mb);
    }
    fn parseAuthTagOpt(opts_v: V, m: CryptoCipherObj.Mode) ?TagOpt {
        if (opts_v.isUndef() or opts_v.isNil()) return .{ .len = 16, .explicit = false };
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return errNull(TagOpt, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        if (!CryptoCipherObj.isAeadMode(m)) return .{ .len = 16, .explicit = false };
        const slot = opts_v.asCol().lookup("authTagLength") orelse return .{ .len = 16, .explicit = false };
        if (slot.*.isUndef()) return .{ .len = 16, .explicit = false };
        if (!slot.*.isNum()) return errNull(TagOpt, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.authTagLength\" property must be of type number");
        const x = slot.asNum();
        const ok = std.math.isFinite(x) and @trunc(x) == x and (if (m == .chacha) x == 16.0 else (x >= 4.0 and x <= 16.0));
        if (!ok) return errNull(TagOpt, "RangeError", "ERR_CRYPTO_INVALID_AUTH_TAG", "Invalid authentication tag length");
        return .{ .len = @intFromFloat(x), .explicit = true };
    }
    fn extractIvArg(iv_v: V, m: CryptoCipherObj.Mode) ?[]const u8 {
        if (m == .ecb) {
            if (iv_v.isNil() or iv_v.isUndef()) return &.{};
            const bytes = extractBytesArg(iv_v) orelse return null;
            if (bytes.len != 0) return errNull([]const u8, "RangeError", "ERR_CRYPTO_INVALID_IV", "Invalid initialization vector");
            return bytes;
        }
        const bytes = extractBytesArg(iv_v) orelse return null;
        const valid = switch (m) {
            .gcm => bytes.len >= 1 and bytes.len <= 65536,
            .chacha => bytes.len == 12,
            .cbc, .ctr => bytes.len == 16,
            .ecb => unreachable,
        };
        if (!valid) return errNull([]const u8, "RangeError", "ERR_CRYPTO_INVALID_IV", "Invalid initialization vector");
        return bytes;
    }
    fn createCipheriv(args: []const V, comptime is_decipher: bool) V {
        if (!use_arc) fail("node:crypto Cipher requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (!alg_v.isStr()) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"algorithm\" argument must be of type string");
        const algo = CryptoCipherObj.parseAlgo(alg_v.asStr().bytes) orelse return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_UNKNOWN_CIPHER", "Unknown cipher");
        const key = extractBytesArg(Builtins.arg(args, 1)) orelse return .undef;
        if (key.len != CryptoCipherObj.algoKeyLen(algo)) return NodeCrypto.throwCodeError("RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Invalid key length");
        const m = CryptoCipherObj.algoMode(algo);
        const iv = extractIvArg(Builtins.arg(args, 2), m) orelse return .undef;
        const tag_opt = parseAuthTagOpt(Builtins.arg(args, 3), m) orelse return .undef;
        return Collection.makeCryptoCipher(CryptoCipherObj.init(algo, is_decipher, key, iv, tag_opt.len, tag_opt.explicit));
    }
    fn getProperty(c: *const CryptoCipherObj, name: []const u8) V {
        _ = c;
        const members = [_][]const u8{ "update", "final", "setAAD", "getAuthTag", "setAuthTag", "setAutoPadding" };
        for (members) |m| if (eq(u8, name, m)) fail("crypto cipher methods require direct calls");
        return .undef;
    }
    fn methodUpdate(c: *CryptoCipherObj, args: []const V) V {
        if (c.finalized) return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Cipher/Decipher already finalized");
        const out_enc = NodeCrypto.parseOutputEncoding(Builtins.arg(args, 2), false) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
        var owned: ?[]u8 = null;
        defer if (owned) |b| allocator.free(b);
        const bytes = extractEncodedBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
        return formatOwned(c.updateBytes(bytes), out_enc);
    }
    fn finalBlock(c: *CryptoCipherObj, out_enc: NodeCrypto.OutputEncoding) V {
        if (!c.is_decipher) {
            if (!c.auto_padding) return if (c.block_len != 0) NodeCrypto.throwCodeError("Error", "ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH", "wrong final block length") else emptyOutput(out_enc);
            const pad: u8 = @intCast(16 - c.block_len);
            @memset(c.block_buf[c.block_len..16], pad);
            const out = allocator.alloc(u8, 16) catch @panic("out of memory");
            c.processBlock(out[0..16], &c.block_buf);
            c.block_len = 0;
            return formatOwned(out, out_enc);
        }
        if (!c.auto_padding and c.block_len == 0) return emptyOutput(out_enc);
        if (c.block_len != 16) return NodeCrypto.throwCodeError("Error", "ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH", "wrong final block length");
        var plain: [16]u8 = undefined;
        c.processBlock(&plain, &c.block_buf);
        c.block_len = 0;
        if (!c.auto_padding) return formatOwned(allocator.dupe(u8, &plain) catch @panic("out of memory"), out_enc);
        const pad = plain[15];
        if (pad == 0 or pad > 16) return NodeCrypto.throwCodeError("Error", "ERR_OSSL_BAD_DECRYPT", "bad decrypt");
        for (plain[16 - pad .. 16]) |b| if (b != pad) return NodeCrypto.throwCodeError("Error", "ERR_OSSL_BAD_DECRYPT", "bad decrypt");
        return formatOwned(allocator.dupe(u8, plain[0 .. 16 - pad]) catch @panic("out of memory"), out_enc);
    }
    fn methodFinal(c: *CryptoCipherObj, args: []const V) V {
        if (c.finalized) return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Cipher/Decipher already finalized");
        const out_enc = NodeCrypto.parseOutputEncoding(Builtins.arg(args, 0), false) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
        c.finalized = true;
        if (c.mode == .ctr) return emptyOutput(out_enc);
        if (CryptoCipherObj.isAeadMode(c.mode)) {
            const computed = c.finalizeAeadTag();
            if (!c.is_decipher) {
                c.auth_tag = computed;
                c.has_auth_tag = true;
                return emptyOutput(out_enc);
            }
            if (!c.has_auth_tag or !tagsEqual(computed, c.auth_tag, c.auth_tag_len))
                return Flow.throwError("Error", "Unsupported state or unable to authenticate data");
            return emptyOutput(out_enc);
        }
        return finalBlock(c, out_enc);
    }
    fn methodSetAad(c: *CryptoCipherObj, base: V, args: []const V) V {
        if (!CryptoCipherObj.isAeadMode(c.mode) or c.finalized or c.has_updated)
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Invalid state for operation setAAD");
        const opt_v = Builtins.arg(args, 1);
        var enc_v: V = .undef;
        if (opt_v.isStr()) enc_v = opt_v else if (opt_v.isCol() and opt_v.asCol().kind == .object) {
            if (opt_v.asCol().lookup("encoding")) |sl| enc_v = sl.*;
        }
        var owned: ?[]u8 = null;
        defer if (owned) |b| allocator.free(b);
        const bytes = extractEncodedBytes(Builtins.arg(args, 0), enc_v, &owned) orelse return .undef;
        switch (c.aead) {
            .gcm => |*g| g.ghash.update(bytes),
            .poly => |*p| p.update(bytes),
            .none => unreachable,
        }
        c.aad_len += bytes.len;
        return base.read();
    }
    fn methodSetAuthTag(c: *CryptoCipherObj, base: V, args: []const V) V {
        if (!CryptoCipherObj.isAeadMode(c.mode) or !c.is_decipher or c.finalized)
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Invalid state for operation setAuthTag");
        var owned: ?[]u8 = null;
        defer if (owned) |b| allocator.free(b);
        const bytes = extractEncodedBytes(Builtins.arg(args, 0), Builtins.arg(args, 1), &owned) orelse return .undef;
        const valid = if (c.mode == .chacha) bytes.len == 16 else if (c.explicit_tag_len) bytes.len == c.auth_tag_len else (bytes.len >= 4 and bytes.len <= 16);
        if (!valid) return NodeCrypto.throwCodeError("RangeError", "ERR_CRYPTO_INVALID_AUTH_TAG", "Invalid authentication tag length");
        @memset(&c.auth_tag, 0);
        @memcpy(c.auth_tag[0..bytes.len], bytes);
        c.auth_tag_len = bytes.len;
        c.has_auth_tag = true;
        return base.read();
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.asCol().data.crypto_cipher.?;
        if (comptime eq(u8, name, "update")) return methodUpdate(c, args);
        if (comptime eq(u8, name, "final")) return methodFinal(c, args);
        if (comptime eq(u8, name, "setAAD")) return methodSetAad(c, base, args);
        if (comptime eq(u8, name, "getAuthTag")) {
            if (!CryptoCipherObj.isAeadMode(c.mode) or c.is_decipher or !c.finalized or !c.has_auth_tag)
                return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Invalid state for operation getAuthTag");
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, c.auth_tag[0..c.auth_tag_len]) catch @panic("out of memory"), true);
        }
        if (comptime eq(u8, name, "setAuthTag")) return methodSetAuthTag(c, base, args);
        if (comptime eq(u8, name, "setAutoPadding")) {
            if (c.finalized) return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_INVALID_STATE", "Cipher/Decipher already finalized");
            const val = Builtins.arg(args, 0);
            c.auto_padding = if (val.isUndef()) true else val.truthy();
            return base.read();
        }
        fail("unsupported crypto cipher method");
    }
    fn parseScryptOpt(opts: *Collection, k1: []const u8, k2: ?[]const u8, default_val: u64) ?u64 {
        const s1 = opts.lookup(k1);
        const s2 = if (k2) |k| opts.lookup(k) else null;
        const has1 = s1 != null and !s1.?.*.isUndef();
        const has2 = s2 != null and !s2.?.*.isUndef();
        if (has1 and has2) return errNull(u64, "RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
        const v: V = if (has1) s1.?.* else if (has2) s2.?.* else return default_val;
        if (!v.isNum()) return errNull(u64, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid scrypt option type");
        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < 0.0 or x > NodeCrypto.max_safe_int)
            return errNull(u64, "RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
        return @intFromFloat(x);
    }
    fn scryptSync(args: []const V) V {
        defer Builtins.release(args);
        const pw = extractBytesArg(Builtins.arg(args, 0)) orelse return .undef;
        const salt = extractBytesArg(Builtins.arg(args, 1)) orelse return .undef;
        const keylen = NodeCrypto.parseRangeInt(Builtins.arg(args, 2), 0.0, @floatFromInt(NodeCrypto.max_bytes), "The \"keylen\" argument must be of type number", "The value of \"keylen\" is out of range") orelse return .undef;
        var n_val: u64 = 16384;
        var r_val: u64 = 8;
        var p_val: u64 = 1;
        var maxmem: u64 = 32 * 1024 * 1024;
        const opts_v = Builtins.arg(args, 3);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            n_val = parseScryptOpt(opts_v.asCol(), "N", "cost", n_val) orelse return .undef;
            r_val = parseScryptOpt(opts_v.asCol(), "r", "blockSize", r_val) orelse return .undef;
            p_val = parseScryptOpt(opts_v.asCol(), "p", "parallelization", p_val) orelse return .undef;
            maxmem = parseScryptOpt(opts_v.asCol(), "maxmem", null, maxmem) orelse return .undef;
        }
        const valid_n = n_val > 1 and (n_val & (n_val - 1)) == 0 and n_val <= (@as(u64, 1) << 30);
        const valid_rp = r_val >= 1 and p_val >= 1 and r_val <= 0x3fffffff and p_val <= 0x3fffffff and (r_val * p_val) < (@as(u64, 1) << 30);
        if (!valid_n or !valid_rp or (@as(u128, 128) * @as(u128, n_val) * @as(u128, r_val)) > @as(u128, maxmem))
            return NodeCrypto.throwCodeError("RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
        const out = allocator.alloc(u8, keylen) catch @panic("out of memory");
        if (keylen > 0) {
            std.crypto.pwhash.scrypt.kdf(allocator, out, pw, salt, .{ .ln = @intCast(@ctz(n_val)), .r = @intCast(r_val), .p = @intCast(p_val) }) catch {
                allocator.free(out);
                return NodeCrypto.throwCodeError("RangeError", "ERR_CRYPTO_INVALID_SCRYPT_PARAMS", "Invalid scrypt params");
            };
        }
        return BufferBuiltin.makeFromRaw(out, true);
    }
    fn hkdfSync(args: []const V) V {
        defer Builtins.release(args);
        const dig_v = Builtins.arg(args, 0);
        if (!dig_v.isStr()) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"digest\" argument must be of type string");
        const algo = CryptoHasher.parseAlgo(dig_v.asStr().bytes) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_DIGEST", "Invalid digest");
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
                if (!len_v.isNum()) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"keylen\" argument must be of type number");
                const lx = len_v.asNum();
                if (!std.math.isFinite(lx) or @trunc(lx) != lx or lx < 0.0 or lx > @as(f64, @floatFromInt(255 * Kdf.prk_length)))
                    return NodeCrypto.throwCodeError("RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Invalid key length");
                const keylen: usize = @intFromFloat(lx);
                if (keylen == 0) return Flow.throwError("Error", "Deriving bits failed");
                const out = allocator.alloc(u8, keylen) catch @panic("out of memory");
                Kdf.expand(out, info, Kdf.extract(salt, ikm));
                return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(out)));
            }
        }
        unreachable;
    }
    fn getCiphers(args: []const V) V {
        defer Builtins.release(args);
        var items: [CryptoCipherObj.algo_names.len]V = undefined;
        for (CryptoCipherObj.algo_names, 0..) |name, i| items[i] = str(name);
        return Collection.make(true, &items);
    }
};
