// Native backtracking NFA virtual machine for ECMAScript RegExp execution.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NumberBuiltin = _zls.NumberBuiltin;
const RegInst = _zls.RegInst;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexSet = _zls.RegexSet;
const Shorthand = _zls.Shorthand;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexVm = struct {
    const Span = struct { start: usize, end: usize };

    const Match = struct {
        re: *const RegexObject,
        start: usize,
        end: usize,
        groups: []?Span,

        fn deinit(self: Match) void {
            if (self.groups.len > 0) allocator.free(self.groups);
        }
    };

    re: *const RegexObject,
    input: []const u16,
    starts: []?usize,
    ends: []?usize,
    counters: []usize,
    marks: []usize,
    steps: usize = 0,
    end_pos: usize = 0,
    backward: bool = false,

    const max_steps: usize = 500_000;
    const max_stack_caps: usize = 32;
    const max_stack_reps: usize = 8;

    const CapSave = struct {
        s_buf: [max_stack_caps]?usize = undefined,
        e_buf: [max_stack_caps]?usize = undefined,
        s: []?usize = &.{},
        e: []?usize = &.{},
        heap: bool = false,

        fn save(self: *CapSave, starts: []const ?usize, ends: []const ?usize) void {
            const n = starts.len;
            if (n > max_stack_caps) {
                self.heap = true;
                self.s = allocator.dupe(?usize, starts) catch @panic("out of memory");
                self.e = allocator.dupe(?usize, ends) catch @panic("out of memory");
            } else {
                @memcpy(self.s_buf[0..n], starts);
                @memcpy(self.e_buf[0..n], ends);
                self.s = self.s_buf[0..n];
                self.e = self.e_buf[0..n];
            }
        }

        fn restore(self: *const CapSave, starts: []?usize, ends: []?usize) void {
            @memcpy(starts, self.s);
            @memcpy(ends, self.e);
        }

        fn deinit(self: *const CapSave) void {
            if (self.heap) {
                allocator.free(self.s);
                allocator.free(self.e);
            }
        }
    };

    inline fn foldChar(u: u16, ignore_case: bool, unicode: bool) u16 {
        if (!ignore_case) return u;
        if (u >= 'A' and u <= 'Z') return u + 32;
        if ((u >= 0x00C0 and u <= 0x00D6) or (u >= 0x00D8 and u <= 0x00DE)) return u + 32;
        if (unicode) {
            if (u == 0x017F) return 's';
            if (u == 0x212A) return 'k';
        }

        return u;
    }

    inline fn isLineTerminator(cp: u32) bool {
        return cp == '\n' or cp == '\r' or cp == 0x2028 or cp == 0x2029;
    }

    inline fn isWordChar(cp: u32) bool {
        return (cp >= 'a' and cp <= 'z') or (cp >= 'A' and cp <= 'Z') or (cp >= '0' and cp <= '9') or cp == '_';
    }

    inline fn matchShorthand(kind: Shorthand, cp: u32) bool {
        if (cp > 0xFFFF) return kind == .not_digit or kind == .not_word or kind == .not_space;
        const u: u16 = @intCast(cp);
        return switch (kind) {
            .digit => u >= '0' and u <= '9',
            .not_digit => !(u >= '0' and u <= '9'),
            .word => isWordChar(cp),
            .not_word => !isWordChar(cp),
            .space => NumberBuiltin.isSpaceUnit(u),
            .not_space => !NumberBuiltin.isSpaceUnit(u),
        };
    }

    fn altFold(cp: u32) ?u32 {
        if (cp >= 'a' and cp <= 'z') return cp - 32;
        if (cp >= 'A' and cp <= 'Z') return cp + 32;
        if ((cp >= 0xE0 and cp <= 0xF6) or (cp >= 0xF8 and cp <= 0xFE)) return cp - 32;
        if ((cp >= 0xC0 and cp <= 0xD6) or (cp >= 0xD8 and cp <= 0xDE)) return cp + 32;
        return null;
    }

    fn matchClass(self: *const RegexVm, cls_idx: usize, cp: u32) bool {
        const cls = self.re.classes[cls_idx];
        if (cp < 128) return ((cls.ascii_mask >> @intCast(cp)) & 1) != 0;
        if (cls.exact) return RegexSet.contains(cls.ranges, cp);
        var hit = (cls.digit and matchShorthand(.digit, cp)) or
            (cls.not_digit and matchShorthand(.not_digit, cp)) or
            (cls.word and matchShorthand(.word, cp)) or
            (cls.not_word and matchShorthand(.not_word, cp)) or
            (cls.space and matchShorthand(.space, cp)) or
            (cls.not_space and matchShorthand(.not_space, cp));
        if (!hit) {
            const alt: ?u32 = if (self.re.flags.ignore_case) altFold(cp) else null;
            for (cls.ranges) |r| {
                if ((cp >= r.lo and cp <= r.hi) or (alt != null and alt.? >= r.lo and alt.? <= r.hi)) {
                    hit = true;
                    break;
                }
            }
        }

        return if (cls.negated) !hit else hit;
    }

    fn runRepeat(self: *RegexVm, r: anytype, pos: usize) bool {
        const iter = self.counters[r.slot];
        const prev_pos = self.marks[r.slot];
        if (iter > r.min and pos == prev_pos) return false;
        if (iter < r.min) return self.runRepeatBody(r, pos, iter);
        if (r.max) |m| {
            if (iter >= m) {
                return self.run(r.after, pos);
            }
        }

        if (r.greedy) {
            if (self.runRepeatBody(r, pos, iter)) return true;
            return self.run(r.after, pos);
        }

        if (self.run(r.after, pos)) return true;
        return self.runRepeatBody(r, pos, iter);
    }

    fn runRepeatBody(self: *RegexVm, r: anytype, pos: usize, iter: usize) bool {
        const saved_cnt = self.counters[r.slot];
        const saved_mark = self.marks[r.slot];
        const cap_n = r.cap_count;
        if (cap_n == 0) {
            self.counters[r.slot] = iter + 1;
            self.marks[r.slot] = pos;
            if (self.run(r.body, pos)) return true;
            self.counters[r.slot] = saved_cnt;
            self.marks[r.slot] = saved_mark;
            return false;
        }

        if (cap_n == 1) {
            const first = r.first_cap - 1;
            const saved_s = self.starts[first];
            const saved_e = self.ends[first];
            self.starts[first] = null;
            self.ends[first] = null;
            self.counters[r.slot] = iter + 1;
            self.marks[r.slot] = pos;
            if (self.run(r.body, pos)) return true;
            self.counters[r.slot] = saved_cnt;
            self.marks[r.slot] = saved_mark;
            self.starts[first] = saved_s;
            self.ends[first] = saved_e;
            return false;
        }

        return @call(.never_inline, runRepeatBodyCaps, .{ self, r.slot, r.body, r.first_cap - 1, cap_n, pos, iter });
    }

    fn runRepeatBodyCaps(self: *RegexVm, slot: usize, body: usize, first: usize, cap_n: usize, pos: usize, iter: usize) bool {
        const saved_cnt = self.counters[slot];
        const saved_mark = self.marks[slot];
        var snap: CapSave = .{};
        snap.save(self.starts[first..][0..cap_n], self.ends[first..][0..cap_n]);
        defer snap.deinit();

        @memset(self.starts[first..][0..cap_n], null);
        @memset(self.ends[first..][0..cap_n], null);
        self.counters[slot] = iter + 1;
        self.marks[slot] = pos;
        if (self.run(body, pos)) return true;
        self.counters[slot] = saved_cnt;
        self.marks[slot] = saved_mark;
        snap.restore(self.starts[first..][0..cap_n], self.ends[first..][0..cap_n]);
        return false;
    }

    fn stepChar(self: *const RegexVm, ch: u16, pos: *usize) bool {
        const uni = self.re.flags.isUnicode();
        if (self.backward) {
            if (pos.* == 0) return false;
            if (foldChar(self.input[pos.* - 1], self.re.flags.ignore_case, uni) != foldChar(ch, self.re.flags.ignore_case, uni)) {
                return false;
            }

            pos.* -= 1;
            return true;
        }

        if (pos.* >= self.input.len) return false;
        if (foldChar(self.input[pos.*], self.re.flags.ignore_case, uni) != foldChar(ch, self.re.flags.ignore_case, uni)) {
            return false;
        }

        pos.* += 1;
        return true;
    }

    fn stepUnit(self: *const RegexVm, inst: RegInst, pos: *usize) bool {
        const uni = self.re.flags.isUnicode();
        const idx = if (self.backward) blk: {
            if (pos.* == 0) return false;
            break :blk RegexBuiltin.retreatIndex(self.input, pos.*, uni);
        } else blk: {
            if (pos.* >= self.input.len) return false;
            break :blk pos.*;
        };
        const u = self.input[idx];
        const cp: u32 = if (uni and idx + 1 < self.input.len and u >= 0xD800 and u <= 0xDBFF and self.input[idx + 1] >= 0xDC00 and self.input[idx + 1] <= 0xDFFF)
            0x10000 + ((@as(u32, u - 0xD800) << 10) | @as(u32, self.input[idx + 1] - 0xDC00))
        else
            @as(u32, u);
        const ok = switch (inst) {
            .any => self.re.flags.dot_all or !isLineTerminator(cp),
            .shorthand => |sh| matchShorthand(sh, cp),
            .class => |cls_idx| self.matchClass(cls_idx, cp),
            else => unreachable,
        };
        if (!ok) return false;
        pos.* = if (self.backward) idx else RegexBuiltin.advanceIndex(self.input, idx, uni);
        return true;
    }

    fn stepBackref(self: *const RegexVm, gid: usize, pos: *usize) bool {
        const gs = self.starts[gid - 1];
        const ge = self.ends[gid - 1];
        if (gs == null or ge == null) return true;
        const slice = self.input[gs.?..ge.?];
        const uni = self.re.flags.isUnicode();
        if (self.backward) {
            if (pos.* < slice.len) return false;
            const start_cmp = pos.* - slice.len;
            for (slice, 0..) |ch, k| {
                if (foldChar(self.input[start_cmp + k], self.re.flags.ignore_case, uni) != foldChar(ch, self.re.flags.ignore_case, uni)) {
                    return false;
                }
            }

            pos.* = start_cmp;
            return true;
        }

        if (pos.* + slice.len > self.input.len) return false;
        for (slice, 0..) |ch, k| {
            if (foldChar(self.input[pos.* + k], self.re.flags.ignore_case, uni) != foldChar(ch, self.re.flags.ignore_case, uni)) {
                return false;
            }
        }

        pos.* += slice.len;
        return true;
    }

    fn runAssertion(self: *RegexVm, positive: bool, body: usize, next: usize, pos: usize, is_behind: bool) bool {
        if (self.starts.len > 0) {
            return @call(.never_inline, runAssertionCaps, .{ self, positive, body, next, pos, is_behind });
        }

        const prev_dir = self.backward;
        self.backward = is_behind;
        const matched = self.run(body, pos);
        self.backward = prev_dir;
        if (self.steps > max_steps or matched != positive) return false;
        return self.run(next, pos);
    }

    fn runAssertionCaps(self: *RegexVm, positive: bool, body: usize, next: usize, pos: usize, is_behind: bool) bool {
        var snap: CapSave = .{};
        snap.save(self.starts, self.ends);
        defer snap.deinit();

        const prev_dir = self.backward;
        self.backward = is_behind;
        const matched = self.run(body, pos);
        self.backward = prev_dir;
        if (self.steps > max_steps or matched != positive) {
            snap.restore(self.starts, self.ends);
            return false;
        }

        if (!positive) snap.restore(self.starts, self.ends);
        if (self.run(next, pos)) return true;
        snap.restore(self.starts, self.ends);
        return false;
    }

    fn run(self: *RegexVm, start_pc: usize, start_pos: usize) bool {
        var pc = start_pc;
        var pos = start_pos;
        while (true) {
            self.steps += 1;
            if (self.steps > max_steps) return false;
            switch (self.re.code[pc]) {
                .match => {
                    self.end_pos = pos;
                    return true;
                },
                .char => |ch| {
                    if (!self.stepChar(ch, &pos)) return false;
                    pc += 1;
                },
                .any, .shorthand, .class => {
                    if (!self.stepUnit(self.re.code[pc], &pos)) return false;
                    pc += 1;
                },
                .anchor_start => {
                    if (pos != 0 and (!self.re.flags.multiline or !isLineTerminator(self.input[pos - 1]))) {
                        return false;
                    }

                    pc += 1;
                },
                .anchor_end => {
                    if (pos != self.input.len and (!self.re.flags.multiline or !isLineTerminator(self.input[pos]))) {
                        return false;
                    }

                    pc += 1;
                },
                .word_boundary => |positive| {
                    const left = pos > 0 and isWordChar(self.input[pos - 1]);
                    const right = pos < self.input.len and isWordChar(self.input[pos]);
                    if ((left != right) != positive) return false;
                    pc += 1;
                },
                .backref => |gid| {
                    if (!self.stepBackref(gid, &pos)) return false;
                    pc += 1;
                },
                .save_start => |gid| {
                    const prev = self.starts[gid - 1];
                    self.starts[gid - 1] = pos;
                    if (self.run(pc + 1, pos)) return true;
                    self.starts[gid - 1] = prev;
                    return false;
                },
                .save_end => |gid| {
                    const prev = self.ends[gid - 1];
                    self.ends[gid - 1] = pos;
                    if (self.run(pc + 1, pos)) return true;
                    self.ends[gid - 1] = prev;
                    return false;
                },
                .split => |s| {
                    if (self.run(s.a, pos)) return true;
                    pc = s.b;
                },
                .jmp => |target| pc = target,
                .rep_init => |slot| {
                    const prev_c = self.counters[slot];
                    const prev_m = self.marks[slot];
                    self.counters[slot] = 0;
                    self.marks[slot] = std.math.maxInt(usize);
                    if (self.run(pc + 1, pos)) return true;
                    self.counters[slot] = prev_c;
                    self.marks[slot] = prev_m;
                    return false;
                },
                .rep_step => |r| return self.runRepeat(r, pos),
                .lookahead => |la| return self.runAssertion(la.positive, la.body, la.next, pos, false),
                .lookbehind => |lb| return self.runAssertion(lb.positive, lb.body, lb.next, pos, true),
            }
        }
    }

    fn execCore(re: *const RegexObject, input: []const u16, from: usize, anchored: bool, comptime with_groups: bool, gbuf: ?[]?Span) ?(if (with_groups) Match else Span) {
        const start_anchored = !re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        if (start_anchored and from > 0) return null;
        const only_once = anchored or start_anchored;
        const lead_pc: usize = if (start_anchored) 1 else 0;
        const lead_char: ?u16 = if (!re.flags.ignore_case and re.code.len > lead_pc and re.code[lead_pc] == .char) blk: {
            const c = re.code[lead_pc].char;
            break :blk if (!re.flags.isUnicode() or c < 0xD800 or c > 0xDFFF) c else null;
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
        const starts = if (heap_caps) allocator.alloc(?usize, cap_n) catch @panic("out of memory") else starts_buf[0..cap_n];
        const ends = if (heap_caps) allocator.alloc(?usize, cap_n) catch @panic("out of memory") else ends_buf[0..cap_n];
        const counters = if (heap_reps) allocator.alloc(usize, rep_n) catch @panic("out of memory") else cnt_buf[0..rep_n];
        const marks = if (heap_reps) allocator.alloc(usize, rep_n) catch @panic("out of memory") else mark_buf[0..rep_n];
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

            var vm = RegexVm{ .re = re, .input = input, .starts = starts, .ends = ends, .counters = counters, .marks = marks };
            if (vm.run(0, pos)) {
                if (comptime !with_groups) return .{ .start = pos, .end = vm.end_pos };
                const groups: []?Span = if (cap_n == 0) &.{} else blk: {
                    const g = if (gbuf != null and cap_n <= gbuf.?.len) gbuf.?[0..cap_n] else allocator.alloc(?Span, cap_n) catch @panic("out of memory");
                    for (0..cap_n) |i| {
                        g[i] = if (starts[i] != null and ends[i] != null) .{ .start = starts[i].?, .end = ends[i].? } else null;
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

    fn execAtBuf(re: *const RegexObject, input: []const u16, from: usize, anchored: bool, gbuf: []?Span) ?Match {
        return execCore(re, input, from, anchored, true, gbuf);
    }

    fn testAt(re: *const RegexObject, input: []const u16, from: usize, anchored: bool) ?Span {
        return execCore(re, input, from, anchored, false, null);
    }
};
