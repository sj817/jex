// Anchored schema micro-pattern parsers (lit union, ASCII class, class+) for RegexPrefilter.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const RegexPrefilter = _zls.RegexPrefilter;
// @jex-zls:end

pub const RegexPrefilterParse = struct {
    const Prefilter = RegexPrefilter.Prefilter;
    const setBit = RegexPrefilter.setBit;
    const max_lit_branches = RegexPrefilter.max_lit_branches;
    const max_lit_len = RegexPrefilter.max_lit_len;

    fn isMetaChar(c: u8) bool {
        return switch (c) {
            '^', '$', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '.', '\\' => true,
            else => false,
        };
    }

    fn tryParseLitUnion(pat: []const u8, pf: *Prefilter) bool {
        if (pat.len < 4 or pat[0] != '^' or pat[pat.len - 1] != '$') return false;
        var inner = pat[1 .. pat.len - 1];
        if (inner.len >= 3 and std.mem.startsWith(u8, inner, "(?:") and inner[inner.len - 1] == ')') {
            inner = inner[3 .. inner.len - 1];
        } else {
            return false;
        }

        var count: u8 = 0;
        var has_empty = false;
        var start: usize = 0;
        var i: usize = 0;
        while (true) {
            if (i == inner.len or inner[i] == '|') {
                const seg = inner[start..i];
                if (seg.len == 0) {
                    has_empty = true;
                } else {
                    if (seg.len > max_lit_len or count >= max_lit_branches) return false;
                    @memcpy(pf.lits[count][0..seg.len], seg);
                    pf.lit_lens[count] = @intCast(seg.len);
                    count += 1;
                }

                if (i == inner.len) break;
                start = i + 1;
                i += 1;
                continue;
            }

            const c = inner[i];
            if (c >= 128 or isMetaChar(c)) return false;
            i += 1;
        }

        if (count == 0) return false;
        pf.kind = .lit_union;
        pf.lit_count = count;
        pf.lit_allows_empty = has_empty;
        return true;
    }

    fn parseSimpleAsciiClass(pat: []const u8, pos: *usize, out_bm: *[4]u64) bool {
        var i = pos.*;
        if (i >= pat.len or pat[i] != '[') return false;
        i += 1;
        if (i >= pat.len or pat[i] == '^') return false;
        var bm: [4]u64 = .{ 0, 0, 0, 0 };
        var count: usize = 0;
        while (i < pat.len and pat[i] != ']') {
            var lo: u8 = 0;
            if (pat[i] == '\\') {
                i += 1;
                if (i >= pat.len) return false;
                const esc = pat[i];
                if (esc == 'd') {
                    var d: u8 = '0';
                    while (d <= '9') : (d += 1) setBit(&bm, d);
                    count += 10;
                    i += 1;
                    continue;
                }

                if (esc == '-' or esc == ']' or esc == '\\') {
                    lo = esc;
                } else {
                    return false;
                }

                i += 1;
            } else {
                if (pat[i] >= 128) return false;
                lo = pat[i];
                i += 1;
            }

            if (i + 1 < pat.len and pat[i] == '-' and pat[i + 1] != ']') {
                i += 1;
                var hi: u8 = 0;
                if (pat[i] == '\\') {
                    i += 1;
                    if (i >= pat.len) return false;
                    const esc = pat[i];
                    if (esc == '-' or esc == ']' or esc == '\\') {
                        hi = esc;
                    } else {
                        return false;
                    }

                    i += 1;
                } else {
                    if (pat[i] >= 128) return false;
                    hi = pat[i];
                    i += 1;
                }

                if (hi < lo) return false;
                var ch: u16 = lo;
                while (ch <= hi) : (ch += 1) {
                    setBit(&bm, @intCast(ch));
                }

                count += 1;
            } else {
                setBit(&bm, lo);
                count += 1;
            }
        }

        if (i >= pat.len or pat[i] != ']' or count == 0) return false;
        out_bm.* = bm;
        pos.* = i + 1;
        return true;
    }

    fn tryParseClassPlus(pat: []const u8, pf: *Prefilter) bool {
        if (pat.len < 5 or pat[0] != '^' or pat[pat.len - 1] != '$') return false;
        var pos: usize = 1;
        var first_bm: [4]u64 = .{ 0, 0, 0, 0 };
        if (parseSimpleAsciiClass(pat, &pos, &first_bm)) {
            if (pos < pat.len and pat[pos] == '+' and pos + 1 == pat.len - 1) {
                pf.kind = .prefix_class_plus;
                pf.prefix_bitmap = .{ 0, 0, 0, 0 };
                pf.body_bitmap = first_bm;
                return true;
            }

            if (pos < pat.len and pat[pos] == '?') {
                pos += 1;
                var body_bm: [4]u64 = .{ 0, 0, 0, 0 };
                if (parseSimpleAsciiClass(pat, &pos, &body_bm)) {
                    if (pos < pat.len and pat[pos] == '+' and pos + 1 == pat.len - 1) {
                        pf.kind = .prefix_class_plus;
                        pf.prefix_bitmap = first_bm;
                        pf.body_bitmap = body_bm;
                        return true;
                    }
                }
            }

            return false;
        }

        pos = 1;
        var plen: u8 = 0;
        var pbytes: [4]u8 = .{ 0, 0, 0, 0 };
        while (pos < pat.len and pat[pos] != '[') {
            const c = pat[pos];
            if (c >= 128 or isMetaChar(c) or plen >= 4) return false;
            pbytes[plen] = c;
            plen += 1;
            pos += 1;
        }

        if (plen == 0) return false;
        var body_bm: [4]u64 = .{ 0, 0, 0, 0 };
        if (!parseSimpleAsciiClass(pat, &pos, &body_bm)) return false;
        if (pos >= pat.len or pat[pos] != '+' or pos + 1 != pat.len - 1) return false;
        pf.kind = .exact_prefix_class_plus;
        pf.prefix_len = plen;
        pf.prefix_bytes = pbytes;
        pf.body_bitmap = body_bm;
        return true;
    }
};
