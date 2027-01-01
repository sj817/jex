// Native TextEncoder and TextDecoder (WHATWG Encoding Standard: utf-8 and windows-1252).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const TextCodec = struct {
    const Mode = enum { encoder, decoder };
    const Label = enum { utf8, windows1252 };

    mode: Mode,
    label: Label = .utf8,
    fatal: bool = false,
    ignore_bom: bool = false,
    pending_buf: [4]u8 = @splat(0),
    pending_len: u8 = 0,
    bom_seen: bool = false,

    fn deinit(self: *TextCodec) void {
        allocator.destroy(self);
    }

    fn clone(self: *const TextCodec) *TextCodec {
        const copy = allocator.create(TextCodec) catch @panic("out of memory");
        copy.* = self.*;
        return copy;
    }
};

pub const TextCodecBuiltin = struct {
    const eq = std.mem.eql;

    const win1252_hi = [32]u21{
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    };

    fn parseLabel(raw: []const u8) ?TextCodec.Label {
        const trimmed = std.mem.trim(u8, raw, " \t\n\x0c\r");
        var buf: [32]u8 = undefined;
        if (trimmed.len == 0 or trimmed.len > buf.len) return null;
        for (trimmed, 0..) |c, i| buf[i] = std.ascii.toLower(c);
        const low = buf[0..trimmed.len];
        const utf8_labels = [_][]const u8{
            "utf-8",         "utf8",          "unicode-1-1-utf-8",
            "unicode11utf8", "unicode20utf8", "x-unicode20utf8",
        };
        for (utf8_labels) |lbl| if (eq(u8, low, lbl)) return .utf8;
        const win_labels = [_][]const u8{
            "ascii",           "us-ascii",    "ansi_x3.4-1968", "cp1252",
            "cp819",           "csisolatin1", "ibm819",         "iso-8859-1",
            "iso-ir-100",      "iso8859-1",   "iso88591",       "iso_8859-1",
            "iso_8859-1:1987", "l1",          "latin1",         "windows-1252",
            "x-cp1252",
        };
        for (win_labels) |lbl| if (eq(u8, low, lbl)) return .windows1252;
        return null;
    }

    // WHATWG UTF-8 decoder with streaming buffering and maximal subpart U+FFFD replacement.
    fn decodeUtf8(bytes: []const u8, fatal: bool) ?[]u8 {
        var tmp: [4]u8 = undefined;
        var tmp_len: u8 = 0;
        return decodeUtf8Stream(bytes, fatal, false, &tmp, &tmp_len);
    }

    fn decodeUtf8Stream(bytes: []const u8, fatal: bool, stream: bool, rem_buf: *[4]u8, rem_len: *u8) ?[]u8 {
        if (std.unicode.utf8ValidateSlice(bytes)) {
            rem_len.* = 0;
            return allocator.dupe(u8, bytes) catch @panic("out of memory");
        }

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        var cp: u21 = 0;
        var seen: u8 = 0;
        var needed: u8 = 0;
        var lower: u8 = 0x80;
        var upper: u8 = 0xBF;
        var seq_start: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) {
            const b = bytes[i];
            if (needed == 0) {
                if (b <= 0x7F) {
                    out.append(allocator, b) catch @panic("out of memory");
                } else if (b >= 0xC2 and b <= 0xDF) {
                    seq_start = i;
                    needed = 1;
                    cp = b & 0x1F;
                } else if (b >= 0xE0 and b <= 0xEF) {
                    seq_start = i;
                    lower = if (b == 0xE0) 0xA0 else 0x80;
                    upper = if (b == 0xED) 0x9F else 0xBF;
                    needed = 2;
                    cp = b & 0x0F;
                } else if (b >= 0xF0 and b <= 0xF4) {
                    seq_start = i;
                    lower = if (b == 0xF0) 0x90 else 0x80;
                    upper = if (b == 0xF4) 0x8F else 0xBF;
                    needed = 3;
                    cp = b & 0x07;
                } else {
                    if (fatal) return null;
                    out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                }

                i += 1;
                continue;
            }

            if (b < lower or b > upper) {
                cp = 0;
                seen = 0;
                needed = 0;
                lower = 0x80;
                upper = 0xBF;
                if (fatal) return null;
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                continue;
            }

            lower = 0x80;
            upper = 0xBF;
            cp = (cp << 6) | @as(u21, b & 0x3F);
            seen += 1;
            i += 1;
            if (seen == needed) {
                var tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                cp = 0;
                seen = 0;
                needed = 0;
            }
        }

        if (needed != 0) {
            if (stream) {
                const tail = bytes[seq_start..];
                @memcpy(rem_buf[0..tail.len], tail);
                rem_len.* = @intCast(tail.len);
            } else {
                rem_len.* = 0;
                if (fatal) return null;
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
            }
        } else {
            rem_len.* = 0;
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn decodeWin1252(bytes: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        for (bytes) |b| {
            if (b < 0x80) {
                out.append(allocator, b) catch @panic("out of memory");
                continue;
            }

            const cp: u21 = if (b <= 0x9F) win1252_hi[b - 0x80] else b;
            var tmp: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
            out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn encoderNew(args: []const V) V {
        defer Builtins.release(args);

        const tc = allocator.create(TextCodec) catch @panic("out of memory");
        tc.* = .{ .mode = .encoder };
        return Collection.makeTextCodec(tc);
    }

    fn decoderNew(args: []const V) V {
        defer Builtins.release(args);

        var label: TextCodec.Label = .utf8;
        const first = Builtins.arg(args, 0);
        if (!first.isUndef()) {
            const raw = RtHelpers.toWebString(first);
            defer allocator.free(raw);

            label = parseLabel(raw) orelse return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_ENCODING_NOT_SUPPORTED",
                "The encoding is not supported",
            );
        }

        var fatal = false;
        var ignore_bom = false;
        const opt = Builtins.arg(args, 1);
        if (!opt.isUndef() and !opt.isNil()) {
            if (!opt.isCol() or opt.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opt.asCol().lookup("fatal")) |slot| fatal = slot.truthy();
            if (opt.asCol().lookup("ignoreBOM")) |slot| ignore_bom = slot.truthy();
        }

        const tc = allocator.create(TextCodec) catch @panic("out of memory");
        tc.* = .{ .mode = .decoder, .label = label, .fatal = fatal, .ignore_bom = ignore_bom };
        return Collection.makeTextCodec(tc);
    }

    fn getProperty(tc: *const TextCodec, name: []const u8) V {
        if (tc.mode == .encoder) {
            if (eq(u8, name, "encoding")) return str("utf-8");
            if (eq(u8, name, "encode") or eq(u8, name, "encodeInto")) {
                fail("TextEncoder methods require direct calls");
            }

            return .undef;
        }

        if (eq(u8, name, "encoding")) {
            return str(if (tc.label == .utf8) "utf-8" else "windows-1252");
        }

        if (eq(u8, name, "fatal")) return boolean(tc.fatal);
        if (eq(u8, name, "ignoreBOM")) return boolean(tc.ignore_bom);
        if (eq(u8, name, "decode")) fail("TextDecoder methods require direct calls");
        return .undef;
    }

    fn encodeInto(args: []const V) V {
        if (!use_arc) fail("TextEncoder.encodeInto requires ARC");
        const src_v = Builtins.arg(args, 0);
        const dst_v = Builtins.arg(args, 1);
        if (!dst_v.isCol() or dst_v.asCol().kind != .bytes) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"dest\" argument must be an instance of Uint8Array",
            );
        }

        const owned: ?[]u8 =
            if (src_v.isUndef())
                null
            else
                RtHelpers.toWebString(src_v);
        defer if (owned) |s| allocator.free(s);

        const src: []const u8 = owned orelse "";
        const dst = dst_v.asCol().data.bytes.?.slice();
        var pos: usize = 0;
        var read: usize = 0;
        var written: usize = 0;
        while (pos < src.len) {
            const n = std.unicode.utf8ByteSequenceLength(src[pos]) catch 1;
            if (pos + n > src.len or written + n > dst.len) break;
            @memcpy(dst[written..][0..n], src[pos..][0..n]);
            pos += n;
            written += n;
            read += if (n == 4) 2 else 1;
        }

        return Collection.make(false, &.{
            str("read"),    Builtins.size(read),
            str("written"), Builtins.size(written),
        });
    }

    fn decode(tc: *TextCodec, args: []const V) V {
        const opt = Builtins.arg(args, 1);
        var stream = false;
        if (!opt.isUndef() and !opt.isNil()) {
            if (!opt.isCol() or opt.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opt.asCol().lookup("stream")) |slot| stream = slot.truthy();
        }

        if (stream and !use_arc) fail("TextDecoder stream mode requires ARC");
        const src = Builtins.arg(args, 0);
        const in_bytes: []const u8 = if (src.isUndef())
            &.{}
        else
            (BinaryViews.extractBytes(src) orelse return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"input\" argument must be an instance of ArrayBuffer or ArrayBufferView",
            ));
        var owned_comb: ?[]u8 = null;
        defer if (owned_comb) |b| allocator.free(b);

        var bytes: []const u8 = in_bytes;
        if (tc.pending_len > 0) {
            const p_len: usize = tc.pending_len;
            owned_comb = allocator.alloc(u8, p_len + in_bytes.len) catch @panic("out of memory");
            @memcpy(owned_comb.?[0..p_len], tc.pending_buf[0..p_len]);
            @memcpy(owned_comb.?[p_len..], in_bytes);
            tc.pending_len = 0;
            bytes = owned_comb.?;
        }

        if (tc.label == .windows1252) {
            if (!stream) tc.bom_seen = false;
            if (BufferBuiltin.isAscii64(bytes)) return BufferBuiltin.allocAsciiString(bytes);
            return String.adopt(decodeWin1252(bytes));
        }

        if (!tc.ignore_bom and !tc.bom_seen) {
            if (stream and
                bytes.len > 0 and
                bytes.len < 3 and
                std.mem.startsWith(u8, "\xEF\xBB\xBF", bytes))
            {
                @memcpy(tc.pending_buf[0..bytes.len], bytes);
                tc.pending_len = @intCast(bytes.len);
                return str("");
            }

            if (bytes.len >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF) {
                bytes = bytes[3..];
                tc.bom_seen = true;
            } else if (bytes.len > 0) {
                tc.bom_seen = true;
            }
        }

        if (BufferBuiltin.isAscii64(bytes)) {
            tc.pending_len = 0;
            if (!stream) tc.bom_seen = false;
            return BufferBuiltin.allocAsciiString(bytes);
        }

        const decoded = decodeUtf8Stream(bytes, tc.fatal, stream, &tc.pending_buf, &tc.pending_len) orelse {
            if (!stream) {
                tc.pending_len = 0;
                tc.bom_seen = false;
            }

            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_ENCODING_INVALID_ENCODED_DATA",
                "The encoded data was not valid for encoding utf-8",
            );
        };
        if (!stream) {
            tc.pending_len = 0;
            tc.bom_seen = false;
        }

        return String.adopt(decoded);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const tc = base.asCol().data.text_codec.?;
        if (tc.mode == .encoder) {
            if (comptime eq(u8, name, "encode")) {
                const src = Builtins.arg(args, 0);
                if (src.isUndef()) {
                    return BufferBuiltin.makeFromRaw(
                        allocator.alloc(u8, 0) catch @panic("out of memory"),
                        false,
                    );
                }

                return BufferBuiltin.makeFromRaw(RtHelpers.toWebString(src), false);
            }

            if (comptime eq(u8, name, "encodeInto")) return encodeInto(args);
            fail("unsupported TextEncoder method");
        }

        if (comptime eq(u8, name, "decode")) return decode(tc, args);
        fail("unsupported TextDecoder method");
    }
};
