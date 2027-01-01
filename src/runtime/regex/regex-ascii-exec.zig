// Execution entry points (execCore, execAt, execAtBuf, testAt) for ASCII RegExp NFA.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const RegexAscii = _zls.RegexAscii;
const RegexAsciiFast = _zls.RegexAsciiFast;
const RegexCache = _zls.RegexCache;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const RegexAsciiExec = struct {
    const max_stack_caps = RegexAscii.max_stack_caps;
    const max_stack_reps = RegexAscii.max_stack_reps;

    fn execCore(
        re: *const RegexObject,
        input: []const u8,
        from: usize,
        anchored: bool,
        comptime with_groups: bool,
        ext_groups: ?[]?RegexVm.Span,
    ) ?(if (with_groups) RegexVm.Match else RegexVm.Span) {
        if (re.fast_alt_mask != 0) {
            const sp = RegexAsciiFast.matchFastAlt(re, input, from, anchored) orelse return null;
            if (comptime with_groups) {
                return .{ .re = re, .start = sp.start, .end = sp.end, .groups = &.{} };
            }
            return sp;
        }

        if (re.code.len == 2 and re.code[0] == .class and re.code[1] == .match and re.capture_count == 0) {
            const mask = re.classes[re.code[0].class].ascii_mask;
            const hit = blk: {
                if (anchored) {
                    if (from < input.len and ((mask >> @intCast(input[from])) & 1) != 0) break :blk from;
                    return null;
                }
                break :blk RegexAsciiFast.findMaskPos(input, from, mask) orelse return null;
            };
            if (comptime with_groups) {
                return .{ .re = re, .start = hit, .end = hit + 1, .groups = &.{} };
            }
            return .{ .start = hit, .end = hit + 1 };
        }

        const start_anchored = !re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        if (start_anchored and from > 0) return null;
        const ml_anchored = re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        const only_once = anchored or start_anchored;
        const lead_pc: usize = if (start_anchored or ml_anchored) 1 else 0;
        if (only_once and !RegexAsciiFast.matchAnchoredPrefix(re, input, from, lead_pc)) return null;
        var has_lead = false;
        var lead_b: u8 = 0;
        var lead_ic_alpha = false;
        var has_cls_lead = false;
        var lead_mask: u128 = 0;
        if (!only_once and !ml_anchored and re.code.len > 0) {
            if (re.code[0] == .char and re.code[0].char < 128) {
                has_lead = true;
                lead_b = @intCast(re.code[0].char);
                const is_alpha = (lead_b >= 'a' and lead_b <= 'z') or (lead_b >= 'A' and lead_b <= 'Z');
                lead_ic_alpha = re.flags.ignore_case and is_alpha;
            } else if (re.code[0] == .class) {
                has_cls_lead = true;
                lead_mask = re.classes[re.code[0].class].ascii_mask;
            }
        }

        const cap_n = re.capture_count;
        const rep_n = re.rep_slots;
        var starts_buf: [max_stack_caps]?usize = undefined;
        var ends_buf: [max_stack_caps]?usize = undefined;
        var cnt_buf: [max_stack_reps]usize = undefined;
        var mark_buf: [max_stack_reps]usize = undefined;
        const heap_caps = cap_n > max_stack_caps;
        const heap_reps = rep_n > max_stack_reps;
        const starts = if (heap_caps)
            allocator.alloc(?usize, cap_n) catch @panic("out of memory")
        else
            starts_buf[0..cap_n];
        const ends = if (heap_caps)
            allocator.alloc(?usize, cap_n) catch @panic("out of memory")
        else
            ends_buf[0..cap_n];
        const counters = if (heap_reps)
            allocator.alloc(usize, rep_n) catch @panic("out of memory")
        else
            cnt_buf[0..rep_n];
        const marks = if (heap_reps)
            allocator.alloc(usize, rep_n) catch @panic("out of memory")
        else
            mark_buf[0..rep_n];
        defer if (heap_caps) {
            allocator.free(starts);
            allocator.free(ends);
        };
        defer if (heap_reps) {
            allocator.free(counters);
            allocator.free(marks);
        };
        const meta = if (!only_once and !ml_anchored)
            RegexCache.getMeta(re)
        else
            RegexCache.FastMeta{};
        var next_anchor_h: usize = std.math.maxInt(usize);
        var pos = from;
        while (pos <= input.len) {
            if (ml_anchored and !RegexAsciiFast.matchAnchoredPrefix(re, input, pos, 1)) {
                if (pos == input.len) break;
                const nl = std.mem.indexOfAnyPos(u8, input, pos, "\r\n") orelse return null;
                pos = nl + 1;
                continue;
            }

            if (meta.qc_len != 0) {
                pos = RegexAsciiFast.findQuickCheck(input, pos, meta) orelse return null;
            } else if (meta.anchor_off != 0) {
                pos = RegexAsciiFast.skipToAnchor(input, pos, meta, &next_anchor_h) orelse return null;
            } else if (has_lead and !lead_ic_alpha) {
                pos = std.mem.indexOfScalarPos(u8, input, pos, lead_b) orelse return null;
            } else if (has_lead and lead_ic_alpha) {
                const lo = std.ascii.toLower(lead_b);
                const hi = std.ascii.toUpper(lead_b);
                pos = std.mem.indexOfAnyPos(u8, input, pos, &.{ lo, hi }) orelse return null;
            } else if (lead_mask != 0) {
                pos = RegexAsciiFast.findMaskPos(input, pos, lead_mask) orelse return null;
            }
            if (cap_n > 0) {
                @memset(starts, null);
                @memset(ends, null);
            }

            if (rep_n > 0) {
                @memset(counters, 0);
                @memset(marks, std.math.maxInt(usize));
            }

            var vm = RegexAscii{
                .re = re,
                .input = input,
                .starts = starts,
                .ends = ends,
                .counters = counters,
                .marks = marks,
            };
            if (vm.run(0, pos)) {
                if (comptime !with_groups) return .{ .start = pos, .end = vm.end_pos };
                const groups: []?RegexVm.Span = if (cap_n == 0) &.{} else blk: {
                    const g = if (ext_groups) |eg|
                        eg[0..cap_n]
                    else
                        allocator.alloc(?RegexVm.Span, cap_n) catch @panic("out of memory");
                    for (0..cap_n) |i| {
                        g[i] = if (starts[i] != null and ends[i] != null)
                            .{ .start = starts[i].?, .end = ends[i].? }
                        else
                            null;
                    }

                    break :blk g;
                };
                return .{ .re = re, .start = pos, .end = vm.end_pos, .groups = groups };
            }

            if (only_once) return null;
            if (pos == input.len) break;
            if (ml_anchored) {
                const nl = std.mem.indexOfAnyPos(u8, input, pos, "\r\n") orelse return null;
                pos = nl + 1;
            } else pos += 1;
        }

        return null;
    }

    fn execAt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Match {
        return execCore(re, input, from, anchored, true, null);
    }

    fn execAtBuf(
        re: *const RegexObject,
        input: []const u8,
        from: usize,
        anchored: bool,
        buf: []?RegexVm.Span,
    ) ?RegexVm.Match {
        const eg: ?[]?RegexVm.Span = if (re.capture_count <= buf.len) buf else null;
        return execCore(re, input, from, anchored, true, eg);
    }

    fn testAt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Span {
        return execCore(re, input, from, anchored, false, null);
    }

    const sliceV = RegexAsciiFast.sliceV;
    const replacePlain = RegexAsciiFast.replacePlain;
    const split = RegexAsciiFast.split;
};
