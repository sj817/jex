// Native Stage 11 node:crypto additions: randomUUIDv7, getCipherInfo, FIPS/heap stubs, and post-quantum ML-KEM.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeCryptoMlKem = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;
    pub const Variant = enum { ml_kem_512, ml_kem_768, ml_kem_1024 };

    pub const KeyPairBytes = struct { pub_bytes: []u8, priv_bytes: []u8 };

    pub const EncapsResult = struct { ct: []u8, ss: []u8 };

    const CipherInfo = struct {
        name: []const u8,
        alias: ?[]const u8,
        nid: u32,
        mode: []const u8,
        block_size: ?u32,
        iv_len: ?u32,
        key_len: u32,
    };

    const cipher_table = [_]CipherInfo{
        .{ .name = "aes-128-cbc", .alias = null, .nid = 419, .mode = "cbc", .block_size = 16, .iv_len = 16, .key_len = 16 },
        .{ .name = "aes-192-cbc", .alias = null, .nid = 423, .mode = "cbc", .block_size = 16, .iv_len = 16, .key_len = 24 },
        .{ .name = "aes-256-cbc", .alias = null, .nid = 427, .mode = "cbc", .block_size = 16, .iv_len = 16, .key_len = 32 },
        .{ .name = "aes-128-ecb", .alias = null, .nid = 418, .mode = "ecb", .block_size = 16, .iv_len = null, .key_len = 16 },
        .{ .name = "aes-192-ecb", .alias = null, .nid = 422, .mode = "ecb", .block_size = 16, .iv_len = null, .key_len = 24 },
        .{ .name = "aes-256-ecb", .alias = null, .nid = 426, .mode = "ecb", .block_size = 16, .iv_len = null, .key_len = 32 },
        .{ .name = "aes-128-ctr", .alias = null, .nid = 904, .mode = "ctr", .block_size = 1, .iv_len = 16, .key_len = 16 },
        .{ .name = "aes-192-ctr", .alias = null, .nid = 905, .mode = "ctr", .block_size = 1, .iv_len = 16, .key_len = 24 },
        .{ .name = "aes-256-ctr", .alias = null, .nid = 906, .mode = "ctr", .block_size = 1, .iv_len = 16, .key_len = 32 },
        .{ .name = "id-aes128-gcm", .alias = "aes-128-gcm", .nid = 895, .mode = "gcm", .block_size = 1, .iv_len = 12, .key_len = 16 },
        .{ .name = "id-aes192-gcm", .alias = "aes-192-gcm", .nid = 898, .mode = "gcm", .block_size = 1, .iv_len = 12, .key_len = 24 },
        .{ .name = "id-aes256-gcm", .alias = "aes-256-gcm", .nid = 901, .mode = "gcm", .block_size = 1, .iv_len = 12, .key_len = 32 },
        .{ .name = "chacha20-poly1305", .alias = null, .nid = 1018, .mode = "stream", .block_size = null, .iv_len = 12, .key_len = 32 },
    };

    fn randomUUIDv7(args: []const V) V {
        defer Builtins.release(args);
        const now_ms_raw = std.Io.Clock.real.now(global_io).toMilliseconds();
        const ts: u64 = if (now_ms_raw > 0) @intCast(now_ms_raw) else 0;
        var rand_bytes: [10]u8 = undefined;
        global_io.randomSecure(&rand_bytes) catch global_io.random(&rand_bytes);
        var bytes: [16]u8 = undefined;
        bytes[0] = @truncate(ts >> 40);
        bytes[1] = @truncate(ts >> 32);
        bytes[2] = @truncate(ts >> 24);
        bytes[3] = @truncate(ts >> 16);
        bytes[4] = @truncate(ts >> 8);
        bytes[5] = @truncate(ts);
        bytes[6] = (rand_bytes[0] & 0x0f) | 0x70;
        bytes[7] = rand_bytes[1];
        bytes[8] = (rand_bytes[2] & 0x3f) | 0x80;
        @memcpy(bytes[9..16], rand_bytes[3..10]);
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

    fn findCipherInfo(arg0: V) ?CipherInfo {
        if (arg0.isStr()) {
            const s = arg0.asStr().bytes;
            for (cipher_table) |info| {
                if (eqlCI(s, info.name)) return info;
                if (info.alias) |a| {
                    if (eqlCI(s, a)) {
                        return info;
                    }
                }
            }
            return null;
        }
        if (arg0.isNum()) {
            const x = arg0.asNum();
            if (!std.math.isFinite(x) or @trunc(x) != x or x < 0.0 or x > 2147483647.0) {
                return null;
            }
            const nid: u32 = @intFromFloat(x);
            for (cipher_table) |info| {
                if (info.nid == nid) return info;
            }
        }
        return null;
    }

    fn matchesCipherOpts(info: CipherInfo, opts_v: V, ok_out: *bool) bool {
        ok_out.* = true;
        if (opts_v.isUndef()) return true;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            ok_out.* = false;
            return false;
        }
        const obj = opts_v.asCol();

        if (obj.lookup("keyLength")) |kl_s| {
            if (!kl_s.*.isUndef()) {
                if (!kl_s.*.isNum()) {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.keyLength\" property must be of type number");
                    ok_out.* = false;
                    return false;
                }
                const kl = kl_s.asNum();
                if (!std.math.isFinite(kl) or @trunc(kl) != kl or kl != @as(f64, @floatFromInt(info.key_len))) {
                    return false;
                }
            }
        }

        if (obj.lookup("ivLength")) |iv_s| {
            if (!iv_s.*.isUndef()) {
                if (!iv_s.*.isNum()) {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.ivLength\" property must be of type number");
                    ok_out.* = false;
                    return false;
                }
                const iv = iv_s.asNum();
                if (!std.math.isFinite(iv) or @trunc(iv) != iv) return false;
                if (eq(u8, info.mode, "ecb")) {
                    if (iv != 0.0) return false;
                } else if (eq(u8, info.mode, "gcm")) {
                    if (iv < 0.0 or iv > 2147483647.0) return false;
                } else {
                    const expected: f64 = @floatFromInt(info.iv_len.?);
                    if (iv != expected) return false;
                }
            }
        }

        return true;
    }

    fn getCipherInfo(args: []const V) V {
        defer Builtins.release(args);
        const arg0 = Builtins.arg(args, 0);
        if (!arg0.isStr() and !arg0.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"nameOrNid\" argument must be of type string or number",
            );
        }
        const info = findCipherInfo(arg0) orelse return .undef;
        var ok = true;
        const matched = matchesCipherOpts(info, Builtins.arg(args, 1), &ok);

        if (!ok or !matched) return .undef;
        var pack: Pack = .{};
        defer pack.free();
        pack.add(str("mode"));
        pack.add(str(info.mode));
        pack.add(str("name"));
        pack.add(str(info.name));
        pack.add(str("nid"));
        pack.add(num(@floatFromInt(info.nid)));

        if (info.block_size) |bs| {
            pack.add(str("blockSize"));
            pack.add(num(@floatFromInt(bs)));
        }
        if (info.iv_len) |iv| {
            pack.add(str("ivLength"));
            pack.add(num(@floatFromInt(iv)));
        }
        pack.add(str("keyLength"));
        pack.add(num(@floatFromInt(info.key_len)));

        return Collection.make(false, pack.values.items);
    }

    fn getFips(args: []const V) V {
        defer Builtins.release(args);
        return num(0);
    }

    fn setFips(args: []const V) V {
        defer Builtins.release(args);
        if (Builtins.arg(args, 0).truthy()) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_CRYPTO_FIPS_UNAVAILABLE",
                "Cannot set FIPS mode; FIPS provider is not available",
            );
        }
        return .undef;
    }

    fn secureHeapUsed(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("total"),       num(0),
            str("used"),        num(0),
            str("utilization"), .nil,
            str("min"),         num(2),
        });
    }

    fn parseVariant(name: []const u8) ?Variant {
        if (eqlCI(name, "ml-kem-512")) return .ml_kem_512;
        if (eqlCI(name, "ml-kem-768")) return .ml_kem_768;
        if (eqlCI(name, "ml-kem-1024")) return .ml_kem_1024;
        return null;
    }

    fn variantName(v: Variant) []const u8 {
        return switch (v) {
            .ml_kem_512 => "ml-kem-512",
            .ml_kem_768 => "ml-kem-768",
            .ml_kem_1024 => "ml-kem-1024",
        };
    }

    fn genScheme(comptime Kem: type) KeyPairBytes {
        const kp = Kem.KeyPair.generate(global_io);
        const pub_arr = kp.public_key.toBytes();
        var priv_arr = kp.secret_key.toBytes();
        defer std.crypto.secureZero(u8, &priv_arr);
        const pub_bytes = allocator.dupe(u8, &pub_arr) catch @panic("out of memory");
        const priv_bytes = allocator.dupe(u8, &priv_arr) catch @panic("out of memory");
        return .{ .pub_bytes = pub_bytes, .priv_bytes = priv_bytes };
    }

    fn generateKeyPair(v: Variant) KeyPairBytes {
        const Kem = std.crypto.kem.ml_kem;
        return switch (v) {
            .ml_kem_512 => genScheme(Kem.MLKem512),
            .ml_kem_768 => genScheme(Kem.MLKem768),
            .ml_kem_1024 => genScheme(Kem.MLKem1024),
        };
    }

    fn pubSliceFromPrivScheme(comptime Kem: type, priv_bytes: []const u8) ?[]const u8 {
        if (priv_bytes.len != Kem.SecretKey.encoded_length) return null;
        const end = Kem.SecretKey.encoded_length - 64;
        const start = end - Kem.PublicKey.encoded_length;
        return priv_bytes[start..end];
    }

    fn pubFromPrivate(v: Variant, priv_bytes: []const u8) ?[]const u8 {
        const Kem = std.crypto.kem.ml_kem;
        return switch (v) {
            .ml_kem_512 => pubSliceFromPrivScheme(Kem.MLKem512, priv_bytes),
            .ml_kem_768 => pubSliceFromPrivScheme(Kem.MLKem768, priv_bytes),
            .ml_kem_1024 => pubSliceFromPrivScheme(Kem.MLKem1024, priv_bytes),
        };
    }

    fn encapsScheme(comptime Kem: type, pub_bytes: []const u8) ?EncapsResult {
        if (pub_bytes.len != Kem.PublicKey.encoded_length) return null;
        const pk = Kem.PublicKey.fromBytes(pub_bytes[0..Kem.PublicKey.encoded_length]) catch return null;
        var res = pk.encaps(global_io);
        defer std.crypto.secureZero(u8, &res.shared_secret);
        const ct = allocator.dupe(u8, &res.ciphertext) catch @panic("out of memory");
        const ss = allocator.dupe(u8, &res.shared_secret) catch @panic("out of memory");
        return .{ .ct = ct, .ss = ss };
    }

    fn encapsBytes(v: Variant, pub_bytes: []const u8) ?EncapsResult {
        const Kem = std.crypto.kem.ml_kem;
        return switch (v) {
            .ml_kem_512 => encapsScheme(Kem.MLKem512, pub_bytes),
            .ml_kem_768 => encapsScheme(Kem.MLKem768, pub_bytes),
            .ml_kem_1024 => encapsScheme(Kem.MLKem1024, pub_bytes),
        };
    }

    fn decapsScheme(comptime Kem: type, priv_bytes: []const u8, ct_bytes: []const u8) ?[]u8 {
        if (priv_bytes.len != Kem.SecretKey.encoded_length) return null;
        if (ct_bytes.len != Kem.ciphertext_length) return null;
        const sk = Kem.SecretKey.fromBytes(priv_bytes[0..Kem.SecretKey.encoded_length]) catch return null;
        var ss_arr = sk.decaps(ct_bytes[0..Kem.ciphertext_length]) catch return null;
        defer std.crypto.secureZero(u8, &ss_arr);
        return allocator.dupe(u8, &ss_arr) catch @panic("out of memory");
    }

    fn decapsBytes(v: Variant, priv_bytes: []const u8, ct_bytes: []const u8) ?[]u8 {
        const Kem = std.crypto.kem.ml_kem;
        return switch (v) {
            .ml_kem_512 => decapsScheme(Kem.MLKem512, priv_bytes, ct_bytes),
            .ml_kem_768 => decapsScheme(Kem.MLKem768, priv_bytes, ct_bytes),
            .ml_kem_1024 => decapsScheme(Kem.MLKem1024, priv_bytes, ct_bytes),
        };
    }

    fn algoToVariant(algo: anytype) ?Variant {
        return switch (algo) {
            .ml_kem_512 => .ml_kem_512,
            .ml_kem_768 => .ml_kem_768,
            .ml_kem_1024 => .ml_kem_1024,
            else => null,
        };
    }

    fn generateKeyPairNode(v: Variant) V {
        if (comptime !feat.crypto_asym) {
            fail("ML-KEM requires crypto_asym runtime");
        } else {
            const pair = generateKeyPair(v);
            defer allocator.free(pair.pub_bytes);
            defer {
                if (pair.priv_bytes.len > 0) std.crypto.secureZero(u8, pair.priv_bytes);
                allocator.free(pair.priv_bytes);
            }
            const algo: CryptoKeyObj.AlgoKind = switch (v) {
                .ml_kem_512 => .ml_kem_512,
                .ml_kem_768 => .ml_kem_768,
                .ml_kem_1024 => .ml_kem_1024,
            };
            const pub_v = Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, algo, null, 0, true, 0, pair.pub_bytes));
            const priv_v = Collection.makeCryptoKey(CryptoKeyObj.create(false, .private, algo, null, 0, true, 0, pair.priv_bytes));
            return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
        }
    }

    fn unwrapKeyObj(v: V) ?*const CryptoKeyObj {
        if (comptime !feat.crypto_asym) {
            return null;
        } else {
            if (v.isCol() and v.asCol().kind == .crypto_key) {
                return v.asCol().data.crypto_key.?;
            }
            if (v.isCol() and v.asCol().kind == .object) {
                if (v.asCol().lookup("key")) |sl| {
                    if (sl.*.isCol() and sl.asCol().kind == .crypto_key) {
                        return sl.asCol().data.crypto_key.?;
                    }
                }
            }
            return null;
        }
    }

    fn callCbErr(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].asCall().call(&.{frame.env[1].read()});
    }

    fn callCb1(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].asCall().call(&.{ V.nil, frame.env[1].read() });
    }

    fn isSyncArgError(err: V) bool {
        if (!err.isCol() or !err.asCol().is_error) return false;
        const nv = err.asCol().lookup("name") orelse return false;
        if (!nv.*.isStr()) return false;
        return eq(u8, nv.asStr().bytes, "TypeError") or eq(u8, nv.asStr().bytes, "RangeError");
    }

    fn finishAsync(cb_owned: V, res: V) V {
        if (comptime !feat.async_rt) {
            unreachable;
        } else {
            if (pending != null) {
                res.drop();
                if (isSyncArgError(pending.?)) {
                    cb_owned.drop();
                    return .undef;
                }
                const err_v = Flow.caught();
                Microtasks.enqueue(.{ .callback = Callable.make(callCbErr, 0, 0, &.{ cb_owned, err_v }) });
                return .undef;
            }
            Microtasks.enqueue(.{ .callback = Callable.make(callCb1, 0, 0, &.{ cb_owned, res }) });
            return .undef;
        }
    }

    fn encapsulateSync(args: []const V) V {
        if (comptime !feat.crypto_asym or !feat.binary) {
            Builtins.release(args);
            fail("crypto.encapsulate requires crypto_asym and binary runtime");
        } else {
            defer Builtins.release(args);
            const k = unwrapKeyObj(Builtins.arg(args, 0)) orelse return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"key\" argument must be a KeyObject",
            );
            const v = algoToVariant(k.algo) orelse return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Unsupported key type for encapsulate",
            );
            const pub_bytes: []const u8 = switch (k.key_type) {
                .public => k.raw,
                .private => pubFromPrivate(v, k.raw) orelse return Flow.throwError("Error", "Invalid ML-KEM private key"),
                .secret => return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                    "Invalid key object type, expected public or private key",
                ),
            };
            const res = encapsBytes(v, pub_bytes) orelse return Flow.throwError("Error", "ML-KEM encapsulation failed");
            return Collection.make(false, &.{
                str("sharedKey"),  BufferBuiltin.makeFromRaw(res.ss, true),
                str("ciphertext"), BufferBuiltin.makeFromRaw(res.ct, true),
            });
        }
    }

    fn decapsulateSync(args: []const V) V {
        if (comptime !feat.crypto_asym or !feat.binary) {
            Builtins.release(args);
            fail("crypto.decapsulate requires crypto_asym and binary runtime");
        } else {
            defer Builtins.release(args);
            const k = unwrapKeyObj(Builtins.arg(args, 0)) orelse return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"key\" argument must be a KeyObject",
            );
            const v = algoToVariant(k.algo) orelse return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                "Unsupported key type for decapsulate",
            );
            if (k.key_type != .private) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE",
                    "Invalid key object type, expected private key",
                );
            }
            const ct_v = Builtins.arg(args, 1);
            const ct_bytes: []const u8 = if (BinaryViews.extractBytes(ct_v)) |b|
                b
            else if (ct_v.isStr())
                ct_v.asStr().bytes
            else
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"ciphertext\" argument must be of type string or an instance of ArrayBuffer, Buffer, TypedArray, or DataView",
                );
            const ss = decapsBytes(v, k.raw, ct_bytes) orelse return Flow.throwError("Error", "ML-KEM decapsulation failed");
            return BufferBuiltin.makeFromRaw(ss, true);
        }
    }

    fn encapsulate(args: []const V) V {
        if (args.len >= 2 and !args[1].isUndef()) {
            if (!args[1].isCall()) {
                Builtins.release(args);
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            }
            if (comptime !feat.async_rt) {
                Builtins.release(args);
                fail("crypto.encapsulate callback requires async runtime");
            } else {
                if (!use_arc) {
                    Builtins.release(args);
                    fail("crypto.encapsulate callback requires ARC");
                }
                const cb_owned = args[1].read();
                Builtins.release(args[1..]);
                const res = encapsulateSync(args[0..1]);
                return finishAsync(cb_owned, res);
            }
        }
        return encapsulateSync(args);
    }

    fn decapsulate(args: []const V) V {
        if (args.len >= 3 and !args[2].isUndef()) {
            if (!args[2].isCall()) {
                Builtins.release(args);
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            }
            if (comptime !feat.async_rt) {
                Builtins.release(args);
                fail("crypto.decapsulate callback requires async runtime");
            } else {
                if (!use_arc) {
                    Builtins.release(args);
                    fail("crypto.decapsulate callback requires ARC");
                }
                const cb_owned = args[2].read();
                Builtins.release(args[2..]);
                const res = decapsulateSync(args[0..2]);
                return finishAsync(cb_owned, res);
            }
        }
        return decapsulateSync(args);
    }

    fn cleanup() void {}
};
