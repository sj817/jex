// Native node:crypto PKCS#12 (.p12 / .pfx) RFC 7292 parser backed by Mbed-TLS (gated by feat.mbedtls).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoKeyObj = _zls.CryptoKeyObj;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoPkcs12Ber = _zls.NodeCryptoPkcs12Ber;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const V = _zls.V;
const X509CertObj = _zls.X509CertObj;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCryptoPkcs12 = struct {
    const eq = std.mem.eql;
    pub const empty_byte: [1]u8 = .{0};
    pub const max_depth: usize = 32;
    pub const max_iterations: u32 = 10_000_000;

    const ParseError = error{ BadFormat, Unsupported, BadDecrypt, MacFail };

    const BerTlv = struct { tag: u8, val: []const u8, rest: []const u8 };

    const CertEntry = struct { cert: *X509CertObj, local_key_id: ?[]u8 = null };

    const ParseState = struct {
        pwd: []const u8,
        priv_der: ?[]u8 = null,
        priv_key_id: ?[]u8 = null,
        certs: std.ArrayList(CertEntry) = .empty,

        fn deinit(self: *ParseState) void {
            if (self.priv_der) |d| {
                if (d.len > 0) std.crypto.secureZero(u8, d);
                allocator.free(d);
            }
            if (self.priv_key_id) |id| allocator.free(id);
            for (self.certs.items) |*e| {
                e.cert.deinit();
                if (e.local_key_id) |id| allocator.free(id);
            }
            self.certs.deinit(allocator);
        }
    };

    const oid_pkcs7_data = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01 };
    const oid_pkcs7_encrypted = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x06 };
    pub const oid_pbes2 = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x05, 0x0d };
    pub const oid_pbe_sha1_3des = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x01, 0x03 };
    pub const oid_pbe_sha1_2des = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x01, 0x04 };
    const oid_key_bag = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x0a, 0x01, 0x01 };
    const oid_shrouded_key_bag = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x0a, 0x01, 0x02 };
    const oid_cert_bag = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x0a, 0x01, 0x03 };
    const oid_safe_contents_bag = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x0a, 0x01, 0x06 };
    const oid_x509_cert = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x16, 0x01 };
    const oid_local_key_id = [_]u8{ 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x15 };
    pub const oid_sha1 = [_]u8{ 0x2b, 0x0e, 0x03, 0x02, 0x1a };
    pub const oid_sha256 = [_]u8{ 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01 };
    pub const oid_sha384 = [_]u8{ 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02 };
    pub const oid_sha512 = [_]u8{ 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03 };
    pub const oid_sha224 = [_]u8{ 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x04 };

    pub extern "c" fn jex_mb_free(p: ?*anyopaque) void;
    pub extern "c" fn jex_p12_mac_verify(
        md_id: c_int,
        iter: u32,
        salt: [*]const u8,
        salt_len: usize,
        pwd: [*]const u8,
        pwd_len: usize,
        data: [*]const u8,
        data_len: usize,
        expected: [*]const u8,
        expected_len: usize,
    ) c_int;
    pub extern "c" fn jex_p12_pbes2_decrypt(
        params: [*]const u8,
        params_len: usize,
        pwd: [*]const u8,
        pwd_len: usize,
        ct: [*]const u8,
        ct_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;
    pub extern "c" fn jex_p12_pbe_decrypt(
        cipher_id: c_int,
        md_id: c_int,
        iter: u32,
        salt: [*]const u8,
        salt_len: usize,
        pwd: [*]const u8,
        pwd_len: usize,
        ct: [*]const u8,
        ct_len: usize,
        out: *?[*]u8,
        out_len: *usize,
    ) c_int;

    const cPtr = NodeCryptoPkcs12Ber.cPtr;
    const mbFreeZero = NodeCryptoPkcs12Ber.mbFreeZero;
    const readTlv = NodeCryptoPkcs12Ber.readTlv;
    const expectTag = NodeCryptoPkcs12Ber.expectTag;
    const appendOctetChunks = NodeCryptoPkcs12Ber.appendOctetChunks;
    const readOctetBytes = NodeCryptoPkcs12Ber.readOctetBytes;
    const parsePositiveInt = NodeCryptoPkcs12Ber.parsePositiveInt;
    const mdIdFromOid = NodeCryptoPkcs12Ber.mdIdFromOid;
    const mapCError = NodeCryptoPkcs12Ber.mapCError;
    const verifyMac = NodeCryptoPkcs12Ber.verifyMac;
    const decryptWithAlg = NodeCryptoPkcs12Ber.decryptWithAlg;

    fn extractLocalKeyId(attrs_rest: []const u8) ?[]u8 {
        if (attrs_rest.len == 0) return null;
        const set_tlv = expectTag(attrs_rest, 0x31, 0) orelse return null;
        var cur = set_tlv.val;
        while (cur.len > 0) {
            const attr = expectTag(cur, 0x30, 0) orelse break;
            cur = attr.rest;
            const oid = expectTag(attr.val, 0x06, 0) orelse continue;
            if (!eq(u8, oid.val, &oid_local_key_id)) continue;
            const vals = expectTag(oid.rest, 0x31, 0) orelse continue;
            const oct = expectTag(vals.val, 0x04, 0) orelse continue;
            return allocator.dupe(u8, oct.val) catch @panic("out of memory");
        }
        return null;
    }

    fn parseCertBag(bag_val: []const u8, local_key_id: ?[]u8, state: *ParseState) ParseError!void {
        var kid = local_key_id;
        errdefer if (kid) |id| allocator.free(id);
        const seq = expectTag(bag_val, 0x30, 0) orelse return error.BadFormat;
        if (seq.rest.len != 0) return error.BadFormat;
        const cert_id = expectTag(seq.val, 0x06, 0) orelse return error.BadFormat;
        if (!eq(u8, cert_id.val, &oid_x509_cert)) {
            if (kid) |id| allocator.free(id);
            return;
        }
        const ctx0 = expectTag(cert_id.rest, 0xa0, 0) orelse return error.BadFormat;
        if (ctx0.rest.len != 0) return error.BadFormat;
        const oct = readOctetBytes(ctx0.val, 0) orelse return error.BadFormat;
        if (oct.rest.len != 0) {
            allocator.free(oct.bytes);
            return error.BadFormat;
        }
        const cert = X509CertObj.parseDer(oct.bytes) orelse {
            allocator.free(oct.bytes);
            return error.BadFormat;
        };
        state.certs.append(allocator, .{ .cert = cert, .local_key_id = kid }) catch @panic("out of memory");
        kid = null;
    }

    fn parseShroudedKeyBag(bag_val: []const u8, local_key_id: ?[]u8, state: *ParseState) ParseError!void {
        var kid = local_key_id;
        defer if (kid) |id| allocator.free(id);
        const seq = expectTag(bag_val, 0x30, 0) orelse return error.BadFormat;
        if (seq.rest.len != 0) return error.BadFormat;
        const alg = expectTag(seq.val, 0x30, 0) orelse return error.BadFormat;
        const oct = readOctetBytes(alg.rest, 0) orelse return error.BadFormat;
        defer allocator.free(oct.bytes);
        if (oct.rest.len != 0) return error.BadFormat;
        const plain = try decryptWithAlg(alg.val, oct.bytes, state.pwd);
        if (state.priv_der == null) {
            state.priv_der = plain;
            state.priv_key_id = kid;
            kid = null;
        } else {
            if (plain.len > 0) std.crypto.secureZero(u8, plain);
            allocator.free(plain);
        }
    }

    fn parseSafeContents(data: []const u8, depth: usize, state: *ParseState) ParseError!void {
        if (depth > max_depth) return error.BadFormat;
        const seq = expectTag(data, 0x30, 0) orelse return error.BadFormat;
        if (seq.rest.len != 0) return error.BadFormat;
        var cur = seq.val;
        while (cur.len > 0) {
            const bag = expectTag(cur, 0x30, 0) orelse return error.BadFormat;
            cur = bag.rest;
            const bag_id = expectTag(bag.val, 0x06, 0) orelse return error.BadFormat;
            const bag_val = expectTag(bag_id.rest, 0xa0, 0) orelse return error.BadFormat;
            const kid = extractLocalKeyId(bag_val.rest);
            if (eq(u8, bag_id.val, &oid_key_bag)) {
                if (state.priv_der == null) {
                    state.priv_der = allocator.dupe(u8, bag_val.val) catch @panic("out of memory");
                    state.priv_key_id = kid;
                } else if (kid) |id| allocator.free(id);
            } else if (eq(u8, bag_id.val, &oid_shrouded_key_bag)) {
                try parseShroudedKeyBag(bag_val.val, kid, state);
            } else if (eq(u8, bag_id.val, &oid_cert_bag)) {
                try parseCertBag(bag_val.val, kid, state);
            } else if (eq(u8, bag_id.val, &oid_safe_contents_bag)) {
                if (kid) |id| allocator.free(id);
                try parseSafeContents(bag_val.val, depth + 1, state);
            } else if (kid) |id| allocator.free(id);
        }
    }

    fn parseEncryptedSafe(ctx0_val: []const u8, state: *ParseState) ParseError!void {
        const enc_data = expectTag(ctx0_val, 0x30, 0) orelse return error.BadFormat;
        if (enc_data.rest.len != 0) return error.BadFormat;
        const ver = expectTag(enc_data.val, 0x02, 0) orelse return error.BadFormat;
        if (ver.val.len != 1 or ver.val[0] != 0) return error.BadFormat;
        const eci = expectTag(ver.rest, 0x30, 0) orelse return error.BadFormat;
        if (eci.rest.len != 0) return error.BadFormat;
        const ctype = expectTag(eci.val, 0x06, 0) orelse return error.BadFormat;
        if (!eq(u8, ctype.val, &oid_pkcs7_data)) return error.Unsupported;
        const alg = expectTag(ctype.rest, 0x30, 0) orelse return error.BadFormat;

        if (alg.rest.len == 0) return;
        const enc_tlv = readTlv(alg.rest, 0) orelse return error.BadFormat;
        if (enc_tlv.rest.len != 0) return error.BadFormat;
        var owned_ct: ?[]u8 = null;
        defer if (owned_ct) |b| allocator.free(b);
        const ct: []const u8 = if (enc_tlv.tag == 0x80)
            enc_tlv.val
        else if (enc_tlv.tag == 0xa0) blk: {
            var chunks: std.ArrayList(u8) = .empty;
            errdefer chunks.deinit(allocator);
            if (!appendOctetChunks(enc_tlv.val, 0, &chunks)) return error.BadFormat;
            owned_ct = chunks.toOwnedSlice(allocator) catch @panic("out of memory");
            break :blk owned_ct.?;
        } else return error.BadFormat;
        const plain = try decryptWithAlg(alg.val, ct, state.pwd);

        defer {
            if (plain.len > 0) std.crypto.secureZero(u8, plain);
            allocator.free(plain);
        }
        try parseSafeContents(plain, 0, state);
    }

    fn parsePfx(bundle: []const u8, state: *ParseState) ParseError!void {
        const pfx = expectTag(bundle, 0x30, 0) orelse return error.BadFormat;
        if (pfx.rest.len != 0) return error.BadFormat;
        const ver = expectTag(pfx.val, 0x02, 0) orelse return error.BadFormat;
        if (ver.val.len != 1 or ver.val[0] != 3) return error.BadFormat;
        const auth_ci = expectTag(ver.rest, 0x30, 0) orelse return error.BadFormat;
        const auth_type = expectTag(auth_ci.val, 0x06, 0) orelse return error.BadFormat;
        if (!eq(u8, auth_type.val, &oid_pkcs7_data)) return error.BadFormat;
        const auth_ctx0 = expectTag(auth_type.rest, 0xa0, 0) orelse return error.BadFormat;

        if (auth_ctx0.rest.len != 0) return error.BadFormat;
        const auth_oct = readOctetBytes(auth_ctx0.val, 0) orelse return error.BadFormat;
        defer allocator.free(auth_oct.bytes);
        if (auth_oct.rest.len != 0) return error.BadFormat;
        if (auth_ci.rest.len > 0) {
            const mac_tlv = expectTag(auth_ci.rest, 0x30, 0) orelse return error.BadFormat;
            if (mac_tlv.rest.len != 0) return error.BadFormat;
            try verifyMac(mac_tlv.val, auth_oct.bytes, state.pwd);
        }
        const safe_seq = expectTag(auth_oct.bytes, 0x30, 0) orelse return error.BadFormat;

        if (safe_seq.rest.len != 0) return error.BadFormat;
        var cur = safe_seq.val;
        while (cur.len > 0) {
            const ci = expectTag(cur, 0x30, 0) orelse return error.BadFormat;
            cur = ci.rest;
            const ctype = expectTag(ci.val, 0x06, 0) orelse return error.BadFormat;
            const ctx0 = expectTag(ctype.rest, 0xa0, 0) orelse return error.BadFormat;
            if (ctx0.rest.len != 0) return error.BadFormat;
            if (eq(u8, ctype.val, &oid_pkcs7_data)) {
                const sc_oct = readOctetBytes(ctx0.val, 0) orelse return error.BadFormat;
                defer allocator.free(sc_oct.bytes);
                if (sc_oct.rest.len != 0) return error.BadFormat;
                try parseSafeContents(sc_oct.bytes, 0, state);
            } else if (eq(u8, ctype.val, &oid_pkcs7_encrypted)) {
                try parseEncryptedSafe(ctx0.val, state);
            } else return error.Unsupported;
        }
    }

    fn decodePrivateKeyObj(der: []const u8) ?V {
        if (NodeCryptoAsym.decodeEd25519Pkcs8(der)) |full64| {
            return Collection.makeCryptoKey(CryptoKeyObj.create(
                false,
                .private,
                .ed25519,
                null,
                0,
                true,
                0,
                &full64,
            ));
        }
        if (NodeCryptoEc.decodePkcs8(der)) |dec| {
            defer allocator.free(dec.raw);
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
        if (NodeCryptoRsa.decodePrivate(der, false)) |dec| {
            defer allocator.free(dec.raw);
            return NodeCryptoRsa.makeKeyObject(.private, dec.algo, dec.raw);
        }
        return null;
    }

    fn certMatchesPrivateKey(cert: *const X509CertObj, k: *const CryptoKeyObj) bool {
        if (k.algo == .rsa or k.algo == .rsa_pss) {
            const p_pub = NodeCryptoRsa.decodedPubFromKeyObj(k) orelse return false;
            defer allocator.free(p_pub.raw);
            const c_pub = NodeCryptoRsa.parseDerRaw(cert.spki_der, false) orelse return false;
            defer allocator.free(c_pub.der);
            return eq(u8, p_pub.raw, c_pub.der);
        }
        const p_pub = NodeCryptoEc.pubFromPrivate(k.algo, k.raw);
        const c_pub = X509CertObj.decodeSpkiPublicKey(cert.spki_der) orelse return false;
        defer allocator.free(c_pub.raw);
        return c_pub.algo == k.algo and eq(u8, c_pub.raw, p_pub);
    }

    fn extractPassphrase(opts_v: V) ?[]const u8 {
        if (opts_v.isUndef()) return &.{};
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return null;
        }
        const pass_v = CryptoKeyObj.objField(opts_v, "passphrase");
        if (pass_v.isUndef()) return &.{};
        const bytes: []const u8 = if (pass_v.isStr())
            pass_v.asStr().bytes
        else if (BinaryViews.extractBytes(pass_v)) |b|
            b
        else {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                ("The \"options.passphrase\" property must be of type string or an instance of " ++
                    // keep wrap
                    "ArrayBuffer, Buffer, TypedArray, or DataView"),
            );
            return null;
        };
        if (std.mem.indexOfScalar(u8, bytes, 0) != null) {
            _ = NodeCrypto.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The property 'options.passphrase' must not contain null bytes",
            );
            return null;
        }
        return bytes;
    }

    fn throwParseError(err: ParseError) V {
        return switch (err) {
            error.MacFail => NodeCrypto.throwCodeError(
                "Error",
                "ERR_OSSL_PKCS12_MAC_VERIFY_FAILURE",
                "PKCS#12 MAC verify failure",
            ),
            error.BadDecrypt => NodeCrypto.throwCodeError(
                "Error",
                "ERR_OSSL_BAD_DECRYPT",
                "PKCS#12 decryption failed",
            ),
            error.Unsupported => NodeCrypto.throwCodeError(
                "Error",
                "ERR_CRYPTO_UNSUPPORTED_OPERATION",
                "PKCS#12 bundle uses an unsupported algorithm",
            ),
            error.BadFormat => NodeCrypto.throwCodeError(
                "Error",
                "ERR_CRYPTO_OPERATION_FAILED",
                "Input is not a valid PKCS#12 structure",
            ),
        };
    }

    fn buildResult(state: *ParseState) V {
        var priv_v: V = .nil;
        var priv_key: ?*const CryptoKeyObj = null;
        if (state.priv_der) |der| {
            priv_v = decodePrivateKeyObj(der) orelse
                return NodeCrypto.throwCodeError(
                    "Error",
                    "ERR_CRYPTO_UNSUPPORTED_OPERATION",
                    "Unsupported private key algorithm in PKCS#12 bundle",
                );
            if (pending != null) return .undef;
            priv_key = priv_v.asCol().data.crypto_key.?;
        }
        var leaf_idx: ?usize = null;

        if (priv_key) |pk| {
            for (state.certs.items, 0..) |ce, i| {
                if (!certMatchesPrivateKey(ce.cert, pk)) continue;
                if (leaf_idx == null) leaf_idx = i;
                if (state.priv_key_id) |pkid| {
                    if (ce.local_key_id) |ckid| {
                        if (eq(u8, pkid, ckid)) {
                            leaf_idx = i;
                            break;
                        }
                    }
                }
            }
        }
        var cert_v: V = .nil;
        var extra_vals: std.ArrayList(V) = .empty;

        defer extra_vals.deinit(allocator);
        for (state.certs.items, 0..) |*ce, i| {
            if (ce.local_key_id) |id| {
                allocator.free(id);
                ce.local_key_id = null;
            }
            const cv = Collection.makePtr(.x509_cert, "x509_cert", ce.cert);
            if (leaf_idx != null and leaf_idx.? == i) {
                cert_v = cv;
            } else {
                extra_vals.append(allocator, cv) catch @panic("out of memory");
            }
        }
        state.certs.items.len = 0;
        const add_arr = Collection.make(true, extra_vals.items);

        return Collection.make(
            false,
            &.{ str("privateKey"), priv_v, str("certificate"), cert_v, str("additionalCertificates"), add_arr },
        );
    }

    pub fn parsePKCS12(args: []const V) V {
        if (comptime !feat.crypto_asym or !feat.binary or !feat.crypto) {
            Builtins.release(args);
            fail("crypto.parsePKCS12 requires crypto_asym and binary runtime");
        } else {
            defer Builtins.release(args);
            const bundle = BinaryViews.extractBytes(Builtins.arg(args, 0)) orelse
                return NodeCrypto.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    ("The \"bundle\" argument must be an instance of " ++
                        // keep wrap
                        "ArrayBuffer, TypedArray, DataView, or Buffer"),
                );
            const pwd = extractPassphrase(Builtins.arg(args, 1)) orelse return .undef;
            if (bundle.len == 0) return throwParseError(error.BadFormat);
            var state: ParseState = .{ .pwd = pwd };
            defer state.deinit();
            parsePfx(bundle, &state) catch |err| return throwParseError(err);
            return buildResult(&state);
        }
    }
};
