// Native node:crypto RSA raw C-bridge helpers, split from node-crypto-rsa-ops.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const CryptoHasher = _zls.CryptoHasher;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const NodeCryptoRsaOps = _zls.NodeCryptoRsaOps;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoRsaRaw = struct {
    const RSA_PKCS1_PADDING = NodeCryptoRsa.RSA_PKCS1_PADDING;
    const RSA_PKCS1_OAEP_PADDING = NodeCryptoRsa.RSA_PKCS1_OAEP_PADDING;
    const RSA_PKCS1_PSS_PADDING = NodeCryptoRsa.RSA_PKCS1_PSS_PADDING;
    const jex_rsa_keygen = NodeCryptoRsa.jex_rsa_keygen;
    const jex_rsa_parse_priv = NodeCryptoRsa.jex_rsa_parse_priv;
    const jex_rsa_parse_pub = NodeCryptoRsa.jex_rsa_parse_pub;
    const jex_rsa_export = NodeCryptoRsa.jex_rsa_export;
    const jex_rsa_priv_decrypt = NodeCryptoRsa.jex_rsa_priv_decrypt;
    const jex_rsa_pub_encrypt = NodeCryptoRsa.jex_rsa_pub_encrypt;
    const jex_rsa_sign = NodeCryptoRsa.jex_rsa_sign;
    const jex_rsa_verify = NodeCryptoRsa.jex_rsa_verify;
    const mbFreeZero = NodeCryptoRsa.mbFreeZero;
    const mdIdForAlgo = NodeCryptoRsa.mdIdForAlgo;
    const cPtr = NodeCryptoRsa.cPtr;
    const mbFree = NodeCryptoRsa.mbFree;
    const RsaKeyPairRaw = NodeCryptoRsaOps.RsaKeyPairRaw;
    const RsaParsedKey = NodeCryptoRsaOps.RsaParsedKey;

    pub fn keygenRaw(bits: c_int, exp: u64) ?RsaKeyPairRaw {
        var pkcs8_ptr: ?[*]u8 = null;
        var pkcs8_len: usize = 0;
        var spki_ptr: ?[*]u8 = null;
        var spki_len: usize = 0;
        defer mbFreeZero(pkcs8_ptr, pkcs8_len, true);
        defer mbFree(spki_ptr);
        const rc = jex_rsa_keygen(bits, @intCast(exp), &pkcs8_ptr, &pkcs8_len, &spki_ptr, &spki_len);
        if (rc != 0 or pkcs8_ptr == null or spki_ptr == null) return null;
        return .{
            .spki = allocator.dupe(u8, spki_ptr.?[0..spki_len]) catch @panic("out of memory"),
            .pkcs8 = allocator.dupe(u8, pkcs8_ptr.?[0..pkcs8_len]) catch @panic("out of memory"),
            .bits = @intCast(bits),
            .exp = exp,
        };
    }

    pub fn parseDerRaw(der: []const u8, is_priv: bool) ?RsaParsedKey {
        if (der.len == 0) return null;
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        var bits: c_int = 0;
        var exp: u64 = 65537;
        defer mbFreeZero(out_ptr, out_len, is_priv);
        const rc = if (is_priv)
            jex_rsa_parse_priv(der.ptr, der.len, 0, &out_ptr, &out_len, null, null, &bits, &exp)
        else
            jex_rsa_parse_pub(der.ptr, der.len, 0, &out_ptr, &out_len, &bits, &exp);
        if (rc != 0 or out_ptr == null or bits <= 0 or bits > 65535) return null;
        return .{
            .der = allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory"),
            .bits = @intCast(bits),
            .exp = exp,
        };
    }

    pub fn exportPkcs1Raw(der: []const u8, is_priv: bool) ?[]u8 {
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        defer mbFreeZero(out_ptr, out_len, is_priv);
        const priv_flag: c_int = if (is_priv) 1 else 0;
        const rc = jex_rsa_export(cPtr(der), der.len, priv_flag, 1, 0, &out_ptr, &out_len);
        if (rc != 0 or out_ptr == null) return null;

        return allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
    }

    pub fn oaepCryptRaw(
        der: []const u8,
        hash_algo: CryptoHasher.Algo,
        label: []const u8,
        data: []const u8,
        comptime is_dec: bool,
    ) ?[]u8 {
        const md_id = mdIdForAlgo(hash_algo) orelse return null;
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        defer mbFreeZero(out_ptr, out_len, is_dec);
        const rc = if (is_dec)
            jex_rsa_priv_decrypt(
                cPtr(der),
                der.len,
                RSA_PKCS1_OAEP_PADDING,
                md_id,
                cPtr(label),
                label.len,
                cPtr(data),
                data.len,
                &out_ptr,
                &out_len,
            )
        else
            jex_rsa_pub_encrypt(
                cPtr(der),
                der.len,
                0,
                RSA_PKCS1_OAEP_PADDING,
                md_id,
                cPtr(label),
                label.len,
                cPtr(data),
                data.len,
                &out_ptr,
                &out_len,
            );

        if (rc != 0 or out_ptr == null) return null;

        return allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
    }
};
