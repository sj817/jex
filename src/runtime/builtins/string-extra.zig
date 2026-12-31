// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StringExtra = struct {
    const eq = std.mem.eql;
    inline fn swarCaseMask(w: u64, comptime lower: bool) u64 {
        const lo: u64 = if (lower) 0x80 - 'A' else 0x80 - 'a';
        const hi: u64 = if (lower) 0x7F - 'Z' else 0x7F - 'z';
        return ((w +% (0x0101010101010101 * lo)) & ~(w +% (0x0101010101010101 * hi))) & 0x8080808080808080;
    }
    fn changeCaseSlow(bytes: []const u8, start: usize, comptime lower: bool) V {
        const dst = if (use_arc) blk: {
            const mem = String.allocInline(bytes.len);
            @as(*String.Header, @ptrFromInt(mem.owner & ~@as(usize, 1))).alloc_len = bytes.len | (@as(usize, 1) << String.len_shift);
            break :blk .{ .dst = mem.dst, .owner = mem.owner };
        } else .{ .dst = allocator.alloc(u8, bytes.len) catch @panic("out of memory"), .owner = @as(usize, 0) };
        if (start > 0) @memcpy(dst.dst[0..start], bytes[0..start]);
        var i = start;
        while (i + 8 <= bytes.len) : (i += 8) {
            const w = std.mem.readInt(u64, bytes[i..][0..8], .little);
            if ((w & 0x8080808080808080) != 0) fail("case conversion requires ASCII");
            const m = swarCaseMask(w, lower);
            std.mem.writeInt(u64, dst.dst[i..][0..8], if (lower) (w | (m >> 2)) else (w ^ (m >> 2)), .little);
        }
        while (i < bytes.len) : (i += 1) {
            const b = bytes[i];
            if (b >= 0x80) fail("case conversion requires ASCII");
            dst.dst[i] = if (lower) (if (b >= 'A' and b <= 'Z') b + 32 else b) else (if (b >= 'a' and b <= 'z') b - 32 else b);
        }
        return if (use_arc) .{ .str = .{ .bytes = dst.dst, .owner = dst.owner } } else String.adopt(dst.dst);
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
            if (if (lower) (b >= 'A' and b <= 'Z') else (b >= 'a' and b <= 'z')) return changeCaseSlow(bytes, i, lower);
        }
        return base.read();
    }
    fn pad(s: []const u16, args: []const V, at_start: bool) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw <= @as(f64, @floatFromInt(s.len)) or !std.math.isFinite(raw)) return Builtins.fromUnits(s);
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
        const count: usize = @intFromFloat(raw);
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
    inline fn sliceValue(comptime T: type, base: V, sub: []const T) V {
        return if (T == u8) String.sliceOf(base.asStr(), sub) else Builtins.fromUnits(sub);
    }
    const ws_mask: u64 = (@as(u64, 1) << 0x09) | (@as(u64, 1) << 0x0A) | (@as(u64, 1) << 0x0B) | (@as(u64, 1) << 0x0C) | (@as(u64, 1) << 0x0D) | (@as(u64, 1) << 0x20);
    inline fn isAsciiWs(b: u8) bool {
        return b < 64 and ((ws_mask >> @intCast(b)) & 1) != 0;
    }
    fn utf8WsLenAt(bytes: []const u8, pos: usize) usize {
        const b0 = bytes[pos];
        if (b0 < 0x80) return if (isAsciiWs(b0)) 1 else 0;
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
        if (last < 0x80) return if (isAsciiWs(last)) 1 else 0;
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
            if (haystack[hit + last_idx] == last_b and eq(u8, haystack[hit + 1 .. hit + last_idx], needle[1..last_idx])) return hit;
            pos = hit + 1;
            probes += 1;
            if (needle.len >= 7 and haystack.len - start >= 64 and probes >= 16 and max_pos - pos >= 32) {
                const span: usize = @min(last_idx, 255);
                var shift = [_]u8{@intCast(span)} ** 256;
                for (last_idx - span..last_idx) |i| shift[needle[i]] = @intCast(last_idx - i);
                while (pos <= max_pos) {
                    const tail = haystack[pos + last_idx];
                    if (tail == last_b and haystack[pos] == first_b and eq(u8, haystack[pos + 1 .. pos + last_idx], needle[1..last_idx])) return pos;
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
        if (comptime eq(u8, name, "startsWith")) return boolean(std.mem.startsWith(u8, bytes, needle));
        if (comptime eq(u8, name, "endsWith")) return boolean(std.mem.endsWith(u8, bytes, needle));
        if (needle.len == 0) return boolean(true);
        return boolean(fastFindPos(bytes, 0, needle) != null);
    }
    fn splitUtf8(base: V, first: V, second: V) ?V {
        if (comptime feat.regex) if (first.isCol() and first.asCol().kind == .regexp) return null;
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
            return .{ .collection = col };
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
                return .{ .collection = col };
            }
            var pos: usize = 0;
            for (0..n) |i| {
                const end = std.mem.indexOfScalarPos(T, data, pos, ch) orelse data.len;
                col.items[i] = sliceValue(T, base, data[pos..end]);
                pos = end + 1;
            }
            return .{ .collection = col };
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
        if (comptime T == u8 and feat.regex) if (first.isCol() and first.asCol().kind == .regexp) return null;
        const raw = if (second.isUndef()) 4294967295.0 else Builtins.integer(second);
        const limit: usize = if (std.math.isFinite(raw)) @intFromFloat(@mod(raw, 4294967296.0)) else 0;
        if (limit == 0) return Collection.make(true, &.{});
        if (first.isUndef()) return Collection.make(true, &.{base.read()});
        if (comptime T == u16 and feat.regex) if (first.isCol() and first.asCol().kind == .regexp)
            return RegexBuiltin.stringSplit(data, first.asCol().data.regex.?, limit);
        var sbuf: [64]u8 = undefined;
        const sep_bytes = Builtins.asText(first, &sbuf);
        if (T == u8) return if (if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(sep_bytes)) splitSeq(u8, base, data, sep_bytes, limit) else null;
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
            if (T == u8 and !(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(raw_needle))) return num(-1);
            if (needle.len == 0) return Builtins.size(@min(limit, data.len));
            if (needle.len > data.len) return num(-1);
            return if (std.mem.findLast(T, data[0 .. @min(limit, data.len - needle.len) + needle.len], needle)) |i| Builtins.size(i) else num(-1);
        }
        const pos = Builtins.position(second, data.len, if (comptime eq(u8, name, "endsWith")) data.len else 0, false);
        if (T == u8 and !(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(raw_needle))) return if (comptime eq(u8, name, "indexOf")) num(-1) else boolean(false);
        if (comptime eq(u8, name, "startsWith")) return boolean(std.mem.startsWith(T, data[pos..], needle));
        if (comptime eq(u8, name, "endsWith")) return boolean(std.mem.endsWith(T, data[0..pos], needle));
        const found = if (comptime T == u8) fastFindPos(data, pos, needle) else if (needle.len == 0) pos else if (needle.len == 1) std.mem.indexOfScalarPos(T, data, pos, needle[0]) else std.mem.findPos(T, data, pos, needle);
        return if (comptime eq(u8, name, "includes")) boolean(found != null) else if (found) |i| Builtins.size(i) else num(-1);
    }
    fn asciiReplace(base: V, bytes: []const u8, first: V, second: V, all: bool) ?V {
        if (comptime feat.regex) if (first.isCol() and first.asCol().kind == .regexp) return null;
        if (second.isCall()) return null;
        var sbuf: [64]u8 = undefined;
        const needle = Builtins.asText(first, &sbuf);
        var rbuf: [64]u8 = undefined;
        const rep = Builtins.asText(second, &rbuf);
        if (!(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(needle)) or std.mem.indexOfScalar(u8, rep, '$') != null) return null;
        if (needle.len == 0) return if (!all) String.concat(rep, bytes) else null;
        const hit = fastFindPos(bytes, 0, needle) orelse return base.read();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.ensureTotalCapacity(allocator, bytes.len + rep.len) catch @panic("out of memory");
        var cursor: usize = 0;
        var pos: ?usize = hit;
        while (pos) |p| {
            out.appendSlice(allocator, bytes[cursor..p]) catch @panic("out of memory");
            out.appendSlice(allocator, rep) catch @panic("out of memory");
            cursor = p + needle.len;
            pos = if (all) fastFindPos(bytes, cursor, needle) else null;
        }
        out.appendSlice(allocator, bytes[cursor..]) catch @panic("out of memory");
        return if (out.items.len <= 1) String.copy(out.items) else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn unitMethod(comptime T: type, comptime name: []const u8, base: V, data: []const T, args: []const V) ?V {
        const first = Builtins.arg(args, 0);
        const second = Builtins.arg(args, 1);
        if (comptime eq(u8, name, "slice") or eq(u8, name, "substring")) {
            const is_slice = comptime eq(u8, name, "slice");
            const s0 = Builtins.position(first, data.len, 0, is_slice);
            const s1 = Builtins.position(second, data.len, data.len, is_slice);
            const a = if (is_slice) s0 else @min(s0, s1);
            const b = @max(s0, s1);
            return if (a == 0 and b == data.len) base.read() else sliceValue(T, base, data[a..b]);
        }
        if (comptime feat.obj_extra and T == u8 and eq(u8, name, "substr")) {
            const limit: f64 = @floatFromInt(data.len);
            const raw_s = if (first.isUndef()) 0.0 else NumberBuiltin.toNumber(first);
            var start_f: f64 = if (std.math.isNan(raw_s)) 0.0 else @trunc(raw_s);
            if (start_f < 0) start_f = @max(0.0, start_f + limit);
            if (start_f >= limit) return str("");
            const start: usize = @intFromFloat(start_f);
            const rem = data.len - start;
            const count: usize = blk: {
                if (second.isUndef()) break :blk rem;
                const raw_l = NumberBuiltin.toNumber(second);
                const len_f = if (std.math.isNan(raw_l)) 0.0 else @trunc(raw_l);
                if (len_f <= 0) break :blk 0;
                if (!std.math.isFinite(len_f)) break :blk rem;
                break :blk @min(rem, @as(usize, @intFromFloat(@min(len_f, @as(f64, @floatFromInt(rem))))));
            };
            return if (start == 0 and count == data.len) base.read() else String.sliceOf(base.asStr(), data[start..][0..count]);
        }
        if (comptime eq(u8, name, "at")) {
            const i = Builtins.at(first, data.len) orelse return V.undef;
            return if (T == u8) str(ascii_chars[data[i]..][0..1]) else Builtins.fromUnits(data[i..][0..1]);
        }
        if (comptime eq(u8, name, "charAt") or eq(u8, name, "charCodeAt") or (T == u8 and eq(u8, name, "codePointAt"))) {
            const n = Builtins.integer(first);
            if (n < 0 or n >= @as(f64, @floatFromInt(data.len)))
                return if (comptime eq(u8, name, "charAt")) str("") else if (comptime eq(u8, name, "charCodeAt")) num(Builtins.nan) else V.undef;
            const u = data[@intFromFloat(n)];
            return if (comptime eq(u8, name, "charAt")) (if (T == u8) str(ascii_chars[u..][0..1]) else Builtins.fromUnits(&.{u})) else Builtins.size(u);
        }
        if (comptime eq(u8, name, "split")) return splitImpl(T, base, data, first, second);
        if (comptime T == u8 and (eq(u8, name, "replace") or eq(u8, name, "replaceAll")))
            return asciiReplace(base, data, first, second, comptime eq(u8, name, "replaceAll"));
        if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf"))
            return searchImpl(T, name, data, first, second);
        return null;
    }
    fn codePointAt(s: []const u16, args: []const V) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw < 0 or raw >= @as(f64, @floatFromInt(s.len))) return .undef;
        const i: usize = @intFromFloat(raw);
        const first: u32 = s[i];
        if (first >= 0xD800 and first <= 0xDBFF and i + 1 < s.len) {
            const second: u32 = s[i + 1];
            if (second >= 0xDC00 and second <= 0xDFFF) {
                const cp = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00);
                return num(@floatFromInt(cp));
            }
        }
        return num(@floatFromInt(first));
    }
    fn appendSubstitution(out: *std.ArrayList(u16), s: []const u16, pos: usize, match_len: usize, rep: []const u16) void {
        var i: usize = 0;
        while (i < rep.len) : (i += 1) {
            if (rep[i] != '$' or i + 1 >= rep.len) {
                out.append(allocator, rep[i]) catch @panic("out of memory");
                continue;
            }
            const next = rep[i + 1];
            if (next == '$') {
                out.append(allocator, '$') catch @panic("out of memory");
                i += 1;
            } else if (next == '&') {
                out.appendSlice(allocator, s[pos..][0..match_len]) catch @panic("out of memory");
                i += 1;
            } else if (next == '`') {
                out.appendSlice(allocator, s[0..pos]) catch @panic("out of memory");
                i += 1;
            } else if (next == '\'') {
                out.appendSlice(allocator, s[pos + match_len ..]) catch @panic("out of memory");
                i += 1;
            } else {
                out.append(allocator, '$') catch @panic("out of memory");
            }
        }
    }
    fn applyReplace(out: *std.ArrayList(u16), s: []const u16, orig: V, pos: usize, match_len: usize, rep_arg: V, rep_units: ?[]const u16) bool {
        if (rep_units) |ru| {
            appendSubstitution(out, s, pos, match_len, ru);
            return true;
        }
        const matched = Builtins.fromUnits(s[pos..][0..match_len]);
        defer matched.drop();
        const res = rep_arg.asCall().callback(&.{ matched, Builtins.size(pos), orig });
        defer res.drop();
        if (pending != null) return false;
        var buf: [64]u8 = undefined;
        const piece = Builtins.units(Builtins.asText(res, &buf));
        defer allocator.free(piece);
        out.appendSlice(allocator, piece) catch @panic("out of memory");
        return true;
    }
    fn replace(base: V, s: []const u16, args: []const V, all: bool) V {
        const search_arg = Builtins.arg(args, 0);
        if (comptime feat.regex) if (search_arg.isCol() and search_arg.asCol().kind == .regexp)
            return RegexBuiltin.stringReplace(base, s, search_arg.asCol().data.regex.?, Builtins.arg(args, 1), all);
        var sbuf: [64]u8 = undefined;
        const needle = Builtins.units(Builtins.asText(search_arg, &sbuf));
        defer allocator.free(needle);
        const rep_arg = Builtins.arg(args, 1);
        var rep_units: ?[]u16 = null;
        defer if (rep_units) |ru| allocator.free(ru);
        if (!rep_arg.isCall()) {
            var rbuf: [64]u8 = undefined;
            rep_units = Builtins.units(Builtins.asText(rep_arg, &rbuf));
        }
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        if (needle.len == 0) {
            if (!all) {
                if (!applyReplace(&out, s, base, 0, 0, rep_arg, rep_units)) return .undef;
                out.appendSlice(allocator, s) catch @panic("out of memory");
                return Builtins.fromUnits(out.items);
            }
            for (0..s.len) |i| {
                if (!applyReplace(&out, s, base, i, 0, rep_arg, rep_units)) return .undef;
                out.append(allocator, s[i]) catch @panic("out of memory");
            }
            if (!applyReplace(&out, s, base, s.len, 0, rep_arg, rep_units)) return .undef;
            return Builtins.fromUnits(out.items);
        }
        var cursor: usize = 0;
        while (std.mem.findPos(u16, s, cursor, needle)) |pos| {
            out.appendSlice(allocator, s[cursor..pos]) catch @panic("out of memory");
            if (!applyReplace(&out, s, base, pos, needle.len, rep_arg, rep_units)) return .undef;
            cursor = pos + needle.len;
            if (!all) break;
        }
        out.appendSlice(allocator, s[cursor..]) catch @panic("out of memory");
        return Builtins.fromUnits(out.items);
    }
    fn method(comptime name: []const u8, base: V, s: []const u16, args: []const V) ?V {
        if (comptime eq(u8, name, "padStart")) return pad(s, args, true);
        if (comptime eq(u8, name, "padEnd")) return pad(s, args, false);
        if (comptime eq(u8, name, "codePointAt")) return codePointAt(s, args);
        if (comptime eq(u8, name, "replace")) return replace(base, s, args, false);
        if (comptime eq(u8, name, "replaceAll")) return replace(base, s, args, true);
        if (comptime feat.regex) {
            if (comptime eq(u8, name, "search")) return RegexBuiltin.stringSearch(s, args);
            if (comptime eq(u8, name, "match")) return RegexBuiltin.stringMatch(base, s, args);
            if (comptime eq(u8, name, "matchAll")) return RegexBuiltin.stringMatchAll(base, args);
        }
        if (comptime feat.obj_extra) if (comptime eq(u8, name, "substr")) return NumberFmt.substr(s, args);
        return null;
    }
    fn fromCharCode(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return str("");
        var stack: [256]u8 = undefined;
        const out = if (args.len <= 256) stack[0..args.len] else allocator.alloc(u8, args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| {
            const c: u16 = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
            if (c >= 128) {
                const buf = allocator.alloc(u16, args.len) catch @panic("out of memory");
                defer allocator.free(buf);
                for (out[0..i], 0..) |b, j| buf[j] = b;
                if (args.len > 256) allocator.free(out);
                buf[i] = c;
                for (args[i + 1 ..], i + 1..) |v2, j| buf[j] = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v2)));
                return Builtins.fromUnits(buf);
            }
            out[i] = @intCast(c);
        }
        return if (args.len <= 256) String.copy(out) else String.adopt(out);
    }
    inline fn clampSlicePos(v: V, limit: usize) usize {
        if (v.isUndef()) return 0;
        const n = if (std.math.isNan(v.asNum())) 0.0 else @trunc(v.asNum());
        if (n < 0.0) return @intFromFloat(@max(0.0, n + @as(f64, @floatFromInt(limit))));
        return @intFromFloat(@min(n, @as(f64, @floatFromInt(limit))));
    }
    inline fn sliceFast(base: V, start_v: V, end_v: V, comptime has_end: bool, comptime own_s: bool, comptime own_e: bool) V {
        if (base.isStr() and String.isAscii(base.asStr()) and (start_v.isNum() or start_v.isUndef()) and (!has_end or end_v.isNum() or end_v.isUndef())) {
            const data = base.asStr().bytes;
            const a = clampSlicePos(start_v, data.len);
            const b = if (!has_end or end_v.isUndef()) data.len else clampSlicePos(end_v, data.len);
            if (a >= b) return str("");
            if (a == 0 and b == data.len) return base.read();
            return String.sliceOf(base.asStr(), data[a..b]);
        }
        return if (has_end) Builtins.method("slice", base.read(), &.{ if (own_s) start_v else start_v.read(), if (own_e) end_v else end_v.read() }) else Builtins.method("slice", base.read(), &.{if (own_s) start_v else start_v.read()});
    }
    inline fn indexOfFast(base: V, needle_v: V, pos_v: V, comptime has_pos: bool, comptime own_n: bool, comptime own_p: bool) V {
        if (base.isStr() and String.isAscii(base.asStr()) and needle_v.isStr() and String.isAscii(needle_v.asStr()) and (!has_pos or pos_v.isNum() or pos_v.isUndef())) {
            const data = base.asStr().bytes;
            const needle = needle_v.asStr().bytes;
            const raw_p = if (!has_pos or pos_v.isUndef()) 0.0 else if (std.math.isNan(pos_v.asNum())) 0.0 else @trunc(pos_v.asNum());
            const pos: usize = if (raw_p <= 0.0) 0 else @intFromFloat(@min(raw_p, @as(f64, @floatFromInt(data.len))));
            if (own_n) needle_v.drop();
            const found = fastFindPos(data, pos, needle);
            return if (found) |i| Builtins.size(i) else num(-1);
        }
        return if (has_pos) Builtins.method("indexOf", base.read(), &.{ if (own_n) needle_v else needle_v.read(), if (own_p) pos_v else pos_v.read() }) else Builtins.method("indexOf", base.read(), &.{if (own_n) needle_v else needle_v.read()});
    }
    inline fn trimFast(base: V) V {
        return if (base.isStr()) trimUtf8("trim", base) else Builtins.method("trim", base.read(), &.{});
    }
    inline fn caseFast(base: V, comptime lower: bool) V {
        if (base.isStr() and String.isAscii(base.asStr())) return changeCase(base, lower);
        return Builtins.method(if (lower) "toLowerCase" else "toUpperCase", base.read(), &.{});
    }
    inline fn strBoolFast(comptime name: []const u8, base: V, needle_v: V, comptime own_n: bool) V {
        if (base.isStr() and needle_v.isStr()) {
            const res = searchUtf8NoPos(name, base.asStr().bytes, needle_v);
            if (own_n) needle_v.drop();
            return res;
        }
        return Builtins.method(name, base.read(), &.{if (own_n) needle_v else needle_v.read()});
    }
    inline fn popFast(base: V) V {
        if (base.isCol() and base.asCol().kind == .array and base.asCol().props == null and !base.asCol().is_frozen and !base.asCol().is_sealed and base.asCol().class_id == null) {
            const c = base.asCol();
            if (c.items.len == 0) return .undef;
            const last = c.items[c.items.len - 1];
            c.items = c.items.ptr[0 .. c.items.len - 1];
            return last;
        }
        return Builtins.method("pop", base.read(), &.{});
    }
    fn fromCodePoint(args: []const V) V {
        defer Builtins.release(args);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (args) |v| {
            const n = NumberBuiltin.toNumber(v);
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 0 or n > 0x10FFFF)
                return Flow.throwError("RangeError", "Invalid code point");
            const cp: u21 = @intFromFloat(n);
            if (cp >= 0xD800 and cp <= 0xDFFF) fail("isolated UTF-16 surrogate");
            var enc: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &enc) catch fail("invalid code point");
            out.appendSlice(allocator, enc[0..len]) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
