// Helper utilities for RegExp flag/source handling, named capture groups, and PC relocation.
const RegexExt = struct {
    fn parseFlags(raw: []const u8) ?struct { flags: RegexFlags, str: []u8 } {
        var f: RegexFlags = .{};
        for (raw) |c| {
            const slot: *bool = switch (c) {
                'g' => &f.global,
                'i' => &f.ignore_case,
                'm' => &f.multiline,
                's' => &f.dot_all,
                'u' => &f.unicode,
                'y' => &f.sticky,
                'd', 'v' => fail("unsupported RegExp flag"),
                else => return null,
            };
            if (slot.*) return null;
            slot.* = true;
        }
        const pairs = .{ .{ f.global, 'g' }, .{ f.ignore_case, 'i' }, .{ f.multiline, 'm' }, .{ f.dot_all, 's' }, .{ f.unicode, 'u' }, .{ f.sticky, 'y' } };
        var buf: [6]u8 = undefined;
        var len: usize = 0;
        inline for (pairs) |pair| {
            if (pair[0]) {
                buf[len] = pair[1];
                len += 1;
            }
        }
        return .{ .flags = f, .str = allocator.dupe(u8, buf[0..len]) catch @panic("out of memory") };
    }

    fn escapeSource(raw: []const u8) []u8 {
        if (raw.len == 0) return allocator.dupe(u8, "(?:)") catch @panic("out of memory");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var in_class = false;
        var i: usize = 0;
        while (i < raw.len) : (i += 1) {
            const c = raw[i];
            if (c == '\\' and i + 1 < raw.len) {
                out.append(allocator, '\\') catch @panic("out of memory");
                i += 1;
                const next = raw[i];
                if (next == '\n') out.append(allocator, 'n') catch @panic("out of memory") else if (next == '\r') out.append(allocator, 'r') catch @panic("out of memory") else out.append(allocator, next) catch @panic("out of memory");
                continue;
            }
            if (c == '[' and !in_class) in_class = true else if (c == ']' and in_class) in_class = false;
            if (c == '/' and !in_class) {
                out.appendSlice(allocator, "\\/") catch @panic("out of memory");
            } else if (c == '\n') {
                out.appendSlice(allocator, "\\n") catch @panic("out of memory");
            } else if (c == '\r') {
                out.appendSlice(allocator, "\\r") catch @panic("out of memory");
            } else {
                out.append(allocator, c) catch @panic("out of memory");
            }
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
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

    fn scanGroups(pat: []const u16) RegexParser.ParseErr!struct { names: []?[]u8, has_named: bool } {
        var names: std.ArrayList(?[]u8) = .empty;
        errdefer {
            for (names.items) |gn| if (gn) |s| allocator.free(s);
            names.deinit(allocator);
        }
        var has_named = false;
        var in_class = false;
        var i: usize = 0;
        while (i < pat.len) : (i += 1) {
            if (pat[i] == '\\') {
                i += 1;
                if (i >= pat.len) break;
                continue;
            }
            if (pat[i] == '[' and !in_class) {
                in_class = true;
            } else if (pat[i] == ']' and in_class) {
                in_class = false;
            } else if (!in_class and pat[i] == '(') {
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

    fn hasNextBranch(pat: []const u16, start_pos: usize) bool {
        var depth: usize = 0;
        var in_cls = false;
        var i = start_pos;
        while (i < pat.len) : (i += 1) {
            if (pat[i] == '\\') {
                i += 1;
                continue;
            }
            if (pat[i] == '[' and !in_cls) in_cls = true else if (pat[i] == ']' and in_cls) in_cls = false else if (!in_cls) {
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

    fn appendPropRanges(name: []const u8, out: *std.ArrayList(CharRange)) bool {
        const eq = std.mem.eql;
        const prop = if (std.mem.startsWith(u8, name, "gc="))
            name[3..]
        else if (std.mem.startsWith(u8, name, "General_Category="))
            name[17..]
        else
            name;
        const id_start: []const CharRange = &.{
            .{ .lo = 'A', .hi = 'Z' },       .{ .lo = 'a', .hi = 'z' },
            .{ .lo = 0x00AA, .hi = 0x00AA }, .{ .lo = 0x00B5, .hi = 0x00B5 },
            .{ .lo = 0x00BA, .hi = 0x00BA }, .{ .lo = 0x00C0, .hi = 0x00D6 },
            .{ .lo = 0x00D8, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x02C1 },
            .{ .lo = 0x0370, .hi = 0x0377 }, .{ .lo = 0x0386, .hi = 0x03FF },
            .{ .lo = 0x0400, .hi = 0x052F }, .{ .lo = 0x3041, .hi = 0x3096 },
            .{ .lo = 0x30A1, .hi = 0x30FA }, .{ .lo = 0x4E00, .hi = 0x9FFF },
            .{ .lo = 0xAC00, .hi = 0xD7A3 },
        };
        const id_extra: []const CharRange = &.{
            .{ .lo = '0', .hi = '9' },       .{ .lo = '_', .hi = '_' },
            .{ .lo = 0x0300, .hi = 0x036F }, .{ .lo = 0x200C, .hi = 0x200D },
        };
        const slices: []const CharRange = if (eq(u8, prop, "ASCII"))
            &.{.{ .lo = 0x00, .hi = 0x7F }}
        else if (eq(u8, prop, "ASCII_Hex_Digit") or eq(u8, prop, "AHex"))
            &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'F' }, .{ .lo = 'a', .hi = 'f' } }
        else if (eq(u8, prop, "White_Space") or eq(u8, prop, "space") or eq(u8, prop, "Z") or eq(u8, prop, "Separator"))
            &.{
                .{ .lo = 0x09, .hi = 0x0D },     .{ .lo = 0x20, .hi = 0x20 },
                .{ .lo = 0xA0, .hi = 0xA0 },     .{ .lo = 0x1680, .hi = 0x1680 },
                .{ .lo = 0x2000, .hi = 0x200A }, .{ .lo = 0x2028, .hi = 0x2029 },
                .{ .lo = 0x202F, .hi = 0x202F }, .{ .lo = 0x205F, .hi = 0x205F },
                .{ .lo = 0x3000, .hi = 0x3000 }, .{ .lo = 0xFEFF, .hi = 0xFEFF },
            }
        else if (eq(u8, prop, "Lu") or eq(u8, prop, "Uppercase_Letter"))
            &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 0x00C0, .hi = 0x00D6 }, .{ .lo = 0x00D8, .hi = 0x00DE } }
        else if (eq(u8, prop, "Ll") or eq(u8, prop, "Lowercase_Letter"))
            &.{ .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0x00DF, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x00FF } }
        else if (eq(u8, prop, "N") or eq(u8, prop, "Number") or eq(u8, prop, "Nd") or eq(u8, prop, "Decimal_Number"))
            &.{.{ .lo = '0', .hi = '9' }}
        else if (eq(u8, prop, "P") or eq(u8, prop, "Punctuation"))
            &.{
                .{ .lo = 0x21, .hi = 0x23 },     .{ .lo = 0x25, .hi = 0x2A },
                .{ .lo = 0x2C, .hi = 0x2F },     .{ .lo = 0x3A, .hi = 0x3B },
                .{ .lo = 0x3F, .hi = 0x40 },     .{ .lo = 0x5B, .hi = 0x5D },
                .{ .lo = 0x5F, .hi = 0x5F },     .{ .lo = 0x7B, .hi = 0x7B },
                .{ .lo = 0x7D, .hi = 0x7D },     .{ .lo = 0x2010, .hi = 0x2027 },
                .{ .lo = 0x3001, .hi = 0x3003 }, .{ .lo = 0x3008, .hi = 0x3011 },
            }
        else if (eq(u8, prop, "S") or eq(u8, prop, "Symbol"))
            &.{
                .{ .lo = '$', .hi = '$' },       .{ .lo = '+', .hi = '+' },
                .{ .lo = '<', .hi = '>' },       .{ .lo = '^', .hi = '^' },
                .{ .lo = '`', .hi = '`' },       .{ .lo = '|', .hi = '|' },
                .{ .lo = '~', .hi = '~' },       .{ .lo = 0x00A2, .hi = 0x00A6 },
                .{ .lo = 0x20A0, .hi = 0x20CF },
            }
        else if (eq(u8, prop, "L") or eq(u8, prop, "Letter") or eq(u8, prop, "ID_Start") or eq(u8, prop, "IDS") or eq(u8, prop, "XID_Start"))
            id_start
        else if (eq(u8, prop, "ID_Continue") or eq(u8, prop, "IDC") or eq(u8, prop, "XID_Continue")) {
            out.appendSlice(allocator, id_start) catch @panic("out of memory");
            out.appendSlice(allocator, id_extra) catch @panic("out of memory");
            return true;
        } else return false;
        out.appendSlice(allocator, slices) catch @panic("out of memory");
        return true;
    }

    fn parseUnicodeProp(pat: []const u16, pos: *usize, out: *std.ArrayList(CharRange)) RegexParser.ParseErr!void {
        if (pos.* >= pat.len or pat[pos.*] != '{') return error.InvalidPattern;
        const start = pos.* + 1;
        var p = start;
        var buf: [64]u8 = undefined;
        var len: usize = 0;
        while (p < pat.len and pat[p] != '}') : (p += 1) {
            if (pat[p] > 0x7F or len >= buf.len) return error.InvalidPattern;
            buf[len] = @intCast(pat[p]);
            len += 1;
        }
        if (p >= pat.len or len == 0) return error.InvalidPattern;
        if (!appendPropRanges(buf[0..len], out)) return error.InvalidPattern;
        pos.* = p + 1;
    }
};
