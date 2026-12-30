// Native CryptoKeyObj, Ed25519 ASN.1/PEM codecs, and node:crypto asymmetric key APIs.
const CryptoKeyObj = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;

    const KeyType = enum { secret, public, private };
    const AlgoKind = enum { hmac, aes_gcm, aes_cbc, aes_ctr, hkdf, pbkdf2, ed25519, ecdsa_p256, ecdsa_p384, ecdh_p256, ecdh_p384, x25519, ml_kem_512, ml_kem_768, ml_kem_1024, rsa, rsa_pss };

    const USE_ENCRYPT: u16 = 1;
    const USE_DECRYPT: u16 = 2;
    const USE_SIGN: u16 = 4;
    const USE_VERIFY: u16 = 8;
    const USE_DERIVE_BITS: u16 = 16;
    const USE_DERIVE_KEY: u16 = 32;
    const USE_WRAP_KEY: u16 = 64;
    const USE_UNWRAP_KEY: u16 = 128;

    is_web_key: bool,
    key_type: KeyType,
    algo: AlgoKind,
    hash_algo: ?CryptoHasher.Algo = null,
    aes_bits: u16 = 0,
    rsa_bits: u16 = 0,
    rsa_exp: u64 = 65537,
    extractable: bool = true,
    usages: u16 = 0,
    raw: []u8,

    fn create(
        is_web_key: bool,
        key_type: KeyType,
        algo: AlgoKind,
        hash_algo: ?CryptoHasher.Algo,
        aes_bits: u16,
        extractable: bool,
        usages: u16,
        raw_bytes: []const u8,
    ) *CryptoKeyObj {
        const obj = allocator.create(CryptoKeyObj) catch @panic("out of memory");
        obj.* = .{
            .is_web_key = is_web_key,
            .key_type = key_type,
            .algo = algo,
            .hash_algo = hash_algo,
            .aes_bits = aes_bits,
            .extractable = extractable,
            .usages = usages,
            .raw = allocator.dupe(u8, raw_bytes) catch @panic("out of memory"),
        };
        return obj;
    }

    fn clone(self: *const CryptoKeyObj) *CryptoKeyObj {
        const copy = create(
            self.is_web_key,
            self.key_type,
            self.algo,
            self.hash_algo,
            self.aes_bits,
            self.extractable,
            self.usages,
            self.raw,
        );
        copy.rsa_bits = self.rsa_bits;
        copy.rsa_exp = self.rsa_exp;
        return copy;
    }

    fn deinit(self: *CryptoKeyObj) void {
        if (self.raw.len > 0) std.crypto.secureZero(u8, self.raw);
        allocator.free(self.raw);
        allocator.destroy(self);
    }

    fn objField(v: V, key: []const u8) V {
        if (v == .collection and v.collection.kind == .object) {
            if (v.collection.lookup(key)) |slot| return slot.*;
        }
        return .undef;
    }

    fn algName(v: V) ?[]const u8 {
        if (v == .str) return v.str.bytes;
        const n = objField(v, "name");
        return if (n == .str) n.str.bytes else null;
    }

    fn parseWebHash(v: V) ?CryptoHasher.Algo {
        const name = algName(v) orelse return null;
        if (eqlCI(name, "SHA-1")) return .sha1;
        if (eqlCI(name, "SHA-256")) return .sha256;
        if (eqlCI(name, "SHA-384")) return .sha384;
        if (eqlCI(name, "SHA-512")) return .sha512;
        return null;
    }

    fn parseAlgoKind(v: V) ?AlgoKind {
        const name = algName(v) orelse return null;
        if (eqlCI(name, "HMAC")) return .hmac;
        if (eqlCI(name, "AES-GCM")) return .aes_gcm;
        if (eqlCI(name, "AES-CBC")) return .aes_cbc;
        if (eqlCI(name, "AES-CTR")) return .aes_ctr;
        if (eqlCI(name, "HKDF")) return .hkdf;
        if (eqlCI(name, "PBKDF2")) return .pbkdf2;
        if (eqlCI(name, "Ed25519")) return .ed25519;
        if (eqlCI(name, "ECDSA")) return .ecdsa_p256;
        if (eqlCI(name, "ECDH")) return .ecdh_p256;
        if (eqlCI(name, "X25519")) return .x25519;
        return null;
    }

    fn parseUsages(v: V) ?u16 {
        if (v == .str or !Iterator.canIterate(v)) return null;
        var iter = Iterator.initBorrowed(v);
        defer iter.deinit();
        var mask: u16 = 0;
        while (iter.next()) |item| {
            defer item.drop();
            if (item != .str) return null;
            const s = item.str.bytes;
            if (eq(u8, s, "encrypt")) mask |= USE_ENCRYPT else if (eq(u8, s, "decrypt")) mask |= USE_DECRYPT else if (eq(u8, s, "sign")) mask |= USE_SIGN else if (eq(u8, s, "verify")) mask |= USE_VERIFY else if (eq(u8, s, "deriveBits")) mask |= USE_DERIVE_BITS else if (eq(u8, s, "deriveKey")) mask |= USE_DERIVE_KEY else if (eq(u8, s, "wrapKey")) mask |= USE_WRAP_KEY else if (eq(u8, s, "unwrapKey")) mask |= USE_UNWRAP_KEY else return null;
        }
        return mask;
    }

    fn jwkAlgName(algo: AlgoKind, hash_algo: ?CryptoHasher.Algo, aes_bits: u16) ?[]const u8 {
        return switch (algo) {
            .hmac => switch (hash_algo orelse return null) {
                .sha1 => "HS1",
                .sha256 => "HS256",
                .sha384 => "HS384",
                .sha512 => "HS512",
                else => null,
            },
            .aes_gcm => if (aes_bits == 128) "A128GCM" else if (aes_bits == 192) "A192GCM" else if (aes_bits == 256) "A256GCM" else null,
            .aes_cbc => if (aes_bits == 128) "A128CBC" else if (aes_bits == 192) "A192CBC" else if (aes_bits == 256) "A256CBC" else null,
            .aes_ctr => if (aes_bits == 128) "A128CTR" else if (aes_bits == 192) "A192CTR" else if (aes_bits == 256) "A256CTR" else null,
            .ed25519 => "Ed25519",
            else => null,
        };
    }

    fn decodeB64Url(s: []const u8) ?[]u8 {
        const len = std.base64.url_safe_no_pad.Decoder.calcSizeForSlice(s) catch return null;
        const out = allocator.alloc(u8, len) catch @panic("out of memory");
        std.base64.url_safe_no_pad.Decoder.decode(out, s) catch {
            allocator.free(out);
            return null;
        };
        return out;
    }
};

