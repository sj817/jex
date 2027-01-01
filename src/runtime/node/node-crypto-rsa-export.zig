// Native node:crypto RSA export and key generation, split from node-crypto-rsa.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const NodeCryptoRsaOps = _zls.NodeCryptoRsaOps;
const String = _zls.String;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCryptoRsaExport = struct {
    const eqlCI = std.ascii.eqlIgnoreCase;
    const jex_rsa_export = NodeCryptoRsa.jex_rsa_export;
    const jex_rsa_keygen = NodeCryptoRsa.jex_rsa_keygen;
    const eq = std.mem.eql;
    const RsaExportOpt = NodeCryptoRsa.RsaExportOpt;
    const cPtr = NodeCryptoRsa.cPtr;
    const mbFree = NodeCryptoRsa.mbFree;
    const mbFreeZero = NodeCryptoRsa.mbFreeZero;
    const makeRsaKey = NodeCryptoRsa.makeRsaKey;
    const parseDigestAlgo = NodeCryptoRsa.parseDigestAlgo;

    pub fn parseRsaExportOpt(opt_v: V, is_priv: bool) ?RsaExportOpt {
        if (!opt_v.isCol() or opt_v.asCol().kind != .object) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return null;
        }
        const obj = opt_v.asCol();
        const fmt_v: V = if (obj.lookup("format")) |s| s.* else .undef;
        const fmt = NodeCryptoAsym.parseFormatField(fmt_v) orelse
            return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        if (!type_v.isStr()) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Invalid key encoding type",
            );
            return null;
        }
        const ts = type_v.asStr().bytes;
        const expected: []const u8 = if (is_priv) "pkcs8" else "spki";
        const is_pkcs1 = if (eq(u8, ts, "pkcs1"))
            true
        else if (eq(u8, ts, expected))
            false
        else {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Invalid key encoding type",
            );
            return null;
        };
        return .{ .is_pem = fmt == .pem, .is_pkcs1 = is_pkcs1 };
    }

    pub fn exportDer(der: []const u8, is_priv: bool, is_pkcs1: bool, is_pem: bool) V {
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        defer mbFreeZero(out_ptr, out_len, is_priv);
        const rc = jex_rsa_export(
            cPtr(der),
            der.len,
            if (is_priv) 1 else 0,
            if (is_pkcs1) 1 else 0,
            if (is_pem) 1 else 0,
            &out_ptr,
            &out_len,
        );
        if (rc != 0 or out_ptr == null) {
            return Flow.throwError("Error", "RSA key export failed");
        }
        const dup = allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
        if (is_pem) {
            return String.adopt(dup);
        }
        return BufferBuiltin.makeFromRaw(dup, true);
    }

    pub fn exportKeyObject(k: *const CryptoKeyObj, opt_v: V) V {
        const is_priv = k.key_type == .private;
        const enc = parseRsaExportOpt(opt_v, is_priv) orelse return .undef;
        return exportDer(k.raw, is_priv, enc.is_pkcs1, enc.is_pem);
    }

    pub fn parseIntOpt(v: V, min_v: f64, max_v: f64, type_msg: []const u8, range_msg: []const u8) ?c_int {
        if (!v.isNum()) {
            _ = NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", type_msg);
            return null;
        }
        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < min_v or x > max_v) {
            _ = NodeCrypto.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", range_msg);
            return null;
        }
        return @intFromFloat(x);
    }

    pub fn parseKeygenExponent(opts_v: V) ?u64 {
        const exp_v = CryptoKeyObj.objField(opts_v, "publicExponent");
        if (exp_v.isUndef()) return 65537;
        const ev = parseIntOpt(
            exp_v,
            3.0,
            2147483647.0,
            "The \"options.publicExponent\" property must be of type number",
            "The value of \"options.publicExponent\" is out of range",
        ) orelse return null;
        const exp_u: u64 = @intCast(ev);
        if ((exp_u & 1) == 0) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The \"options.publicExponent\" property must be an odd integer >= 3",
            );
            return null;
        }
        return exp_u;
    }

    pub fn generateKeyPairSync(type_str: []const u8, opts_v: V) V {
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        const bits = parseIntOpt(
            CryptoKeyObj.objField(opts_v, "modulusLength"),
            512.0,
            8192.0,
            "The \"options.modulusLength\" property must be of type number",
            "The value of \"options.modulusLength\" is out of range",
        ) orelse return .undef;
        const exp_u = parseKeygenExponent(opts_v) orelse return .undef;
        var pub_enc: ?RsaExportOpt = null;
        var priv_enc: ?RsaExportOpt = null;
        if (opts_v.asCol().lookup("publicKeyEncoding")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                pub_enc = parseRsaExportOpt(s.*, false) orelse return .undef;
            }
        }

        if (opts_v.asCol().lookup("privateKeyEncoding")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                priv_enc = parseRsaExportOpt(s.*, true) orelse return .undef;
            }
        }
        var pkcs8_ptr: ?[*]u8 = null;
        var pkcs8_len: usize = 0;
        var spki_ptr: ?[*]u8 = null;
        var spki_len: usize = 0;

        defer mbFreeZero(pkcs8_ptr, pkcs8_len, true);
        defer mbFree(spki_ptr);
        const rc = jex_rsa_keygen(bits, @intCast(exp_u), &pkcs8_ptr, &pkcs8_len, &spki_ptr, &spki_len);
        if (rc != 0 or pkcs8_ptr == null or spki_ptr == null) {
            return Flow.throwError("Error", "RSA key generation failed");
        }

        const algo: CryptoKeyObj.AlgoKind = if (eqlCI(type_str, "rsa-pss"))
            .rsa_pss
        else
            .rsa;
        const spki = spki_ptr.?[0..spki_len];
        const pkcs8 = pkcs8_ptr.?[0..pkcs8_len];
        const pub_v = if (pub_enc) |pe|
            exportDer(spki, false, pe.is_pkcs1, pe.is_pem)
        else
            Collection.makeCryptoKey(makeRsaKey(.public, algo, spki, bits, exp_u));

        if (pending != null) return .undef;
        const priv_v = if (priv_enc) |pe|
            exportDer(pkcs8, true, pe.is_pkcs1, pe.is_pem)
        else
            Collection.makeCryptoKey(makeRsaKey(.private, algo, pkcs8, bits, exp_u));
        if (pending != null) {
            pub_v.drop();
            return .undef;
        }

        return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
    }

    const parseSignOpt = NodeCryptoRsaOps.parseSignOpt;
    pub const signRaw = NodeCryptoRsaOps.signRaw;
    pub const signBytes = NodeCryptoRsaOps.signBytes;
    pub const verifyRaw = NodeCryptoRsaOps.verifyRaw;
    pub const verifyBytes = NodeCryptoRsaOps.verifyBytes;
    pub const signOneShot = NodeCryptoRsaOps.signOneShot;
    pub const verifyOneShot = NodeCryptoRsaOps.verifyOneShot;
    const parseOaepOpts = NodeCryptoRsaOps.parseOaepOpts;
    const parsePkcs1OnlyPadding = NodeCryptoRsaOps.parsePkcs1OnlyPadding;
    const runCrypt = NodeCryptoRsaOps.runCrypt;
    pub const publicEncrypt = NodeCryptoRsaOps.publicEncrypt;
    pub const privateDecrypt = NodeCryptoRsaOps.privateDecrypt;
    pub const privateEncrypt = NodeCryptoRsaOps.privateEncrypt;
    pub const publicDecrypt = NodeCryptoRsaOps.publicDecrypt;
    pub const keygenRaw = NodeCryptoRsaOps.keygenRaw;
    pub const parseDerRaw = NodeCryptoRsaOps.parseDerRaw;
    pub const exportPkcs1Raw = NodeCryptoRsaOps.exportPkcs1Raw;
    pub const oaepCryptRaw = NodeCryptoRsaOps.oaepCryptRaw;
};
