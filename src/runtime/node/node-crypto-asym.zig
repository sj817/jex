// Native Ed25519 ASN.1/PEM codecs and node:crypto asymmetric key APIs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsymOps = _zls.NodeCryptoAsymOps;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoMlKem = _zls.NodeCryptoMlKem;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const String = _zls.String;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoAsym = struct {
    pub const eq = std.mem.eql;
    const Ed25519 = std.crypto.sign.Ed25519;

    const ed25519_spki_prefix = [_]u8{ 0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00 };
    const ed25519_pkcs8_prefix = [_]u8{ 0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20 };

    const KeyFormat = enum { pem, der };

    const KeyInputType = enum { auto, spki, pkcs8, pkcs1 };

    const KeyInput = struct { bytes: []const u8, fmt: ?KeyFormat, key_type: KeyInputType };

    fn encodeEd25519Spki(pub32: [32]u8) []u8 {
        const out = allocator.alloc(u8, 44) catch @panic("out of memory");
        @memcpy(out[0..12], &ed25519_spki_prefix);
        @memcpy(out[12..44], &pub32);
        return out;
    }

    fn encodeEd25519Pkcs8(seed32: [32]u8) []u8 {
        const out = allocator.alloc(u8, 48) catch @panic("out of memory");
        @memcpy(out[0..16], &ed25519_pkcs8_prefix);
        @memcpy(out[16..48], &seed32);
        return out;
    }

    fn decodeEd25519Spki(der: []const u8) ?[32]u8 {
        if (der.len != 44 or !eq(u8, der[0..12], &ed25519_spki_prefix)) return null;
        return der[12..44].*;
    }

    fn decodeEd25519Pkcs8(der: []const u8) ?[64]u8 {
        if (der.len != 48 or !eq(u8, der[0..16], &ed25519_pkcs8_prefix)) return null;
        const kp = Ed25519.KeyPair.generateDeterministic(der[16..48].*) catch return null;
        return kp.secret_key.toBytes();
    }

    fn encodePem(label: []const u8, der: []const u8) []u8 {
        const b64_len = std.base64.standard.Encoder.calcSize(der.len);
        const b64 = allocator.alloc(u8, b64_len) catch @panic("out of memory");
        defer allocator.free(b64);
        _ = std.base64.standard.Encoder.encode(b64, der);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, "-----BEGIN ") catch @panic("out of memory");
        out.appendSlice(allocator, label) catch @panic("out of memory");
        out.appendSlice(allocator, "-----\n") catch @panic("out of memory");
        var pos: usize = 0;
        while (pos < b64.len) {
            const chunk = @min(64, b64.len - pos);
            out.appendSlice(allocator, b64[pos..][0..chunk]) catch @panic("out of memory");
            out.append(allocator, '\n') catch @panic("out of memory");
            pos += chunk;
        }
        out.appendSlice(allocator, "-----END ") catch @panic("out of memory");
        out.appendSlice(allocator, label) catch @panic("out of memory");
        out.appendSlice(allocator, "-----\n") catch @panic("out of memory");
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn decodePem(pem: []const u8) ?[]u8 {
        const begin_tag = "-----BEGIN ";
        const end_tag = "-----END ";
        const dash = "-----";
        const b_pos = std.mem.indexOf(u8, pem, begin_tag) orelse return null;
        const label_start = b_pos + begin_tag.len;
        const h_end_rel = std.mem.indexOf(u8, pem[label_start..], dash) orelse return null;
        const h_label = pem[label_start .. label_start + h_end_rel];
        const body_start = label_start + h_end_rel + dash.len;
        const e_rel = std.mem.indexOf(u8, pem[body_start..], end_tag) orelse return null;
        const body = pem[body_start .. body_start + e_rel];
        const e_label_start = body_start + e_rel + end_tag.len;
        const e_end_rel = std.mem.indexOf(u8, pem[e_label_start..], dash) orelse return null;

        if (!eq(u8, h_label, pem[e_label_start .. e_label_start + e_end_rel])) return null;
        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(allocator);
        for (body) |c| {
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') continue;
            clean.append(allocator, c) catch @panic("out of memory");
        }
        const decoded_len = std.base64.standard.Decoder.calcSizeForSlice(clean.items) catch return null;
        const out = allocator.alloc(u8, decoded_len) catch @panic("out of memory");
        std.base64.standard.Decoder.decode(out, clean.items) catch {
            allocator.free(out);
            return null;
        };

        return out;
    }

    fn ed25519Generate() struct { pub32: [32]u8, full64: [64]u8 } {
        while (true) {
            var seed: [32]u8 = undefined;
            NodeCrypto.fillRandom(&seed);
            const kp = Ed25519.KeyPair.generateDeterministic(seed) catch continue;
            return .{ .pub32 = kp.public_key.toBytes(), .full64 = kp.secret_key.toBytes() };
        }
    }

    pub fn ed25519Sign(full64: [64]u8, msg: []const u8) ?[64]u8 {
        const sk = Ed25519.SecretKey.fromBytes(full64) catch return null;
        const kp = Ed25519.KeyPair.fromSecretKey(sk) catch return null;
        const sig = kp.sign(msg, null) catch return null;
        return sig.toBytes();
    }

    pub fn ed25519Verify(pub32: [32]u8, sig64: []const u8, msg: []const u8) bool {
        if (sig64.len != 64) return false;
        const pk = Ed25519.PublicKey.fromBytes(pub32) catch return false;
        const sig = Ed25519.Signature.fromBytes(sig64[0..64].*);
        sig.verify(msg, pk) catch return false;
        return true;
    }

    fn errNull(comptime T: type, name: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = NodeCrypto.throwCodeError(name, code, msg);
        return null;
    }

    pub fn extractDataBytes(v: V, msg: []const u8) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        if (BinaryViews.extractBytes(v)) |bytes| return bytes;
        return errNull([]const u8, "TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }

    fn parseFormatField(v: V) ?KeyFormat {
        if (v.isUndef()) return .pem;
        if (!v.isStr()) {
            return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"format\" property must be of type string");
        }
        if (eq(u8, v.asStr().bytes, "pem")) return .pem;
        if (eq(u8, v.asStr().bytes, "der")) return .der;
        return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key format");
    }

    pub fn parseExportOpt(opt_v: V, is_priv: bool) ?KeyFormat {
        if (!opt_v.isCol() or opt_v.asCol().kind != .object)
            return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const obj = opt_v.asCol();
        const fmt = parseFormatField(if (obj.lookup("format")) |s| s.* else .undef) orelse return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        const expected = if (is_priv) "pkcs8" else "spki";
        if (!type_v.isStr() or !eq(u8, type_v.asStr().bytes, expected))
            return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");
        return fmt;
    }

    pub fn encodeEd25519Key(raw: []const u8, is_priv: bool, fmt: KeyFormat) V {
        const der = if (is_priv) encodeEd25519Pkcs8(raw[0..32].*) else encodeEd25519Spki(raw[0..32].*);
        if (fmt == .der) return BufferBuiltin.makeFromRaw(der, true);
        defer allocator.free(der);
        return String.adopt(encodePem(if (is_priv) "PRIVATE KEY" else "PUBLIC KEY", der));
    }

    fn looksLikePem(bytes: []const u8) bool {
        return std.mem.startsWith(u8, std.mem.trimStart(u8, bytes, " \t\r\n"), "-----BEGIN ");
    }

    fn extractKeyInput(v: V, unwrap_key: *?*const CryptoKeyObj) ?KeyInput {
        if (v.isCol() and v.asCol().kind == .crypto_key) {
            unwrap_key.* = v.asCol().data.crypto_key.?;
            return .{ .bytes = &.{}, .fmt = null, .key_type = .auto };
        }
        if (v.isStr()) return .{ .bytes = v.asStr().bytes, .fmt = .pem, .key_type = .auto };
        if (BinaryViews.extractBytes(v)) |bytes| {
            return .{ .bytes = bytes, .fmt = null, .key_type = .auto };
        }

        if (!v.isCol() or v.asCol().kind != .object)
            return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"key\" argument must be a KeyObject, string, Buffer, TypedArray, or object");
        const obj = v.asCol();
        const key_v: V = if (obj.lookup("key")) |s| s.* else return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"key.key\" property is required");
        if (key_v.isCol() and key_v.asCol().kind == .crypto_key) {
            unwrap_key.* = key_v.asCol().data.crypto_key.?;
            return .{ .bytes = &.{}, .fmt = null, .key_type = .auto };
        }
        const bytes = extractDataBytes(key_v, "The \"key.key\" property must be a string, Buffer, or TypedArray") orelse return null;
        const fmt_v: V = if (obj.lookup("format")) |s| s.* else .undef;
        const fmt: ?KeyFormat = if (fmt_v.isUndef()) (if (key_v.isStr()) @as(?KeyFormat, .pem) else null) else parseFormatField(fmt_v) orelse return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        const ktype: KeyInputType = if (type_v.isUndef())
            .auto
        else if (type_v.isStr() and eq(u8, type_v.asStr().bytes, "spki"))
            .spki
        else if (type_v.isStr() and eq(u8, type_v.asStr().bytes, "pkcs8"))
            .pkcs8
        else if (type_v.isStr() and eq(u8, type_v.asStr().bytes, "pkcs1"))
            .pkcs1
        else
            return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");

        return .{ .bytes = bytes, .fmt = fmt, .key_type = ktype };
    }

    pub fn resolvePrivateKey(v: V) ?NodeCryptoEc.DecodedKey {
        var key_obj: ?*const CryptoKeyObj = null;
        const inp = extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            const is_rsa = (comptime feat.mbedtls) and (k.algo == .rsa or k.algo == .rsa_pss);
            if (k.key_type != .private or (!is_rsa and k.algo != .ed25519 and !NodeCryptoEc.isEcOrX25519(k.algo)))
                return errNull(NodeCryptoEc.DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Invalid key object type, expected private key");
            return .{ .algo = k.algo, .raw = allocator.dupe(u8, k.raw) catch @panic("out of memory") };
        }

        if (inp.key_type == .spki)
            return errNull(NodeCryptoEc.DecodedKey, "TypeError", "ERR_INVALID_ARG_VALUE", "Private key cannot have type 'spki'");
        const is_pem = if (inp.fmt) |f| f == .pem else looksLikePem(inp.bytes);
        var owned_der: ?[]u8 = null;
        defer if (owned_der) |d| allocator.free(d);
        const maybe_der: ?[]const u8 = if (is_pem) blk: {
            owned_der = decodePem(inp.bytes);
            break :blk owned_der;
        } else inp.bytes;

        if (inp.key_type != .pkcs1) {
            if (maybe_der) |der| {
                if (decodeEd25519Pkcs8(der)) |full64| {
                    return .{ .algo = .ed25519, .raw = allocator.dupe(u8, &full64) catch @panic("out of memory") };
                }
                if (NodeCryptoEc.decodePkcs8(der)) |dec| return dec;
            }
        }
        if (comptime feat.mbedtls) {
            if (NodeCryptoRsa.decodePrivate(inp.bytes, is_pem)) |dec| {
                return dec;
            }
        }

        return errNull(NodeCryptoEc.DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", if (is_pem and owned_der == null) "Invalid PEM private key" else "Unsupported or invalid private key");
    }

    pub fn resolvePublicKey(v: V) ?NodeCryptoEc.DecodedKey {
        var key_obj: ?*const CryptoKeyObj = null;
        const inp = extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            if (comptime feat.mbedtls) {
                if (k.algo == .rsa or k.algo == .rsa_pss) {
                    return NodeCryptoRsa.decodedPubFromKeyObj(k);
                }
            }
            if (k.algo != .ed25519 and !NodeCryptoEc.isEcOrX25519(k.algo))
                return errNull(NodeCryptoEc.DecodedKey, "TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Expected asymmetric key object");
            const ps = if (k.key_type == .public) k.raw else NodeCryptoEc.pubFromPrivate(k.algo, k.raw);
            return .{ .algo = k.algo, .raw = allocator.dupe(u8, ps) catch @panic("out of memory") };
        }
        const is_pem = if (inp.fmt) |f| f == .pem else looksLikePem(inp.bytes);
        var owned_der: ?[]u8 = null;

        defer if (owned_der) |d| allocator.free(d);
        const maybe_der: ?[]const u8 = if (is_pem) blk: {
            owned_der = decodePem(inp.bytes);
            break :blk owned_der;
        } else inp.bytes;
        if (inp.key_type != .pkcs1) {
            if (maybe_der) |der| {
                if (inp.key_type != .pkcs8) {
                    if (decodeEd25519Spki(der)) |pub32| {
                        return .{ .algo = .ed25519, .raw = allocator.dupe(u8, &pub32) catch @panic("out of memory") };
                    }
                    if (NodeCryptoEc.decodeSpki(der)) |dec| return dec;
                }
                if (inp.key_type != .spki) {
                    if (decodeEd25519Pkcs8(der)) |full64| {
                        return .{ .algo = .ed25519, .raw = allocator.dupe(u8, full64[32..64]) catch @panic("out of memory") };
                    }
                    if (NodeCryptoEc.decodePkcs8(der)) |dec| {
                        defer allocator.free(dec.raw);
                        return .{ .algo = dec.algo, .raw = allocator.dupe(u8, NodeCryptoEc.pubFromPrivate(dec.algo, dec.raw)) catch @panic("out of memory") };
                    }
                }
            }
        }

        if (comptime feat.mbedtls) {
            if (NodeCryptoRsa.decodePublic(inp.bytes, is_pem, inp.key_type)) |dec| {
                return dec;
            }
        }
        return errNull(NodeCryptoEc.DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", if (is_pem and owned_der == null) "Invalid PEM key" else "Unsupported or invalid public key");
    }

    pub fn parseDsaEncoding(key_v: V) ?bool {
        if (!key_v.isCol() or key_v.asCol().kind != .object) return false;
        const enc_v = CryptoKeyObj.objField(key_v, "dsaEncoding");
        if (enc_v.isUndef() or (enc_v.isStr() and eq(u8, enc_v.asStr().bytes, "der"))) {
            return false;
        }
        if (enc_v.isStr() and eq(u8, enc_v.asStr().bytes, "ieee-p1363")) return true;
        return errNull(bool, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid dsaEncoding");
    }

    fn generateKeyPairSync(args: []const V) V {
        defer Builtins.release(args);
        const type_v = Builtins.arg(args, 0);
        if (!type_v.isStr()) {
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"type\" argument must be of type string");
        }
        if (comptime feat.mbedtls) {
            if (std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "rsa") or std.ascii.eqlIgnoreCase(type_v.asStr().bytes, "rsa-pss")) {
                return NodeCryptoRsa.generateKeyPairSync(type_v.asStr().bytes, Builtins.arg(args, 1));
            }
        }
        var pub_fmt: ?KeyFormat = null;
        var priv_fmt: ?KeyFormat = null;
        const opts_v = Builtins.arg(args, 1);

        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object)
                return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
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
            const pub_v = if (pub_fmt) |f| encodeEd25519Key(&pair.pub32, false, f) else Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, .ed25519, null, 0, true, 0, &pair.pub32));
            const priv_v = if (priv_fmt) |f| encodeEd25519Key(&pair.full64, true, f) else Collection.makeCryptoKey(CryptoKeyObj.create(false, .private, .ed25519, null, 0, true, 0, &pair.full64));
            return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
        }
        if (NodeCryptoMlKem.parseVariant(type_v.asStr().bytes)) |v| {
            return NodeCryptoMlKem.generateKeyPairNode(v);
        }

        return NodeCryptoEc.generateKeyPairNode(type_v.asStr().bytes, opts_v, pub_fmt, priv_fmt);
    }

    fn createPublicKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePublicKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.makeKeyObject(.public, dec.algo, dec.raw);
            }
        }
        return Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, dec.algo, null, 0, true, 0, dec.raw));
    }

    fn createPrivateKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePrivateKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) {
            if (dec.algo == .rsa or dec.algo == .rsa_pss) {
                return NodeCryptoRsa.makeKeyObject(.private, dec.algo, dec.raw);
            }
        }
        return Collection.makeCryptoKey(CryptoKeyObj.create(false, .private, dec.algo, null, 0, true, 0, dec.raw));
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