const NodeCryptoAsym = struct {
    const eq = std.mem.eql;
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

    fn ed25519Sign(full64: [64]u8, msg: []const u8) ?[64]u8 {
        const sk = Ed25519.SecretKey.fromBytes(full64) catch return null;
        const kp = Ed25519.KeyPair.fromSecretKey(sk) catch return null;
        const sig = kp.sign(msg, null) catch return null;
        return sig.toBytes();
    }

    fn ed25519Verify(pub32: [32]u8, sig64: []const u8, msg: []const u8) bool {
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

    fn extractDataBytes(v: V, msg: []const u8) ?[]const u8 {
        if (v == .str) return v.str.bytes;
        if (BinaryViews.extractBytes(v)) |bytes| return bytes;
        return errNull([]const u8, "TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }

    fn parseFormatField(v: V) ?KeyFormat {
        if (v == .undef) return .pem;
        if (v != .str) return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"format\" property must be of type string");
        if (eq(u8, v.str.bytes, "pem")) return .pem;
        if (eq(u8, v.str.bytes, "der")) return .der;
        return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key format");
    }

    fn parseExportOpt(opt_v: V, is_priv: bool) ?KeyFormat {
        if (opt_v != .collection or opt_v.collection.kind != .object)
            return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const obj = opt_v.collection;
        const fmt = parseFormatField(if (obj.lookup("format")) |s| s.* else .undef) orelse return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        const expected = if (is_priv) "pkcs8" else "spki";
        if (type_v != .str or !eq(u8, type_v.str.bytes, expected))
            return errNull(KeyFormat, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");
        return fmt;
    }

    fn encodeEd25519Key(raw: []const u8, is_priv: bool, fmt: KeyFormat) V {
        const der = if (is_priv) encodeEd25519Pkcs8(raw[0..32].*) else encodeEd25519Spki(raw[0..32].*);
        if (fmt == .der) return BufferBuiltin.makeFromRaw(der, true);
        defer allocator.free(der);
        return String.adopt(encodePem(if (is_priv) "PRIVATE KEY" else "PUBLIC KEY", der));
    }

    fn looksLikePem(bytes: []const u8) bool {
        return std.mem.startsWith(u8, std.mem.trimStart(u8, bytes, " \t\r\n"), "-----BEGIN ");
    }

    fn extractKeyInput(v: V, unwrap_key: *?*const CryptoKeyObj) ?KeyInput {
        if (v == .collection and v.collection.kind == .crypto_key) {
            unwrap_key.* = v.collection.data.crypto_key.?;
            return .{ .bytes = &.{}, .fmt = null, .key_type = .auto };
        }
        if (v == .str) return .{ .bytes = v.str.bytes, .fmt = .pem, .key_type = .auto };
        if (BinaryViews.extractBytes(v)) |bytes| return .{ .bytes = bytes, .fmt = null, .key_type = .auto };
        if (v != .collection or v.collection.kind != .object)
            return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"key\" argument must be a KeyObject, string, Buffer, TypedArray, or object");
        const obj = v.collection;
        const key_v: V = if (obj.lookup("key")) |s| s.* else return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"key.key\" property is required");
        if (key_v == .collection and key_v.collection.kind == .crypto_key) {
            unwrap_key.* = key_v.collection.data.crypto_key.?;
            return .{ .bytes = &.{}, .fmt = null, .key_type = .auto };
        }
        const bytes = extractDataBytes(key_v, "The \"key.key\" property must be a string, Buffer, or TypedArray") orelse return null;
        const fmt_v: V = if (obj.lookup("format")) |s| s.* else .undef;
        const fmt: ?KeyFormat = if (fmt_v == .undef) (if (key_v == .str) @as(?KeyFormat, .pem) else null) else parseFormatField(fmt_v) orelse return null;
        const type_v: V = if (obj.lookup("type")) |s| s.* else .undef;
        const ktype: KeyInputType = if (type_v == .undef)
            .auto
        else if (type_v == .str and eq(u8, type_v.str.bytes, "spki"))
            .spki
        else if (type_v == .str and eq(u8, type_v.str.bytes, "pkcs8"))
            .pkcs8
        else if (type_v == .str and eq(u8, type_v.str.bytes, "pkcs1"))
            .pkcs1
        else
            return errNull(KeyInput, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid key encoding type");
        return .{ .bytes = bytes, .fmt = fmt, .key_type = ktype };
    }

    fn resolvePrivateKey(v: V) ?NodeCryptoEc.DecodedKey {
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
        if (inp.key_type != .pkcs1) if (maybe_der) |der| {
            if (decodeEd25519Pkcs8(der)) |full64| return .{ .algo = .ed25519, .raw = allocator.dupe(u8, &full64) catch @panic("out of memory") };
            if (NodeCryptoEc.decodePkcs8(der)) |dec| return dec;
        };
        if (comptime feat.mbedtls) if (NodeCryptoRsa.decodePrivate(inp.bytes, is_pem)) |dec| return dec;
        return errNull(NodeCryptoEc.DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", if (is_pem and owned_der == null) "Invalid PEM private key" else "Unsupported or invalid private key");
    }

    fn resolvePublicKey(v: V) ?NodeCryptoEc.DecodedKey {
        var key_obj: ?*const CryptoKeyObj = null;
        const inp = extractKeyInput(v, &key_obj) orelse return null;
        if (key_obj) |k| {
            if (comptime feat.mbedtls) if (k.algo == .rsa or k.algo == .rsa_pss) return NodeCryptoRsa.decodedPubFromKeyObj(k);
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
        if (inp.key_type != .pkcs1) if (maybe_der) |der| {
            if (inp.key_type != .pkcs8) {
                if (decodeEd25519Spki(der)) |pub32| return .{ .algo = .ed25519, .raw = allocator.dupe(u8, &pub32) catch @panic("out of memory") };
                if (NodeCryptoEc.decodeSpki(der)) |dec| return dec;
            }
            if (inp.key_type != .spki) {
                if (decodeEd25519Pkcs8(der)) |full64| return .{ .algo = .ed25519, .raw = allocator.dupe(u8, full64[32..64]) catch @panic("out of memory") };
                if (NodeCryptoEc.decodePkcs8(der)) |dec| {
                    defer allocator.free(dec.raw);
                    return .{ .algo = dec.algo, .raw = allocator.dupe(u8, NodeCryptoEc.pubFromPrivate(dec.algo, dec.raw)) catch @panic("out of memory") };
                }
            }
        };
        if (comptime feat.mbedtls) if (NodeCryptoRsa.decodePublic(inp.bytes, is_pem, inp.key_type)) |dec| return dec;
        return errNull(NodeCryptoEc.DecodedKey, "Error", "ERR_OSSL_UNSUPPORTED", if (is_pem and owned_der == null) "Invalid PEM key" else "Unsupported or invalid public key");
    }

    fn parseDsaEncoding(key_v: V) ?bool {
        if (key_v != .collection or key_v.collection.kind != .object) return false;
        const enc_v = CryptoKeyObj.objField(key_v, "dsaEncoding");
        if (enc_v == .undef or (enc_v == .str and eq(u8, enc_v.str.bytes, "der"))) return false;
        if (enc_v == .str and eq(u8, enc_v.str.bytes, "ieee-p1363")) return true;
        return errNull(bool, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid dsaEncoding");
    }

    fn generateKeyPairSync(args: []const V) V {
        defer Builtins.release(args);
        const type_v = Builtins.arg(args, 0);
        if (type_v != .str) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"type\" argument must be of type string");
        if (comptime feat.mbedtls) if (std.ascii.eqlIgnoreCase(type_v.str.bytes, "rsa") or std.ascii.eqlIgnoreCase(type_v.str.bytes, "rsa-pss"))
            return NodeCryptoRsa.generateKeyPairSync(type_v.str.bytes, Builtins.arg(args, 1));
        var pub_fmt: ?KeyFormat = null;
        var priv_fmt: ?KeyFormat = null;
        const opts_v = Builtins.arg(args, 1);
        if (opts_v != .undef and opts_v != .nil) {
            if (opts_v != .collection or opts_v.collection.kind != .object)
                return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            if (opts_v.collection.lookup("publicKeyEncoding")) |s| {
                if (s.* != .undef and s.* != .nil) pub_fmt = parseExportOpt(s.*, false) orelse return .undef;
            }
            if (opts_v.collection.lookup("privateKeyEncoding")) |s| {
                if (s.* != .undef and s.* != .nil) priv_fmt = parseExportOpt(s.*, true) orelse return .undef;
            }
        }
        if (std.ascii.eqlIgnoreCase(type_v.str.bytes, "ed25519")) {
            const pair = ed25519Generate();
            const pub_v = if (pub_fmt) |f| encodeEd25519Key(&pair.pub32, false, f) else Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, .ed25519, null, 0, true, 0, &pair.pub32));
            const priv_v = if (priv_fmt) |f| encodeEd25519Key(&pair.full64, true, f) else Collection.makeCryptoKey(CryptoKeyObj.create(false, .private, .ed25519, null, 0, true, 0, &pair.full64));
            return Collection.make(false, &.{ str("publicKey"), pub_v, str("privateKey"), priv_v });
        }
        if (NodeCryptoMlKem.parseVariant(type_v.str.bytes)) |v| {
            return NodeCryptoMlKem.generateKeyPairNode(v);
        }
        return NodeCryptoEc.generateKeyPairNode(type_v.str.bytes, opts_v, pub_fmt, priv_fmt);
    }

    fn createPublicKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePublicKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) if (dec.algo == .rsa or dec.algo == .rsa_pss) return NodeCryptoRsa.makeKeyObject(.public, dec.algo, dec.raw);
        return Collection.makeCryptoKey(CryptoKeyObj.create(false, .public, dec.algo, null, 0, true, 0, dec.raw));
    }

    fn createPrivateKey(args: []const V) V {
        defer Builtins.release(args);
        const dec = resolvePrivateKey(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(dec.raw);
        if (comptime feat.mbedtls) if (dec.algo == .rsa or dec.algo == .rsa_pss) return NodeCryptoRsa.makeKeyObject(.private, dec.algo, dec.raw);
        return Collection.makeCryptoKey(CryptoKeyObj.create(false, .private, dec.algo, null, 0, true, 0, dec.raw));
    }

    fn signOneShot(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const data = extractDataBytes(Builtins.arg(args, 1), "The \"data\" argument must be a string, Buffer, TypedArray, DataView, or ArrayBuffer") orelse return .undef;
        const key_v = Builtins.arg(args, 2);
        const ieee = parseDsaEncoding(key_v) orelse return .undef;
        const dec = resolvePrivateKey(key_v) orelse return .undef;
        defer allocator.free(dec.raw);
        if (dec.algo == .ed25519) {
            if (alg_v != .nil and alg_v != .undef) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Ed25519 sign requires null or undefined algorithm");
            const sig = ed25519Sign(dec.raw[0..64].*, data) orelse return Flow.throwError("Error", "Ed25519 signing failed");
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, &sig) catch @panic("out of memory"), true);
        }
        if (comptime feat.mbedtls) if (dec.algo == .rsa or dec.algo == .rsa_pss) return NodeCryptoRsa.signOneShot(alg_v, data, key_v, dec.algo, dec.raw);
        if (dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Key does not support signing");
        const hash_algo = (if (alg_v == .str) CryptoHasher.parseAlgo(alg_v.str.bytes) else null) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "ECDSA sign requires a digest algorithm");
        const sig = NodeCryptoEc.signEc(dec.algo, hash_algo, dec.raw, data, ieee) orelse return Flow.throwError("Error", "ECDSA signing failed");
        return BufferBuiltin.makeFromRaw(sig, true);
    }

    fn verifyOneShot(args: []const V) V {
        defer Builtins.release(args);
        const alg_v = Builtins.arg(args, 0);
        const data = extractDataBytes(Builtins.arg(args, 1), "The \"data\" argument must be a string, Buffer, TypedArray, DataView, or ArrayBuffer") orelse return .undef;
        const key_v = Builtins.arg(args, 2);
        const ieee = parseDsaEncoding(key_v) orelse return .undef;
        const dec = resolvePublicKey(key_v) orelse return .undef;
        defer allocator.free(dec.raw);
        const sig_bytes = BinaryViews.extractBytes(Builtins.arg(args, 3)) orelse
            return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"signature\" argument must be an instance of Buffer, TypedArray, DataView, or ArrayBuffer");
        if (dec.algo == .ed25519) {
            if (alg_v != .nil and alg_v != .undef) return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Ed25519 verify requires null or undefined algorithm");
            return boolean(ed25519Verify(dec.raw[0..32].*, sig_bytes, data));
        }
        if (comptime feat.mbedtls) if (dec.algo == .rsa or dec.algo == .rsa_pss) return NodeCryptoRsa.verifyOneShot(alg_v, data, key_v, dec.algo, dec.raw, sig_bytes);
        if (dec.algo != .ecdsa_p256 and dec.algo != .ecdsa_p384) return NodeCrypto.throwCodeError("TypeError", "ERR_CRYPTO_INVALID_KEY_OBJECT_TYPE", "Key does not support verification");
        const hash_algo = (if (alg_v == .str) CryptoHasher.parseAlgo(alg_v.str.bytes) else null) orelse return NodeCrypto.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "ECDSA verify requires a digest algorithm");
        return boolean(NodeCryptoEc.verifyEc(dec.algo, hash_algo, dec.raw, sig_bytes, data, ieee));
    }

    fn webHashName(algo: CryptoHasher.Algo) []const u8 {
        return switch (algo) {
            .sha1 => "SHA-1",
            .sha256 => "SHA-256",
            .sha384 => "SHA-384",
            .sha512 => "SHA-512",
            else => "SHA-256",
        };
    }

    fn makeUsagesArray(usages: u16) V {
        var items: [8]V = undefined;
        var count: usize = 0;
        const table = .{
            .{ CryptoKeyObj.USE_ENCRYPT, "encrypt" },      .{ CryptoKeyObj.USE_DECRYPT, "decrypt" },
            .{ CryptoKeyObj.USE_SIGN, "sign" },            .{ CryptoKeyObj.USE_VERIFY, "verify" },
            .{ CryptoKeyObj.USE_DERIVE_KEY, "deriveKey" }, .{ CryptoKeyObj.USE_DERIVE_BITS, "deriveBits" },
            .{ CryptoKeyObj.USE_WRAP_KEY, "wrapKey" },     .{ CryptoKeyObj.USE_UNWRAP_KEY, "unwrapKey" },
        };
        inline for (table) |row| if ((usages & row[0]) != 0) {
            items[count] = str(row[1]);
            count += 1;
        };
        return Collection.make(true, items[0..count]);
    }

    fn makeWebAlgorithm(k: *const CryptoKeyObj) V {
        return switch (k.algo) {
            .hmac => Collection.make(false, &.{
                str("name"),   str("HMAC"),
                str("hash"),   Collection.make(false, &.{ str("name"), str(webHashName(k.hash_algo.?)) }),
                str("length"), num(@floatFromInt(k.raw.len * 8)),
            }),
            .aes_gcm => Collection.make(false, &.{ str("name"), str("AES-GCM"), str("length"), num(@floatFromInt(k.aes_bits)) }),
            .aes_cbc => Collection.make(false, &.{ str("name"), str("AES-CBC"), str("length"), num(@floatFromInt(k.aes_bits)) }),
            .aes_ctr => Collection.make(false, &.{ str("name"), str("AES-CTR"), str("length"), num(@floatFromInt(k.aes_bits)) }),
            .ed25519 => Collection.make(false, &.{ str("name"), str("Ed25519") }),
            .ecdsa_p256, .ecdsa_p384, .ecdh_p256, .ecdh_p384, .x25519 => NodeCryptoEc.webAlgorithm(k),
            .hkdf => Collection.make(false, &.{ str("name"), str("HKDF") }),
            .pbkdf2 => Collection.make(false, &.{ str("name"), str("PBKDF2") }),
            .ml_kem_512 => Collection.make(false, &.{ str("name"), str("ML-KEM-512") }),
            .ml_kem_768 => Collection.make(false, &.{ str("name"), str("ML-KEM-768") }),
            .ml_kem_1024 => Collection.make(false, &.{ str("name"), str("ML-KEM-1024") }),
            .rsa, .rsa_pss => WebCryptoExtra.rsaWebAlgorithm(k),
        };
    }

    fn keyGetProperty(k: *const CryptoKeyObj, name: []const u8) V {
        const type_name = switch (k.key_type) {
            .secret => "secret",
            .public => "public",
            .private => "private",
        };
        if (eq(u8, name, "type")) return str(type_name);
        if (!k.is_web_key) {
            if (eq(u8, name, "asymmetricKeyType")) return if (k.algo == .rsa) str("rsa") else if (k.algo == .rsa_pss) str("rsa-pss") else if (NodeCryptoEc.nodeAsymKeyType(k.algo)) |t| str(t) else .undef;
            if (eq(u8, name, "asymmetricKeyDetails")) {
                if (comptime feat.mbedtls) if (k.algo == .rsa or k.algo == .rsa_pss) return NodeCryptoRsa.keyDetails(k);
                return if (k.key_type != .secret) NodeCryptoEc.nodeAsymKeyDetails(k) else .undef;
            }
            if (eq(u8, name, "symmetricKeySize")) return if (k.key_type == .secret) Builtins.size(k.raw.len) else .undef;
            if (eq(u8, name, "export")) return .{ .callable = .{ .code = keyExportFn, .arity = 0, .named = 0, .env = null } };
            if (eq(u8, name, "equals")) return .{ .callable = .{ .code = keyEqualsFn, .arity = 1, .named = 0, .env = null } };
            return .undef;
        }
        if (eq(u8, name, "extractable")) return boolean(k.extractable);
        if (eq(u8, name, "algorithm")) return makeWebAlgorithm(k);
        if (eq(u8, name, "usages")) return makeUsagesArray(k.usages);
        return .undef;
    }

    fn keyExportFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver != .collection or frame.receiver.collection.kind != .crypto_key) return Flow.throwError("TypeError", "Illegal invocation");
        return keyMethod("export", frame.receiver, frame.args);
    }

    fn keyEqualsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver != .collection or frame.receiver.collection.kind != .crypto_key) return Flow.throwError("TypeError", "Illegal invocation");
        return keyMethod("equals", frame.receiver, frame.args);
    }

    fn keyMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "equals")) {
            const k = base.collection.data.crypto_key.?;
            if (k.is_web_key) return Flow.throwError("TypeError", "CryptoKey does not support equals()");
            return CryptoPrime.keyEquals(k, Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "export")) {
            const k = base.collection.data.crypto_key.?;
            if (k.is_web_key) return Flow.throwError("TypeError", "CryptoKey does not support export()");
            if (k.key_type == .secret)
                return BufferBuiltin.makeFromRaw(allocator.dupe(u8, k.raw) catch @panic("out of memory"), true);
            const is_priv = k.key_type == .private;
            if (comptime feat.mbedtls) if (k.algo == .rsa or k.algo == .rsa_pss) return NodeCryptoRsa.exportKeyObject(k, Builtins.arg(args, 0));
            const fmt = parseExportOpt(Builtins.arg(args, 0), is_priv) orelse return .undef;
            if (NodeCryptoEc.isEcOrX25519(k.algo)) return NodeCryptoEc.encodeKey(k.algo, k.raw, is_priv, fmt);
            return encodeEd25519Key(k.raw, is_priv, fmt);
        }
        fail("unsupported CryptoKey method");
    }
};
