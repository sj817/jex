// Native node:crypto asymmetric key generation and KeyObject creators, split from node-crypto-asym.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoAsymOps = _zls.NodeCryptoAsymOps;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoMlKem = _zls.NodeCryptoMlKem;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoAsymGen = struct {
    const encodeEd25519Key = NodeCryptoAsym.encodeEd25519Key;
    const parseExportOpt = NodeCryptoAsym.parseExportOpt;
    const KeyFormat = NodeCryptoAsym.KeyFormat;
    const eq = std.mem.eql;
    const ed25519Generate = NodeCryptoAsym.ed25519Generate;
    const resolvePublicKey = NodeCryptoAsym.resolvePublicKey;
    const resolvePrivateKey = NodeCryptoAsym.resolvePrivateKey;

    pub fn generateKeyPairSync(args: []const V) V {
        defer Builtins.release(args);
        const type_v = Builtins.arg(args, 0);
        if (!type_v.isStr()) {
            return NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"type\" argument must be of type string",
            );
        }
        if (comptime feat.mbedtls) {
            const ts = type_v.asStr().bytes;
            if (std.ascii.eqlIgnoreCase(ts, "rsa") or std.ascii.eqlIgnoreCase(ts, "rsa-pss")) {
                return NodeCryptoRsa.generateKeyPairSync(type_v.asStr().bytes, Builtins.arg(args, 1));
            }
        }
        var pub_fmt: ?KeyFormat = null;
        var priv_fmt: ?KeyFormat = null;
        const opts_v = Builtins.arg(args, 1);

        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object)
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            if (opts_v.asCol().lookup("publicKeyEncoding")) |s| {
                if (!s.*.isUndef() and !s.*.isNil()) {
                    pub_fmt = parseExportOpt(s.*, false) orelse return .undef;
                }
            }
            if (opts_v.asCol().lookup("privateKeyEncoding")) |s| {
                if (!s.*.isUndef() and !s.*.isNil()) {
                    priv_fmt = parseExportOpt(s.*, true) orelse return .undef;
                }
            }
        }

        if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "ed25519")) {
            const pair = ed25519Generate();
            const pub_v = if (pub_fmt) |f|
                encodeEd25519Key(&pair.pub32, false, f)
            else
                Collection.makeCryptoKey(CryptoKeyObj.create(
                    false,
                    .public,
                    .ed25519,
                    null,
                    0,
                    true,
                    0,
                    &pair.pub32,
                ));
            const priv_v = if (priv_fmt) |f|
                encodeEd25519Key(&pair.full64, true, f)
            else
                Collection.makeCryptoKey(CryptoKeyObj.create(
                    false,
                    .private,
                    .ed25519,
                    null,
                    0,
                    true,
                    0,
                    &pair.full64,
                ));
            return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
        }
        if (NodeCryptoMlKem.parseVariant(type_v.asStr().bytes)) |v| {
            return NodeCryptoMlKem.generateKeyPairNode(v);
        }

        return NodeCryptoEc.generateKeyPairNode(type_v.asStr().bytes, opts_v, pub_fmt, priv_fmt);
    }

    pub fn createPublicKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePublicKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.makeKeyObject(.public, dec.algo, dec.raw);
            }
        }
        return Collection.makeCryptoKey(CryptoKeyObj.create(
            false,
            .public,
            dec.algo,
            null,
            0,
            true,
            0,
            dec.raw,
        ));
    }

    pub fn createPrivateKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePrivateKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.makeKeyObject(.private, dec.algo, dec.raw);
            }
        }

        return Collection.makeCryptoKey(CryptoKeyObj.create(
            false,
            .private,
            dec.algo,
            null,
            0,
            true,
            0,
            dec.raw,
        ));
    }

    const signOneShot = NodeCryptoAsymOps.signOneShot;
    const verifyOneShot = NodeCryptoAsymOps.verifyOneShot;
    const webHashName = NodeCryptoAsymOps.webHashName;
    const makeUsagesArray = NodeCryptoAsymOps.makeUsagesArray;
    const makeWebAlgorithm = NodeCryptoAsymOps.makeWebAlgorithm;
    const keyGetProperty = NodeCryptoAsymOps.keyGetProperty;
    const keyExportFn = NodeCryptoAsymOps.keyExportFn;
    const keyEqualsFn = NodeCryptoAsymOps.keyEqualsFn;
    const keyMethod = NodeCryptoAsymOps.keyMethod;
};
