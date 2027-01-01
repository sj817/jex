// Native FIPS 197 AES-192 block cipher and async callback-style node:crypto APIs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CryptoPrime = _zls.CryptoPrime;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoSign = _zls.NodeCryptoSign;
const RtHelpers = _zls.RtHelpers;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const Aes192 = struct {
    const Block = std.crypto.core.aes.Block;

    fn gfMul(a: u8, b: u8) u8 {
        var lhs: u8 = a;
        var rhs: u9 = b;
        var acc: u9 = 0;
        while (lhs > 0) : (lhs >>= 1) {
            if ((lhs & 1) != 0) acc ^= rhs;
            rhs <<= 1;
            if ((rhs & 0x100) != 0) rhs ^= 0x11b;
        }
        return @truncate(acc);
    }

    const sbox: [256]u8 = blk: {
        @setEvalBranchQuota(50000);
        var tbl: [256]u8 = undefined;
        var p: u8 = 1;
        var q: u8 = 1;
        for (&tbl) |_| {
            p = gfMul(p, 3);
            q = gfMul(q, 0xf6);
            var sub: u8 = q ^ 0x63;
            sub ^= std.math.rotl(u8, q, 1);
            sub ^= std.math.rotl(u8, q, 2);
            sub ^= std.math.rotl(u8, q, 3);
            sub ^= std.math.rotl(u8, q, 4);
            tbl[p] = sub;
        }
        tbl[0] = 0x63;
        break :blk tbl;
    };

    const rcon = [_]u8{ 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80 };

    const EncCtx = struct {
        rks: [13]Block,

        fn init(key: [24]u8) EncCtx {
            var words: [52][4]u8 = undefined;
            for (0..6) |i| words[i] = key[i * 4 ..][0..4].*;
            for (6..52) |i| {
                const prev = words[i - 1];
                const tmp: [4]u8 = if (i % 6 == 0) .{
                    sbox[prev[1]] ^ rcon[i / 6 - 1],
                    sbox[prev[2]],
                    sbox[prev[3]],
                    sbox[prev[0]],
                } else prev;
                for (0..4) |j| words[i][j] = words[i - 6][j] ^ tmp[j];
            }
            var rks: [13]Block = undefined;
            for (0..13) |r| {
                var rk_bytes: [16]u8 = undefined;
                @memcpy(rk_bytes[0..4], &words[r * 4]);
                @memcpy(rk_bytes[4..8], &words[r * 4 + 1]);
                @memcpy(rk_bytes[8..12], &words[r * 4 + 2]);
                @memcpy(rk_bytes[12..16], &words[r * 4 + 3]);
                rks[r] = Block.fromBytes(&rk_bytes);
            }
            return .{ .rks = rks };
        }

        fn encrypt(self: *const EncCtx, dst: *[16]u8, src: *const [16]u8) void {
            var state = Block.fromBytes(src).xorBlocks(self.rks[0]);
            inline for (1..12) |i| {
                state = state.encrypt(self.rks[i]);
            }
            state = state.encryptLast(self.rks[12]);
            dst.* = state.toBytes();
        }
    };

    const DecCtx = struct {
        rks: [13]Block,

        fn init(key: [24]u8) DecCtx {
            const enc = EncCtx.init(key);
            var inv: [13]Block = undefined;
            inv[0] = enc.rks[12];
            inline for (1..12) |i| {
                inv[i] = enc.rks[12 - i].invMixColumns();
            }
            inv[12] = enc.rks[0];
            return .{ .rks = inv };
        }

        fn decrypt(self: *const DecCtx, dst: *[16]u8, src: *const [16]u8) void {
            var state = Block.fromBytes(src).xorBlocks(self.rks[0]);
            inline for (1..12) |i| {
                state = state.decrypt(self.rks[i]);
            }
            state = state.decryptLast(self.rks[12]);
            dst.* = state.toBytes();
        }
    };
};

