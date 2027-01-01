// Native node:crypto Sign/Verify streaming, createSecretKey, generateKeySync, randomFillSync, getCurves.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CryptoSignObj = struct {
    is_verify: bool,
    hash_algo: CryptoHasher.Algo,
    data: std.ArrayList(u8) = .empty,
    finalized: bool = false,

    fn create(is_verify: bool, hash_algo: CryptoHasher.Algo) *CryptoSignObj {
        const self = allocator.create(CryptoSignObj) catch @panic("out of memory");
        self.* = .{ .is_verify = is_verify, .hash_algo = hash_algo };
        return self;
    }

    fn deinit(self: *CryptoSignObj) void {
        self.data.deinit(allocator);
        allocator.destroy(self);
    }
};

pub const NodeCryptoSign = struct {
    const eq = std.mem.eql;

    fn parseSignAlgo(raw: []const u8) ?CryptoHasher.Algo {
        var trimmed = raw;
        if (raw.len >= 4 and std.ascii.eqlIgnoreCase(raw[0..4], "rsa-")) {
            trimmed = raw[4..];
        } else if (raw.len >= 6 and std.ascii.eqlIgnoreCase(raw[0..6], "ecdsa-")) {
            trimmed = raw[6..];
        }
        if (trimmed.len > 17 and std.ascii.eqlIgnoreCase(
            trimmed[trimmed.len - 17 ..],
            "withrsaencryption",
        )) {
            trimmed = trimmed[0 .. trimmed.len - 17];
        }
        const algo = CryptoHasher.parseAlgo(trimmed) orelse return null;
        return switch (algo) {
            .sha1, .sha224, .sha256, .sha384, .sha512 => algo,
            else => null,
        };
    }

    fn createSecretKey(args: []const V) V {
        defer Builtins.release(args);
        const key_v = Builtins.arg(args, 0);
        if (key_v.isStr()) {
            const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 1)) orelse
                return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            const bytes = BufferBuiltin.encodeString(key_v.asStr().bytes, enc);
            defer allocator.free(bytes);
            const k = CryptoKeyObj.create(false, .secret, .hmac, null, 0, true, 0, bytes);
            return Collection.makeCryptoKey(k);
        }
        if (BinaryViews.extractBytes(key_v)) |bytes| {
            const k = CryptoKeyObj.create(false, .secret, .hmac, null, 0, true, 0, bytes);
            return Collection.makeCryptoKey(k);
        }
        return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            ("The \"key\" argument must be of type string or an instance of " ++
                // keep wrap
                "ArrayBuffer, Buffer, TypedArray, or DataView"),
        );
    }

    fn generateKeySync(args: []const V) V {
        defer Builtins.release(args);
        const type_v = Builtins.arg(args, 0);
        if (!type_v.isStr()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"type\" argument must be of type string",
            );
        }
        const is_hmac = eq(u8, type_v.asStr().bytes, "hmac");
        const is_aes = eq(u8, type_v.asStr().bytes, "aes");
        if (!is_hmac and !is_aes) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'type' must be 'hmac' or 'aes'",
            );
        }
        const opts_v = Builtins.arg(args, 1);

        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        const len_v = CryptoKeyObj.objField(opts_v, "length");
        if (!len_v.isNum()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.length\" property must be of type number",
            );
        }
        const x = len_v.asNum();
        var bits: usize = 0;

        if (is_hmac) {
            if (!std.math.isFinite(x) or @trunc(x) != x or x < 8.0 or x > 16384.0) {
                return NodeCrypto.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"options.length\" is out of range",
                );
            }
            bits = @intFromFloat(x);
        } else {
            if (!std.math.isFinite(x) or @trunc(x) != x or (x != 128.0 and x != 192.0 and x != 256.0)) {
                return NodeCrypto.throwCodeError(
                    "RangeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The property 'options.length' must be 128, 192, or 256",
                );
            }
            bits = @intFromFloat(x);
        }
        const byte_len = bits / 8;
        const buf = allocator.alloc(u8, byte_len) catch @panic("out of memory");

        defer {
            if (buf.len > 0) std.crypto.secureZero(u8, buf);
            allocator.free(buf);
        }
        NodeCrypto.fillRandom(buf);
        const k = CryptoKeyObj.create(
            false,
            .secret,
            if (is_aes) .aes_gcm else .hmac,
            null,
            if (is_aes) @intCast(bits) else 0,
            true,
            0,
            buf,
        );

        return Collection.makeCryptoKey(k);
    }

    fn randomFillSync(args: []const V) V {
        if (!use_arc) fail("crypto.randomFillSync requires ARC");
        defer Builtins.release(args);
        const buf_v = Builtins.arg(args, 0);
        if (!buf_v.isCol()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"buffer\" argument must be an instance of Buffer, TypedArray, or DataView",
            );
        }

        const ViewInfo = struct { slice: []u8, elem_size: usize, elem_count: usize };
        const info: ViewInfo = switch (buf_v.asCol().kind) {
            .bytes => blk: {
                const bv = buf_v.asCol().data.bytes.?;
                break :blk .{ .slice = bv.slice(), .elem_size = 1, .elem_count = bv.len };
            },
            .typed_array => blk: {
                const ta = buf_v.asCol().data.typed_array.?;
                break :blk .{
                    .slice = ta.byteSlice(),
                    .elem_size = TypedArrayObj.elemSize(ta.elem_kind),
                    .elem_count = ta.len,
                };
            },
            .data_view => blk: {
                const dv = buf_v.asCol().data.data_view.?;
                break :blk .{ .slice = dv.slice(), .elem_size = 1, .elem_count = dv.byte_len };
            },
            else => return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"buffer\" argument must be an instance of Buffer, TypedArray, or DataView",
            ),
        };
        const off_v = Builtins.arg(args, 1);
        const offset: usize = if (off_v.isUndef()) 0 else NodeCrypto.parseRangeInt(
            off_v,
            0.0,
            @floatFromInt(info.elem_count),
            "The \"offset\" argument must be of type number",
            "The value of \"offset\" is out of range",
        ) orelse return .undef;
        const max_size = info.elem_count - offset;
        const size_v = Builtins.arg(args, 2);
        const size: usize = if (size_v.isUndef())
            max_size
        else
            NodeCrypto.parseRangeInt(
                size_v,
                0.0,
                @floatFromInt(max_size),
                "The \"size\" argument must be of type number",
                "The value of \"size\" is out of range",
            ) orelse return .undef;
        const byte_off = offset * info.elem_size;
        const byte_size = size * info.elem_size;
        NodeCrypto.fillRandom(info.slice[byte_off .. byte_off + byte_size]);

        return args[0].read();
    }

    fn getCurves(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(true, &.{ str("prime256v1"), str("secp384r1") });
    }

    fn createSignOrVerify(args: []const V, is_verify: bool) V {
        if (!use_arc) fail("crypto Sign/Verify requires ARC");
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        if (!alg_v.isStr()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"algorithm\" argument must be of type string",
            );
        }
        const algo = parseSignAlgo(alg_v.asStr().bytes) orelse {
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_HASH_UNKNOWN", "Unknown hash algorithm");
        };
        return Collection.makeCryptoSign(CryptoSignObj.create(is_verify, algo));
    }

    fn createSign(args: []const V) V {
        return createSignOrVerify(args, false);
    }

    fn createVerify(args: []const V) V {
        return createSignOrVerify(args, true);
    }

    fn getProperty(s: *const CryptoSignObj, name: []const u8) V {
        if (eq(u8, name, "update")) fail("Sign/Verify methods require direct calls");
        if (!s.is_verify and eq(u8, name, "sign")) {
            fail("Sign/Verify methods require direct calls");
        }
        if (s.is_verify and eq(u8, name, "verify")) {
            fail("Sign/Verify methods require direct calls");
        }
        return .undef;
    }

    fn methodUpdate(s: *CryptoSignObj, base: V, args: []const V) V {
        if (s.finalized) {
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
        }
        const data_v = Builtins.arg(args, 0);
        if (BinaryViews.extractBytes(data_v)) |bytes| {
            s.data.appendSlice(allocator, bytes) catch @panic("out of memory");
            return base.read();
        }

        if (data_v.isStr()) {
            const enc_v = Builtins.arg(args, 1);
            if (!enc_v.isUndef() and !enc_v.isStr()) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"encoding\" argument must be of type string",
                );
            }
            const enc = BufferBuiltin.parseEncoding(enc_v) orelse
                return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            if (enc == .utf8) {
                s.data.appendSlice(allocator, data_v.asStr().bytes) catch @panic("out of memory");
            } else {
                const bytes = BufferBuiltin.encodeString(data_v.asStr().bytes, enc);
                defer allocator.free(bytes);
                s.data.appendSlice(allocator, bytes) catch @panic("out of memory");
            }
            return base.read();
        }

        return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            ("The \"data\" argument must be of type string or an instance of " ++
                // keep wrap
                "Buffer, TypedArray, DataView, or ArrayBuffer"),
        );
    }

    fn methodSign(s: *CryptoSignObj, args: []const V) V {
        if (s.is_verify) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_STATE",
                "verify.sign is not a function",
            );
        }
        if (s.finalized) {
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
        }
        const out_enc = NodeCrypto.parseOutputEncoding(Builtins.arg(args, 1), false) orelse
            return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
        const key_v = Builtins.arg(args, 0);
        const ieee = NodeCryptoAsym.parseDsaEncoding(key_v) orelse return .undef;
        const dec = NodeCryptoAsym.resolvePrivateKey(key_v) orelse return .undef;

        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                const rsa_sig = NodeCryptoRsa.signBytes(
                    s.hash_algo,
                    s.data.items,
                    key_v,
                    dec.algo,
                    dec.raw,
                ) orelse return .undef;
                s.finalized = true;
                return switch (out_enc) {
                    .buffer => BufferBuiltin.makeFromRaw(rsa_sig, true),
                    .text => |enc| blk: {
                        defer allocator.free(rsa_sig);
                        break :blk BufferBuiltin.decodeBytes(rsa_sig, enc);
                    },
                };
            }
        }

        if (dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Sign requires an ECDSA or RSA private key",
            );
        }
        s.finalized = true;
        const sig = NodeCryptoEc.signEc(dec.algo, s.hash_algo, dec.raw, s.data.items, ieee) orelse
            return Flow.throwError("Error", "ECDSA signing failed");
        return switch (out_enc) {
            .buffer => BufferBuiltin.makeFromRaw(sig, true),
            .text => |enc| blk: {
                defer allocator.free(sig);
                break :blk BufferBuiltin.decodeBytes(sig, enc);
            },
        };
    }

    fn methodVerify(s: *CryptoSignObj, args: []const V) V {
        if (!s.is_verify) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_STATE",
                "sign.verify is not a function",
            );
        }
        if (s.finalized) {
            return NodeCrypto.throwCodeError("Error", "ERR_CRYPTO_HASH_FINALIZED", "Digest already called");
        }
        const key_v = Builtins.arg(args, 0);
        const ieee = NodeCryptoAsym.parseDsaEncoding(key_v) orelse return .undef;
        const dec = NodeCryptoAsym.resolvePublicKey(key_v) orelse return .undef;

        defer allocator.free(dec.raw);
        const is_rsa = (comptime feat.mbedtls) and (dec.algo == .rsa or dec.algo == .rsa_pss);
        if (!is_rsa and dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Verify requires an ECDSA or RSA public key",
            );
        }
        const sig_v = Builtins.arg(args, 1);
        var owned_sig: ?[]u8 = null;
        defer if (owned_sig) |b| allocator.free(b);
        const sig_bytes: []const u8 = if (BinaryViews.extractBytes(sig_v)) |b|
            b
        else if (sig_v.isStr()) blk: {
            const enc_v = Builtins.arg(args, 2);
            if (!enc_v.isUndef() and !enc_v.isStr()) {
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"encoding\" argument must be of type string",
                );
            }
            const enc = BufferBuiltin.parseEncoding(enc_v) orelse
                return NodeCrypto.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            owned_sig = BufferBuiltin.encodeString(sig_v.asStr().bytes, enc);
            break :blk owned_sig.?;
        } else {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                ("The \"signature\" argument must be of type string or an instance of " ++
                    // keep wrap
                    "Buffer, TypedArray, DataView, or ArrayBuffer"),
            );
        };

        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                const ok = NodeCryptoRsa.verifyBytes(
                    s.hash_algo,
                    s.data.items,
                    key_v,
                    dec.algo,
                    dec.raw,
                    sig_bytes,
                ) orelse return .undef;
                s.finalized = true;
                return boolean(ok);
            }
        }
        s.finalized = true;

        return boolean(NodeCryptoEc.verifyEc(
            dec.algo,
            s.hash_algo,
            dec.raw,
            sig_bytes,
            s.data.items,
            ieee,
        ));
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const s = base.asCol().data.crypto_sign.?;
        if (comptime eq(u8, name, "update")) return methodUpdate(s, base, args);
        if (comptime eq(u8, name, "sign")) return methodSign(s, args);
        if (comptime eq(u8, name, "verify")) return methodVerify(s, args);
        fail("unsupported crypto Sign/Verify method");
    }
};
