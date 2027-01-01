// Helper utilities for RegExp named capture groups, escapes, and PC relocation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharRange = _zls.CharRange;
const RegInst = _zls.RegInst;
const RegexParser = _zls.RegexParser;
const RegexProps = _zls.RegexProps;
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

    fn parseGroupName(
        pat: []const u16,
        start: usize,
    ) RegexParser.ParseErr!struct { name: []u8, end_gt: usize } {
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
            out[i] = if (gn) |s|
                allocator.dupe(u8, s) catch @panic("out of memory")
            else
                null;
        }

        return out;
    }

    fn scanGroups(
        pat: []const u16,
        unicode_sets: bool,
    ) RegexParser.ParseErr!struct { names: []?[]u8, has_named: bool } {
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
                        if (i + 3 < pat.len and (pat[i + 3] == '=' or pat[i + 3] == '!')) {
                            continue;
                        }

                        const parsed = try parseGroupName(pat, i + 3);
                        for (names.items) |prev| {
                            if (prev) |p| {
                                if (std.mem.eql(u8, p, parsed.name)) {
                                    allocator.free(parsed.name);
                                    return error.InvalidPattern;
                                }
                            }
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

        return .{
            .names = names.toOwnedSlice(allocator) catch @panic("out of memory"),
            .has_named = has_named,
        };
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

    fn parseBackrefName(
        pat: []const u16,
        pos: *usize,
        group_names: []const ?[]u8,
    ) RegexParser.ParseErr!usize {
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

            if (pat[i] == '[' and (unicode_sets or cls_depth == 0)) {
                cls_depth += 1;
            } else if (pat[i] == ']' and cls_depth > 0) {
                cls_depth -= 1;
            } else if (cls_depth == 0) {
                if (pat[i] == '(') {
                    depth += 1;
                } else if (pat[i] == ')') {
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

    fn parseUnicodeProp(
        pat: []const u16,
        pos: *usize,
        out: *std.ArrayList(CharRange),
    ) RegexParser.ParseErr!void {
        var buf: [64]u8 = undefined;
        const name = try readPropName(pat, pos, &buf);
        if (!RegexProps.appendPropRanges(name, out)) return error.InvalidPattern;
    }
};
