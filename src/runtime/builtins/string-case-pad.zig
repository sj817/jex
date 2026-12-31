// String case conversion, padding, repeat, concat, trim, and split helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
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
        const dst = if (use_arc) mem.dst else allocator.alloc(u8, bytes.len) catch @panic("out of memory");
        if (start > 0) @memcpy(dst[0..start], bytes[0..start]);
        var i = start;
        while (i + 8 <= bytes.len) : (i += 8) {
            const w = std.mem.readInt(u64, bytes[i..][0..8], .little);
            if ((w & 0x8080808080808080) != 0) fail("case conversion requires ASCII");
            const m = swarCaseMask(w, lower);
            std.mem.writeInt(u64, dst[i..][0..8], if (lower) (w | (m >> 2)) else (w ^ (m >> 2)), .little);
        }

        while (i < bytes.len) : (i += 1) {
            const b = bytes[i];
            if (b >= 0x80) fail("case conversion requires ASCII");
            dst[i] = if (lower) (if (b >= 'A' and b <= 'Z') b + 32 else b) else (if (b >= 'a' and b <= 'z') b - 32 else b);
        }

        return if (use_arc) String.finishInline(mem, bytes.len, 1) else String.adopt(dst);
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
            if (if (lower) (b >= 'A' and b <= 'Z') else (b >= 'a' and b <= 'z')) {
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
        const filler = if (pad_arg.isUndef()) Builtins.units(" ") else Builtins.units(Builtins.asText(pad_arg, &buf));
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
            return if (right.len == 0) base.read() else String.concat(bytes, right);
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
            return if (isAsciiWs(b0)) 1 else 0;
        }

        if (b0 == 0xC2 and pos + 1 < bytes.len and bytes[pos + 1] == 0xA0) return 2;
        if (pos + 2 >= bytes.len) return 0;
        const b1 = bytes[pos + 1];
        const b2 = bytes[pos + 2];
        return switch (b0) {
            0xE1 => if (b1 == 0x9A and b2 == 0x80) 3 else 0,
            0xE2 => if (b1 == 0x80 and ((b2 >= 0x80 and b2 <= 0x8A) or b2 == 0xA8 or b2 == 0xA9 or b2 == 0xAF)) 3 else if (b1 == 0x81 and b2 == 0x9F) 3 else 0,
            0xE3 => if (b1 == 0x80 and b2 == 0x80) 3 else 0,
            0xEF => if (b1 == 0xBB and b2 == 0xBF) 3 else 0,
            else => 0,
        };
    }

    fn utf8WsLenEnd(bytes: []const u8, end: usize) usize {
        const last = bytes[end - 1];
        if (last < 0x80) {
            return if (isAsciiWs(last)) 1 else 0;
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

    fn fastFindPos(haystack: []const u8, start: usize, needle: []const u8) ?usize {
        if (needle.len == 0) return @min(start, haystack.len);
        if (start > haystack.len or needle.len > haystack.len - start) return null;
        if (needle.len == 1) return std.mem.indexOfScalarPos(u8, haystack, start, needle[0]);
        const last_idx, const max_pos = .{ needle.len - 1, haystack.len - needle.len };
        const first_b, const last_b = .{ needle[0], needle[last_idx] };
        var pos, var probes: usize = .{ start, 0 };
        while (pos <= max_pos) {
            const hit = std.mem.indexOfScalarPos(u8, haystack[0 .. max_pos + 1], pos, first_b) orelse return null;
            if (haystack[hit + last_idx] == last_b and eq(u8, haystack[hit + 1 .. hit + last_idx], needle[1..last_idx])) {
                return hit;
            }

            pos = hit + 1;
            probes += 1;
            if (needle.len >= 7 and haystack.len - start >= 64 and probes >= 16 and pos <= max_pos and max_pos - pos >= 32) {
                const span: usize = @min(last_idx, 255);
                var shift = [_]u8{@intCast(span)} ** 256;
                for (last_idx - span..last_idx) |i| shift[needle[i]] = @intCast(last_idx - i);
                while (pos <= max_pos) {
                    const tail = haystack[pos + last_idx];
                    if (tail == last_b and haystack[pos] == first_b and eq(u8, haystack[pos + 1 .. pos + last_idx], needle[1..last_idx])) {
                        return pos;
                    }

                    pos += shift[tail];
                }

                return null;
            }
        }

        return null;
    }

    fn searchUtf8NoPos(comptime name: []const u8, bytes: []const u8, first: V) V {
        if (first.isCol() and first.asCol().kind == .regexp)
            return Flow.throwError("TypeError", "First argument must not be a regular expression");
        var buf: [64]u8 = undefined;
        const needle = Builtins.asText(first, &buf);
        if (comptime eq(u8, name, "startsWith")) {
            return boolean(std.mem.startsWith(u8, bytes, needle));
        }

        if (comptime eq(u8, name, "endsWith")) {
            return boolean(std.mem.endsWith(u8, bytes, needle));
        }

        if (needle.len == 0) return boolean(true);
        return boolean(fastFindPos(bytes, 0, needle) != null);
    }

    fn splitUtf8(base: V, first: V, second: V) ?V {
        if (comptime feat.regex) {
            if (first.isCol() and first.asCol().kind == .regexp) {
                return null;
            }
        }

        const raw = if (second.isUndef()) 4294967295.0 else Builtins.integer(second);
        const limit: usize = if (std.math.isFinite(raw)) @intFromFloat(@mod(raw, 4294967296.0)) else 0;
        if (limit == 0) return Collection.make(true, &.{});
        if (first.isUndef()) return Collection.make(true, &.{base.read()});
        var sbuf: [64]u8 = undefined;
        const sep = Builtins.asText(first, &sbuf);
        if (sep.len == 0) return null;
        return splitSeq(u8, base, base.asStr().bytes, sep, limit);
    }

    fn splitSeq(comptime T: type, base: V, data: []const T, sep: []const T, limit: usize) V {
        if (sep.len == 0) {
            const n = @min(data.len, limit);
            Collection.next_id += 1;
            const col = Collection.create(.array, n, Collection.next_id);
            for (0..n) |i| col.items[i] = if (T == u8) str(ascii_chars[data[i]..][0..1]) else Builtins.fromUnits(data[i..][0..1]);
            return V.makeCol(col);
        }

        if (sep.len == 1) {
            const ch = sep[0];
            var n: usize = 1;
            if (limit > 1) {
                for (data) |c| if (c == ch) {
                    n += 1;
                    if (n == limit) break;
                };
            }

            Collection.next_id += 1;
            const col = Collection.create(.array, n, Collection.next_id);
            if (n == 1) {
                const end = if (limit == 1) (std.mem.indexOfScalar(T, data, ch) orelse data.len) else data.len;
                col.items[0] = if (end == data.len) base.read() else sliceValue(T, base, data[0..end]);
                return V.makeCol(col);
            }

            var pos: usize = 0;
            for (0..n) |i| {
                const end = std.mem.indexOfScalarPos(T, data, pos, ch) orelse data.len;
                col.items[i] = sliceValue(T, base, data[pos..end]);
                pos = end + 1;
            }

            return V.makeCol(col);
        }

        var fields: std.ArrayList(V) = .empty;
        defer fields.deinit(allocator);

        if (comptime T == u8) {
            var pos: usize = 0;
            while (true) {
                const end = fastFindPos(data, pos, sep) orelse data.len;
                fields.append(allocator, if (pos == 0 and end == data.len) base.read() else sliceValue(u8, base, data[pos..end])) catch @panic("out of memory");
                if (end == data.len or fields.items.len == limit) break;
                pos = end + sep.len;
            }

            return Collection.make(true, fields.items);
        }

        var iter = std.mem.splitSequence(T, data, sep);
        while (iter.next()) |field| {
            fields.append(allocator, if (field.len == data.len) base.read() else sliceValue(T, base, field)) catch @panic("out of memory");
            if (fields.items.len == limit) break;
        }

        return Collection.make(true, fields.items);
    }

    fn splitImpl(comptime T: type, base: V, data: []const T, first: V, second: V) ?V {
        if (comptime T == u8 and feat.regex) {
            if (first.isCol() and first.asCol().kind == .regexp) {
                return null;
            }
        }

        const raw = if (second.isUndef()) 4294967295.0 else Builtins.integer(second);
        const limit: usize = if (std.math.isFinite(raw)) @intFromFloat(@mod(raw, 4294967296.0)) else 0;
        if (limit == 0) return Collection.make(true, &.{});
        if (first.isUndef()) return Collection.make(true, &.{base.read()});
        if (comptime T == u16 and feat.regex) {
            if (first.isCol() and first.asCol().kind == .regexp) {
                return RegexBuiltin.stringSplit(data, first.asCol().data.regex.?, limit);
            }
        }
        var sbuf: [64]u8 = undefined;
        const sep_bytes = Builtins.asText(first, &sbuf);
        if (T == u8) {
            return if (if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(sep_bytes)) splitSeq(u8, base, data, sep_bytes, limit) else null;
        }

        const sep = Builtins.units(sep_bytes);
        defer allocator.free(sep);

        return splitSeq(u16, base, data, sep, limit);
    }

    fn searchImpl(comptime T: type, comptime name: []const u8, data: []const T, first: V, second: V) V {
        if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes")) {
            if (first.isCol() and first.asCol().kind == .regexp)
                return Flow.throwError("TypeError", "First argument must not be a regular expression");
        }

        var buf: [64]u8 = undefined;
        const raw_needle = Builtins.asText(first, &buf);
        const needle_u16: []const u16 = if (T == u16) Builtins.units(raw_needle) else &.{};
        defer if (T == u16) allocator.free(needle_u16);

        const needle: []const T = if (T == u8) raw_needle else needle_u16;
        if (comptime eq(u8, name, "lastIndexOf")) {
            const limit = lastIndexLimit(second, data.len);
            if (T == u8 and !(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(raw_needle))) {
                return num(-1);
            }

            if (needle.len == 0) return Builtins.size(@min(limit, data.len));
            if (needle.len > data.len) return num(-1);
            return if (std.mem.findLast(T, data[0 .. @min(limit, data.len - needle.len) + needle.len], needle)) |i| Builtins.size(i) else num(-1);
        }

        const pos = Builtins.position(second, data.len, if (comptime eq(u8, name, "endsWith")) data.len else 0, false);
        if (T == u8 and !(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(raw_needle))) {
            return if (comptime eq(u8, name, "indexOf")) num(-1) else boolean(false);
        }

        if (comptime eq(u8, name, "startsWith")) {
            return boolean(std.mem.startsWith(T, data[pos..], needle));
        }

        if (comptime eq(u8, name, "endsWith")) {
            return boolean(std.mem.endsWith(T, data[0..pos], needle));
        }

        const found = if (comptime T == u8) fastFindPos(data, pos, needle) else if (needle.len == 0) pos else if (needle.len == 1) std.mem.indexOfScalarPos(T, data, pos, needle[0]) else std.mem.findPos(T, data, pos, needle);
        return if (comptime eq(u8, name, "includes")) boolean(found != null) else if (found) |i| Builtins.size(i) else num(-1);
    }
};
