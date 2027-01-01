// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const StringCasePad = _zls.StringCasePad;
const StringExtraFast = _zls.StringExtraFast;
const V = _zls.V;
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
        if (String.isAsciiKnown(bs)) {
            return String.sliceAscii(bs, sub);
        } else {
            return String.sliceOf(bs, sub);
        }
    }

    const ws_mask: u64 = (@as(u64, 1) << 0x09) | (@as(u64, 1) << 0x0A) |
        (@as(u64, 1) << 0x0B) | (@as(u64, 1) << 0x0C) |
        (@as(u64, 1) << 0x0D) | (@as(u64, 1) << 0x20);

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
        const needle_ascii = if (first.isStr())
            String.isAscii(first.asStr())
        else
            Builtins.isAscii(needle);
        if (!needle_ascii or
            std.mem.indexOfScalar(u8, rep, '$') != null)
        {
            return null;
        }

        if (needle.len == 0) {
            if (!all) {
                return String.concat(rep, bytes);
            } else {
                return null;
            }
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
        if (out.items.len <= 256) {
            return String.copy(out.items);
        } else {
            return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
        }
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
            if (a == 0 and b == data.len) {
                return base.read();
            } else {
                return sliceValue(T, base, data[a..b]);
            }
        }

        if (comptime feat.obj_extra and T == u8 and eq(u8, name, "substr")) {
            const limit: f64 = @floatFromInt(data.len);
            const raw_s =
                if (first.isUndef())
                    0.0
                else
                    NumberBuiltin.toNumber(first);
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
            if (start == 0 and count == data.len) {
                return base.read();
            } else {
                return sliceValue(u8, base, data[start..][0..count]);
            }
        }

        if (comptime eq(u8, name, "at")) {
            const i = Builtins.at(first, data.len) orelse return V.undef;
            if (T == u8) {
                return V.mk(V.TAG_CHAR1_STR, data[i]);
            } else {
                return Builtins.fromUnits(data[i..][0..1]);
            }
        }

        if (comptime eq(u8, name, "charAt") or
            eq(u8, name, "charCodeAt") or
            (T == u8 and eq(u8, name, "codePointAt")))
        {
            const n = Builtins.integer(first);
            if (n < 0 or n >= @as(f64, @floatFromInt(data.len))) {
                if (comptime eq(u8, name, "charAt")) return V.empty_str;
                if (comptime eq(u8, name, "charCodeAt")) return num(Builtins.nan);
                return V.undef;
            }
            const u = data[@intFromFloat(n)];
            if (comptime eq(u8, name, "charAt")) {
                if (T == u8) return V.mk(V.TAG_CHAR1_STR, u);
                return Builtins.fromUnits(&.{u});
            } else {
                return Builtins.size(u);
            }
        }

        if (comptime eq(u8, name, "split")) return splitImpl(T, base, data, first, second);
        if (comptime T == u8 and (eq(u8, name, "replace") or eq(u8, name, "replaceAll")))
            return asciiReplace(base, data, first, second, comptime eq(u8, name, "replaceAll"));
        if (comptime eq(u8, name, "startsWith") or
            eq(u8, name, "endsWith") or
            eq(u8, name, "includes") or
            eq(u8, name, "indexOf") or
            eq(u8, name, "lastIndexOf"))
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

    fn appendSubstitution(
        out: *std.ArrayList(u16),
        s: []const u16,
        pos: usize,
        match_len: usize,
        rep: []const u16,
    ) void {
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

    fn applyReplace(
        out: *std.ArrayList(u16),
        s: []const u16,
        orig: V,
        pos: usize,
        match_len: usize,
        rep_arg: V,
        rep_units: ?[]const u16,
    ) bool {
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
                return RegexBuiltin.stringReplace(
                    base,
                    s,
                    search_arg.asCol().data.regex.?,
                    Builtins.arg(args, 1),
                    all,
                );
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

    const fromCharCode = StringExtraFast.fromCharCode;
    const sliceFast = StringExtraFast.sliceFast;
    const indexOfFast = StringExtraFast.indexOfFast;
    pub const charAtFast = StringExtraFast.charAtFast;
    pub const atFast = StringExtraFast.atFast;
    const trimFast = StringExtraFast.trimFast;
    const caseFast = StringExtraFast.caseFast;
    const strBoolFast = StringExtraFast.strBoolFast;
    const popFast = StringExtraFast.popFast;
    const fromCodePoint = StringExtraFast.fromCodePoint;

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
