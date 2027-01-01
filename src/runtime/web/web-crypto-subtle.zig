// Native WebCrypto SubtleCrypto implementation (digest, key mgmt, HMAC, Ed25519, EC, RSA, AES, KDF).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoEc = _zls.NodeCryptoEc;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebCryptoExtra = _zls.WebCryptoExtra;
const WebCryptoSubtleDerive = _zls.WebCryptoSubtleDerive;
const WebCryptoSubtleKeys = _zls.WebCryptoSubtleKeys;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const WebCryptoSubtle = struct {
    const parseAesBits = WebCryptoSubtleKeys.parseAesBits;
    const parseHmacBitLen = WebCryptoSubtleKeys.parseHmacBitLen;
    const generateKey = WebCryptoSubtleKeys.generateKey;
    const importRaw = WebCryptoSubtleKeys.importRaw;
    const importJwk = WebCryptoSubtleKeys.importJwk;
    const importKey = WebCryptoSubtleKeys.importKey;
    const exportJwk = WebCryptoSubtleKeys.exportJwk;
    const exportKey = WebCryptoSubtleKeys.exportKey;

    const eq = std.mem.eql;
    const K = CryptoKeyObj;

    fn resolveProm(v: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.asCol(), v);
        return p;
    }

    fn rejectProm(err: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.asCol(), err);
        return p;
    }

    fn rejectDom(name: []const u8, msg: []const u8) V {
        const code: f64 = if (eq(u8, name, "NotSupportedError"))
            9
        else if (eq(u8, name, "SyntaxError"))
            12
        else if (eq(u8, name, "InvalidAccessError"))
            15
        else
            0;
        return rejectProm(RtHelpers.makeDomError(name, msg, code));
    }

    fn rejectType(msg: []const u8) V {
        return rejectProm(Flow.makeNamedError("TypeError", str(msg)));
    }

    fn makeArrayBuffer(bytes: []u8) V {
        return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(bytes)));
    }

    fn makeKeyProm(
        kt: K.KeyType,
        algo: K.AlgoKind,
        h: ?CryptoHasher.Algo,
        bits: u16,
        ext: bool,
        usages: u16,
        raw: []const u8,
    ) V {
        return resolveProm(Collection.makeCryptoKey(K.create(true, kt, algo, h, bits, ext, usages, raw)));
    }

    fn getWebKey(v: V) ?*const K {
        if (!v.isCol() or v.asCol().kind != .crypto_key) return null;
        const k = v.asCol().data.crypto_key.?;
        return if (k.is_web_key) k else null;
    }
    const aes_usages: u16 = K.USE_ENCRYPT | K.USE_DECRYPT | K.USE_WRAP_KEY | K.USE_UNWRAP_KEY;

    fn failDerive(err_out: *?V, prom: V) ?[]u8 {
        err_out.* = prom;
        return null;
    }

    fn digest(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const algo = K.parseWebHash(Builtins.arg(args, 0)) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized digest algorithm",
        );
        const data = BinaryViews.extractBytes(Builtins.arg(args, 1)) orelse
            return rejectType("The \"data\" argument must be a BufferSource");
        var hasher = CryptoHasher.initHashValue(algo);
        hasher.updateBytes(data);
        var buf: [64]u8 = undefined;
        const len = hasher.finalizeInto(&buf);
        return resolveProm(makeArrayBuffer(allocator.dupe(u8, buf[0..len]) catch @panic("out of memory")));
    }

    fn computeHmac(algo: CryptoHasher.Algo, key_bytes: []const u8, data: []const u8, out: *[64]u8) usize {
        const h = CryptoHasher.initHmac(algo, key_bytes);
        defer h.deinit();
        h.updateBytes(data);
        return h.finalizeInto(out);
    }

    fn sign(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| {
            return WebCryptoExtra.rsaSign(alg_v, rk, Builtins.arg(args, 1), Builtins.arg(args, 2));
        }

        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized sign algorithm",
        );
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"key\" argument must be a CryptoKey");
        const is_ec = kind == .ecdsa_p256;
        const alg_ok = if (is_ec)
            (k.algo == .ecdsa_p256 or k.algo == .ecdsa_p384)
        else
            k.algo == kind;
        if (!alg_ok or (k.usages & K.USE_SIGN) == 0) {
            return rejectDom("InvalidAccessError", "Key does not support sign");
        }

        const data = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse
            return rejectType("data must be a BufferSource");
        if (kind == .hmac) {
            var mac: [64]u8 = undefined;
            const len = computeHmac(k.hash_algo.?, k.raw, data, &mac);
            return resolveProm(makeArrayBuffer(allocator.dupe(
                u8,
                mac[0..len],
            ) catch @panic("out of memory")));
        }

        if (kind == .ed25519) {
            if (k.key_type != .private or k.raw.len != 64) {
                return rejectDom("InvalidAccessError", "Ed25519 sign requires a private key");
            }

            const sig = NodeCryptoAsym.ed25519Sign(k.raw[0..64].*, data) orelse return rejectDom(
                "OperationError",
                "Ed25519 signing failed",
            );
            return resolveProm(makeArrayBuffer(allocator.dupe(u8, &sig) catch @panic("out of memory")));
        }

        if (is_ec) return NodeCryptoEc.subtleSignEc(alg_v, k, data);
        return rejectDom("NotSupportedError", "Algorithm does not support sign");
    }

    fn verify(args: []const V) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| {
            return WebCryptoExtra.rsaVerify(
                alg_v,
                rk,
                Builtins.arg(args, 1),
                Builtins.arg(args, 2),
                Builtins.arg(args, 3),
            );
        }

        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized verify algorithm",
        );
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"key\" argument must be a CryptoKey");
        const is_ec = kind == .ecdsa_p256;
        const alg_ok = if (is_ec)
            (k.algo == .ecdsa_p256 or k.algo == .ecdsa_p384)
        else
            k.algo == kind;
        if (!alg_ok or (k.usages & K.USE_VERIFY) == 0) {
            return rejectDom("InvalidAccessError", "Key does not support verify");
        }

        const sig = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse
            return rejectType("signature must be a BufferSource");
        const data = BinaryViews.extractBytes(Builtins.arg(args, 3)) orelse
            return rejectType("data must be a BufferSource");
        if (kind == .hmac) {
            var mac: [64]u8 = undefined;
            const len = computeHmac(k.hash_algo.?, k.raw, data, &mac);
            return resolveProm(boolean(sig.len == len and std.crypto.timing_safe.compare(
                u8,
                mac[0..len],
                sig,
                .big,
            ) == .eq));
        }

        if (kind == .ed25519) {
            if (k.key_type != .public or k.raw.len != 32) {
                return rejectDom("InvalidAccessError", "Ed25519 verify requires a public key");
            }

            return resolveProm(boolean(NodeCryptoAsym.ed25519Verify(k.raw[0..32].*, sig, data)));
        }

        if (is_ec) return NodeCryptoEc.subtleVerifyEc(alg_v, k, sig, data);
        return rejectDom("NotSupportedError", "Algorithm does not support verify");
    }

    fn incCtrBits(ctr: *[16]u8, bits: u8) void {
        const val = std.mem.readInt(u128, ctr, .big);
        const next: u128 = if (bits == 128) val +% 1 else blk: {
            const mask: u128 = (@as(u128, 1) << @as(u7, @intCast(bits))) - 1;
            break :blk (val & ~mask) | ((val +% 1) & mask);
        };
        std.mem.writeInt(u128, ctr, next, .big);
    }

    fn cryptGcm(alg_v: V, k: *const K, data: []const u8, comptime is_dec: bool) V {
        const iv = BinaryViews.extractBytes(K.objField(alg_v, "iv")) orelse
            return rejectType("AES-GCM iv must be a BufferSource");
        if (iv.len == 0 or iv.len > 65536) {
            return rejectDom("OperationError", "Invalid AES-GCM IV length");
        }

        const aad_v = K.objField(alg_v, "additionalData");
        const aad: []const u8 = if (aad_v.isUndef())
            &.{}
        else
            BinaryViews.extractBytes(aad_v) orelse
                return rejectType("AES-GCM additionalData must be a BufferSource");
        const tl_v = K.objField(alg_v, "tagLength");
        const tag_bits: usize = if (tl_v.isUndef()) 128 else blk: {
            if (!tl_v.isNum()) return rejectType("AES-GCM tagLength must be a number");
            const x = tl_v.asNum();
            if (x == 32 or x == 64 or x == 96 or x == 104 or x == 112 or x == 120 or x == 128) {
                break :blk @intFromFloat(x);
            }

            return rejectDom("OperationError", "Invalid AES-GCM tagLength");
        };
        const tag_len = tag_bits / 8;
        const gcm_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128)
            .aes_128_gcm
        else if (k.aes_bits == 192)
            .aes_192_gcm
        else
            .aes_256_gcm;
        const c = CryptoCipherObj.init(gcm_alg, is_dec, k.raw, iv, tag_len, true);
        defer c.deinit();
        if (aad.len > 0) {
            c.aead.gcm.ghash.update(aad);
            c.aad_len += aad.len;
        }

        if (!is_dec) {
            const ct = c.updateBytes(data);
            defer allocator.free(ct);
            const tag = c.finalizeAeadTag();
            const out = allocator.alloc(u8, ct.len + tag_len) catch @panic("out of memory");
            @memcpy(out[0..ct.len], ct);
            @memcpy(out[ct.len..], tag[0..tag_len]);
            return resolveProm(makeArrayBuffer(out));
        }

        if (data.len < tag_len) return rejectDom("OperationError", "AES-GCM ciphertext too short");
        const ct_len = data.len - tag_len;
        const pt = c.updateBytes(data[0..ct_len]);
        const computed = c.finalizeAeadTag();
        var given: [16]u8 = @splat(0);
        @memcpy(given[0..tag_len], data[ct_len..]);
        if (!NodeCryptoCipher.tagsEqual(computed, given, tag_len)) {
            allocator.free(pt);
            return rejectDom("OperationError", "AES-GCM authentication failed");
        }

        return resolveProm(makeArrayBuffer(pt));
    }

    fn cryptCbc(alg_v: V, k: *const K, data: []const u8, comptime is_dec: bool) V {
        const iv = BinaryViews.extractBytes(K.objField(alg_v, "iv")) orelse
            return rejectType("AES-CBC iv must be a BufferSource");
        if (iv.len != 16) return rejectDom("OperationError", "AES-CBC iv must be 16 bytes");
        const cbc_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128)
            .aes_128_cbc
        else if (k.aes_bits == 192)
            .aes_192_cbc
        else
            .aes_256_cbc;
        const c = CryptoCipherObj.init(cbc_alg, is_dec, k.raw, iv, 0, false);
        defer c.deinit();
        if (!is_dec) {
            const body = c.updateBytes(data);
            defer allocator.free(body);
            const pad: u8 = @intCast(16 - c.block_len);
            @memset(c.block_buf[c.block_len..16], pad);
            var tail: [16]u8 = undefined;
            c.processBlock(&tail, &c.block_buf);
            const out = allocator.alloc(u8, body.len + 16) catch @panic("out of memory");
            @memcpy(out[0..body.len], body);
            @memcpy(out[body.len..], &tail);
            return resolveProm(makeArrayBuffer(out));
        }

        if (data.len == 0 or data.len % 16 != 0) {
            return rejectDom("OperationError", "Invalid AES-CBC ciphertext length");
        }

        const body = c.updateBytes(data);
        defer allocator.free(body);
        var plain: [16]u8 = undefined;
        c.processBlock(&plain, &c.block_buf);
        const pad = plain[15];
        if (pad == 0 or pad > 16) {
            return rejectDom("OperationError", "AES-CBC bad padding");
        }

        for (plain[16 - pad .. 16]) |b| if (b != pad) return rejectDom(
            "OperationError",
            "AES-CBC bad padding",
        );
        const keep = 16 - pad;
        const out = allocator.alloc(u8, body.len + keep) catch @panic("out of memory");
        @memcpy(out[0..body.len], body);
        @memcpy(out[body.len..], plain[0..keep]);
        return resolveProm(makeArrayBuffer(out));
    }

    fn cryptCtr(alg_v: V, k: *const K, data: []const u8) V {
        const counter = BinaryViews.extractBytes(K.objField(
            alg_v,
            "counter",
        )) orelse return rejectType("AES-CTR counter must be a BufferSource");
        if (counter.len != 16) {
            return rejectDom("OperationError", "AES-CTR counter must be 16 bytes");
        }

        const lv = K.objField(alg_v, "length");
        if (!lv.isNum()) return rejectType("AES-CTR length must be a number");
        if (!std.math.isFinite(lv.asNum()) or @trunc(lv.asNum()) != lv.asNum() or lv.asNum() < 1.0 or
            lv.asNum() > 128.0)
            return rejectDom("OperationError", "AES-CTR length must be between 1 and 128");
        const bits: u8 = @intFromFloat(lv.asNum());
        const blocks: u128 = (@as(u128, data.len) + 15) / 16;
        if (bits < 128 and blocks > (@as(u128, 1) << @as(u7, @intCast(bits))))
            return rejectDom("OperationError", "AES-CTR counter length too short for data");
        const ctr_alg: CryptoCipherObj.Algo = if (k.aes_bits == 128)
            .aes_128_ctr
        else if (k.aes_bits == 192)
            .aes_192_ctr
        else
            .aes_256_ctr;
        const c = CryptoCipherObj.init(ctr_alg, false, k.raw, counter, 0, false);
        defer c.deinit();
        var ctr: [16]u8 = counter[0..16].*;
        const out = allocator.alloc(u8, data.len) catch @panic("out of memory");
        var pos: usize = 0;
        while (pos < data.len) {
            var ks: [16]u8 = undefined;
            c.aesBlock(&ks, &ctr);
            incCtrBits(&ctr, bits);
            const chunk = @min(16, data.len - pos);
            for (0..chunk) |j| out[pos + j] = data[pos + j] ^ ks[j];
            pos += chunk;
        }

        return resolveProm(makeArrayBuffer(out));
    }

    fn cryptAes(args: []const V, comptime is_dec: bool) V {
        if (!use_arc) fail("WebCrypto subtle requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (WebCryptoExtra.parseRsaAlgo(alg_v)) |rk| {
            return WebCryptoExtra.rsaCrypt(alg_v, rk, Builtins.arg(args, 1), Builtins.arg(args, 2), is_dec);
        }

        const kind = K.parseAlgoKind(alg_v) orelse return rejectDom(
            "NotSupportedError",
            "Unrecognized cipher algorithm",
        );
        const k = getWebKey(Builtins.arg(args, 1)) orelse
            return rejectType("The \"key\" argument must be a CryptoKey");
        const req = if (is_dec) K.USE_DECRYPT else K.USE_ENCRYPT;
        if (k.algo != kind or (k.usages & req) == 0) {
            return rejectDom("InvalidAccessError", "Key does not support this cipher operation");
        }

        const data = BinaryViews.extractBytes(Builtins.arg(args, 2)) orelse
            return rejectType("data must be a BufferSource");
        return switch (kind) {
            .aes_gcm => cryptGcm(alg_v, k, data, is_dec),
            .aes_cbc => cryptCbc(alg_v, k, data, is_dec),
            .aes_ctr => cryptCtr(alg_v, k, data),
            else => rejectDom("NotSupportedError", "Algorithm does not support encrypt/decrypt"),
        };
    }

    fn encrypt(args: []const V) V {
        return cryptAes(args, false);
    }

    fn decrypt(args: []const V) V {
        return cryptAes(args, true);
    }

    pub const deriveBits = WebCryptoSubtleDerive.deriveBits;
    pub const deriveKey = WebCryptoSubtleDerive.deriveKey;
};
