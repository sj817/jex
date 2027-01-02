// UTF-8 to UTF-16 length and cursor-cached decoding helpers for String.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const String = _zls.String;
// @jex-zls:end

pub const StringUtf8 = struct {
    const isAscii = String.isAscii;

    const Utf16LenSlot = struct {
        ptr: ?[*]const u8 = null,
        byte_len: usize = 0,
        u16_len: usize = 0,
        owner: usize = 0,
    };
    const Utf8CurSlot = struct {
        ptr: ?[*]const u8 = null,
        byte_len: usize = 0,
        u16_idx: usize = 0,
        byte_off: usize = 0,
        owner: usize = 0,
    };

    var utf16_len_cache: [2]Utf16LenSlot = .{ .{}, .{} };
    var utf16_len_next: u1 = 0;
    var utf8_cur_cache: [8]Utf8CurSlot = @splat(.{});
    var utf8_cur_next: u3 = 0;

    pub inline fn invalidateUtf8Caches(owner: usize) void {
        inline for (0..2) |k| {
            if (utf16_len_cache[k].owner == owner) utf16_len_cache[k].ptr = null;
        }
        inline for (0..8) |k| {
            if (utf8_cur_cache[k].owner == owner) utf8_cur_cache[k].ptr = null;
        }
    }

    pub fn utf16Len(s: String) usize {
        if (String.isAscii(s)) return s.bytes.len;
        inline for (0..2) |k| {
            if (utf16_len_cache[k].ptr == s.bytes.ptr and utf16_len_cache[k].byte_len == s.bytes.len) {
                return utf16_len_cache[k].u16_len;
            }
        }

        const n = std.unicode.calcUtf16LeLen(s.bytes) catch @panic("invalid UTF-8");
        const idx: usize = utf16_len_next;
        utf16_len_next +%= 1;
        utf16_len_cache[idx] = .{
            .ptr = s.bytes.ptr,
            .byte_len = s.bytes.len,
            .u16_len = n,
            .owner = s.owner,
        };
        return n;
    }

    pub fn decodeAtU16(
        s: String,
        target_u16: usize,
        comptime as_cp: bool,
    ) ?(if (as_cp) u21 else u16) {
        const bytes = s.bytes;

        var slot: *Utf8CurSlot = undefined;
        var hit = false;
        inline for (0..8) |k| {
            if (utf8_cur_cache[k].ptr == bytes.ptr and utf8_cur_cache[k].byte_len == bytes.len) {
                slot = &utf8_cur_cache[k];
                hit = true;
                break;
            }
        }
        if (!hit) {
            const idx: usize = utf8_cur_next;
            utf8_cur_next +%= 1;
            slot = &utf8_cur_cache[idx];
        }
        var i: usize = if (hit and target_u16 >= slot.u16_idx) slot.byte_off else 0;
        var u: usize = if (hit and target_u16 >= slot.u16_idx) slot.u16_idx else 0;
        while (i < bytes.len) {
            const b0 = bytes[i];
            if (b0 < 0x80) {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return b0;
                }
                i += 1;
                u += 1;
                continue;
            }
            const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return null;
            if (i + seq_len > bytes.len) return null;
            const cp = std.unicode.utf8Decode(bytes[i .. i + seq_len]) catch return null;
            if (cp < 0x10000) {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return @intCast(cp);
                }
                i += seq_len;
                u += 1;
            } else {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    if (comptime as_cp) {
                        return cp;
                    }
                    return @intCast(0xD800 + ((cp - 0x10000) >> 10));
                }
                if (u + 1 == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF));
                }
                i += seq_len;
                u += 2;
            }
        }
        return null;
    }

    pub inline fn charCodeAtUsize(s: String, target_u16: usize) ?u16 {
        if (String.isAscii(s)) {
            return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        }
        return decodeAtU16(s, target_u16, false);
    }

    pub inline fn codePointAtUsize(s: String, target_u16: usize) ?u21 {
        if (String.isAscii(s)) {
            return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        }
        return decodeAtU16(s, target_u16, true);
    }
};
