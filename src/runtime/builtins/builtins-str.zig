// Builtins regex call and UTF-16/UTF-8 string dispatch helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const jex_re_aot_dispatch = _zls.jex_re_aot_dispatch;
const Builtins = _zls.Builtins;
const BuiltinsMath = _zls.BuiltinsMath;
const Collection = _zls.Collection;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexCache = _zls.RegexCache;
const RegexStrMethods = _zls.RegexStrMethods;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const BuiltinsStr = struct {
    const arg = Builtins.arg;
    const call = Builtins.call;
    const eq = Builtins.eq;
    const release = Builtins.release;
    const size = Builtins.size;
    const integer = BuiltinsMath.integer;

    fn regexCall(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.regex) return null;
        if (comptime eq(u8, name, "regex_new")) return RegexBuiltin.create(args, true);
        if (comptime eq(u8, name, "regex_call")) return RegexBuiltin.create(args, false);
        if (comptime eq(u8, name, "regex_lit_test")) return RegexCache.litTest(args);
        if (comptime eq(u8, name, "regex_lit_exec")) return RegexCache.litExec(args);
        if (comptime eq(u8, name, "regex_lit_search")) return RegexCache.litSearch(args);
        if (comptime eq(u8, name, "regex_lit_replace")) return RegexCache.litReplace(args);
        if (comptime eq(u8, name, "regex_lit_split")) return RegexCache.litSplit(args);

        if (comptime eq(u8, name, "regex_aot_test")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res != .fallback_utf8) {
                    release(args);
                    return boolean(res == .matched);
                }
            }

            return RegexCache.litTest(args[1..]);
        }

        if (comptime eq(u8, name, "regex_aot_search")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res != .fallback_utf8) {
                    release(args);
                    return if (res == .matched)
                        size(@intCast(caps[0]))
                    else
                        num(-1);
                }
            }

            return RegexCache.litSearch(args[1..]);
        }

        if (comptime eq(u8, name, "regex_aot_exec")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = @splat(-2);
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res == .missed) {
                    release(args);
                    return V.nil;
                }

                if (res == .matched and caps[0] >= 0 and caps[1] >= caps[0]) {
                    var n_groups: usize = 0;
                    while (n_groups < 15 and caps[(1 + n_groups) * 2] != -2) : (n_groups += 1) {}
                    const in_v = args[3];
                    const s = in_v.asStr();
                    Collection.next_id += 1;
                    const col = Collection.create(.array, 1 + n_groups, Collection.next_id);
                    const s0: usize = @intCast(caps[0]);
                    const e0: usize = @intCast(caps[1]);
                    col.items[0] = if (s0 == 0 and e0 == s.bytes.len)
                        in_v.read()
                    else
                        String.sliceOf(s, s.bytes[s0..e0]);
                    var gi: usize = 0;
                    while (gi < n_groups) : (gi += 1) {
                        const cs = caps[(1 + gi) * 2];
                        const ce = caps[(1 + gi) * 2 + 1];
                        col.items[1 + gi] = if (cs >= 0 and ce >= cs)
                            String.sliceOf(s, s.bytes[@intCast(cs)..@intCast(ce)])
                        else
                            .undef;
                    }

                    const ex = col.ensureArrayExtras();
                    ex.match_index = s0;
                    ex.match_input = in_v.read();
                    ex.match_groups = null;
                    release(args);
                    return V.makeCol(col);
                }
            }

            return RegexCache.litExec(args[1..]);
        }

        if (comptime eq(u8, name, "regex_aot_replace")) {
            if (args.len >= 6 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                const req_g = args[5].isBool() and args[5].asBool();
                if (!req_g or (args[2].isStr() and std.mem.indexOfScalar(
                    u8,
                    args[2].asStr().bytes,
                    'g',
                ) != null)) {
                    var caps: [32]isize = undefined;
                    const rid: usize = @intFromFloat(args[0].asNum());
                    if (jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps) == .missed) {
                        const out_v = args[3].read();
                        release(args);
                        return out_v;
                    }
                }
            }

            return RegexCache.litReplace(args[1..]);
        }

        if (comptime eq(u8, name, "regex_aot_split")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                if (jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps) == .missed) {
                    const raw_lim = if (args.len < 5 or args[4].isUndef())
                        4294967295.0
                    else
                        integer(args[4]);
                    const lim: usize = if (std.math.isFinite(raw_lim))
                        @intFromFloat(@mod(raw_lim, 4294967296.0))
                    else
                        0;
                    if (lim == 0) {
                        release(args);
                        return Collection.make(true, &.{});
                    }

                    const item = args[3].read();
                    release(args);
                    return Collection.make(true, &.{item});
                }
            }

            return RegexCache.litSplit(args[1..]);
        }

        return null;
    }

    fn isAscii(bytes: []const u8) bool {
        var i: usize = 0;
        while (i + 8 <= bytes.len) : (i += 8) if ((std.mem.readInt(
            u64,
            bytes[i..][0..8],
            .little,
        ) & 0x8080808080808080) != 0) return false;
        while (i < bytes.len) : (i += 1) if (bytes[i] >= 0x80) return false;
        return true;
    }

    fn units(bytes: []const u8) []u16 {
        return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail("invalid UTF-8");
    }

    fn fromUnits(s: []const u16) V {
        if (s.len == 0) return V.empty_str;
        if (s.len == 1 and s[0] < 128) return V.mk(V.TAG_CHAR1_STR, s[0]);
        return String.adopt(std.unicode.utf16LeToUtf8Alloc(
            allocator,
            s,
        ) catch fail("isolated UTF-16 surrogate"));
    }

    fn stringProperty(s_val: String, key: []const u8) V {
        const bytes = s_val.bytes;
        if (eq(u8, key, "length")) {
            return size(String.utf16Len(s_val));
        }

        if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef;
        for (key) |c| if (c < '0' or c > '9') return .undef;
        const i = std.fmt.parseInt(usize, key, 10) catch return .undef;
        if (String.isAscii(s_val)) {
            return if (i < bytes.len)
                V.mk(V.TAG_CHAR1_STR, bytes[i])
            else
                .undef;
        }

        const s = units(bytes);
        defer allocator.free(s);

        return if (i < s.len)
            fromUnits(s[i..][0..1])
        else
            .undef;
    }

    fn stringUtf16(comptime name: []const u8, base: V, bytes: []const u8, args: []const V) V {
        const s = units(bytes);
        defer allocator.free(s);

        if (comptime @hasDecl(StringExtra, "unitMethod")) {
            if (StringExtra.unitMethod(u16, name, base, s, args)) |res| return res;
        }
        if (comptime @hasDecl(StringExtra, "method")) {
            if (StringExtra.method(name, base, s, args)) |res| return res;
        }
        fail("unsupported string method: " ++ name);
    }

    fn string(comptime name: []const u8, base: V, args: []const V) V {
        const bytes = base.asStr().bytes;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "valueOf") or eq(u8, name, "toWellFormed")) {
            return base.read();
        }

        if (comptime eq(u8, name, "isWellFormed")) return boolean(true);
        if (comptime eq(u8, name, "repeat") and @hasDecl(StringExtra, "repeat")) {
            return StringExtra.repeat(base, args);
        }
        if (comptime eq(u8, name, "concat") and @hasDecl(StringExtra, "concat")) {
            return StringExtra.concat(base, args);
        }
        if (comptime @hasDecl(StringExtra, "changeCase") and
            (eq(u8, name, "toLowerCase") or eq(u8, name, "toUpperCase") or
                eq(u8, name, "toLocaleLowerCase") or eq(u8, name, "toLocaleUpperCase")))
        {
            return StringExtra.changeCase(
                base,
                comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toLocaleLowerCase"),
            );
        }

        if (comptime @hasDecl(StringExtra, "trimUtf8") and
            (eq(u8, name, "trim") or eq(u8, name, "trimStart") or
                eq(u8, name, "trimLeft") or eq(u8, name, "trimEnd") or eq(u8, name, "trimRight")))
        {
            return StringExtra.trimUtf8(name, base);
        }

        if (comptime @hasDecl(StringExtra, "searchUtf8NoPos") and
            (eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes")))
        {
            if (args.len <= 1 or args[1].isUndef()) {
                return StringExtra.searchUtf8NoPos(name, bytes, arg(args, 0));
            }
        }

        if (comptime eq(u8, name, "split") and @hasDecl(StringExtra, "splitUtf8")) {
            if (StringExtra.splitUtf8(base, arg(args, 0), arg(args, 1))) |res| return res;
        }

        if (comptime eq(u8, name, "charCodeAt")) {
            const n = integer(arg(args, 0));
            if (n < 0 or !std.math.isFinite(n) or n >= @as(
                f64,
                @floatFromInt(bytes.len),
            )) return num(Builtins.nan);
            return if (String.charCodeAtUsize(base.asStr(), @intFromFloat(n))) |cu|
                size(cu)
            else
                num(Builtins.nan);
        }

        if (comptime eq(u8, name, "codePointAt")) {
            const n = integer(arg(args, 0));
            if (n < 0 or !std.math.isFinite(n) or n >= @as(f64, @floatFromInt(bytes.len))) return .undef;
            return if (String.codePointAtUsize(base.asStr(), @intFromFloat(n))) |cp|
                size(cp)
            else
                .undef;
        }

        if (String.isAscii(base.asStr())) {
            if (comptime feat.regex) {
                if (args.len >= 1) {
                    if (RegexStrMethods.tryAsciiRegexMethod(name, base, bytes, args)) |res| {
                        return res;
                    }
                }
            }

            if (comptime @hasDecl(StringExtra, "unitMethod")) {
                if (StringExtra.unitMethod(u8, name, base, bytes, args)) |res| return res;
            }
        }

        return @call(.never_inline, stringUtf16, .{ name, base, bytes, args });
    }
};
