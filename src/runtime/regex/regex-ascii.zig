// Pure ASCII ([]const u8) zero-widening RegExp NFA engine and fast replace/split helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CharClass = _zls.CharClass;
const Collection = _zls.Collection;
const RegInst = _zls.RegInst;
const RegexCache = _zls.RegexCache;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const Shorthand = _zls.Shorthand;
const String = _zls.String;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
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
    const max_stack_caps: usize = 16;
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
        if (r.max) |m| if (iter >= m) return self.run(r.after, pos);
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
        return @call(.never_inline, runRepeatBodyCaps, .{ self, r.slot, r.body, r.first_cap - 1, cap_n, pos, iter });
    }
    fn runRepeatBodyCaps(self: *RegexAscii, slot: usize, body: usize, first: usize, cap_n: usize, pos: usize, iter: usize) bool {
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
            if (foldByte(self.input[pos.* - 1], self.re.flags.ignore_case) != target) return false;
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
    fn runAssertion(self: *RegexAscii, positive: bool, body: usize, next: usize, pos: usize, is_behind: bool) bool {
        if (self.starts.len > 0) return @call(.never_inline, runAssertionCaps, .{ self, positive, body, next, pos, is_behind });
        const prev_dir = self.backward;
        self.backward = is_behind;
        const matched = self.run(body, pos);
        self.backward = prev_dir;
        if (self.steps > max_steps or matched != positive) return false;
        return self.run(next, pos);
    }
    fn runAssertionCaps(self: *RegexAscii, positive: bool, body: usize, next: usize, pos: usize, is_behind: bool) bool {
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
                    if (pos != 0 and (!self.re.flags.multiline or !isLineTerm(self.input[pos - 1]))) return false;
                    pc += 1;
                },
                .anchor_end => {
                    if (pos != self.input.len and (!self.re.flags.multiline or !isLineTerm(self.input[pos]))) return false;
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
    inline fn findLeadPos(input: []const u8, pos: usize, lead_b: u8, ic_alpha: bool) ?usize {
        if (ic_alpha) {
            const lo: u8 = lead_b | 0x20;
            const hi: u8 = lo - 32;
            const pair = [2]u8{ lo, hi };
            return std.mem.indexOfAnyPos(u8, input, pos, &pair);
        }
        return std.mem.indexOfScalarPos(u8, input, pos, lead_b);
    }
    inline fn findMaskPos(input: []const u8, pos: usize, mask: u128) ?usize {
        const lo: u64 = @truncate(mask);
        const hi: u64 = @truncate(mask >> 64);
        var p = pos;
        while (p < input.len) : (p += 1) {
            const b = input[p];
            const word = if (b < 64) lo else hi;
            if (((word >> @intCast(b & 63)) & 1) != 0) return p;
        }
        return null;
    }
    inline fn findQuickCheck(input: []const u8, pos: usize, meta: RegexCache.FastMeta) ?usize {
        var p = pos;
        if (meta.qc_len == 4) {
            const m = meta.qc_mask;
            const v = meta.qc_val;
            while (p + 4 <= input.len) : (p += 1) {
                if ((std.mem.readInt(u32, input[p..][0..4], .little) & m) == v) return p;
            }
            return null;
        }
        const m: u16 = @truncate(meta.qc_mask);
        const v: u16 = @truncate(meta.qc_val);
        while (p + 2 <= input.len) : (p += 1) {
            if ((std.mem.readInt(u16, input[p..][0..2], .little) & m) == v) return p;
        }
        return null;
    }
    inline fn skipToAnchor(input: []const u8, pos: usize, meta: RegexCache.FastMeta, next_h: *usize) ?usize {
        const off: usize = meta.anchor_off;
        if (pos + off >= input.len) return null;
        if (next_h.* < pos + off or next_h.* == std.math.maxInt(usize)) {
            const h = findLeadPos(input, pos + off, meta.anchor_byte, meta.anchor_ic) orelse return null;
            next_h.* = h;
            if (!meta.has_back_walk) return pos;
            var q = h;
            const m = meta.lead_rep_cls;
            while (q > pos and ((m >> @intCast(input[q - 1])) & 1) != 0) q -= 1;
            return q;
        }
        return pos;
    }
    inline fn matchFastAlt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Span {
        var p = from;
        const base = re.fast_base_mask;
        const alt = re.fast_alt_mask;
        const n = re.fast_pref_count;
        while (p < input.len) {
            const hit = if (anchored) p else (findMaskPos(input, p, alt) orelse return null);
            const b = input[hit];
            if (((base >> @intCast(b)) & 1) != 0) return .{ .start = hit, .end = hit + 1 };
            if (anchored and ((alt >> @intCast(b)) & 1) == 0) return null;
            var pi: usize = 0;
            while (pi < n) : (pi += 1) {
                const plen: usize = re.fast_pref_lens[pi];
                if (b == re.fast_prefs[pi][0] and hit + plen <= input.len and std.mem.eql(u8, input[hit .. hit + plen], re.fast_prefs[pi][0..plen])) {
                    return .{ .start = hit, .end = hit + plen };
                }
            }
            if (anchored) return null;
            p = hit + 1;
        }
        return null;
    }
    inline fn checkByteInst(re: *const RegexObject, inst: RegInst, b: u8) ?bool {
        return switch (inst) {
            .char => |ch| if (ch >= 128) null else foldByte(b, re.flags.ignore_case) == foldByte(@intCast(ch), re.flags.ignore_case),
            .class => |cls_idx| matchClass(re.classes[cls_idx], b),
            .shorthand => |sh| matchShorthand(sh, b),
            else => null,
        };
    }
    fn matchAnchoredPrefix(re: *const RegexObject, input: []const u8, pos: usize, start_pc: usize) bool {
        var pc = start_pc;
        var off: usize = 0;
        const ic = re.flags.ignore_case;
        var skipped_rep = false;
        while (pc < re.code.len) {
            switch (re.code[pc]) {
                .save_start, .save_end => pc += 1,
                .char, .class, .shorthand => {
                    if (pos + off >= input.len) {
                        return switch (re.code[pc]) {
                            .char => |ch| ch >= 128,
                            else => false,
                        };
                    }
                    const ok = checkByteInst(re, re.code[pc], input[pos + off]) orelse return true;
                    if (!ok) return false;
                    off += 1;
                    pc += 1;
                },
                .rep_init => {
                    if (skipped_rep or pc + 1 >= re.code.len or re.code[pc + 1] != .rep_step) return true;
                    const r = re.code[pc + 1].rep_step;
                    const max_n = r.max orelse return true;
                    if (r.min != 0 or r.body >= re.code.len or re.code[r.body] != .char or re.code[r.body].char >= 128) return true;
                    if (r.body + 1 >= re.code.len or re.code[r.body + 1] != .jmp or re.code[r.body + 1].jmp != pc + 1) return true;
                    const rep_b = foldByte(@intCast(re.code[r.body].char), ic);
                    var after_pc = r.after;
                    while (after_pc < re.code.len and (re.code[after_pc] == .save_start or re.code[after_pc] == .save_end)) after_pc += 1;
                    if (after_pc >= re.code.len) return true;
                    const after_accepts_rep = checkByteInst(re, re.code[after_pc], rep_b) orelse return true;
                    if (after_accepts_rep) return true;
                    const limit = @min(input.len, pos + off + max_n);
                    while (pos + off < limit and foldByte(input[pos + off], ic) == rep_b) off += 1;
                    skipped_rep = true;
                    pc = after_pc;
                },
                else => return true,
            }
        }
        return true;
    }
    fn execCore(re: *const RegexObject, input: []const u8, from: usize, anchored: bool, comptime with_groups: bool, ext_groups: ?[]?RegexVm.Span) ?(if (with_groups) RegexVm.Match else RegexVm.Span) {
        if (re.fast_alt_mask != 0) {
            const sp = matchFastAlt(re, input, from, anchored) orelse return null;
            return if (comptime with_groups) .{ .re = re, .start = sp.start, .end = sp.end, .groups = &.{} } else sp;
        }
        if (re.code.len == 2 and re.code[0] == .class and re.code[1] == .match and re.capture_count == 0) {
            const mask = re.classes[re.code[0].class].ascii_mask;
            const hit = if (anchored) (if (from < input.len and ((mask >> @intCast(input[from])) & 1) != 0) from else return null) else (findMaskPos(input, from, mask) orelse return null);
            return if (comptime with_groups) .{ .re = re, .start = hit, .end = hit + 1, .groups = &.{} } else .{ .start = hit, .end = hit + 1 };
        }
        const start_anchored = !re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        if (start_anchored and from > 0) return null;
        const ml_anchored = re.flags.multiline and re.code.len > 0 and re.code[0] == .anchor_start;
        const only_once = anchored or start_anchored;
        const lead_pc: usize = if (start_anchored or ml_anchored) 1 else 0;
        if (only_once and !matchAnchoredPrefix(re, input, from, lead_pc)) return null;
        var has_lead = false;
        var lead_b: u8 = 0;
        var lead_ic_alpha = false;
        var has_cls_lead = false;
        var lead_mask: u128 = 0;
        if (!only_once and !ml_anchored and re.code.len > 0) {
            if (re.code[0] == .char and re.code[0].char < 128) {
                has_lead = true;
                lead_b = @intCast(re.code[0].char);
                lead_ic_alpha = re.flags.ignore_case and ((lead_b >= 'a' and lead_b <= 'z') or (lead_b >= 'A' and lead_b <= 'Z'));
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
        const meta = if (!only_once and !ml_anchored) RegexCache.getMeta(re) else RegexCache.FastMeta{};
        var next_anchor_h: usize = std.math.maxInt(usize);
        var pos = from;
        while (pos <= input.len) {
            if (ml_anchored and !matchAnchoredPrefix(re, input, pos, 1)) {
                if (pos == input.len) break;
                const nl = std.mem.indexOfAnyPos(u8, input, pos, "\r\n") orelse return null;
                pos = nl + 1;
                continue;
            }
            if (meta.qc_len != 0) pos = findQuickCheck(input, pos, meta) orelse return null else if (meta.anchor_off != 0) pos = skipToAnchor(input, pos, meta, &next_anchor_h) orelse return null else if (has_lead and !only_once) pos = findLeadPos(input, pos, lead_b, lead_ic_alpha) orelse return null else if (has_cls_lead and !only_once) pos = findMaskPos(input, pos, lead_mask) orelse return null;
            if (cap_n > 0) {
                @memset(starts, null);
                @memset(ends, null);
            }
            if (rep_n > 0) {
                @memset(counters, 0);
                @memset(marks, std.math.maxInt(usize));
            }
            var vm = RegexAscii{ .re = re, .input = input, .starts = starts, .ends = ends, .counters = counters, .marks = marks };
            if (vm.run(0, pos)) {
                if (comptime !with_groups) return .{ .start = pos, .end = vm.end_pos };
                const groups: []?RegexVm.Span = if (cap_n == 0) &.{} else blk: {
                    const g = if (ext_groups) |eg| eg[0..cap_n] else allocator.alloc(?RegexVm.Span, cap_n) catch @panic("out of memory");
                    for (0..cap_n) |i| {
                        g[i] = if (starts[i] != null and ends[i] != null) .{ .start = starts[i].?, .end = ends[i].? } else null;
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
    fn execAtBuf(re: *const RegexObject, input: []const u8, from: usize, anchored: bool, buf: []?RegexVm.Span) ?RegexVm.Match {
        return execCore(re, input, from, anchored, true, if (re.capture_count <= buf.len) buf else null);
    }
    fn testAt(re: *const RegexObject, input: []const u8, from: usize, anchored: bool) ?RegexVm.Span {
        return execCore(re, input, from, anchored, false, null);
    }
    inline fn sliceV(input_v: V, bytes: []const u8, start: usize, end: usize) V {
        if (start == 0 and end == bytes.len) return input_v.read();
        if (input_v.isStr()) return String.sliceOf(input_v.asStr(), bytes[start..end]);
        return String.copy(bytes[start..end]);
    }
    fn replacePlain(base: V, bytes: []const u8, re: *const RegexObject, rep_bytes: []const u8, is_all: bool) V {
        const first = testAt(re, bytes, 0, re.flags.sticky) orelse return base.read();
        if (!is_all) {
            const total = first.start + rep_bytes.len + (bytes.len - first.end);
            var stack: [256]u8 = undefined;
            const dst = if (total <= 256) stack[0..total] else allocator.alloc(u8, total) catch @panic("out of memory");
            @memcpy(dst[0..first.start], bytes[0..first.start]);
            @memcpy(dst[first.start..][0..rep_bytes.len], rep_bytes);
            @memcpy(dst[first.start + rep_bytes.len .. total], bytes[first.end..]);
            return if (total <= 256) String.copy(dst) else String.adopt(dst);
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, bytes[0..first.start]) catch @panic("out of memory");
        out.appendSlice(allocator, rep_bytes) catch @panic("out of memory");
        var last_end = first.end;
        var pos = if (first.end == first.start) first.end + 1 else first.end;
        while (pos <= bytes.len) {
            const sp = testAt(re, bytes, pos, re.flags.sticky) orelse break;
            out.appendSlice(allocator, bytes[last_end..sp.start]) catch @panic("out of memory");
            out.appendSlice(allocator, rep_bytes) catch @panic("out of memory");
            last_end = sp.end;
            pos = if (sp.end == sp.start) sp.end + 1 else sp.end;
        }
        out.appendSlice(allocator, bytes[last_end..]) catch @panic("out of memory");
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn split(base: V, bytes: []const u8, re: *const RegexObject, limit: usize) V {
        if (limit == 0) return Collection.make(true, &.{});
        if (bytes.len == 0) return if (testAt(re, bytes, 0, true) != null) Collection.make(true, &.{}) else Collection.make(true, &.{str("")});
        const res = Collection.make(true, &.{});
        var last_end: usize = 0;
        var pos: usize = 0;
        while (pos < bytes.len) {
            if (re.capture_count == 0) {
                const sp = testAt(re, bytes, pos, false) orelse break;
                if (sp.start == bytes.len) break;
                if (sp.end == last_end and sp.start == last_end) {
                    pos = sp.end + 1;
                    continue;
                }
                res.asCol().pushItem(sliceV(base, bytes, last_end, sp.start));
                if (res.asCol().items.len == limit) return res;
                last_end = sp.end;
                pos = if (sp.end == sp.start) sp.end + 1 else sp.end;
                continue;
            }
            const m = execAt(re, bytes, pos, false) orelse break;
            defer m.deinit();
            if (m.start == bytes.len) break;
            if (m.end == last_end and m.start == last_end) {
                pos = m.end + 1;
                continue;
            }
            res.asCol().pushItem(sliceV(base, bytes, last_end, m.start));
            if (res.asCol().items.len == limit) return res;
            for (m.groups) |g| {
                res.asCol().pushItem(if (g) |sp| sliceV(base, bytes, sp.start, sp.end) else .undef);
                if (res.asCol().items.len == limit) return res;
            }
            last_end = m.end;
            pos = if (m.end == m.start) m.end + 1 else m.end;
        }
        res.asCol().pushItem(sliceV(base, bytes, last_end, bytes.len));
        return res;
    }
};
