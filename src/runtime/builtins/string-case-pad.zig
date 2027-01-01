// String case conversion, padding, repeat, concat, trim, and split helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const StringSplitSearch = _zls.StringSplitSearch;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const StringCasePad = struct {
    const isAsciiWs = StringExtra.isAsciiWs;
    const sliceValue = StringExtra.sliceValue;
    const swarCaseMask = StringExtra.swarCaseMask;
    const eq = StringExtra.eq;

    fn changeCaseSlow(bytes: []const u8, start: usize, comptime lower: bool) V {
        const mem = if (use_arc) String.allocInline(bytes.len) else undefined;
        const dst =
            if (use_arc)
                mem.dst
            else
                allocator.alloc(u8, bytes.len) catch @panic("out of memory");
        if (start > 0) @memcpy(dst[0..start], bytes[0..start]);
        var i = start;
        while (i + 8 <= bytes.len) : (i += 8) {
            const w = std.mem.readInt(u64, bytes[i..][0..8], .little);
            if ((w & 0x8080808080808080) != 0) fail("case conversion requires ASCII");
            const m = swarCaseMask(w, lower);
            const out_w = if (lower) (w | (m >> 2)) else (w ^ (m >> 2));
            std.mem.writeInt(u64, dst[i..][0..8], out_w, .little);
        }

        while (i < bytes.len) : (i += 1) {
            const b = bytes[i];
            if (b >= 0x80) fail("case conversion requires ASCII");
            if (lower) {
                dst[i] = if (b >= 'A' and b <= 'Z') b + 32 else b;
            } else {
                dst[i] = if (b >= 'a' and b <= 'z') b - 32 else b;
            }
        }

        if (use_arc) {
            return String.finishInline(mem, bytes.len, 1);
        } else {
            return String.adopt(dst);
        }
    }

    fn changeCase(base: V, comptime lower: bool) V {
        const bytes = base.asStr().bytes;
        var i: usize = 0;
        while (i + 8 <= bytes.len) : (i += 8) {
            const w = std.mem.readInt(u64, bytes[i..][0..8], .little);
            if ((w & 0x8080808080808080) != 0) fail("case conversion requires ASCII");
            if (swarCaseMask(w, lower) != 0) return changeCaseSlow(bytes, i, lower);
        }

        while (i < bytes.len) : (i += 1) {
            const b = bytes[i];
            if (b >= 0x80) fail("case conversion requires ASCII");
            const hit = if (lower)
                (b >= 'A' and b <= 'Z')
            else
                (b >= 'a' and b <= 'z');
            if (hit) {
                return changeCaseSlow(bytes, i, lower);
            }
        }

        return base.read();
    }

    fn pad(s: []const u16, args: []const V, at_start: bool) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw <= @as(f64, @floatFromInt(s.len)) or !std.math.isFinite(raw)) {
            return Builtins.fromUnits(s);
        }

        const target: usize = @intFromFloat(@min(raw, 64 * 1024 * 1024));
        const pad_arg = Builtins.arg(args, 1);
        var buf: [64]u8 = undefined;
        const filler =
            if (pad_arg.isUndef())
                Builtins.units(" ")
            else
                Builtins.units(Builtins.asText(pad_arg, &buf));
        defer allocator.free(filler);

        if (filler.len == 0) return Builtins.fromUnits(s);
        const fill_len = target - s.len;
        var out = allocator.alloc(u16, target) catch @panic("out of memory");
        defer allocator.free(out);

        const pad_slice = if (at_start) out[0..fill_len] else out[s.len..target];
        const body_slice = if (at_start) out[fill_len..target] else out[0..s.len];
        @memcpy(body_slice, s);
        var pos: usize = 0;
        while (pos < fill_len) {
            const chunk = @min(filler.len, fill_len - pos);
            @memcpy(pad_slice[pos..][0..chunk], filler[0..chunk]);
            pos += chunk;
        }

        return Builtins.fromUnits(out);
    }

    fn repeat(base: V, args: []const V) V {
        const bytes = base.asStr().bytes;
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw < 0 or !std.math.isFinite(raw))
            return Flow.throwError("RangeError", "Invalid count value");
        if (raw > 0 and bytes.len > 0 and raw > @as(f64, @floatFromInt(64 * 1024 * 1024)))
            return Flow.throwError("RangeError", "Invalid string length");
        const count: usize = if (bytes.len == 0) 0 else @intFromFloat(raw);
        if (count == 0 or bytes.len == 0) return str("");
        if (count == 1) return base.read();
        const total = std.math.mul(usize, bytes.len, count) catch
            return Flow.throwError("RangeError", "Invalid string length");
        if (total > 64 * 1024 * 1024)
            return Flow.throwError("RangeError", "Invalid string length");
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        for (0..count) |i| @memcpy(out[i * bytes.len ..][0..bytes.len], bytes);
        return String.adopt(out);
    }

    fn lastIndexLimit(pos_arg: V, len: usize) usize {
        if (pos_arg.isUndef()) return len;
        const n = pos_arg.numeric();
        if (std.math.isNan(n)) return len;
        const t = @trunc(n);
        if (t <= 0) return 0;
        if (t >= @as(f64, @floatFromInt(len))) return len;
        return @intFromFloat(t);
    }

    fn concat(base: V, args: []const V) V {
        const bytes = base.asStr().bytes;
        if (args.len == 0) return base.read();
        if (args.len == 1) {
            var buf: [64]u8 = undefined;
            const right = Builtins.asText(args[0], &buf);
            if (right.len == 0) {
                return base.read();
            } else {
                return String.concat(bytes, right);
            }
        }

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        out.appendSlice(allocator, bytes) catch @panic("out of memory");
        for (args) |arg| {
            var buf: [64]u8 = undefined;
            out.appendSlice(allocator, Builtins.asText(arg, &buf)) catch @panic("out of memory");
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn utf8WsLenAt(bytes: []const u8, pos: usize) usize {
        const b0 = bytes[pos];
        if (b0 < 0x80) {
            if (isAsciiWs(b0)) {
                return 1;
            } else {
                return 0;
            }
        }

        if (b0 == 0xC2 and pos + 1 < bytes.len and bytes[pos + 1] == 0xA0) return 2;
        if (pos + 2 >= bytes.len) return 0;
        const b1 = bytes[pos + 1];
        const b2 = bytes[pos + 2];
        return switch (b0) {
            0xE1 => if (b1 == 0x9A and b2 == 0x80) 3 else 0,
            0xE2 => blk: {
                const is_space_e2 = b2 >= 0x80 and b2 <= 0x8A;
                const is_sep_e2 = b2 == 0xA8 or b2 == 0xA9 or b2 == 0xAF;
                if (b1 == 0x80 and (is_space_e2 or is_sep_e2)) break :blk 3;
                if (b1 == 0x81 and b2 == 0x9F) break :blk 3;
                break :blk 0;
            },
            0xE3 => if (b1 == 0x80 and b2 == 0x80) 3 else 0,
            0xEF => if (b1 == 0xBB and b2 == 0xBF) 3 else 0,
            else => 0,
        };
    }

    fn utf8WsLenEnd(bytes: []const u8, end: usize) usize {
        const last = bytes[end - 1];
        if (last < 0x80) {
            if (isAsciiWs(last)) {
                return 1;
            } else {
                return 0;
            }
        }

        if (end >= 2 and bytes[end - 2] == 0xC2 and last == 0xA0) return 2;
        if (end >= 3 and utf8WsLenAt(bytes[0..end], end - 3) == 3) return 3;
        return 0;
    }

    fn trimUtf8(comptime name: []const u8, base: V) V {
        const bytes = base.asStr().bytes;
        var start: usize = 0;
        var end: usize = bytes.len;
        const do_start = comptime eq(u8, name, "trim") or eq(u8, name, "trimStart") or eq(u8, name, "trimLeft");
        const do_end = comptime eq(u8, name, "trim") or eq(u8, name, "trimEnd") or eq(u8, name, "trimRight");
        if (String.isAscii(base.asStr())) {
            if (do_start) while (start < end and isAsciiWs(bytes[start])) {
                start += 1;
            };
            if (do_end) while (end > start and isAsciiWs(bytes[end - 1])) {
                end -= 1;
            };
        } else {
            if (do_start) while (start < end) {
                const b = bytes[start];
                if (b < 0x80) {
                    if (!isAsciiWs(b)) break;
                    start += 1;
                } else {
                    const step = @call(.never_inline, utf8WsLenAt, .{ bytes, start });
                    if (step == 0) break;
                    start += step;
                }
            };
            if (do_end) while (end > start) {
                const b = bytes[end - 1];
                if (b < 0x80) {
                    if (!isAsciiWs(b)) break;
                    end -= 1;
                } else {
                    const step = @call(.never_inline, utf8WsLenEnd, .{ bytes, end });
                    if (step == 0 or end - start < step) break;
                    end -= step;
                }
            };
        }

        if (start == 0 and end == bytes.len) return base.read();
        return String.sliceOf(base.asStr(), bytes[start..end]);
    }

    const fastFindPos = StringSplitSearch.fastFindPos;
    const searchUtf8NoPos = StringSplitSearch.searchUtf8NoPos;
    const splitUtf8 = StringSplitSearch.splitUtf8;
    const splitSeq = StringSplitSearch.splitSeq;
    const splitImpl = StringSplitSearch.splitImpl;
    const searchImpl = StringSplitSearch.searchImpl;
};
