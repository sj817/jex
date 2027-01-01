// URLPattern regex-like component matching helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const UrlPatternOps = _zls.UrlPatternOps;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlPatternMatch = struct {
    const Capture = UrlPatternOps.Capture;
    const GroupSpec = UrlPatternOps.GroupSpec;
    const isIdent = UrlPatternOps.isIdent;
    fn matchEsc(esc: u8, ch: u8) bool {
        const sp = ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == 0x0b or ch == 0x0c;
        const word = std.ascii.isAlphabetic(ch) or (ch >= '0' and ch <= '9') or ch == '_';
        return switch (esc) {
            'd' => ch >= '0' and ch <= '9',
            'D' => !(ch >= '0' and ch <= '9'),
            'w' => word,
            'W' => !word,
            's' => sp,
            'S' => !sp,
            else => ch == esc,
        };
    }

    fn matchAtom(re: []const u8, pos: usize, ch: u8, end_out: *usize) bool {
        if (re[pos] == '\\' and pos + 1 < re.len) {
            end_out.* = pos + 2;
            return matchEsc(re[pos + 1], ch);
        }

        if (re[pos] == '[') {
            var cl = pos + 1;
            while (cl < re.len and re[cl] != ']') : (cl += 1) {
                if (re[cl] == '\\' and cl + 1 < re.len) cl += 1;
            }

            if (cl < re.len) {
                end_out.* = cl + 1;
                const cls = re[pos + 1 .. cl];
                const neg = cls.len > 0 and cls[0] == '^';
                var i: usize = if (neg) 1 else 0;
                var hit = false;
                while (i < cls.len) {
                    if (cls[i] == '\\' and i + 1 < cls.len) {
                        hit = hit or matchEsc(cls[i + 1], ch);
                        i += 2;
                    } else if (i + 2 < cls.len and cls[i + 1] == '-') {
                        hit = hit or (ch >= cls[i] and ch <= cls[i + 2]);
                        i += 3;
                    } else {
                        hit = hit or (ch == cls[i]);
                        i += 1;
                    }
                }

                return if (neg) !hit else hit;
            }
        }

        end_out.* = pos + 1;
        return re[pos] == '.' or ch == re[pos];
    }

    fn findClose(s: []const u8, open_pos: usize) ?usize {
        var d: usize = 1;
        var i = open_pos + 1;
        while (i < s.len) : (i += 1) {
            if (s[i] == '\\' and i + 1 < s.len)
                i += 1
            else if (s[i] == '(')
                d += 1
            else if (s[i] == ')') {
                d -= 1;
                if (d == 0) return i;
            }
        }

        return null;
    }

    fn parseQuant(re: []const u8, pos: usize) struct { next: usize, min: usize, max: usize } {
        const inf = std.math.maxInt(usize);
        if (pos >= re.len) return .{ .next = pos, .min = 1, .max = 1 };
        switch (re[pos]) {
            '?' => return .{ .next = pos + 1, .min = 0, .max = 1 },
            '*' => return .{ .next = pos + 1, .min = 0, .max = inf },
            '+' => return .{ .next = pos + 1, .min = 1, .max = inf },
            '{' => if (std.mem.indexOfScalar(u8, re[pos + 1 ..], '}')) |rel| {
                const b = re[pos + 1 .. pos + 1 + rel];
                if (std.mem.indexOfScalar(u8, b, ',')) |cm| {
                    const lo = std.fmt.parseInt(usize, b[0..cm], 10) catch return .{
                        .next = pos,
                        .min = 1,
                        .max = 1,
                    };
                    const hi = if (cm + 1 == b.len)
                        inf
                    else
                        (std.fmt.parseInt(usize, b[cm + 1 ..], 10) catch return .{
                            .next = pos,
                            .min = 1,
                            .max = 1,
                        });
                    return .{ .next = pos + rel + 2, .min = lo, .max = hi };
                }

                const ex = std.fmt.parseInt(usize, b, 10) catch return .{ .next = pos, .min = 1, .max = 1 };
                return .{ .next = pos + rel + 2, .min = ex, .max = ex };
            },
            else => {},
        }

        return .{ .next = pos, .min = 1, .max = 1 };
    }

    fn matchRegexSeq(re: []const u8, rpos: usize, text: []const u8, tpos: usize, depth: usize) bool {
        if (depth > 64) return false;
        if (rpos == re.len) return tpos == text.len;
        if (re[rpos] == '(') {
            if (findClose(re, rpos)) |cl| {
                const sub = if (cl > rpos + 2 and re[rpos + 1] == '?' and re[rpos + 2] == ':')
                    re[rpos + 3 .. cl]
                else
                    re[rpos + 1 .. cl];
                const q = parseQuant(re, cl + 1);
                if (q.min == 0 and matchRegexSeq(re, q.next, text, tpos, depth + 1)) {
                    return true;
                }

                var end = text.len;
                while (true) {
                    if (matchRegexAlt(sub, text[tpos..end], depth + 1) and
                        matchRegexSeq(re, q.next, text, end, depth + 1))
                    {
                        return true;
                    }

                    if (end == tpos) break;
                    end -= 1;
                }

                return false;
            }
        }

        var atom_end: usize = rpos + 1;
        _ = matchAtom(re, rpos, 0, &atom_end);
        const q = parseQuant(re, atom_end);
        var max_m: usize = 0;
        var tmp: usize = 0;
        while (max_m < q.max and tpos + max_m < text.len and
            matchAtom(re, rpos, text[tpos + max_m], &tmp)) max_m += 1;
        var k = max_m;
        while (k >= q.min) : (k -= 1) {
            if (matchRegexSeq(re, q.next, text, tpos + k, depth + 1)) return true;
            if (k == 0) break;
        }

        return false;
    }

    fn matchRegexAlt(re: []const u8, text: []const u8, depth: usize) bool {
        var pd: usize = 0;
        var cls = false;
        var start: usize = 0;
        var i: usize = 0;
        while (i <= re.len) : (i += 1) {
            if (i < re.len) {
                if (re[i] == '\\' and i + 1 < re.len)
                    i += 1
                else if (cls) {
                    if (re[i] == ']') cls = false;
                } else if (re[i] == '[')
                    cls = true
                else if (re[i] == '(')
                    pd += 1
                else if (re[i] == ')' and pd > 0)
                    pd -= 1
                else if (pd == 0 and re[i] == '|') {
                    if (matchRegexSeq(re[start..i], 0, text, 0, depth + 1)) return true;
                    start = i + 1;
                }
            } else if (matchRegexSeq(re[start..i], 0, text, 0, depth + 1)) return true;
        }

        return false;
    }

    fn takeMod(pat: []const u8, j: *usize) u8 {
        if (j.* >= pat.len) return 0;
        const c = pat[j.*];
        if (c == '?' or c == '*' or c == '+') {
            j.* += 1;
            return c;
        }

        return 0;
    }

    fn parseGroupAt(pat: []const u8, pi: usize) ?GroupSpec {
        if (pi >= pat.len) return null;
        if (pat[pi] == ':' and pi + 1 < pat.len and isIdent(pat[pi + 1])) {
            var j = pi + 1;
            while (j < pat.len and isIdent(pat[j])) j += 1;
            const name_end = j;
            var re_body: []const u8 = "";
            var has_re = false;
            if (j < pat.len and pat[j] == '(') {
                if (findClose(pat, j)) |cl| {
                    re_body = pat[j + 1 .. cl];
                    has_re = true;
                    j = cl + 1;
                }
            }

            return .{
                .name = pat[pi + 1 .. name_end],
                .re = re_body,
                .has_re = has_re,
                .mod = takeMod(pat, &j),
                .next = j,
                .inc_num = false,
            };
        }

        if (pat[pi] == '(') {
            if (findClose(pat, pi)) |cl| {
                var j = cl + 1;
                return .{
                    .name = "",
                    .re = pat[pi + 1 .. cl],
                    .has_re = true,
                    .mod = takeMod(pat, &j),
                    .next = j,
                    .inc_num = true,
                };
            }
        }

        return null;
    }

    fn matchGroup(
        pat: []const u8,
        g: GroupSpec,
        pref: []const u8,
        input: []const u8,
        pos: usize,
        sep: u8,
        n_idx: usize,
        caps: *std.ArrayList(Capture),
    ) bool {
        const saved = caps.items.len;
        const next_n = n_idx + @intFromBool(g.inc_num);
        if (std.mem.startsWith(u8, input[pos..], pref)) {
            const vs = pos + pref.len;
            const span = g.has_re or g.mod == '+' or g.mod == '*';
            const max_e = if (!span and sep != 0)
                (if (std.mem.indexOfScalar(u8, input[vs..], sep)) |rel|
                    vs + rel
                else
                    input.len)
            else
                input.len;
            const min_e: usize = if (g.has_re) vs else vs + 1;
            if (max_e >= min_e) {
                var end = max_e;
                while (end >= min_e) : (end -= 1) {
                    if (!g.has_re or matchRegexAlt(g.re, input[vs..end], 0)) {
                        caps.items.len = saved;
                        caps.append(allocator, .{
                            .name = g.name,
                            .num_idx = n_idx,
                            .val = input[vs..end],
                        }) catch @panic("out of memory");
                        if (matchPat(pat, g.next, input, end, sep, next_n, caps)) return true;
                    }

                    if (end == min_e) break;
                }
            }
        }

        if (g.mod == '?' or g.mod == '*') {
            caps.items.len = saved;
            caps.append(allocator, .{
                .name = g.name,
                .num_idx = n_idx,
                .val = null,
            }) catch @panic("out of memory");
            if (matchPat(pat, g.next, input, pos, sep, next_n, caps)) return true;
        }

        caps.items.len = saved;
        return false;
    }

    fn matchPat(
        pat: []const u8,
        pi: usize,
        input: []const u8,
        pos: usize,
        sep: u8,
        n_idx: usize,
        caps: *std.ArrayList(Capture),
    ) bool {
        if (pi == pat.len) return pos == input.len;
        const c = pat[pi];
        if (c == '\\' and pi + 1 < pat.len) {
            return pos < input.len and input[pos] == pat[pi + 1] and
                matchPat(pat, pi + 2, input, pos + 1, sep, n_idx, caps);
        }

        if (c == '*') {
            const saved = caps.items.len;
            var end = input.len;
            while (true) {
                caps.items.len = saved;
                caps.append(allocator, .{
                    .name = "",
                    .num_idx = n_idx,
                    .val = input[pos..end],
                }) catch @panic("out of memory");
                if (matchPat(pat, pi + 1, input, end, sep, n_idx + 1, caps)) return true;
                if (end == pos) break;
                end -= 1;
            }

            caps.items.len = saved;
            return false;
        }

        if (sep != 0 and c == sep) {
            if (parseGroupAt(pat, pi + 1)) |g| {
                if (g.mod == '?' or g.mod == '*') {
                    return matchGroup(pat, g, pat[pi .. pi + 1], input, pos, sep, n_idx, caps);
                }
            }
        }

        if (parseGroupAt(pat, pi)) |g| return matchGroup(pat, g, "", input, pos, sep, n_idx, caps);
        return pos < input.len and input[pos] == c and
            matchPat(pat, pi + 1, input, pos + 1, sep, n_idx, caps);
    }

    fn matchComponent(pattern: []const u8, input: []const u8, sep: u8, groups_out: *V) bool {
        var caps: std.ArrayList(Capture) = .empty;
        defer caps.deinit(allocator);
        if (!matchPat(pattern, 0, input, 0, sep, 0, &caps)) return false;
        var pack: Pack = .{};
        defer pack.free();
        for (caps.items) |cap| {
            var nbuf: [24]u8 = undefined;
            const k_v = if (cap.name.len > 0)
                RtHelpers.makeStr(cap.name)
            else
                RtHelpers.makeStr(std.fmt.bufPrint(&nbuf, "{d}", .{cap.num_idx}) catch unreachable);
            pack.field(k_v, if (cap.val) |s| RtHelpers.makeStr(s) else .undef);
        }

        groups_out.* = Collection.make(false, pack.values.items);
        return true;
    }
};
// @jex-rt:end
