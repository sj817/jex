// Helper utilities for RegExp named capture groups, PC relocation, and ES2024 v-mode classes.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharRange = _zls.CharRange;
const RegInst = _zls.RegInst;
const RegexFlags = _zls.RegexFlags;
const RegexParser = _zls.RegexParser;
const RegexProps = _zls.RegexProps;
const RegexSet = _zls.RegexSet;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexExt = struct {
    fn hexVal(u: u16) ?u16 {
        if (u >= '0' and u <= '9') return u - '0';
        if (u >= 'a' and u <= 'f') return u - 'a' + 10;
        if (u >= 'A' and u <= 'F') return u - 'A' + 10;
        return null;
    }

    fn parseHex(pat: []const u16, pos: *usize, count: usize) ?u16 {
        if (pos.* + count > pat.len) return null;
        var val: u16 = 0;
        for (pat[pos.*..][0..count]) |c| {
            const d = hexVal(c) orelse return null;
            val = (val << 4) | d;
        }
        pos.* += count;
        return val;
    }

    fn parseBracedUnicode(pat: []const u16, pos: *usize) RegexParser.ParseErr!u32 {
        pos.* += 1;
        var cp: u32 = 0;
        const start = pos.*;
        while (pos.* < pat.len and pat[pos.*] != '}') : (pos.* += 1) {
            const d = hexVal(pat[pos.*]) orelse return error.InvalidPattern;
            cp = (cp << 4) | d;
            if (cp > 0x10FFFF) return error.InvalidPattern;
        }
        if (pos.* == start or pos.* >= pat.len) return error.InvalidPattern;
        pos.* += 1;
        return cp;
    }

    fn emitCodePoint(p: *RegexParser, cp: u32) void {
        if (cp <= 0xFFFF) {
            _ = p.emit(.{ .char = @intCast(cp) });
            return;
        }
        const hi: u16 = @intCast(((cp - 0x10000) >> 10) + 0xD800);
        const lo: u16 = @intCast(((cp - 0x10000) & 0x3FF) + 0xDC00);
        if (p.backward) {
            _ = p.emit(.{ .char = lo });
            _ = p.emit(.{ .char = hi });
        } else {
            _ = p.emit(.{ .char = hi });
            _ = p.emit(.{ .char = lo });
        }
    }

    fn isGroupStart(u: u16) bool {
        return (u >= 'a' and u <= 'z') or (u >= 'A' and u <= 'Z') or u == '_' or u == '$';
    }

    fn isGroupPart(u: u16) bool {
        return isGroupStart(u) or (u >= '0' and u <= '9');
    }

    fn parseGroupName(pat: []const u16, start: usize) RegexParser.ParseErr!struct { name: []u8, end_gt: usize } {
        if (start >= pat.len or !isGroupStart(pat[start])) return error.InvalidPattern;
        var p = start + 1;
        while (p < pat.len and isGroupPart(pat[p])) : (p += 1) {}
        if (p >= pat.len or pat[p] != '>') return error.InvalidPattern;
        const name = allocator.alloc(u8, p - start) catch @panic("out of memory");
        for (pat[start..p], 0..) |ch, idx| name[idx] = @intCast(ch);
        return .{ .name = name, .end_gt = p };
    }

    fn skipGroupName(pat: []const u16, pos: *usize) RegexParser.ParseErr!void {
        if (pos.* >= pat.len or !isGroupStart(pat[pos.*])) return error.InvalidPattern;
        pos.* += 1;
        while (pos.* < pat.len and isGroupPart(pat[pos.*])) : (pos.* += 1) {}
        if (pos.* >= pat.len or pat[pos.*] != '>') return error.InvalidPattern;
        pos.* += 1;
    }

    fn freeGroupNames(names: []?[]u8) void {
        for (names) |gn| if (gn) |s| allocator.free(s);
        allocator.free(names);
    }

    fn cloneGroupNames(names: []const ?[]u8) []?[]u8 {
        const out = allocator.alloc(?[]u8, names.len) catch @panic("out of memory");
        for (names, 0..) |gn, i| {
            out[i] = if (gn) |s| allocator.dupe(u8, s) catch @panic("out of memory") else null;
        }
        return out;
    }

    fn scanGroups(pat: []const u16, unicode_sets: bool) RegexParser.ParseErr!struct { names: []?[]u8, has_named: bool } {
        var names: std.ArrayList(?[]u8) = .empty;
        errdefer {
            for (names.items) |gn| if (gn) |s| allocator.free(s);
            names.deinit(allocator);
        }
        var has_named = false;
        var cls_depth: usize = 0;
        var i: usize = 0;
        while (i < pat.len) : (i += 1) {
            if (pat[i] == '\\') {
                i += 1;
                if (i >= pat.len) break;
                continue;
            }
            if (pat[i] == '[' and (unicode_sets or cls_depth == 0)) {
                cls_depth += 1;
            } else if (pat[i] == ']' and cls_depth > 0) {
                cls_depth -= 1;
            } else if (cls_depth == 0 and pat[i] == '(') {
                if (i + 1 < pat.len and pat[i + 1] == '?') {
                    if (i + 2 < pat.len and pat[i + 2] == '<') {
                        if (i + 3 < pat.len and (pat[i + 3] == '=' or pat[i + 3] == '!')) continue;
                        const parsed = try parseGroupName(pat, i + 3);
                        for (names.items) |prev| {
                            if (prev) |p| if (std.mem.eql(u8, p, parsed.name)) {
                                allocator.free(parsed.name);
                                return error.InvalidPattern;
                            };
                        }
                        names.append(allocator, parsed.name) catch @panic("out of memory");
                        has_named = true;
                        i = parsed.end_gt;
                    }
                    continue;
                }
                names.append(allocator, null) catch @panic("out of memory");
            }
        }
        return .{ .names = names.toOwnedSlice(allocator) catch @panic("out of memory"), .has_named = has_named };
    }

    fn findNamedGroupU16(group_names: []const ?[]u8, name_u16: []const u16) ?usize {
        for (group_names, 0..) |gn_opt, idx| {
            const gn = gn_opt orelse continue;
            if (gn.len != name_u16.len) continue;
            var all_eq = true;
            for (gn, name_u16) |b, u| {
                if (u != b) {
                    all_eq = false;
                    break;
                }
            }
            if (all_eq) return idx;
        }
        return null;
    }

    fn parseBackrefName(pat: []const u16, pos: *usize, group_names: []const ?[]u8) RegexParser.ParseErr!usize {
        if (pos.* >= pat.len or pat[pos.*] != '<') return error.InvalidPattern;
        const start = pos.* + 1;
        if (start >= pat.len or !isGroupStart(pat[start])) return error.InvalidPattern;
        var p = start + 1;
        while (p < pat.len and isGroupPart(pat[p])) : (p += 1) {}
        if (p >= pat.len or pat[p] != '>') return error.InvalidPattern;
        const idx = findNamedGroupU16(group_names, pat[start..p]) orelse return error.InvalidPattern;
        pos.* = p + 1;
        return idx + 1;
    }

    fn hasNextBranch(pat: []const u16, start_pos: usize, unicode_sets: bool) bool {
        var depth: usize = 0;
        var cls_depth: usize = 0;
        var i = start_pos;
        while (i < pat.len) : (i += 1) {
            if (pat[i] == '\\') {
                i += 1;
                continue;
            }
            if (pat[i] == '[' and (unicode_sets or cls_depth == 0)) cls_depth += 1 else if (pat[i] == ']' and cls_depth > 0) cls_depth -= 1 else if (cls_depth == 0) {
                if (pat[i] == '(') depth += 1 else if (pat[i] == ')') {
                    if (depth == 0) break;
                    depth -= 1;
                } else if (pat[i] == '|' and depth == 0) return true;
            }
        }
        return false;
    }

    fn shiftIdx(pc: usize, delta: isize) usize {
        return @intCast(@as(isize, @intCast(pc)) + delta);
    }

    fn shiftPcSigned(inst: RegInst, delta: isize) RegInst {
        return switch (inst) {
            .split => |s| .{ .split = .{ .a = shiftIdx(s.a, delta), .b = shiftIdx(s.b, delta) } },
            .jmp => |t| .{ .jmp = shiftIdx(t, delta) },
            .rep_step => |r| blk: {
                var copy = r;
                copy.body = shiftIdx(r.body, delta);
                copy.after = shiftIdx(r.after, delta);
                break :blk .{ .rep_step = copy };
            },
            .lookahead => |la| .{ .lookahead = .{
                .positive = la.positive,
                .body = shiftIdx(la.body, delta),
                .next = shiftIdx(la.next, delta),
            } },
            .lookbehind => |lb| .{ .lookbehind = .{
                .positive = lb.positive,
                .body = shiftIdx(lb.body, delta),
                .next = shiftIdx(lb.next, delta),
            } },
            else => inst,
        };
    }

    fn readPropName(pat: []const u16, pos: *usize, buf: *[64]u8) RegexParser.ParseErr![]const u8 {
        if (pos.* >= pat.len or pat[pos.*] != '{') return error.InvalidPattern;
        var p = pos.* + 1;
        var len: usize = 0;
        while (p < pat.len and pat[p] != '}') : (p += 1) {
            if (pat[p] > 0x7F or len >= buf.len) return error.InvalidPattern;
            buf[len] = @intCast(pat[p]);
            len += 1;
        }
        if (p >= pat.len or len == 0) return error.InvalidPattern;
        pos.* = p + 1;
        return buf[0..len];
    }

    fn parseUnicodeProp(pat: []const u16, pos: *usize, out: *std.ArrayList(CharRange)) RegexParser.ParseErr!void {
        var buf: [64]u8 = undefined;
        const name = try readPropName(pat, pos, &buf);
        if (!RegexProps.appendPropRanges(name, out)) return error.InvalidPattern;
    }
};

