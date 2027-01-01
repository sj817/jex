// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const StringCasePad = _zls.StringCasePad;
const V = _zls.V;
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

    inline fn sliceValue(comptime T: type, base: V, sub: []const T) V {
        if (T != u8) return Builtins.fromUnits(sub);
        const bs = base.asStr();
        return if (String.isAsciiKnown(bs)) String.sliceAscii(bs, sub) else String.sliceOf(bs, sub);
    }

    const ws_mask: u64 = (@as(u64, 1) << 0x09) | (@as(u64, 1) << 0x0A) | (@as(u64, 1) << 0x0B) | (@as(u64, 1) << 0x0C) | (@as(u64, 1) << 0x0D) | (@as(u64, 1) << 0x20);

    inline fn isAsciiWs(b: u8) bool {
        return b < 64 and ((ws_mask >> @intCast(b)) & 1) != 0;
    }

    fn asciiReplace(base: V, bytes: []const u8, first: V, second: V, all: bool) ?V {
        if (comptime feat.regex) {
            if (first.isCol() and first.asCol().kind == .regexp) {
                return null;
            }
        }

        if (second.isCall()) return null;
        var sbuf: [64]u8 = undefined;
        const needle = Builtins.asText(first, &sbuf);
        var rbuf: [64]u8 = undefined;
        const rep = Builtins.asText(second, &rbuf);
        if (!(if (first.isStr()) String.isAscii(first.asStr()) else Builtins.isAscii(needle)) or std.mem.indexOfScalar(u8, rep, '$') != null) {
            return null;
        }

        if (needle.len == 0) {
            return if (!all) String.concat(rep, bytes) else null;
        }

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
        return if (out.items.len <= 256) String.copy(out.items) else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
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
            return if (start == 0 and count == data.len) base.read() else sliceValue(u8, base, data[start..][0..count]);
        }

        if (comptime eq(u8, name, "at")) {
            const i = Builtins.at(first, data.len) orelse return V.undef;
            return if (T == u8) V.mk(V.TAG_CHAR1_STR, data[i]) else Builtins.fromUnits(data[i..][0..1]);
        }

        if (comptime eq(u8, name, "charAt") or eq(u8, name, "charCodeAt") or (T == u8 and eq(u8, name, "codePointAt"))) {
            const n = Builtins.integer(first);
            if (n < 0 or n >= @as(f64, @floatFromInt(data.len)))
                return if (comptime eq(u8, name, "charAt")) V.empty_str else if (comptime eq(u8, name, "charCodeAt")) num(Builtins.nan) else V.undef;
            const u = data[@intFromFloat(n)];
            return if (comptime eq(u8, name, "charAt")) (if (T == u8) V.mk(V.TAG_CHAR1_STR, u) else Builtins.fromUnits(&.{u})) else Builtins.size(u);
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
        if (comptime feat.regex) {
            if (search_arg.isCol() and search_arg.asCol().kind == .regexp) {
                return RegexBuiltin.stringReplace(base, s, search_arg.asCol().data.regex.?, Builtins.arg(args, 1), all);
            }
        }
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
            if (!applyReplace(&out, s, base, pos, needle.len, rep_arg, rep_units)) {
                return .undef;
            }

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
            if (comptime eq(u8, name, "matchAll")) {
                return RegexBuiltin.stringMatchAll(base, args);
            }
        }

        if (comptime feat.obj_extra) {
            if (comptime eq(u8, name, "substr")) {
                return NumberFmt.substr(s, args);
            }
        }

        return null;
    }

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

        return if (args.len <= 256) String.copyAscii(out) else String.adopt(out);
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

            if (a >= b) return V.empty_str;

            if (a == 0 and b == data.len) return base.read();

            return String.sliceAscii(base.asStr(), data[a..b]);
        }

        return if (has_end) Builtins.method("slice", base.read(), &.{ if (own_s) start_v else start_v.read(), if (own_e) end_v else end_v.read() }) else Builtins.method("slice", base.read(), &.{if (own_s) start_v else start_v.read()});
    }

    inline fn indexOfFast(base: V, needle_v: V, pos_v: V, comptime has_pos: bool, comptime own_n: bool, comptime own_p: bool) V {
        if (comptime !has_pos) {
            if (needle_v.fastAsciiLen()) |nl| {
                if (nl == 1 and base.fastAsciiLen() != null) {
                    const target = needle_v.asStr().bytes[0];
                    if (comptime own_n) needle_v.drop();
                    return if (std.mem.indexOfScalar(u8, base.asStr().bytes, target)) |idx| num(@floatFromInt(idx)) else num(-1.0);
                }
            }
        }

        if ((!has_pos or pos_v.isUndef()) and base.isStr() and needle_v.isStr()) {
            const nb = needle_v.asStr().bytes;
            if (nb.len == 1 and nb[0] < 0x80 and String.isAscii(base.asStr())) {
                const target = nb[0];
                if (own_n) needle_v.drop();
                return if (std.mem.indexOfScalar(u8, base.asStr().bytes, target)) |idx| num(@floatFromInt(idx)) else num(-1.0);
            }
        }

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

    pub fn charAtFast(base: V, idx_v: V) V {
        if (base.isStr()) {
            const bs = base.asStr();
            const n = if (idx_v.isNum()) (if (std.math.isNan(idx_v.asNum())) 0.0 else @trunc(idx_v.asNum())) else if (idx_v.isUndef()) 0.0 else Builtins.integer(idx_v);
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

        return if (out.items.len <= 256) String.copy(out.items) else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    const changeCase = StringCasePad.changeCase;

    const changeCaseSlow = StringCasePad.changeCaseSlow;

    const concat = StringCasePad.concat;

    const fastFindPos = StringCasePad.fastFindPos;

    const lastIndexLimit = StringCasePad.lastIndexLimit;

    const pad = StringCasePad.pad;

    const repeat = StringCasePad.repeat;

    const searchUtf8NoPos = StringCasePad.searchUtf8NoPos;

    const splitImpl = StringCasePad.splitImpl;

    const splitSeq = StringCasePad.splitSeq;

    const splitUtf8 = StringCasePad.splitUtf8;

    const trimUtf8 = StringCasePad.trimUtf8;

    const utf8WsLenAt = StringCasePad.utf8WsLenAt;

    const utf8WsLenEnd = StringCasePad.utf8WsLenEnd;
    const searchImpl = StringCasePad.searchImpl;
};