pub const NodeCryptoAsync = struct {
    const eq = std.mem.eql;

    fn callCbErr(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].asCall().call(&.{frame.env[1].read()});
    }

    fn callCb1(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].asCall().call(&.{ V.nil, frame.env[1].read() });
    }

    fn callCb2(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].asCall().call(&.{ V.nil, frame.env[1].read(), frame.env[2].read() });
    }

    fn isSyncArgError(err: V) bool {
        if (!err.isCol() or !err.asCol().is_error) return false;
        const nv = err.asCol().lookup("name") orelse return false;
        if (!nv.*.isStr()) return false;
        return eq(u8, nv.asStr().bytes, "TypeError") or eq(u8, nv.asStr().bytes, "RangeError");
    }

    fn extractCallback(args: []const V) ?V {
        if (args.len == 0 or !args[args.len - 1].isCall()) {
            Builtins.release(args);
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
            return null;
        }
        return args[args.len - 1];
    }

    fn finishSingle(cb_owned: V, res: V) V {
        if (comptime !feat.async_rt) unreachable;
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

    fn runSingle(args: []const V, comptime sync_fn: fn ([]const V) V) V {
        if (comptime !feat.async_rt) unreachable;
        if (!use_arc) fail("node:crypto async requires ARC");
        const cb_v = extractCallback(args) orelse return .undef;
        const cb_owned = cb_v.read();
        Builtins.release(args[args.len - 1 ..]);
        const res = sync_fn(args[0 .. args.len - 1]);
        return finishSingle(cb_owned, res);
    }

    fn randomFillFallback(args: []const V) V {
        if (!use_arc) fail("crypto.randomFill requires ARC");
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
        NodeCrypto.fillRandom(info.slice[offset * info.elem_size ..][0 .. size * info.elem_size]);

        return args[0].read();
    }

    fn pbkdf2(args: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        return runSingle(args, NodeCrypto.pbkdf2Sync);
    }

    fn scrypt(args: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        return runSingle(args, NodeCryptoCipher.scryptSync);
    }

    fn hkdf(args: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        return runSingle(args, NodeCryptoCipher.hkdfSync);
    }

    fn randomFill(args: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        if (comptime feat.crypto_asym) return runSingle(args, NodeCryptoSign.randomFillSync);
        if (comptime feat.binary) return runSingle(args, randomFillFallback);
        unreachable;
    }

    fn generateKey(args: []const V) V {
        if (comptime !feat.async_rt or !feat.crypto_asym) unreachable;
        return runSingle(args, NodeCryptoSign.generateKeySync);
    }

    fn generateKeyPair(args: []const V) V {
        if (comptime !feat.async_rt or !feat.crypto_asym) unreachable;
        if (!use_arc) fail("node:crypto async requires ARC");
        const cb_v = extractCallback(args) orelse return .undef;
        const cb_owned = cb_v.read();
        Builtins.release(args[args.len - 1 ..]);
        const res = NodeCryptoAsym.generateKeyPairSync(args[0 .. args.len - 1]);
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
        const pub_v = if (res.asCol().lookup("publicKey")) |s| s.read() else V.undef;
        const priv_v = if (res.asCol().lookup("privateKey")) |s|
            s.read()
        else
            V.undef;
        res.drop();
        Microtasks.enqueue(.{ .callback = Callable.make(callCb2, 0, 0, &.{ cb_owned, pub_v, priv_v }) });
        return .undef;
    }

    fn generatePrime(args: []const V) V {
        if (comptime !feat.async_rt or !feat.crypto_asym) unreachable;
        return runSingle(args, CryptoPrime.generatePrimeSync);
    }

    fn checkPrime(args: []const V) V {
        if (comptime !feat.async_rt or !feat.crypto_asym) unreachable;
        return runSingle(args, CryptoPrime.checkPrimeSync);
    }

    fn randomBytesMaybeAsync(args: []const V) V {
        if (args.len >= 2 and args[1].isCall()) {
            if (comptime !feat.async_rt) unreachable;
            if (!use_arc) fail("node:crypto async requires ARC");
            const cb_owned = args[1].read();
            Builtins.release(args[1..]);
            const res = NodeCrypto.randomBytes(args[0..1]);
            return finishSingle(cb_owned, res);
        }
        return NodeCrypto.randomBytes(args);
    }

    fn extractBytesOrStr(v: V) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        if (comptime feat.binary) {
            if (v.isCol()) {
                return switch (v.asCol().kind) {
                    .bytes => v.asCol().data.bytes.?.slice(),
                    .typed_array => v.asCol().data.typed_array.?.byteSlice(),
                    .data_view => v.asCol().data.data_view.?.slice(),
                    .array_buffer => v.asCol().data.array_buffer.?.sliceBytes(),
                    else => null,
                };
            }
        }
        return null;
    }

    fn parseArgon2Mode(v: V) ?std.crypto.pwhash.argon2.Mode {
        if (!v.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"algorithm\" argument must be of type string",
            );
            return null;
        }
        const s = v.asStr().bytes;
        if (eq(u8, s, "argon2d")) return .argon2d;
        if (eq(u8, s, "argon2i")) return .argon2i;
        if (eq(u8, s, "argon2id")) return .argon2id;
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid Argon2 algorithm");
        return null;
    }

    fn parseArgon2U32(obj: *Collection, key: []const u8, min_val: f64, max_val: f64) ?u32 {
        const slot = obj.lookup(key) orelse {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "Missing required Argon2 integer parameter",
            );
            return null;
        };
        if (!slot.*.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "Argon2 parameter must be of type number",
            );
            return null;
        }
        const x = slot.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < min_val or x > max_val) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "Argon2 parameter is out of range",
            );
            return null;
        }
        return @intFromFloat(x);
    }

    fn parseArgon2OptBytes(obj: *Collection, key: []const u8, ok: *bool) ?[]const u8 {
        ok.* = true;
        const slot = obj.lookup(key) orelse return null;
        if (slot.*.isUndef()) return null;
        const bytes = extractBytesOrStr(slot.*) orelse {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "Argon2 optional parameter must be a string or buffer",
            );
            ok.* = false;
            return null;
        };
        if (bytes.len > 0) {
            return bytes;
        }
        return null;
    }

    fn argon2Sync(args: []const V) V {
        defer Builtins.release(args);
        const mode = parseArgon2Mode(Builtins.arg(args, 0)) orelse return .undef;
        const params_v = Builtins.arg(args, 1);
        if (!params_v.isCol() or params_v.asCol().kind != .object) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"parameters\" argument must be of type object",
            );
        }
        const obj = params_v.asCol();
        const msg_slot = obj.lookup("message") orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"parameters.message\" property must be a string or buffer",
            );
        const msg = extractBytesOrStr(msg_slot.*) orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"parameters.message\" property must be a string or buffer",
            );
        const nonce_slot = obj.lookup("nonce") orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"parameters.nonce\" property must be a string or buffer",
            );
        const nonce = extractBytesOrStr(nonce_slot.*) orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"parameters.nonce\" property must be a string or buffer",
            );

        if (nonce.len < 8) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The \"parameters.nonce\" length must be at least 8 bytes",
            );
        }
        var ok = true;
        const secret = parseArgon2OptBytes(obj, "secret", &ok);
        if (!ok) return .undef;
        const ad = parseArgon2OptBytes(obj, "associatedData", &ok);
        if (!ok) return .undef;
        const parallelism = parseArgon2U32(obj, "parallelism", 1.0, 16_777_215.0) orelse return .undef;
        const tag_len_u32 = parseArgon2U32(obj, "tagLength", 4.0, 65_536.0) orelse return .undef;
        const min_mem: f64 = @floatFromInt(@as(u64, parallelism) * 8);
        const memory = parseArgon2U32(obj, "memory", min_mem, 4_294_967_295.0) orelse return .undef;
        const passes = parseArgon2U32(obj, "passes", 1.0, 4_294_967_295.0) orelse return .undef;
        const out = allocator.alloc(u8, @intCast(tag_len_u32)) catch @panic("out of memory");
        std.crypto.pwhash.argon2.kdf(
            allocator,
            out,
            msg,
            nonce,
            .{
                .t = passes,
                .m = memory,
                .p = @intCast(parallelism),
                .secret = secret,
                .ad = ad,
            },
            mode,
            global_io,
        ) catch {
            allocator.free(out);
            return Flow.throwError("Error", "Argon2 key derivation failed");
        };

        return BufferBuiltin.makeFromRaw(out, true);
    }

    fn argon2(args: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        return runSingle(args, argon2Sync);
    }
};