// ES2024 v-mode (unicodeSets) character class expression parser and NFA bytecode emitter.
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
            '&', '!', '#', '$', '%', '*', '+', ',', '.', ':', ';', '<', '=', '>', '?', '@', '^', '`', '~' => true,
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
            if (isDoublePunctChar(c) and pos.* + 1 < pat.len and pat[pos.* + 1] == c) return error.InvalidPattern;
            pos.* += 1;
            if (c >= 0xD800 and c <= 0xDBFF and pos.* < pat.len and pat[pos.*] >= 0xDC00 and pat[pos.*] <= 0xDFFF) {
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
                if (pos.* < pat.len and pat[pos.*] >= '0' and pat[pos.*] <= '9') return error.InvalidPattern;
                return 0;
            },
            'c' => {
                if (pos.* >= pat.len) return error.InvalidPattern;
                const ch = pat[pos.*];
                if (!((ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z'))) return error.InvalidPattern;
                pos.* += 1;
                return ch % 32;
            },
            'x' => return RegexExt.parseHex(pat, pos, 2) orelse return error.InvalidPattern,
            'u' => {
                if (pos.* < pat.len and pat[pos.*] == '{') return try RegexExt.parseBracedUnicode(pat, pos);
                const hi = RegexExt.parseHex(pat, pos, 4) orelse return error.InvalidPattern;
                if (hi >= 0xD800 and hi <= 0xDBFF and pos.* + 6 <= pat.len and pat[pos.*] == '\\' and pat[pos.* + 1] == 'u') {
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
                    units.append(allocator, @intCast(((cp - 0x10000) >> 10) + 0xD800)) catch @panic("out of memory");
                    units.append(allocator, @intCast(((cp - 0x10000) & 0x3FF) + 0xDC00)) catch @panic("out of memory");
                }
            }
            if (cp_count == 1) {
                set.chars.append(allocator, .{ .lo = first_cp, .hi = first_cp }) catch @panic("out of memory");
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
        if (ignore_case) RegexSet.caseFoldRanges(&set.chars) else RegexSet.normalizeRanges(&set.chars);
        return set;
    }

    fn parseVProp(pat: []const u16, pos: *usize, negated: bool, ignore_case: bool) ParseErr!RegexSet.ClassSet {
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
        if (ignore_case) RegexSet.caseFoldRanges(&set.chars) else RegexSet.normalizeRanges(&set.chars);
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
            if (isDoubleOp(pat, pos.*, '&') or isDoubleOp(pat, pos.*, '-')) return error.InvalidPattern;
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

    fn parseVClass(pat: []const u16, pos: *usize, flags: RegexFlags, depth: usize) ParseErr!RegexSet.ClassSet {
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
        const total = non_empty.items.len + @as(usize, if (has_chars) 1 else 0) + @as(usize, if (has_empty) 1 else 0);
        var jmps: std.ArrayList(usize) = .empty;
        defer jmps.deinit(allocator);
        var bi: usize = 0;
        for (non_empty.items) |s| {
            defer allocator.free(s);
            const is_last = bi + 1 == total;
            const sp = if (!is_last) p.emit(.{ .split = .{ .a = p.code.items.len + 1, .b = 0 } }) else 0;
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
            const sp = if (!is_last) p.emit(.{ .split = .{ .a = p.code.items.len + 1, .b = 0 } }) else 0;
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
