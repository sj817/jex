// Native node:crypto ECDH, DiffieHellman, prime generation/checking, and KeyObject helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const CryptoEcdhObj = struct {
    const eq = std.mem.eql;
    const P256 = std.crypto.ecc.P256;
    const P384 = std.crypto.ecc.P384;

    const Curve = enum { p256, p384 };

    curve: Curve,
    priv: [48]u8 = @splat(0),
    has_key: bool = false,
    pub_uncomp: [97]u8 = @splat(0),

    fn errNull(comptime T: type, name: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = NodeCrypto.throwCodeError(name, code, msg);
        return null;
    }

    fn parseCurve(v: V) ?Curve {
        if (!v.isStr()) {
            return errNull(
                Curve,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"curveName\" argument must be of type string",
            );
        }
        const s = v.asStr().bytes;
        if (eq(u8, s, "prime256v1") or eq(u8, s, "secp256r1") or eq(u8, s, "P-256")) {
            return .p256;
        }
        if (eq(u8, s, "secp384r1") or eq(u8, s, "P-384")) return .p384;
        return errNull(Curve, "TypeError", "ERR_CRYPTO_ECDH_INVALID_CURVE", "Invalid curve name");
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const curve = parseCurve(Builtins.arg(args, 0)) orelse return .undef;
        const obj = allocator.create(CryptoEcdhObj) catch @panic("out of memory");
        obj.* = .{ .curve = curve };
        return Collection.makePtr(.crypto_ecdh, "crypto_ecdh", obj);
    }

    fn clone(self: *const CryptoEcdhObj) *CryptoEcdhObj {
        const copy = allocator.create(CryptoEcdhObj) catch @panic("out of memory");
        copy.* = self.*;
        return copy;
    }

    fn deinit(self: *CryptoEcdhObj) void {
        std.crypto.secureZero(u8, &self.priv);
        allocator.destroy(self);
    }

    fn decodePointCurve(comptime C: type, raw: []const u8) ?[97]u8 {
        const pt = C.fromSec1(raw) catch return null;
        pt.rejectIdentity() catch return null;
        const sec1 = pt.toUncompressedSec1();
        var out: [97]u8 = @splat(0);
        @memcpy(out[0..sec1.len], &sec1);
        return out;
    }

    fn decodePubPoint(curve: Curve, raw: []const u8) ?[97]u8 {
        if (curve == .p256) {
            return decodePointCurve(P256, raw);
        }
        return decodePointCurve(P384, raw);
    }

    fn extractInputBytes(val_v: V, enc_v: V, owned_out: *?[]u8) ?[]const u8 {
        const enc_opt: V = if (enc_v.isNil()) .undef else enc_v;
        return NodeCryptoCipher.extractEncodedBytes(val_v, enc_opt, owned_out);
    }

    fn formatOut(raw: []const u8, enc_v: V) V {
        if (enc_v.isUndef() or enc_v.isNil()) {
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
        }
        const enc = BufferBuiltin.parseEncoding(enc_v) orelse return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_UNKNOWN_ENCODING",
            "Unknown encoding",
        );
        return BufferBuiltin.decodeBytes(raw, enc);
    }

    fn formatPubKey(curve: Curve, uncomp: *const [97]u8, enc_v: V, fmt_v: V) V {
        const clen: usize = if (curve == .p256) 32 else 48;
        const ulen: usize = 1 + 2 * clen;
        if (fmt_v.isUndef() or fmt_v.isNil() or (fmt_v.isStr() and eq(
            u8,
            fmt_v.asStr().bytes,
            "uncompressed",
        ))) {
            return formatOut(uncomp[0..ulen], enc_v);
        }
        if (fmt_v.isStr() and (eq(
            u8,
            fmt_v.asStr().bytes,
            "compressed",
        ) or eq(u8, fmt_v.asStr().bytes, "hybrid"))) {
            const is_comp = fmt_v.asStr().bytes[0] == 'c';
            const len: usize = if (is_comp) 1 + clen else ulen;
            var buf: [97]u8 = undefined;
            const base_hdr: u8 = if (is_comp) 0x02 else 0x06;
            buf[0] = base_hdr + @intFromBool((uncomp[ulen - 1] & 1) != 0);
            @memcpy(buf[1..len], uncomp[1..len]);
            return formatOut(buf[0..len], enc_v);
        }
        return NodeCrypto.throwCodeError(
            "TypeError",
            "ERR_CRYPTO_ECDH_INVALID_FORMAT",
            "Invalid ECDH format",
        );
    }

    fn deriveCurve(comptime C: type, raw_priv: []const u8, out_priv: *[48]u8, out_pub: *[97]u8) bool {
        const slen = C.scalar.encoded_length;
        if (raw_priv.len == 0 or raw_priv.len > slen) return false;
        var padded: [slen]u8 = @splat(0);
        @memcpy(padded[slen - raw_priv.len .. slen], raw_priv);
        const sc = C.scalar.Scalar.fromBytes(padded, .big) catch return false;
        if (sc.isZero()) return false;
        const pt = C.basePoint.mul(padded, .big) catch return false;
        const sec1 = pt.toUncompressedSec1();
        @memcpy(out_priv[0..slen], &padded);
        @memcpy(out_pub[0..sec1.len], &sec1);
        return true;
    }

    fn deriveFromScalar(curve: Curve, raw_priv: []const u8, out_priv: *[48]u8, out_pub: *[97]u8) bool {
        if (curve == .p256) {
            return deriveCurve(P256, raw_priv, out_priv, out_pub);
        }
        return deriveCurve(P384, raw_priv, out_priv, out_pub);
    }

    fn generateKeys(self: *CryptoEcdhObj, enc_v: V, fmt_v: V) V {
        const slen: usize = if (self.curve == .p256) 32 else 48;
        var cand: [48]u8 = @splat(0);
        defer std.crypto.secureZero(u8, &cand);
        while (true) {
            global_io.randomSecure(cand[0..slen]) catch global_io.random(cand[0..slen]);
            if (deriveFromScalar(self.curve, cand[0..slen], &self.priv, &self.pub_uncomp)) {
                break;
            }
        }
        self.has_key = true;
        return formatPubKey(self.curve, &self.pub_uncomp, enc_v, fmt_v);
    }

    fn computeSharedCurve(comptime C: type, priv: *const [48]u8, other_raw: []const u8, out_enc: V) V {
        const slen = C.scalar.encoded_length;
        const pt = C.fromSec1(other_raw) catch return NodeCrypto.throwCodeError(
            "Error",
            "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY",
            "Public key is not valid for specified curve",
        );
        pt.rejectIdentity() catch return NodeCrypto.throwCodeError(
            "Error",
            "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY",
            "Public key is not valid for specified curve",
        );
        const shared = pt.mul(priv[0..slen].*, .big) catch return Flow.throwError(
            "Error",
            "ECDH computeSecret failed",
        );
        const sec1 = shared.toUncompressedSec1();
        return formatOut(sec1[1 .. 1 + slen], out_enc);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.crypto_ecdh.?;
        if (comptime eq(u8, name, "generateKeys")) {
            return self.generateKeys(Builtins.arg(args, 0), Builtins.arg(args, 1));
        }
        if (comptime eq(u8, name, "getPublicKey")) {
            if (!self.has_key) {
                return Flow.throwError("Error", "Failed to get ECDH public key");
            }
            return formatPubKey(self.curve, &self.pub_uncomp, Builtins.arg(args, 0), Builtins.arg(args, 1));
        }

        if (comptime eq(u8, name, "getPrivateKey")) {
            if (!self.has_key) {
                return Flow.throwError("Error", "Failed to get ECDH private key");
            }
            return formatOut(
                self.priv[0..(if (self.curve == .p256) @as(usize, 32) else 48)],
                Builtins.arg(args, 0),
            );
        }
        if (comptime eq(u8, name, "setPrivateKey")) {
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const raw = extractInputBytes(
                Builtins.arg(args, 0),
                Builtins.arg(args, 1),
                &owned,
            ) orelse return .undef;
            if (!deriveFromScalar(self.curve, raw, &self.priv, &self.pub_uncomp)) {
                return Flow.throwError("Error", "Private key is not valid for specified curve");
            }
            self.has_key = true;
            return .undef;
        }

        if (comptime eq(u8, name, "computeSecret")) {
            if (!self.has_key) return Flow.throwError("Error", "Key has not been generated");
            var owned: ?[]u8 = null;
            defer if (owned) |b| allocator.free(b);
            const other_raw = extractInputBytes(
                Builtins.arg(args, 0),
                Builtins.arg(args, 1),
                &owned,
            ) orelse return .undef;
            const out_enc = Builtins.arg(args, 2);
            if (self.curve == .p256) {
                return computeSharedCurve(P256, &self.priv, other_raw, out_enc);
            }
            return computeSharedCurve(P384, &self.priv, other_raw, out_enc);
        }
        fail("unsupported ECDH method");
    }

    fn convertKey(args: []const V) V {
        defer Builtins.release(args);
        const curve = parseCurve(Builtins.arg(args, 1)) orelse return .undef;
        var owned: ?[]u8 = null;
        defer if (owned) |b| allocator.free(b);
        const raw = extractInputBytes(
            Builtins.arg(args, 0),
            Builtins.arg(args, 2),
            &owned,
        ) orelse return .undef;
        const uncomp = decodePubPoint(curve, raw) orelse return NodeCrypto.throwCodeError(
            "Error",
            "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY",
            "Failed to convert key",
        );
        return formatPubKey(curve, &uncomp, Builtins.arg(args, 3), Builtins.arg(args, 4));
    }

    fn getProperty(name: []const u8) V {
        const methods = [_][]const u8{
            "generateKeys",  "getPublicKey", "getPrivateKey", "setPrivateKey",
            "computeSecret",
        };
        for (methods) |m| if (eq(u8, name, m)) fail("ECDH methods require direct calls");
        return .undef;
    }
};
