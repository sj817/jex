// String fast-path helpers and fromCharCode/fromCodePoint.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const StringCasePad = _zls.StringCasePad;
const StringSplitSearch = _zls.StringSplitSearch;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const StringExtraFast = struct {
    const fastFindPos = StringSplitSearch.fastFindPos;
    const searchUtf8NoPos = StringSplitSearch.searchUtf8NoPos;
    const trimUtf8 = StringCasePad.trimUtf8;
    const changeCase = StringCasePad.changeCase;
    fn fromCharCode(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0) return V.empty_str;
        if (args.len == 1) {
            const c: u16 = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(args[0])));
            if (c < 128) return V.mk(V.TAG_CHAR1_STR, @intCast(c));
            const single = [1]u16{c};
            return Builtins.fromUnits(&single);
        }

        var stack: [256]u8 = undefined;
        const out =
            if (args.len <= 256)
                stack[0..args.len]
            else
                allocator.alloc(u8, args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| {
            const c: u16 = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
            if (c >= 128) {
                const buf = allocator.alloc(u16, args.len) catch @panic("out of memory");
                defer allocator.free(buf);

                for (out[0..i], 0..) |b, j| buf[j] = b;
                if (args.len > 256) allocator.free(out);
                buf[i] = c;
                for (args[i + 1 ..], i + 1..) |v2, j| buf[j] =
                    @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v2)));
                return Builtins.fromUnits(buf);
            }

            out[i] = @intCast(c);
        }

        if (args.len <= 256) {
            return String.copyAscii(out);
        } else {
            return String.adopt(out);
        }
    }

    inline fn clampSlicePos(v: V, limit: usize) usize {
        if (v.isUndef()) return 0;

        const n = if (std.math.isNan(v.asNum())) 0.0 else @trunc(v.asNum());

        if (n < 0.0) return @intFromFloat(@max(0.0, n + @as(f64, @floatFromInt(limit))));

        return @intFromFloat(@min(n, @as(f64, @floatFromInt(limit))));
    }

    inline fn sliceFast(
        base: V,
        start_v: V,
        end_v: V,
        comptime has_end: bool,
        comptime own_s: bool,
        comptime own_e: bool,
    ) V {
        if (base.isStr() and
            String.isAscii(base.asStr()) and
            (start_v.isNum() or start_v.isUndef()) and
            (!has_end or end_v.isNum() or end_v.isUndef()))
        {
            const data = base.asStr().bytes;

            const a = clampSlicePos(start_v, data.len);

            const b =
                if (!has_end or end_v.isUndef())
                    data.len
                else
                    clampSlicePos(end_v, data.len);

            if (a >= b) return V.empty_str;

            if (a == 0 and b == data.len) return base.read();

            return String.sliceAscii(base.asStr(), data[a..b]);
        }

        if (has_end) {
            return Builtins.method(
                "slice",
                base.read(),
                &.{
                    if (own_s) start_v else start_v.read(),
                    if (own_e) end_v else end_v.read(),
                },
            );
        } else {
            const a0 = if (own_s) start_v else start_v.read();
            return Builtins.method("slice", base.read(), &.{a0});
        }
    }

    inline fn indexOfFast(
        base: V,
        needle_v: V,
        pos_v: V,
        comptime has_pos: bool,
        comptime own_n: bool,
        comptime own_p: bool,
    ) V {
        if (comptime !has_pos) {
            if (needle_v.fastAsciiLen()) |nl| {
                if (nl == 1 and base.fastAsciiLen() != null) {
                    const target = needle_v.asStr().bytes[0];
                    if (comptime own_n) needle_v.drop();
                    if (std.mem.indexOfScalar(u8, base.asStr().bytes, target)) |idx| {
                        return num(@floatFromInt(idx));
                    } else {
                        return num(-1.0);
                    }
                }
            }
        }

        if ((!has_pos or pos_v.isUndef()) and base.isStr() and needle_v.isStr()) {
            const nb = needle_v.asStr().bytes;
            if (nb.len == 1 and nb[0] < 0x80 and String.isAscii(base.asStr())) {
                const target = nb[0];
                if (own_n) needle_v.drop();
                if (std.mem.indexOfScalar(u8, base.asStr().bytes, target)) |idx| {
                    return num(@floatFromInt(idx));
                } else {
                    return num(-1.0);
                }
            }
        }

        if (base.isStr() and
            String.isAscii(base.asStr()) and
            needle_v.isStr() and
            String.isAscii(needle_v.asStr()) and
            (!has_pos or pos_v.isNum() or pos_v.isUndef()))
        {
            const data = base.asStr().bytes;

            const needle = needle_v.asStr().bytes;

            const raw_p =
                if (!has_pos or pos_v.isUndef())
                    0.0
                else if (std.math.isNan(pos_v.asNum()))
                    0.0
                else
                    @trunc(pos_v.asNum());

            const pos: usize =
                if (raw_p <= 0.0)
                    0
                else
                    @intFromFloat(@min(raw_p, @as(f64, @floatFromInt(data.len))));

            defer if (own_n) needle_v.drop();

            const found = fastFindPos(data, pos, needle);

            if (found) |i| {
                return Builtins.size(i);
            } else {
                return num(-1);
            }
        }

        if (has_pos) {
            return Builtins.method(
                "indexOf",
                base.read(),
                &.{
                    if (own_n) needle_v else needle_v.read(),
                    if (own_p) pos_v else pos_v.read(),
                },
            );
        } else {
            const a0 = if (own_n) needle_v else needle_v.read();
            return Builtins.method("indexOf", base.read(), &.{a0});
        }
    }

    pub fn charAtFast(base: V, idx_v: V) V {
        if (base.isStr()) {
            const bs = base.asStr();
            const n =
                if (idx_v.isNum())
                    (blk: {
                        if (std.math.isNan(idx_v.asNum())) break :blk 0.0;
                        break :blk @trunc(idx_v.asNum());
                    })
                else if (idx_v.isUndef())
                    0.0
                else
                    Builtins.integer(idx_v);
            if (String.isAscii(bs)) {
                if (n < 0.0 or n >= @as(f64, @floatFromInt(bs.bytes.len))) return V.empty_str;
                return V.mk(V.TAG_CHAR1_STR, bs.bytes[@intFromFloat(n)]);
            }

            const units = Builtins.units(bs.bytes);
            defer allocator.free(units);

            if (n < 0.0 or n >= @as(f64, @floatFromInt(units.len))) return V.empty_str;
            return Builtins.fromUnits(units[@intFromFloat(n)..][0..1]);
        }

        return Builtins.method("charAt", base.read(), &.{idx_v.read()});
    }

    pub fn atFast(base: V, idx_v: V) V {
        if (base.isStr()) {
            const bs = base.asStr();
            if (String.isAscii(bs)) {
                const i = Builtins.at(idx_v, bs.bytes.len) orelse return V.undef;
                return V.mk(V.TAG_CHAR1_STR, bs.bytes[i]);
            }

            const units = Builtins.units(bs.bytes);
            defer allocator.free(units);

            const i = Builtins.at(idx_v, units.len) orelse return V.undef;
            return Builtins.fromUnits(units[i..][0..1]);
        }

        return Builtins.method("at", base.read(), &.{idx_v.read()});
    }

    inline fn trimFast(base: V) V {
        if (base.isStr()) {
            return trimUtf8("trim", base);
        } else {
            return Builtins.method("trim", base.read(), &.{});
        }
    }

    inline fn caseFast(base: V, comptime lower: bool) V {
        if (base.isStr() and String.isAscii(base.asStr())) return changeCase(base, lower);

        const mname = if (lower) "toLowerCase" else "toUpperCase";
        return Builtins.method(mname, base.read(), &.{});
    }

    inline fn strBoolFast(comptime name: []const u8, base: V, needle_v: V, comptime own_n: bool) V {
        if (base.isStr() and needle_v.isStr()) {
            const res = searchUtf8NoPos(name, base.asStr().bytes, needle_v);

            if (own_n) needle_v.drop();

            return res;
        }

        const a0 = if (own_n) needle_v else needle_v.read();
        return Builtins.method(name, base.read(), &.{a0});
    }

    inline fn popFast(base: V) V {
        if (base.isCol() and
            base.asCol().kind == .array and
            base.asCol().props == null and
            !base.asCol().is_frozen and
            !base.asCol().is_sealed and
            base.asCol().class_id == null)
        {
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

        if (out.items.len <= 256) {
            return String.copy(out.items);
        } else {
            return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
        }
    }
};
