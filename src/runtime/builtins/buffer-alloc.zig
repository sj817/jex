// Buffer encoding/decoding lookup tables and UTF-8/base64/hex codecs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const BufferAlloc = struct {
    const isAscii64 = BufferBuiltin.isAscii64;
    const hex_lut: [256]u8 = blk: {
        var t: [256]u8 = @splat(0xFF);
        for ('0'..('9' + 1)) |c| t[c] = c - '0';
        for ('a'..('f' + 1)) |c| t[c] = c - 'a' + 10;
        for ('A'..('F' + 1)) |c| t[c] = c - 'A' + 10;
        break :blk t;
    };

    const b64_lut: [256]u8 = blk: {
        var t: [256]u8 = @splat(0xFF);
        for ('A'..('Z' + 1)) |c| t[c] = c - 'A';
        for ('a'..('z' + 1)) |c| t[c] = c - 'a' + 26;
        for ('0'..('9' + 1)) |c| t[c] = c - '0' + 52;
        t['+'] = 62;
        t['-'] = 62;
        t['/'] = 63;
        t['_'] = 63;
        t['='] = 0xFE;
        t[' '] = 0xFD;
        t[9] = 0xFD;
        t[13] = 0xFD;
        t[10] = 0xFD;
        break :blk t;
    };

    fn allocAsciiString(bytes: []const u8) V {
        if (bytes.len == 0) return str("");
        if (bytes.len == 1) return str(ascii_chars[bytes[0]..][0..1]);
        if (!use_arc) {
            return String.adopt(allocator.dupe(u8, bytes) catch @panic("out of memory"));
        }

        const mem = String.allocInline(bytes.len);
        @memcpy(mem.dst, bytes);
        return String.finishInline(mem, bytes.len, 1);
    }

    fn decodeHexLut(text: []const u8) []u8 {
        if (text.len < 2) return allocator.alloc(u8, 0) catch @panic("out of memory");
        const out = allocator.alloc(u8, text.len / 2) catch @panic("out of memory");
        var i: usize = 0;
        var o: usize = 0;
        while (i + 1 < text.len) : (i += 2) {
            const hi = hex_lut[text[i]];
            const lo = hex_lut[text[i + 1]];
            if ((hi | lo) >= 16) break;
            out[o] = (hi << 4) | lo;
            o += 1;
        }

        if (o == out.len) return out;
        return allocator.realloc(out, o) catch @panic("out of memory");
    }

    fn decodeBase64Lut(text: []const u8) []u8 {
        if (text.len == 0) return allocator.alloc(u8, 0) catch @panic("out of memory");
        const max_out = ((text.len + 3) / 4) * 3;
        const out = allocator.alloc(u8, max_out) catch @panic("out of memory");
        var i: usize = 0;
        var o: usize = 0;
        while (i + 4 <= text.len) {
            const a = b64_lut[text[i]];
            const b = b64_lut[text[i + 1]];
            const c = b64_lut[text[i + 2]];
            const d = b64_lut[text[i + 3]];
            if ((a | b | c | d) < 64) {
                const v: u32 = (@as(u32, a) << 18) | (@as(u32, b) << 12) | (@as(u32, c) << 6) | @as(u32, d);
                out[o] = @truncate(v >> 16);
                out[o + 1] = @truncate(v >> 8);
                out[o + 2] = @truncate(v);
                o += 3;
                i += 4;
            } else break;
        }

        var acc: u32 = 0;
        var bits: u5 = 0;
        while (i < text.len) : (i += 1) {
            const val = b64_lut[text[i]];
            if (val == 0xFE) break;
            if (val >= 64) continue;
            acc = (acc << 6) | val;
            bits += 6;
            if (bits >= 8) {
                bits -= 8;
                out[o] = @truncate(acc >> bits);
                o += 1;
            }
        }

        if (o == out.len) return out;
        return allocator.realloc(out, o) catch @panic("out of memory");
    }

    fn encodeString(text: []const u8, enc: BufferEncoding) []u8 {
        switch (enc) {
            .utf8 => return allocator.dupe(u8, text) catch @panic("out of memory"),
            .ascii, .latin1 => {
                const units = Builtins.units(text);
                defer allocator.free(units);

                const out = allocator.alloc(u8, units.len) catch @panic("out of memory");
                for (units, 0..) |u, i| out[i] = @truncate(u);
                return out;
            },
            .hex => return decodeHexLut(text),
            .base64, .base64url => return decodeBase64Lut(text),
            .utf16le => {
                const units = Builtins.units(text);
                defer allocator.free(units);

                const out = allocator.alloc(u8, units.len * 2) catch @panic("out of memory");
                for (units, 0..) |u, i| std.mem.writeInt(u16, out[i * 2 ..][0..2], u, .little);
                return out;
            },
        }
    }

    fn decodeUtf8Lossy(bytes: []const u8) []u8 {
        if (std.unicode.utf8ValidateSlice(bytes)) {
            return allocator.dupe(u8, bytes) catch @panic("out of memory");
        }

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        var i: usize = 0;
        while (i < bytes.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
                continue;
            };
            if (i + seq_len <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i..][0..seq_len])) {
                out.appendSlice(allocator, bytes[i..][0..seq_len]) catch @panic("out of memory");
                i += seq_len;
            } else {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
            }
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn decodeBytes(bytes: []const u8, enc: BufferEncoding) V {
        switch (enc) {
            .utf8 => {
                if (isAscii64(bytes)) return allocAsciiString(bytes);
                return String.adopt(decodeUtf8Lossy(bytes));
            },
            .ascii => {
                if (isAscii64(bytes)) return allocAsciiString(bytes);
                if (use_arc) {
                    const mem = String.allocInline(bytes.len);
                    for (bytes, 0..) |b, i| mem.dst[i] = b & 0x7F;
                    return String.finishInline(mem, bytes.len, 1);
                }

                const out = allocator.alloc(u8, bytes.len) catch @panic("out of memory");
                for (bytes, 0..) |b, i| out[i] = b & 0x7F;
                return String.adopt(out);
            },
            .latin1 => {
                if (isAscii64(bytes)) return allocAsciiString(bytes);
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);

                for (bytes) |b| {
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(b, &tmp) catch unreachable;
                    out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                }

                return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
            },
            .hex => {
                const hex_digits = "0123456789abcdef";
                if (bytes.len == 0) return str("");
                const out_len = bytes.len * 2;
                if (use_arc) {
                    const mem = String.allocInline(out_len);
                    for (bytes, 0..) |b, i| {
                        mem.dst[i * 2] = hex_digits[b >> 4];
                        mem.dst[i * 2 + 1] = hex_digits[b & 0x0F];
                    }

                    return String.finishInline(mem, out_len, 1);
                }

                const out = allocator.alloc(u8, out_len) catch @panic("out of memory");
                for (bytes, 0..) |b, i| {
                    out[i * 2] = hex_digits[b >> 4];
                    out[i * 2 + 1] = hex_digits[b & 0x0F];
                }

                return String.adopt(out);
            },
            .base64 => {
                const n = std.base64.standard.Encoder.calcSize(bytes.len);
                if (n == 0) return str("");
                if (use_arc) {
                    const mem = String.allocInline(n);
                    _ = std.base64.standard.Encoder.encode(mem.dst, bytes);
                    return String.finishInline(mem, n, 1);
                }

                const out = allocator.alloc(u8, n) catch @panic("out of memory");
                _ = std.base64.standard.Encoder.encode(out, bytes);
                return String.adopt(out);
            },
            .base64url => {
                const n = std.base64.url_safe_no_pad.Encoder.calcSize(bytes.len);
                if (n == 0) return str("");
                if (use_arc) {
                    const mem = String.allocInline(n);
                    _ = std.base64.url_safe_no_pad.Encoder.encode(mem.dst, bytes);
                    return String.finishInline(mem, n, 1);
                }

                const out = allocator.alloc(u8, n) catch @panic("out of memory");
                _ = std.base64.url_safe_no_pad.Encoder.encode(out, bytes);
                return String.adopt(out);
            },
            .utf16le => {
                const count = bytes.len / 2;
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);

                var i: usize = 0;
                while (i < count) : (i += 1) {
                    const u = std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little);
                    var cp: u21 = u;
                    if (u >= 0xD800 and u <= 0xDBFF) {
                        if (i + 1 < count) {
                            const lo = std.mem.readInt(u16, bytes[(i + 1) * 2 ..][0..2], .little);
                            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                cp = 0x10000 + (@as(u21, u - 0xD800) << 10) + @as(u21, lo - 0xDC00);
                                i += 1;
                            } else cp = 0xFFFD;
                        } else cp = 0xFFFD;
                    } else if (u >= 0xDC00 and u <= 0xDFFF) cp = 0xFFFD;
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                    out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                }

                return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
            },
        }
    }
};
