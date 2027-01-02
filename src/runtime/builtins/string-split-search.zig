// String split, fast ASCII/UTF-8 substring search helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const StringSplitSearch = struct {
    pub const builtin = @import("builtin");
    const vec_w: usize = if (builtin.cpu.arch == .x86_64) 32 else 16;
    const lastIndexLimit = StringExtra.lastIndexLimit;
    const eq = std.mem.eql;
    const sliceValue = StringExtra.sliceValue;
    inline fn findVec(comptime W: usize, hay: []const u8, pos: *usize, max_p: usize, nd: []const u8) ?usize {
        const Vec, const Mask = .{ @Vector(W, u8), std.meta.Int(.unsigned, W) };
        const last_i = nd.len - 1;
        const first_v: Vec, const last_v: Vec = .{ @splat(nd[0]), @splat(nd[last_i]) };

        while (pos.* + W <= max_p + 1) : (pos.* += W) {
            const h0: Vec = hay[pos.*..][0..W].*;
            const h1: Vec = hay[pos.* + last_i ..][0..W].*;
            var mask: Mask = @bitCast((h0 == first_v) & (h1 == last_v));
            while (mask != 0) : (mask &= mask - 1) {
                const hit = pos.* + @ctz(mask);
                if (nd.len <= 2 or eq(u8, hay[hit + 1 .. hit + last_i], nd[1..last_i])) return hit;
            }
        }

        return null;
    }

    fn fastFindPos(haystack: []const u8, start: usize, needle: []const u8) ?usize {
        if (needle.len == 0) return @min(start, haystack.len);
        if (start > haystack.len or needle.len > haystack.len - start) return null;
        if (needle.len == 1) return std.mem.indexOfScalarPos(u8, haystack, start, needle[0]);

        const last_idx, const max_pos = .{ needle.len - 1, haystack.len - needle.len };
        const first_b, const last_b = .{ needle[0], needle[last_idx] };
        var pos: usize = start;

        if (findVec(vec_w, haystack, &pos, max_pos, needle)) |hit| return hit;
        if (comptime vec_w == 32) {
            if (findVec(16, haystack, &pos, max_pos, needle)) |hit| return hit;
        }

        while (pos <= max_pos) {
            const hit = std.mem.indexOfScalarPos(u8, haystack[0 .. max_pos + 1], pos, first_b) orelse
                return null;
            if (haystack[hit + last_idx] == last_b and
                (needle.len <= 2 or eq(u8, haystack[hit + 1 .. hit + last_idx], needle[1..last_idx])))
            {
                return hit;
            }

            pos = hit + 1;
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
        const limit: usize =
            if (std.math.isFinite(raw))
                @intFromFloat(@mod(raw, 4294967296.0))
            else
                0;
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
            for (0..n) |i| col.items[i] =
                if (T == u8)
                    V.mk(V.TAG_CHAR1_STR, data[i])
                else
                    Builtins.fromUnits(data[i..][0..1]);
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
                const end =
                    if (limit == 1)
                        (std.mem.indexOfScalar(T, data, ch) orelse data.len)
                    else
                        data.len;
                if (end == data.len) {
                    col.items[0] = base.read();
                } else {
                    col.items[0] = sliceValue(T, base, data[0..end]);
                }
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
                fields.append(
                    allocator,
                    if (pos == 0 and end == data.len)
                        base.read()
                    else
                        sliceValue(u8, base, data[pos..end]),
                ) catch
                    @panic("out of memory");
                if (end == data.len or fields.items.len == limit) break;
                pos = end + sep.len;
            }

            return Collection.make(true, fields.items);
        }

        var iter = std.mem.splitSequence(T, data, sep);
        while (iter.next()) |field| {
            fields.append(
                allocator,
                if (field.len == data.len)
                    base.read()
                else
                    sliceValue(T, base, field),
            ) catch
                @panic("out of memory");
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
        const limit: usize =
            if (std.math.isFinite(raw))
                @intFromFloat(@mod(raw, 4294967296.0))
            else
                0;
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
            const is_sep_ascii = if (first.isStr())
                String.isAscii(first.asStr())
            else
                Builtins.isAscii(sep_bytes);
            if (is_sep_ascii) {
                return splitSeq(u8, base, data, sep_bytes, limit);
            } else {
                return null;
            }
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
        const needle_u16: []const u16 =
            if (T == u16)
                Builtins.units(raw_needle)
            else
                &.{};
        defer if (T == u16) allocator.free(needle_u16);

        const needle: []const T = if (T == u8) raw_needle else needle_u16;
        if (comptime eq(u8, name, "lastIndexOf")) {
            const limit = lastIndexLimit(second, data.len);
            if (T == u8 and
                !(blk: {
                    if (first.isStr()) break :blk String.isAscii(first.asStr());
                    break :blk Builtins.isAscii(raw_needle);
                }))
            {
                return num(-1);
            }

            if (needle.len == 0) return Builtins.size(@min(limit, data.len));
            if (needle.len > data.len) return num(-1);
            if (std.mem.findLast(T, data[0 .. @min(limit, data.len - needle.len) + needle.len], needle)) |i| {
                return Builtins.size(i);
            } else {
                return num(-1);
            }
        }

        const pos = Builtins.position(
            second,
            data.len,
            if (comptime eq(u8, name, "endsWith")) data.len else 0,
            false,
        );
        if (T == u8 and
            !(blk: {
                if (first.isStr()) break :blk String.isAscii(first.asStr());
                break :blk Builtins.isAscii(raw_needle);
            }))
        {
            if (comptime eq(u8, name, "indexOf")) {
                return num(-1);
            } else {
                return boolean(false);
            }
        }

        if (comptime eq(u8, name, "startsWith")) {
            return boolean(std.mem.startsWith(T, data[pos..], needle));
        }

        if (comptime eq(u8, name, "endsWith")) {
            return boolean(std.mem.endsWith(T, data[0..pos], needle));
        }

        const found =
            if (comptime T == u8)
                fastFindPos(data, pos, needle)
            else if (needle.len == 0)
                pos
            else if (needle.len == 1)
                std.mem.indexOfScalarPos(T, data, pos, needle[0])
            else
                std.mem.findPos(T, data, pos, needle);
        if (comptime eq(u8, name, "includes")) return boolean(found != null);
        if (found) |i| return Builtins.size(i);
        return num(-1);
    }
};
