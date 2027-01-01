// PKCS#12 BER/DER parsing, MAC verification, and decryption helpers, split from node-crypto-pkcs12.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NodeCryptoPkcs12 = _zls.NodeCryptoPkcs12;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeCryptoPkcs12Ber = struct {
    const oid_pbe_sha1_3des = NodeCryptoPkcs12.oid_pbe_sha1_3des;
    const oid_pbe_sha1_2des = NodeCryptoPkcs12.oid_pbe_sha1_2des;
    const oid_sha256 = NodeCryptoPkcs12.oid_sha256;
    const oid_sha384 = NodeCryptoPkcs12.oid_sha384;
    const oid_sha512 = NodeCryptoPkcs12.oid_sha512;
    const oid_sha224 = NodeCryptoPkcs12.oid_sha224;
    const jex_p12_pbes2_decrypt = NodeCryptoPkcs12.jex_p12_pbes2_decrypt;
    const jex_p12_pbe_decrypt = NodeCryptoPkcs12.jex_p12_pbe_decrypt;
    const empty_byte = NodeCryptoPkcs12.empty_byte;
    const max_depth = NodeCryptoPkcs12.max_depth;
    const max_iterations = NodeCryptoPkcs12.max_iterations;
    const oid_pbes2 = NodeCryptoPkcs12.oid_pbes2;
    const oid_sha1 = NodeCryptoPkcs12.oid_sha1;
    const jex_mb_free = NodeCryptoPkcs12.jex_mb_free;
    const jex_p12_mac_verify = NodeCryptoPkcs12.jex_p12_mac_verify;
    const eq = std.mem.eql;
    const BerTlv = NodeCryptoPkcs12.BerTlv;
    const ParseError = NodeCryptoPkcs12.ParseError;

    pub fn cPtr(bytes: []const u8) [*]const u8 {
        if (bytes.len == 0) {
            return &empty_byte;
        }
        return bytes.ptr;
    }

    pub fn mbFreeZero(ptr: ?[*]u8, len: usize) void {
        if (ptr) |p| {
            if (len > 0) std.crypto.secureZero(u8, p[0..len]);
            jex_mb_free(@ptrCast(p));
        }
    }

    pub fn readTlv(data: []const u8, depth: usize) ?BerTlv {
        if (depth > max_depth or data.len < 2) return null;
        const tag = data[0];
        const b1 = data[1];
        if (b1 < 0x80) {
            const len: usize = b1;
            if (len > data.len - 2) return null;
            return .{ .tag = tag, .val = data[2 .. 2 + len], .rest = data[2 + len ..] };
        }

        if (b1 == 0x80) {
            if ((tag & 0x20) == 0) return null;
            var cur = data[2..];
            while (cur.len >= 2) {
                if (cur[0] == 0 and cur[1] == 0) {
                    const end_off = @intFromPtr(cur.ptr) - @intFromPtr(data.ptr);
                    return .{ .tag = tag, .val = data[2..end_off], .rest = cur[2..] };
                }
                const child = readTlv(cur, depth + 1) orelse return null;
                cur = child.rest;
            }
            return null;
        }
        const count: usize = b1 & 0x7f;

        if (count == 0 or count > 4 or 2 + count > data.len) return null;
        var len: usize = 0;
        for (0..count) |i| len = (len << 8) | data[2 + i];
        const off = 2 + count;
        if (len > data.len - off) return null;
        return .{ .tag = tag, .val = data[off .. off + len], .rest = data[off + len ..] };
    }

    pub fn expectTag(data: []const u8, tag: u8, depth: usize) ?BerTlv {
        const tlv = readTlv(data, depth) orelse return null;
        if (tlv.tag == tag) {
            return tlv;
        }
        return null;
    }

    pub fn appendOctetChunks(chunks: []const u8, depth: usize, out: *std.ArrayList(u8)) bool {
        if (depth > max_depth) return false;
        var cur = chunks;
        while (cur.len > 0) {
            const tlv = readTlv(cur, depth) orelse return false;
            cur = tlv.rest;
            if (tlv.tag == 0x04) {
                out.appendSlice(allocator, tlv.val) catch @panic("out of memory");
            } else if (tlv.tag == 0x24) {
                if (!appendOctetChunks(tlv.val, depth + 1, out)) return false;
            } else return false;
        }
        return true;
    }

    pub fn readOctetBytes(data: []const u8, depth: usize) ?struct { bytes: []u8, rest: []const u8 } {
        const tlv = readTlv(data, depth) orelse return null;
        if (tlv.tag == 0x04) {
            return .{ .bytes = allocator.dupe(u8, tlv.val) catch @panic("out of memory"), .rest = tlv.rest };
        }
        if (tlv.tag == 0x24) {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            if (!appendOctetChunks(tlv.val, depth + 1, &out)) return null;
            return .{ .bytes = out.toOwnedSlice(allocator) catch @panic("out of memory"), .rest = tlv.rest };
        }
        return null;
    }

    pub fn parsePositiveInt(val: []const u8) ?u32 {
        if (val.len == 0 or (val[0] & 0x80) != 0) return null;
        var acc: u64 = 0;
        for (val) |b| {
            acc = (acc << 8) | b;
            if (acc > max_iterations) return null;
        }
        if (acc == 0) {
            return null;
        }
        return @intCast(acc);
    }

    pub fn mdIdFromOid(oid: []const u8) ?c_int {
        if (eq(u8, oid, &oid_sha1)) return 1;
        if (eq(u8, oid, &oid_sha256)) return 2;
        if (eq(u8, oid, &oid_sha384)) return 3;
        if (eq(u8, oid, &oid_sha512)) return 4;
        if (eq(u8, oid, &oid_sha224)) return 5;
        return null;
    }

    pub fn mapCError(rc: c_int) ParseError {
        return switch (rc) {
            -2 => error.Unsupported,
            -4 => error.BadDecrypt,
            -5 => error.MacFail,
            else => error.BadFormat,
        };
    }

    pub fn verifyMac(mac_seq_val: []const u8, auth_safe: []const u8, pwd: []const u8) ParseError!void {
        const digest_info = expectTag(mac_seq_val, 0x30, 0) orelse return error.BadFormat;
        const salt_tlv = expectTag(digest_info.rest, 0x04, 0) orelse return error.BadFormat;
        var iter: u32 = 1;
        if (salt_tlv.rest.len > 0) {
            const iter_tlv = expectTag(salt_tlv.rest, 0x02, 0) orelse return error.BadFormat;
            if (iter_tlv.rest.len != 0) return error.BadFormat;
            iter = parsePositiveInt(iter_tlv.val) orelse return error.BadFormat;
        }
        const alg_tlv = expectTag(digest_info.val, 0x30, 0) orelse return error.BadFormat;
        const mac_tlv = expectTag(alg_tlv.rest, 0x04, 0) orelse return error.BadFormat;
        if (mac_tlv.rest.len != 0 or salt_tlv.val.len > 4096) return error.BadFormat;
        const oid_tlv = expectTag(alg_tlv.val, 0x06, 0) orelse return error.BadFormat;
        const md_id = mdIdFromOid(oid_tlv.val) orelse return error.Unsupported;
        const rc = jex_p12_mac_verify(
            md_id,
            iter,
            cPtr(salt_tlv.val),
            salt_tlv.val.len,
            cPtr(pwd),
            pwd.len,
            cPtr(auth_safe),
            auth_safe.len,
            cPtr(mac_tlv.val),
            mac_tlv.val.len,
        );
        if (rc != 0) return mapCError(rc);
    }

    pub fn decryptWithAlg(alg_seq_val: []const u8, ct: []const u8, pwd: []const u8) ParseError![]u8 {
        const oid_tlv = expectTag(alg_seq_val, 0x06, 0) orelse return error.BadFormat;
        var out_ptr: ?[*]u8 = null;
        var out_len: usize = 0;
        defer mbFreeZero(out_ptr, out_len);
        if (eq(u8, oid_tlv.val, &oid_pbes2)) {
            const params = expectTag(oid_tlv.rest, 0x30, 0) orelse return error.BadFormat;
            if (params.rest.len != 0) return error.BadFormat;
            const rc = jex_p12_pbes2_decrypt(
                cPtr(params.val),
                params.val.len,
                cPtr(pwd),
                pwd.len,
                cPtr(ct),
                ct.len,
                &out_ptr,
                &out_len,
            );
            if (rc != 0 or out_ptr == null) return mapCError(rc);
            return allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
        }
        const cipher_id: c_int = if (eq(u8, oid_tlv.val, &oid_pbe_sha1_3des))
            1
        else if (eq(u8, oid_tlv.val, &oid_pbe_sha1_2des))
            2
        else
            return error.Unsupported;
        const params = expectTag(oid_tlv.rest, 0x30, 0) orelse return error.BadFormat;
        if (params.rest.len != 0) return error.BadFormat;
        const salt_tlv = expectTag(params.val, 0x04, 0) orelse return error.BadFormat;
        const iter_tlv = expectTag(salt_tlv.rest, 0x02, 0) orelse return error.BadFormat;
        if (iter_tlv.rest.len != 0 or salt_tlv.val.len > 4096) return error.BadFormat;
        const iter = parsePositiveInt(iter_tlv.val) orelse return error.BadFormat;
        const rc = jex_p12_pbe_decrypt(
            cipher_id,
            1,
            iter,
            cPtr(salt_tlv.val),
            salt_tlv.val.len,
            cPtr(pwd),
            pwd.len,
            cPtr(ct),
            ct.len,
            &out_ptr,
            &out_len,
        );
        if (rc != 0 or out_ptr == null) return mapCError(rc);
        return allocator.dupe(u8, out_ptr.?[0..out_len]) catch @panic("out of memory");
    }
};
