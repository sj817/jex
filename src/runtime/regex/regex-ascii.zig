// Pure ASCII ([]const u8) zero-widening RegExp NFA engine and fast replace/split helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CharClass = _zls.CharClass;
const RegInst = _zls.RegInst;
const RegexAsciiExec = _zls.RegexAsciiExec;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const Shorthand = _zls.Shorthand;
// @jex-zls:end
pub const RegexAscii = struct {
    re: *const RegexObject,
    input: []const u8,
    starts: []?usize,
    ends: []?usize,
    counters: []usize,
    marks: []usize,
    steps: usize = 0,
    end_pos: usize = 0,
    backward: bool = false,

    const max_steps: usize = 500_000;
    const max_stack_caps: usize = 64;
    const max_stack_reps: usize = 8;

    inline fn canUse(re: *const RegexObject, bytes: []const u8) bool {
        return !re.flags.isUnicode() and Builtins.isAscii(bytes);
    }

    inline fn isLineTerm(b: u8) bool {
        return b == '\n' or b == '\r';
    }

    inline fn isWordByte(b: u8) bool {
        return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_';
    }

    inline fn isSpaceByte(b: u8) bool {
        return (b >= 0x09 and b <= 0x0D) or b == 0x20;
    }

    inline fn foldByte(b: u8, ignore_case: bool) u8 {
        if (ignore_case and b >= 'A' and b <= 'Z') return b + 32;
        return b;
    }

    inline fn matchShorthand(kind: Shorthand, b: u8) bool {
        return switch (kind) {
            .digit => b >= '0' and b <= '9',
            .not_digit => !(b >= '0' and b <= '9'),
            .word => isWordByte(b),
            .not_word => !isWordByte(b),
            .space => isSpaceByte(b),
            .not_space => !isSpaceByte(b),
        };
    }

    inline fn matchClass(cls: CharClass, b: u8) bool {
        return ((cls.ascii_mask >> @intCast(b)) & 1) != 0;
    }

    fn runRepeat(self: *RegexAscii, r: anytype, pos: usize) bool {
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

    fn runRepeatBody(self: *RegexAscii, r: anytype, pos: usize, iter: usize) bool {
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

        return @call(
            .never_inline,
            runRepeatBodyCaps,
            .{ self, r.slot, r.body, r.first_cap - 1, cap_n, pos, iter },
        );
    }

    fn runRepeatBodyCaps(
        self: *RegexAscii,
        slot: usize,
        body: usize,
        first: usize,
        cap_n: usize,
        pos: usize,
        iter: usize,
    ) bool {
        const saved_cnt = self.counters[slot];
        const saved_mark = self.marks[slot];
        var snap: RegexVm.CapSave = .{};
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

    inline fn stepChar(self: *const RegexAscii, ch: u16, pos: *usize) bool {
        if (ch >= 128) return false;
        const target = foldByte(@intCast(ch), self.re.flags.ignore_case);
        if (self.backward) {
            if (pos.* == 0) return false;
            if (foldByte(self.input[pos.* - 1], self.re.flags.ignore_case) != target) {
                return false;
            }

            pos.* -= 1;
            return true;
        }

        if (pos.* >= self.input.len) return false;
        if (foldByte(self.input[pos.*], self.re.flags.ignore_case) != target) return false;
        pos.* += 1;
        return true;
    }

    inline fn stepUnit(self: *const RegexAscii, inst: RegInst, pos: *usize) bool {
        const idx = if (self.backward) blk: {
            if (pos.* == 0) return false;
            break :blk pos.* - 1;
        } else blk: {
            if (pos.* >= self.input.len) return false;
            break :blk pos.*;
        };
        const b = self.input[idx];
        const ok = switch (inst) {
            .any => self.re.flags.dot_all or !isLineTerm(b),
            .shorthand => |sh| matchShorthand(sh, b),
            .class => |cls_idx| matchClass(self.re.classes[cls_idx], b),
            else => unreachable,
        };
        if (!ok) return false;
        pos.* = if (self.backward) idx else idx + 1;
        return true;
    }

    fn stepBackref(self: *const RegexAscii, gid: usize, pos: *usize) bool {
        const gs = self.starts[gid - 1];
        const ge = self.ends[gid - 1];
        if (gs == null or ge == null) return true;
        const slice = self.input[gs.?..ge.?];
        const ic = self.re.flags.ignore_case;
        if (self.backward) {
            if (pos.* < slice.len) return false;
            const start_cmp = pos.* - slice.len;
            for (slice, 0..) |ch, k| {
                if (foldByte(self.input[start_cmp + k], ic) != foldByte(ch, ic)) return false;
            }

            pos.* = start_cmp;
            return true;
        }

        if (pos.* + slice.len > self.input.len) return false;
        for (slice, 0..) |ch, k| {
            if (foldByte(self.input[pos.* + k], ic) != foldByte(ch, ic)) return false;
        }

        pos.* += slice.len;
        return true;
    }

    fn runAssertion(
        self: *RegexAscii,
        positive: bool,
        body: usize,
        next: usize,
        pos: usize,
        is_behind: bool,
    ) bool {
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

    fn runAssertionCaps(
        self: *RegexAscii,
        positive: bool,
        body: usize,
        next: usize,
        pos: usize,
        is_behind: bool,
    ) bool {
        var snap: RegexVm.CapSave = .{};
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

    fn run(self: *RegexAscii, start_pc: usize, start_pos: usize) bool {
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
                    if (pos != 0 and (!self.re.flags.multiline or !isLineTerm(self.input[pos - 1]))) {
                        return false;
                    }

                    pc += 1;
                },
                .anchor_end => {
                    if (pos != self.input.len and
                        (!self.re.flags.multiline or !isLineTerm(self.input[pos])))
                    {
                        return false;
                    }

                    pc += 1;
                },
                .word_boundary => |positive| {
                    const left = pos > 0 and isWordByte(self.input[pos - 1]);
                    const right = pos < self.input.len and isWordByte(self.input[pos]);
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

    fn execCore(
        re: *const RegexObject,
        input: []const u8,
        from: usize,
        anchored: bool,
        out_buf: []?RegexVm.Span,
        want_groups: bool,
    ) ?RegexVm.Match {
        return RegexAsciiExec.execCore(re, input, from, anchored, out_buf, want_groups);
    }

    fn execAt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Match {
        return RegexAsciiExec.execAt(re, input, from, anchored);
    }

    fn execAtBuf(
        re: *const RegexObject,
        input: []const u8,
        from: usize,
        anchored: bool,
        out_buf: []?RegexVm.Span,
    ) ?RegexVm.Match {
        return RegexAsciiExec.execAtBuf(re, input, from, anchored, out_buf);
    }

    fn testAt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Span {
        return RegexAsciiExec.testAt(re, input, from, anchored);
    }
};
