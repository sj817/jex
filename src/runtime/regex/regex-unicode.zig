// ES2024 UnicodeSets (v-flag) character/string set algebra and Unicode property tables.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharRange = _zls.CharRange;
const RegexParser = _zls.RegexParser;
const RegexVm = _zls.RegexVm;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexSet = struct {
    const max_cp: u32 = 0x10FFFF;

    const ClassSet = struct {
        chars: std.ArrayList(CharRange) = .empty,
        strings: std.ArrayList([]u16) = .empty,
        may_contain_strings: bool = false,

        fn deinit(self: *ClassSet) void {
            self.chars.deinit(allocator);
            for (self.strings.items) |s| allocator.free(s);
            self.strings.deinit(allocator);
        }
    };

    fn contains(ranges: []const CharRange, cp: u32) bool {
        var lo: usize = 0;
        var hi: usize = ranges.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const r = ranges[mid];
            if (cp < r.lo) {
                hi = mid;
            } else if (cp > r.hi) lo = mid + 1 else return true;
        }

        return false;
    }

    fn lessRange(_: void, a: CharRange, b: CharRange) bool {
        return if (a.lo != b.lo) a.lo < b.lo else a.hi < b.hi;
    }

    fn normalizeRanges(list: *std.ArrayList(CharRange)) void {
        if (list.items.len <= 1) return;
        std.mem.sort(CharRange, list.items, {}, lessRange);
        var write: usize = 0;
        for (list.items[1..]) |r| {
            if (r.lo <= list.items[write].hi + 1) {
                if (r.hi > list.items[write].hi) list.items[write].hi = r.hi;
            } else {
                write += 1;
                list.items[write] = r;
            }
        }

        list.items.len = write + 1;
    }

    fn complementRanges(sorted: []const CharRange) []CharRange {
        var out: std.ArrayList(CharRange) = .empty;
        var cursor: u32 = 0;
        for (sorted) |r| {
            if (r.lo > cursor) {
                out.append(allocator, .{ .lo = cursor, .hi = r.lo - 1 }) catch @panic("out of memory");
            }

            if (r.hi >= max_cp) {
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            }

            cursor = r.hi + 1;
        }

        if (cursor <= max_cp) {
            out.append(allocator, .{ .lo = cursor, .hi = max_cp }) catch @panic("out of memory");
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn intersectRanges(a: []const CharRange, b: []const CharRange) []CharRange {
        var out: std.ArrayList(CharRange) = .empty;
        var i: usize = 0;
        var j: usize = 0;
        while (i < a.len and j < b.len) {
            const lo = @max(a[i].lo, b[j].lo);
            const hi = @min(a[i].hi, b[j].hi);
            if (lo <= hi) {
                out.append(allocator, .{ .lo = lo, .hi = hi }) catch @panic("out of memory");
            }

            if (a[i].hi < b[j].hi) i += 1 else j += 1;
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn subtractRanges(a: []const CharRange, b: []const CharRange) []CharRange {
        const inv = complementRanges(b);
        defer allocator.free(inv);

        return intersectRanges(a, inv);
    }

    fn addFoldMirror(
        list: *std.ArrayList(CharRange),
        orig: []const CharRange,
        src_lo: u32,
        src_hi: u32,
        dst_lo: u32,
    ) void {
        for (orig) |r| {
            const lo = @max(r.lo, src_lo);
            const hi = @min(r.hi, src_hi);
            if (lo <= hi) {
                const mr: CharRange = .{ .lo = dst_lo + (lo - src_lo), .hi = dst_lo + (hi - src_lo) };
                list.append(allocator, mr) catch @panic("out of memory");
            }
        }
    }

    fn caseFoldRanges(list: *std.ArrayList(CharRange)) void {
        normalizeRanges(list);
        if (list.items.len == 0) return;
        const orig = allocator.dupe(CharRange, list.items) catch @panic("out of memory");
        defer allocator.free(orig);

        addFoldMirror(list, orig, 'A', 'Z', 'a');
        addFoldMirror(list, orig, 'a', 'z', 'A');
        addFoldMirror(list, orig, 0x00C0, 0x00D6, 0x00E0);
        addFoldMirror(list, orig, 0x00E0, 0x00F6, 0x00C0);
        addFoldMirror(list, orig, 0x00D8, 0x00DE, 0x00F8);
        addFoldMirror(list, orig, 0x00F8, 0x00FE, 0x00D8);
        if (contains(orig, 's') or contains(orig, 'S') or contains(orig, 0x017F)) {
            for ([_]u32{ 's', 'S', 0x017F }) |cp| {
                list.append(allocator, .{ .lo = cp, .hi = cp }) catch @panic("out of memory");
            }
        }

        if (contains(orig, 'k') or contains(orig, 'K') or contains(orig, 0x212A)) {
            for ([_]u32{ 'k', 'K', 0x212A }) |cp| {
                list.append(allocator, .{ .lo = cp, .hi = cp }) catch @panic("out of memory");
            }
        }

        normalizeRanges(list);
    }

    fn foldStrEql(a: []const u16, b: []const u16, ignore_case: bool) bool {
        if (a.len != b.len) return false;
        for (a, b) |ca, cb| {
            if (RegexVm.foldChar(ca, ignore_case, true) != RegexVm.foldChar(cb, ignore_case, true)) {
                return false;
            }
        }

        return true;
    }

    fn addStrUnique(list: *std.ArrayList([]u16), s: []const u16, ignore_case: bool) void {
        for (list.items) |prev| if (foldStrEql(prev, s, ignore_case)) return;
        const duped = allocator.dupe(u16, s) catch @panic("out of memory");
        list.append(allocator, duped) catch @panic("out of memory");
    }

    fn replaceChars(dst: *ClassSet, owned: []CharRange) void {
        dst.chars.deinit(allocator);
        dst.chars = .empty;
        dst.chars.appendSlice(allocator, owned) catch @panic("out of memory");
        allocator.free(owned);
    }

    fn unionInto(dst: *ClassSet, rhs: *const ClassSet, ignore_case: bool) void {
        dst.may_contain_strings = dst.may_contain_strings or rhs.may_contain_strings;
        dst.chars.appendSlice(allocator, rhs.chars.items) catch @panic("out of memory");
        normalizeRanges(&dst.chars);
        for (rhs.strings.items) |s| addStrUnique(&dst.strings, s, ignore_case);
    }

    fn filterStrings(dst: *ClassSet, rhs: []const []u16, ignore_case: bool, keep_matched: bool) void {
        var write: usize = 0;
        for (dst.strings.items) |s| {
            var matched = false;
            for (rhs) |t| if (foldStrEql(s, t, ignore_case)) {
                matched = true;
                break;
            };
            if (matched == keep_matched) {
                dst.strings.items[write] = s;
                write += 1;
            } else allocator.free(s);
        }

        dst.strings.items.len = write;
    }

    fn intersectInto(dst: *ClassSet, rhs: *const ClassSet, ignore_case: bool) void {
        dst.may_contain_strings = dst.may_contain_strings and rhs.may_contain_strings;
        replaceChars(dst, intersectRanges(dst.chars.items, rhs.chars.items));
        filterStrings(dst, rhs.strings.items, ignore_case, true);
    }

    fn subtractInto(dst: *ClassSet, rhs: *const ClassSet, ignore_case: bool) void {
        replaceChars(dst, subtractRanges(dst.chars.items, rhs.chars.items));
        filterStrings(dst, rhs.strings.items, ignore_case, false);
    }

    fn negateInPlace(dst: *ClassSet) RegexParser.ParseErr!void {
        if (dst.may_contain_strings) return error.InvalidPattern;
        replaceChars(dst, complementRanges(dst.chars.items));
    }

    fn shorthandRanges(esc: u16, ignore_case: bool) []CharRange {
        const ws: []const CharRange = &.{
            .{ .lo = 0x09, .hi = 0x0D },
            .{ .lo = 0x20, .hi = 0x20 },
            .{ .lo = 0xA0, .hi = 0xA0 },
            .{ .lo = 0x1680, .hi = 0x1680 },
            .{ .lo = 0x2000, .hi = 0x200A },
            .{ .lo = 0x2028, .hi = 0x2029 },
            .{ .lo = 0x202F, .hi = 0x202F },
            .{ .lo = 0x205F, .hi = 0x205F },
            .{ .lo = 0x3000, .hi = 0x3000 },
            .{ .lo = 0xFEFF, .hi = 0xFEFF },
        };
        const base: []const CharRange = switch (esc) {
            'd', 'D' => &.{.{ .lo = '0', .hi = '9' }},
            'w', 'W' => &.{
                .{ .lo = '0', .hi = '9' },
                .{ .lo = 'A', .hi = 'Z' },
                .{ .lo = '_', .hi = '_' },
                .{ .lo = 'a', .hi = 'z' },
            },
            's', 'S' => ws,
            else => unreachable,
        };
        var list: std.ArrayList(CharRange) = .empty;
        list.appendSlice(allocator, base) catch @panic("out of memory");
        if (ignore_case) caseFoldRanges(&list) else normalizeRanges(&list);
        if (esc == 'D' or esc == 'W' or esc == 'S') {
            const inv = complementRanges(list.items);
            list.deinit(allocator);
            return inv;
        }

        return list.toOwnedSlice(allocator) catch @panic("out of memory");
    }
};
