// Native backtracking NFA virtual machine for ECMAScript RegExp execution.
const RegexVm = struct {
    const Span = struct { start: usize, end: usize };
    const Match = struct {
        re: *const RegexObject,
        start: usize,
        end: usize,
        groups: []?Span,
        fn deinit(self: Match) void {
            allocator.free(self.groups);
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

    fn foldChar(u: u16, ignore_case: bool) u16 {
        if (!ignore_case) return u;
        if (u >= 'A' and u <= 'Z') return u + 32;
        return u;
    }
    fn isLineTerminator(u: u16) bool {
        return u == '\n' or u == '\r' or u == 0x2028 or u == 0x2029;
    }
    fn isWordChar(u: u16) bool {
        return (u >= 'a' and u <= 'z') or (u >= 'A' and u <= 'Z') or (u >= '0' and u <= '9') or u == '_';
    }
    fn matchShorthand(kind: Shorthand, u: u16) bool {
        return switch (kind) {
            .digit => u >= '0' and u <= '9',
            .not_digit => !(u >= '0' and u <= '9'),
            .word => isWordChar(u),
            .not_word => !isWordChar(u),
            .space => NumberBuiltin.isSpaceUnit(u),
            .not_space => !NumberBuiltin.isSpaceUnit(u),
        };
    }
    fn matchClass(self: *const RegexVm, cls_idx: usize, u: u16) bool {
        const cls = self.re.classes[cls_idx];
        var hit = (cls.digit and matchShorthand(.digit, u)) or
            (cls.not_digit and matchShorthand(.not_digit, u)) or
            (cls.word and matchShorthand(.word, u)) or
            (cls.not_word and matchShorthand(.not_word, u)) or
            (cls.space and matchShorthand(.space, u)) or
            (cls.not_space and matchShorthand(.not_space, u));
        if (!hit) {
            const alt: ?u16 = if (!self.re.flags.ignore_case) null else if (u >= 'a' and u <= 'z') u - 32 else if (u >= 'A' and u <= 'Z') u + 32 else null;
            for (cls.ranges) |r| {
                if ((u >= r.lo and u <= r.hi) or (alt != null and alt.? >= r.lo and alt.? <= r.hi)) {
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
        if (r.max) |m| if (iter >= m) return self.run(r.after, pos);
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
        var saved_s: []?usize = &.{};
        var saved_e: []?usize = &.{};
        if (cap_n > 0) {
            const first = r.first_cap - 1;
            saved_s = allocator.dupe(?usize, self.starts[first..][0..cap_n]) catch @panic("out of memory");
            saved_e = allocator.dupe(?usize, self.ends[first..][0..cap_n]) catch @panic("out of memory");
            @memset(self.starts[first..][0..cap_n], null);
            @memset(self.ends[first..][0..cap_n], null);
        }
        defer if (cap_n > 0) {
            allocator.free(saved_s);
            allocator.free(saved_e);
        };
        self.counters[r.slot] = iter + 1;
        self.marks[r.slot] = pos;
        if (self.run(r.body, pos)) return true;
        self.counters[r.slot] = saved_cnt;
        self.marks[r.slot] = saved_mark;
        if (cap_n > 0) {
            const first = r.first_cap - 1;
            @memcpy(self.starts[first..][0..cap_n], saved_s);
            @memcpy(self.ends[first..][0..cap_n], saved_e);
        }
        return false;
    }

    fn stepChar(self: *const RegexVm, ch: u16, pos: *usize) bool {
        if (self.backward) {
            if (pos.* == 0) return false;
            if (foldChar(self.input[pos.* - 1], self.re.flags.ignore_case) != foldChar(ch, self.re.flags.ignore_case)) return false;
            pos.* -= 1;
            return true;
        }
        if (pos.* >= self.input.len) return false;
        if (foldChar(self.input[pos.*], self.re.flags.ignore_case) != foldChar(ch, self.re.flags.ignore_case)) return false;
        pos.* += 1;
        return true;
    }

    fn stepUnit(self: *const RegexVm, inst: RegInst, pos: *usize) bool {
        const idx = if (self.backward) blk: {
            if (pos.* == 0) return false;
            break :blk RegexBuiltin.retreatIndex(self.input, pos.*, self.re.flags.unicode);
        } else blk: {
            if (pos.* >= self.input.len) return false;
            break :blk pos.*;
        };
        const u = self.input[idx];
        const ok = switch (inst) {
            .any => self.re.flags.dot_all or !isLineTerminator(u),
            .shorthand => |sh| matchShorthand(sh, u),
            .class => |cls_idx| self.matchClass(cls_idx, u),
            else => unreachable,
        };
        if (!ok) return false;
        pos.* = if (self.backward) idx else RegexBuiltin.advanceIndex(self.input, idx, self.re.flags.unicode);
        return true;
    }

    fn stepBackref(self: *const RegexVm, gid: usize, pos: *usize) bool {
        const gs = self.starts[gid - 1];
        const ge = self.ends[gid - 1];
        if (gs == null or ge == null) return true;
        const slice = self.input[gs.?..ge.?];
        if (self.backward) {
            if (pos.* < slice.len) return false;
            const start_cmp = pos.* - slice.len;
            for (slice, 0..) |ch, k| {
                if (foldChar(self.input[start_cmp + k], self.re.flags.ignore_case) != foldChar(ch, self.re.flags.ignore_case)) return false;
            }
            pos.* = start_cmp;
            return true;
        }
        if (pos.* + slice.len > self.input.len) return false;
        for (slice, 0..) |ch, k| {
            if (foldChar(self.input[pos.* + k], self.re.flags.ignore_case) != foldChar(ch, self.re.flags.ignore_case)) return false;
        }
        pos.* += slice.len;
        return true;
    }

    fn runAssertion(self: *RegexVm, positive: bool, body: usize, next: usize, pos: usize, is_behind: bool) bool {
        const cap_n = self.starts.len;
        const saved_s = allocator.dupe(?usize, self.starts) catch @panic("out of memory");
        const saved_e = allocator.dupe(?usize, self.ends) catch @panic("out of memory");
        defer allocator.free(saved_s);
        defer allocator.free(saved_e);
        const prev_dir = self.backward;
        self.backward = is_behind;
        const matched = self.run(body, pos);
        self.backward = prev_dir;
        if (self.steps > max_steps or matched != positive) {
            @memcpy(self.starts[0..cap_n], saved_s);
            @memcpy(self.ends[0..cap_n], saved_e);
            return false;
        }
        if (!positive) {
            @memcpy(self.starts[0..cap_n], saved_s);
            @memcpy(self.ends[0..cap_n], saved_e);
        }
        if (self.run(next, pos)) return true;
        @memcpy(self.starts[0..cap_n], saved_s);
        @memcpy(self.ends[0..cap_n], saved_e);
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
                    if (pos != 0 and (!self.re.flags.multiline or !isLineTerminator(self.input[pos - 1]))) return false;
                    pc += 1;
                },
                .anchor_end => {
                    if (pos != self.input.len and (!self.re.flags.multiline or !isLineTerminator(self.input[pos]))) return false;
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

    fn execAt(re: *const RegexObject, input: []const u16, from: usize, anchored: bool) ?Match {
        const starts = allocator.alloc(?usize, re.capture_count) catch @panic("out of memory");
        const ends = allocator.alloc(?usize, re.capture_count) catch @panic("out of memory");
        const counters = allocator.alloc(usize, re.rep_slots) catch @panic("out of memory");
        const marks = allocator.alloc(usize, re.rep_slots) catch @panic("out of memory");
        defer {
            allocator.free(starts);
            allocator.free(ends);
            allocator.free(counters);
            allocator.free(marks);
        }
        var pos = from;
        while (pos <= input.len) {
            @memset(starts, null);
            @memset(ends, null);
            @memset(counters, 0);
            @memset(marks, std.math.maxInt(usize));
            var vm = RegexVm{
                .re = re,
                .input = input,
                .starts = starts,
                .ends = ends,
                .counters = counters,
                .marks = marks,
            };
            if (vm.run(0, pos)) {
                const groups = allocator.alloc(?Span, re.capture_count) catch @panic("out of memory");
                for (0..re.capture_count) |i| {
                    groups[i] = if (starts[i] != null and ends[i] != null) .{ .start = starts[i].?, .end = ends[i].? } else null;
                }
                return .{ .re = re, .start = pos, .end = vm.end_pos, .groups = groups };
            }
            if (anchored) return null;
            if (pos == input.len) break;
            pos = RegexBuiltin.advanceIndex(input, pos, re.flags.unicode);
        }
        return null;
    }
};
