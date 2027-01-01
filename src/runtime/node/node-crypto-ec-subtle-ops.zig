// WebCrypto SubtleCrypto EC export, sign, verify, and derive ops, split from node-crypto-ec-subtle.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const V = _zls.V;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoEcSubtleOps = struct {
    const pubFromPrivate = NodeCryptoEc.pubFromPrivate;
    const encodePkcs8 = NodeCryptoEc.encodePkcs8;
    const encodeSpki = NodeCryptoEc.encodeSpki;
    const signEc = NodeCryptoEc.signEc;
    const verifyEc = NodeCryptoEc.verifyEc;
    const eq = std.mem.eql;
    const K = CryptoKeyObj;
    const Asym = NodeCryptoAsym;
    const Sub = WebCryptoSubtle;
    const X25519 = std.crypto.dh.X25519;
    const isP256 = NodeCryptoEc.isP256;
    const isP384 = NodeCryptoEc.isP384;
    const isEcdh = NodeCryptoEc.isEcdh;

    pub fn subtleExportKey(fmt: []const u8, k: *const K) V {
        if (eq(u8, fmt, "raw")) {
            if (k.key_type != .public) {
                return Sub.rejectDom("InvalidAccessError", "raw export requires a public key");
            }
            const raw = allocator.dupe(u8, k.raw) catch @panic("out of memory");
            return Sub.resolveProm(Sub.makeArrayBuffer(raw));
        }

        if (eq(u8, fmt, "spki")) {
            if (k.key_type != .public) {
                return Sub.rejectDom("InvalidAccessError", "spki requires a public key");
            }

            return Sub.resolveProm(Sub.makeArrayBuffer(encodeSpki(k.algo, k.raw)));
        }

        if (eq(u8, fmt, "pkcs8")) {
            if (k.key_type != .private) {
                return Sub.rejectDom("InvalidAccessError", "pkcs8 requires a private key");
            }

            return Sub.resolveProm(Sub.makeArrayBuffer(encodePkcs8(k.algo, k.raw)));
        }

        if (!eq(u8, fmt, "jwk")) {
            return Sub.rejectDom("NotSupportedError", "Unsupported key export format");
        }

        if (k.algo == .x25519) {
            if (k.key_type == .public) {
                return Sub.resolveProm(Collection.make(
                    false,
                    &.{
                        str("kty"),     str("OKP"),
                        str("crv"),     str("X25519"),
                        str("x"),       BufferBuiltin.decodeBytes(k.raw[0..32], .base64url),
                        str("ext"),     boolean(k.extractable),
                        str("key_ops"), Asym.makeUsagesArray(k.usages),
                    },
                ));
            }

            return Sub.resolveProm(Collection.make(
                false,
                &.{
                    str("kty"),     str("OKP"),
                    str("crv"),     str("X25519"),
                    str("x"),       BufferBuiltin.decodeBytes(k.raw[32..64], .base64url),
                    str("d"),       BufferBuiltin.decodeBytes(k.raw[0..32], .base64url),
                    str("ext"),     boolean(k.extractable),
                    str("key_ops"), Asym.makeUsagesArray(k.usages),
                },
            ));
        }

        const crv = if (isP256(k.algo)) "P-256" else "P-384";
        const c_len: usize = if (isP256(k.algo)) 32 else 48;
        const pub_s = if (k.key_type == .public)
            k.raw
        else
            pubFromPrivate(k.algo, k.raw);
        const x_v = BufferBuiltin.decodeBytes(pub_s[1 .. 1 + c_len], .base64url);
        const y_v = BufferBuiltin.decodeBytes(pub_s[1 + c_len .. 1 + 2 * c_len], .base64url);

        if (k.key_type == .public) {
            return Sub.resolveProm(Collection.make(
                false,
                &.{
                    str("kty"),     str("EC"),
                    str("crv"),     str(crv),
                    str("x"),       x_v,
                    str("y"),       y_v,
                    str("ext"),     boolean(k.extractable),
                    str("key_ops"), Asym.makeUsagesArray(k.usages),
                },
            ));
        }

        return Sub.resolveProm(Collection.make(
            false,
            &.{
                str("kty"),     str("EC"),
                str("crv"),     str(crv),
                str("x"),       x_v,
                str("y"),       y_v,
                str("d"),       BufferBuiltin.decodeBytes(k.raw[0..c_len], .base64url),
                str("ext"),     boolean(k.extractable),
                str("key_ops"), Asym.makeUsagesArray(k.usages),
            },
        ));
    }

    pub fn subtleSignEc(alg_v: V, k: *const K, data: []const u8) V {
        if (k.key_type != .private or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) {
            return Sub.rejectDom("InvalidAccessError", "ECDSA sign requires an ECDSA private key");
        }

        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom(
            "NotSupportedError",
            "Invalid ECDSA hash",
        );
        const sig = signEc(k.algo, h, k.raw, data, true) orelse return Sub.rejectDom(
            "OperationError",
            "ECDSA signing failed",
        );
        return Sub.resolveProm(Sub.makeArrayBuffer(sig));
    }

    pub fn subtleVerifyEc(alg_v: V, k: *const K, sig: []const u8, data: []const u8) V {
        if (k.key_type != .public or (k.algo != .ecdsa_p256 and k.algo != .ecdsa_p384)) {
            return Sub.rejectDom("InvalidAccessError", "ECDSA verify requires an ECDSA public key");
        }

        const h = K.parseWebHash(K.objField(alg_v, "hash")) orelse return Sub.rejectDom(
            "NotSupportedError",
            "Invalid ECDSA hash",
        );
        return Sub.resolveProm(boolean(verifyEc(k.algo, h, k.raw, sig, data, true)));
    }

    pub fn subtleDeriveX25519(alg_v: V, base_key: *const K, length_bits: usize, err_out: *?V) ?[]u8 {
        if (base_key.algo != .x25519 or base_key.key_type != .private or base_key.raw.len != 64)
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("InvalidAccessError", "X25519 derivation requires an X25519 private key"),
            );
        const pub_k = Sub.getWebKey(K.objField(alg_v, "public")) orelse return Sub.failDerive(
            err_out,
            Sub.rejectType("X25519 public must be a CryptoKey"),
        );
        if (pub_k.algo != .x25519 or pub_k.key_type != .public or pub_k.raw.len != 32)
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("InvalidAccessError", "X25519 public must be an X25519 public key"),
            );
        if (length_bits > 256) {
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("OperationError", "X25519 derived length exceeds 256 bits"),
            );
        }

        const shared = X25519.scalarmult(base_key.raw[0..32].*, pub_k.raw[0..32].*) catch
            return Sub.failDerive(
                err_out,
                Sub.rejectDom("OperationError", "X25519 derivation failed"),
            );
        const byte_len = (length_bits + 7) / 8;
        const out = allocator.alloc(u8, byte_len) catch @panic("out of memory");
        if (byte_len > 0) {
            @memcpy(out, shared[0..byte_len]);
            const rem = length_bits % 8;
            if (rem != 0) {
                out[byte_len - 1] &= ~((@as(u8, 1) << @as(u3, @intCast(8 - rem))) - 1);
            }
        }

        return out;
    }
};
