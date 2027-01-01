// Execution entry points (execCore, execAt, execAtBuf, testAt) for UTF-16 RegExp NFA.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const RegexVmExec = struct {
    const Span = RegexVm.Span;
    const Match = RegexVm.Match;
    const max_stack_caps = RegexVm.max_stack_caps;
    const max_stack_reps = RegexVm.max_stack_reps;

    fn execCore(
        re: *const RegexObject,
        input: []const u16,
        from: usize,
        anchored: bool,
        comptime with_groups: bool,
        gbuf: ?[]?Span,
    ) ?(if (with_groups) Match else Span) {
        const start_anchored = !re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        if (start_anchored and from > 0) return null;
        const only_once = anchored or start_anchored;
        const lead_pc: usize = if (start_anchored) 1 else 0;
        const lead_char: ?u16 = if (!re.flags.ignore_case and
            re.code.len > lead_pc and re.code[lead_pc] == .char)
        blk: {
            const c = re.code[lead_pc].char;
            if (!re.flags.isUnicode() or c < 0xD800 or c > 0xDFFF) break :blk c;
            break :blk null;
        } else null;
        if (only_once and !re.flags.ignore_case) {
            var p = lead_pc;
            while (p < re.code.len and re.code[p] == .char) : (p += 1) {
                if (from + (p - lead_pc) >= input.len or input[from + (p - lead_pc)] != re.code[p].char) {
                    return null;
                }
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
        var pos = from;
        while (pos <= input.len) {
            if (lead_char) |ch| {
                if (!only_once) {
                    pos = std.mem.indexOfScalarPos(u16, input, pos, ch) orelse return null;
                }
            }

            if (cap_n > 0) {
                @memset(starts, null);
                @memset(ends, null);
            }

            if (rep_n > 0) {
                @memset(counters, 0);
                @memset(marks, std.math.maxInt(usize));
            }

            var vm = RegexVm{
                .re = re,
                .input = input,
                .starts = starts,
                .ends = ends,
                .counters = counters,
                .marks = marks,
            };
            if (vm.run(0, pos)) {
                if (comptime !with_groups) return .{ .start = pos, .end = vm.end_pos };
                const groups: []?Span = if (cap_n == 0) &.{} else blk: {
                    const g = if (gbuf != null and cap_n <= gbuf.?.len)
                        gbuf.?[0..cap_n]
                    else
                        allocator.alloc(?Span, cap_n) catch @panic("out of memory");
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
            pos = RegexBuiltin.advanceIndex(input, pos, re.flags.isUnicode());
        }

        return null;
    }

    fn execAt(re: *const RegexObject, input: []const u16, from: usize, anchored: bool) ?Match {
        return execCore(re, input, from, anchored, true, null);
    }

    fn execAtBuf(
        re: *const RegexObject,
        input: []const u16,
        from: usize,
        anchored: bool,
        gbuf: []?Span,
    ) ?Match {
        return execCore(re, input, from, anchored, true, gbuf);
    }

    fn testAt(re: *const RegexObject, input: []const u16, from: usize, anchored: bool) ?Span {
        return execCore(re, input, from, anchored, false, null);
    }
};
