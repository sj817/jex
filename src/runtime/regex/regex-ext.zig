// ES2024 v-mode (unicodeSets) character class expression parser and NFA bytecode emitter.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const RegexExt = _zls.RegexExt;
const RegexFlags = _zls.RegexFlags;
const RegexParser = _zls.RegexParser;
const RegexProps = _zls.RegexProps;
const RegexSet = _zls.RegexSet;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexVClass = struct {
    const ParseErr = RegexParser.ParseErr;

    const VOperand = struct {
        set: RegexSet.ClassSet,
        single_char: ?u32 = null,
    };

    fn isClassSyntaxChar(c: u16) bool {
        return switch (c) {
            '(', ')', '[', ']', '{', '}', '/', '-', '\\', '|' => true,
            else => false,
        };
    }

    fn isDoublePunctChar(c: u16) bool {
        return switch (c) {
            '&', '!', '#', '$', '%', '*', '+', ',', '.', ':' => true,
            ';', '<', '=', '>', '?', '@', '^', '`', '~' => true,
            else => false,
        };
    }

    fn isEscapableInVClass(c: u16) bool {
        return isClassSyntaxChar(c) or isDoublePunctChar(c);
    }

    fn parseVChar(pat: []const u16, pos: *usize) ParseErr!u32 {
        if (pos.* >= pat.len) return error.InvalidPattern;
        const c = pat[pos.*];
        if (c != '\\') {
            if (isClassSyntaxChar(c)) return error.InvalidPattern;
            if (isDoublePunctChar(c) and pos.* + 1 < pat.len and pat[pos.* + 1] == c) {
                return error.InvalidPattern;
            }

            pos.* += 1;
            const has_lo = pos.* < pat.len and pat[pos.*] >= 0xDC00 and pat[pos.*] <= 0xDFFF;
            if (c >= 0xD800 and c <= 0xDBFF and has_lo) {
                const lo = pat[pos.*];
                pos.* += 1;
                return 0x10000 + ((@as(u32, c - 0xD800) << 10) | @as(u32, lo - 0xDC00));
            }

            return c;
        }

        pos.* += 1;
        if (pos.* >= pat.len) return error.InvalidPattern;
        const esc = pat[pos.*];
        pos.* += 1;
        switch (esc) {
            'b' => return 0x08,
            'f' => return 0x0C,
            'n' => return '\n',
            'r' => return '\r',
            't' => return '\t',
            'v' => return 0x0B,
            '0' => {
                if (pos.* < pat.len and pat[pos.*] >= '0' and pat[pos.*] <= '9') {
                    return error.InvalidPattern;
                }

                return 0;
            },
            'c' => {
                if (pos.* >= pat.len) return error.InvalidPattern;
                const ch = pat[pos.*];
                if (!((ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z'))) {
                    return error.InvalidPattern;
                }

                pos.* += 1;
                return ch % 32;
            },
            'x' => return RegexExt.parseHex(pat, pos, 2) orelse return error.InvalidPattern,
            'u' => {
                if (pos.* < pat.len and pat[pos.*] == '{') {
                    return try RegexExt.parseBracedUnicode(pat, pos);
                }

                const hi = RegexExt.parseHex(pat, pos, 4) orelse return error.InvalidPattern;
                const has_u = pos.* + 6 <= pat.len and pat[pos.*] == '\\' and pat[pos.* + 1] == 'u';
                if (hi >= 0xD800 and hi <= 0xDBFF and has_u) {
                    const saved = pos.*;
                    pos.* += 2;
                    if (RegexExt.parseHex(pat, pos, 4)) |lo| {
                        if (lo >= 0xDC00 and lo <= 0xDFFF) {
                            return 0x10000 + ((@as(u32, hi - 0xD800) << 10) | @as(u32, lo - 0xDC00));
                        }
                    }

                    pos.* = saved;
                }

                return hi;
            },
            else => {
                if (!isEscapableInVClass(esc)) return error.InvalidPattern;
                return esc;
            },
        }
    }

    fn parseVStringDisj(pat: []const u16, pos: *usize, ignore_case: bool) ParseErr!RegexSet.ClassSet {
        if (pos.* >= pat.len or pat[pos.*] != '{') return error.InvalidPattern;
        pos.* += 1;
        var set: RegexSet.ClassSet = .{};
        errdefer set.deinit();

        var units: std.ArrayList(u16) = .empty;
        defer units.deinit(allocator);

        while (true) {
            units.items.len = 0;
            var cp_count: usize = 0;
            var first_cp: u32 = 0;
            while (pos.* < pat.len and pat[pos.*] != '|' and pat[pos.*] != '}') {
                const cp = try parseVChar(pat, pos);
                if (cp_count == 0) first_cp = cp;
                cp_count += 1;
                if (cp <= 0xFFFF) {
                    units.append(allocator, @intCast(cp)) catch @panic("out of memory");
                } else {
                    const hi_u: u16 = @intCast(((cp - 0x10000) >> 10) + 0xD800);
                    units.append(allocator, hi_u) catch @panic("out of memory");
                    const lo_u: u16 = @intCast(((cp - 0x10000) & 0x3FF) + 0xDC00);
                    units.append(allocator, lo_u) catch @panic("out of memory");
                }
            }

            if (cp_count == 1) {
                set.chars.append(allocator, .{
                    .lo = first_cp,
                    .hi = first_cp,
                }) catch @panic("out of memory");
            } else {
                set.may_contain_strings = true;
                RegexSet.addStrUnique(&set.strings, units.items, ignore_case);
            }

            if (pos.* >= pat.len) return error.InvalidPattern;
            const sep = pat[pos.*];
            pos.* += 1;
            if (sep == '}') break;
            if (sep != '|') return error.InvalidPattern;
        }

        if (ignore_case) {
            RegexSet.caseFoldRanges(&set.chars);
        } else {
            RegexSet.normalizeRanges(&set.chars);
        }

        return set;
    }

    fn parseVProp(
        pat: []const u16,
        pos: *usize,
        negated: bool,
        ignore_case: bool,
    ) ParseErr!RegexSet.ClassSet {
        var buf: [64]u8 = undefined;
        const name = try RegexExt.readPropName(pat, pos, &buf);
        var set: RegexSet.ClassSet = .{};
        errdefer set.deinit();

        if (RegexProps.appendStringProp(name, &set, ignore_case)) {
            if (negated) return error.InvalidPattern;
            if (ignore_case) RegexSet.caseFoldRanges(&set.chars);
            return set;
        }

        if (!RegexProps.appendPropRanges(name, &set.chars)) return error.InvalidPattern;
        if (ignore_case) {
            RegexSet.caseFoldRanges(&set.chars);
        } else {
            RegexSet.normalizeRanges(&set.chars);
        }

        if (negated) try RegexSet.negateInPlace(&set);
        return set;
    }

    fn parseVRangeSet(lo: u32, hi: u32, ignore_case: bool) ParseErr!RegexSet.ClassSet {
        if (lo > hi) return error.InvalidPattern;
        var set: RegexSet.ClassSet = .{};
        set.chars.append(allocator, .{ .lo = lo, .hi = hi }) catch @panic("out of memory");
        if (ignore_case) RegexSet.caseFoldRanges(&set.chars);
        return set;
    }

    fn parseVOperand(pat: []const u16, pos: *usize, flags: RegexFlags, depth: usize) ParseErr!VOperand {
        if (pos.* >= pat.len) return error.InvalidPattern;
        if (pat[pos.*] == '[') {
            pos.* += 1;
            return .{ .set = try parseVClass(pat, pos, flags, depth + 1) };
        }

        if (pat[pos.*] == '\\') {
            if (pos.* + 1 >= pat.len) return error.InvalidPattern;
            const esc = pat[pos.* + 1];
            switch (esc) {
                'd', 'D', 'w', 'W', 's', 'S' => {
                    pos.* += 2;
                    const ranges = RegexSet.shorthandRanges(esc, flags.ignore_case);
                    defer allocator.free(ranges);

                    var set: RegexSet.ClassSet = .{};
                    set.chars.appendSlice(allocator, ranges) catch @panic("out of memory");
                    return .{ .set = set };
                },
                'p', 'P' => {
                    pos.* += 2;
                    return .{ .set = try parseVProp(pat, pos, esc == 'P', flags.ignore_case) };
                },
                'q' => {
                    pos.* += 2;
                    return .{ .set = try parseVStringDisj(pat, pos, flags.ignore_case) };
                },
                else => {},
            }
        }

        const cp = try parseVChar(pat, pos);
        return .{ .set = try parseVRangeSet(cp, cp, flags.ignore_case), .single_char = cp };
    }

    fn isDoubleOp(pat: []const u16, pos: usize, ch: u16) bool {
        return pos + 1 < pat.len and pat[pos] == ch and pat[pos + 1] == ch;
    }

    fn parseVExpr(pat: []const u16, pos: *usize, flags: RegexFlags, depth: usize) ParseErr!RegexSet.ClassSet {
        var acc = try parseVOperand(pat, pos, flags, depth);
        errdefer acc.set.deinit();

        if (isDoubleOp(pat, pos.*, '&')) {
            while (isDoubleOp(pat, pos.*, '&')) {
                if (pos.* + 2 < pat.len and pat[pos.* + 2] == '&') return error.InvalidPattern;
                pos.* += 2;
                var rhs = try parseVOperand(pat, pos, flags, depth);
                defer rhs.set.deinit();

                RegexSet.intersectInto(&acc.set, &rhs.set, flags.ignore_case);
            }

            if (pos.* >= pat.len or pat[pos.*] != ']') return error.InvalidPattern;
            return acc.set;
        }

        if (isDoubleOp(pat, pos.*, '-')) {
            while (isDoubleOp(pat, pos.*, '-')) {
                pos.* += 2;
                var rhs = try parseVOperand(pat, pos, flags, depth);
                defer rhs.set.deinit();

                RegexSet.subtractInto(&acc.set, &rhs.set, flags.ignore_case);
            }

            if (pos.* >= pat.len or pat[pos.*] != ']') return error.InvalidPattern;
            return acc.set;
        }

        if (pos.* < pat.len and pat[pos.*] == '-') {
            const lo = acc.single_char orelse return error.InvalidPattern;
            pos.* += 1;
            const hi = try parseVChar(pat, pos);
            const rset = try parseVRangeSet(lo, hi, flags.ignore_case);
            acc.set.deinit();
            acc.set = rset;
        }

        while (pos.* < pat.len and pat[pos.*] != ']') {
            var item = try parseVOperand(pat, pos, flags, depth);
            defer item.set.deinit();

            if (isDoubleOp(pat, pos.*, '&') or isDoubleOp(pat, pos.*, '-')) {
                return error.InvalidPattern;
            }

            if (pos.* < pat.len and pat[pos.*] == '-') {
                const lo = item.single_char orelse return error.InvalidPattern;
                pos.* += 1;
                const hi = try parseVChar(pat, pos);
                const rset = try parseVRangeSet(lo, hi, flags.ignore_case);
                item.set.deinit();
                item.set = rset;
            }

            RegexSet.unionInto(&acc.set, &item.set, flags.ignore_case);
        }

        return acc.set;
    }

    fn parseVClass(
        pat: []const u16,
        pos: *usize,
        flags: RegexFlags,
        depth: usize,
    ) ParseErr!RegexSet.ClassSet {
        if (depth > 64) return error.InvalidPattern;
        var negated = false;
        if (pos.* < pat.len and pat[pos.*] == '^') {
            negated = true;
            pos.* += 1;
        }

        var set: RegexSet.ClassSet = .{};
        errdefer set.deinit();

        if (pos.* < pat.len and pat[pos.*] != ']') {
            set = try parseVExpr(pat, pos, flags, depth);
        }

        if (pos.* >= pat.len or pat[pos.*] != ']') return error.InvalidPattern;
        pos.* += 1;
        if (negated) try RegexSet.negateInPlace(&set);
        return set;
    }

    fn longerStr(_: void, a: []u16, b: []u16) bool {
        return a.len > b.len;
    }

    fn emitClassSet(p: *RegexParser, set: *RegexSet.ClassSet) void {
        if (set.strings.items.len == 0) {
            const idx = p.classes.items.len;
            p.classes.append(allocator, .{
                .exact = true,
                .ranges = set.chars.toOwnedSlice(allocator) catch @panic("out of memory"),
            }) catch @panic("out of memory");
            set.strings.deinit(allocator);
            _ = p.emit(.{ .class = idx });
            return;
        }

        var non_empty: std.ArrayList([]u16) = .empty;
        defer non_empty.deinit(allocator);

        var has_empty = false;
        for (set.strings.items) |s| {
            if (s.len == 0) {
                has_empty = true;
                allocator.free(s);
            } else non_empty.append(allocator, s) catch @panic("out of memory");
        }

        set.strings.deinit(allocator);
        std.mem.sort([]u16, non_empty.items, {}, longerStr);
        const has_chars = set.chars.items.len > 0;
        const c_n: usize = if (has_chars) 1 else 0;
        const e_n: usize = if (has_empty) 1 else 0;
        const total = non_empty.items.len + c_n + e_n;
        var jmps: std.ArrayList(usize) = .empty;
        defer jmps.deinit(allocator);

        var bi: usize = 0;
        for (non_empty.items) |s| {
            defer allocator.free(s);

            const is_last = bi + 1 == total;
            const sp = if (!is_last)
                p.emit(.{ .split = .{ .a = p.code.items.len + 1, .b = 0 } })
            else
                0;
            if (p.backward) {
                var k = s.len;
                while (k > 0) {
                    k -= 1;
                    _ = p.emit(.{ .char = s[k] });
                }
            } else {
                for (s) |u| _ = p.emit(.{ .char = u });
            }

            if (!is_last) {
                jmps.append(allocator, p.emit(.{ .jmp = 0 })) catch @panic("out of memory");
                p.code.items[sp].split.b = p.code.items.len;
            }

            bi += 1;
        }

        if (has_chars) {
            const is_last = bi + 1 == total;
            const sp = if (!is_last)
                p.emit(.{ .split = .{ .a = p.code.items.len + 1, .b = 0 } })
            else
                0;
            const cls_idx = p.classes.items.len;
            p.classes.append(allocator, .{
                .exact = true,
                .ranges = set.chars.toOwnedSlice(allocator) catch @panic("out of memory"),
            }) catch @panic("out of memory");
            _ = p.emit(.{ .class = cls_idx });
            if (!is_last) {
                jmps.append(allocator, p.emit(.{ .jmp = 0 })) catch @panic("out of memory");
                p.code.items[sp].split.b = p.code.items.len;
            }
        } else {
            set.chars.deinit(allocator);
        }

        const end_pc = p.code.items.len;
        for (jmps.items) |j| p.code.items[j].jmp = end_pc;
    }

    fn parseAndEmit(p: *RegexParser) ParseErr!void {
        var set = try parseVClass(p.pat, &p.pos, p.flags, 0);
        emitClassSet(p, &set);
    }

    fn parseAndEmitProp(p: *RegexParser, negated: bool) ParseErr!void {
        var set = try parseVProp(p.pat, &p.pos, negated, p.flags.ignore_case);
        emitClassSet(p, &set);
    }
};
