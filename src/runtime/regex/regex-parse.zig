// Native ECMAScript RegExp pattern parser & bytecode compiler (UTF-16 code units).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const RegexCache = _zls.RegexCache;
const RegexExt = _zls.RegexExt;
const RegexSet = _zls.RegexSet;
const RegexVClass = _zls.RegexVClass;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexFlags = struct {
    has_indices: bool = false,
    global: bool = false,
    ignore_case: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
    unicode: bool = false,
    unicode_sets: bool = false,
    sticky: bool = false,
    fn isUnicode(self: RegexFlags) bool {
        return self.unicode or self.unicode_sets;
    }
};

pub const Shorthand = enum { digit, not_digit, word, not_word, space, not_space };
pub const CharRange = struct { lo: u32, hi: u32 };
pub const CharClass = struct {
    negated: bool = false,
    exact: bool = false,
    ascii_mask: u128 = 0,
    ranges: []CharRange = &.{},
    digit: bool = false,
    not_digit: bool = false,
    word: bool = false,
    not_word: bool = false,
    space: bool = false,
    not_space: bool = false,
};

pub const RegInst = union(enum) {
    char: u16,
    any,
    shorthand: Shorthand,
    class: usize,
    anchor_start,
    anchor_end,
    word_boundary: bool,
    backref: usize,
    save_start: usize,
    save_end: usize,
    split: struct { a: usize, b: usize },
    jmp: usize,
    rep_init: usize,
    rep_step: struct {
        slot: usize,
        min: usize,
        max: ?usize,
        greedy: bool,
        body: usize,
        after: usize,
        first_cap: usize,
        cap_count: usize,
    },
    lookahead: struct { positive: bool, body: usize, next: usize },
    lookbehind: struct { positive: bool, body: usize, next: usize },
    match,
};

pub const RegexObject = struct {
    source: []u8,
    flags_str: []u8,
    flags: RegexFlags,
    code: []RegInst,
    classes: []CharClass,
    capture_count: usize,
    rep_slots: usize,
    group_names: []?[]u8,
    has_named_groups: bool,
    last_index: f64 = 0.0,
    fast_alt_mask: u128 = 0,
    fast_base_mask: u128 = 0,
    fast_pref_count: u8 = 0,
    fast_pref_lens: [4]u8 = .{ 0, 0, 0, 0 },
    fast_prefs: [4][12]u8 = undefined,
    aot_fn: ?*const fn ([]const u8, *[32]isize) i32 = null,
    fn deinit(self: *RegexObject) void {
        allocator.free(self.source);
        allocator.free(self.flags_str);
        allocator.free(self.code);
        for (self.classes) |cls| allocator.free(cls.ranges);
        allocator.free(self.classes);
        RegexExt.freeGroupNames(self.group_names);
        allocator.destroy(self);
    }
    fn clone(self: *const RegexObject) *RegexObject {
        const copy = allocator.create(RegexObject) catch @panic("out of memory");
        const classes = allocator.alloc(CharClass, self.classes.len) catch @panic("out of memory");
        for (self.classes, 0..) |cls, i| {
            classes[i] = cls;
            classes[i].ranges = allocator.dupe(CharRange, cls.ranges) catch @panic("out of memory");
        }
        copy.* = .{
            .source = allocator.dupe(u8, self.source) catch @panic("out of memory"),
            .flags_str = allocator.dupe(u8, self.flags_str) catch @panic("out of memory"),
            .flags = self.flags,
            .code = allocator.dupe(RegInst, self.code) catch @panic("out of memory"),
            .classes = classes,
            .capture_count = self.capture_count,
            .rep_slots = self.rep_slots,
            .group_names = RegexExt.cloneGroupNames(self.group_names),
            .has_named_groups = self.has_named_groups,
            .last_index = self.last_index,
            .fast_alt_mask = self.fast_alt_mask,
            .fast_base_mask = self.fast_base_mask,
            .fast_pref_count = self.fast_pref_count,
            .fast_pref_lens = self.fast_pref_lens,
            .fast_prefs = self.fast_prefs,
            .aot_fn = self.aot_fn,
        };
        return copy;
    }
};

pub const RegexParser = struct {
    pat: []const u16,
    pos: usize = 0,
    flags: RegexFlags,
    total_caps: usize,
    group_names: []?[]u8,
    has_named_groups: bool,
    backward: bool = false,
    next_cap: usize = 1,
    rep_slots: usize = 0,
    code: std.ArrayList(RegInst) = .empty,
    classes: std.ArrayList(CharClass) = .empty,

    const ParseErr = error{InvalidPattern};
    const CompileErr = error{ InvalidFlags, InvalidPattern };
    fn deinitOnError(self: *RegexParser) void {
        self.code.deinit(allocator);
        for (self.classes.items) |cls| allocator.free(cls.ranges);
        self.classes.deinit(allocator);
        RegexExt.freeGroupNames(self.group_names);
    }
    fn emit(self: *RegexParser, inst: RegInst) usize {
        const idx = self.code.items.len;
        self.code.append(allocator, inst) catch @panic("out of memory");
        return idx;
    }
    fn parseClassAtom(self: *RegexParser, cls: *CharClass, ranges: *std.ArrayList(CharRange)) ParseErr!?u32 {
        const c = self.pat[self.pos];
        self.pos += 1;
        if (c != '\\') {
            if (self.flags.isUnicode() and c >= 0xD800 and c <= 0xDBFF and self.pos < self.pat.len and self.pat[self.pos] >= 0xDC00 and self.pat[self.pos] <= 0xDFFF) {
                const lo = self.pat[self.pos];
                self.pos += 1;
                return 0x10000 + ((@as(u32, c - 0xD800) << 10) | @as(u32, lo - 0xDC00));
            }
            return c;
        }
        if (self.pos >= self.pat.len) return error.InvalidPattern;
        const esc = self.pat[self.pos];
        self.pos += 1;
        switch (esc) {
            'd' => {
                cls.digit = true;
                return null;
            },
            'D' => {
                cls.not_digit = true;
                return null;
            },
            'w' => {
                cls.word = true;
                return null;
            },
            'W' => {
                cls.not_word = true;
                return null;
            },
            's' => {
                cls.space = true;
                return null;
            },
            'S' => {
                cls.not_space = true;
                return null;
            },
            'p', 'P' => {
                if (!self.flags.isUnicode()) return esc;
                var prop: std.ArrayList(CharRange) = .empty;
                defer prop.deinit(allocator);
                try RegexExt.parseUnicodeProp(self.pat, &self.pos, &prop);
                if (esc == 'P') {
                    RegexSet.normalizeRanges(&prop);
                    const inv = RegexSet.complementRanges(prop.items);
                    defer allocator.free(inv);
                    ranges.appendSlice(allocator, inv) catch @panic("out of memory");
                } else {
                    ranges.appendSlice(allocator, prop.items) catch @panic("out of memory");
                }
                return null;
            },
            'b' => return 0x08,
            'n' => return '\n',
            'r' => return '\r',
            't' => return '\t',
            'f' => return 0x0C,
            'v' => return 0x0B,
            '0' => return 0,
            'x' => return RegexExt.parseHex(self.pat, &self.pos, 2) orelse 'x',
            'u' => {
                if (self.flags.isUnicode() and self.pos < self.pat.len and self.pat[self.pos] == '{') {
                    return try RegexExt.parseBracedUnicode(self.pat, &self.pos);
                }
                return RegexExt.parseHex(self.pat, &self.pos, 4) orelse 'u';
            },
            else => return esc,
        }
    }
    fn parseClass(self: *RegexParser) ParseErr!usize {
        var cls: CharClass = .{};
        var ranges: std.ArrayList(CharRange) = .empty;
        errdefer ranges.deinit(allocator);
        if (self.pos < self.pat.len and self.pat[self.pos] == '^') {
            cls.negated = true;
            self.pos += 1;
        }
        while (self.pos < self.pat.len and self.pat[self.pos] != ']') {
            const first = try self.parseClassAtom(&cls, &ranges);
            if (first != null and self.pos + 1 < self.pat.len and self.pat[self.pos] == '-' and self.pat[self.pos + 1] != ']') {
                self.pos += 1;
                const second = try self.parseClassAtom(&cls, &ranges) orelse return error.InvalidPattern;
                if (first.? > second) return error.InvalidPattern;
                ranges.append(allocator, .{ .lo = first.?, .hi = second }) catch @panic("out of memory");
            } else if (first) |ch| {
                ranges.append(allocator, .{ .lo = ch, .hi = ch }) catch @panic("out of memory");
            }
        }
        if (self.pos >= self.pat.len or self.pat[self.pos] != ']') return error.InvalidPattern;
        self.pos += 1;
        cls.ranges = ranges.toOwnedSlice(allocator) catch @panic("out of memory");
        const idx = self.classes.items.len;
        self.classes.append(allocator, cls) catch @panic("out of memory");
        return idx;
    }
    fn parseEscape(self: *RegexParser) ParseErr!void {
        if (self.pos >= self.pat.len) return error.InvalidPattern;
        const c = self.pat[self.pos];
        self.pos += 1;
        switch (c) {
            'd' => _ = self.emit(.{ .shorthand = .digit }),
            'D' => _ = self.emit(.{ .shorthand = .not_digit }),
            'w' => _ = self.emit(.{ .shorthand = .word }),
            'W' => _ = self.emit(.{ .shorthand = .not_word }),
            's' => _ = self.emit(.{ .shorthand = .space }),
            'S' => _ = self.emit(.{ .shorthand = .not_space }),
            'b' => _ = self.emit(.{ .word_boundary = true }),
            'B' => _ = self.emit(.{ .word_boundary = false }),
            'n' => _ = self.emit(.{ .char = '\n' }),
            'r' => _ = self.emit(.{ .char = '\r' }),
            't' => _ = self.emit(.{ .char = '\t' }),
            'f' => _ = self.emit(.{ .char = 0x0C }),
            'v' => _ = self.emit(.{ .char = 0x0B }),
            'x' => _ = self.emit(.{ .char = RegexExt.parseHex(self.pat, &self.pos, 2) orelse 'x' }),
            'u' => {
                if (self.flags.isUnicode() and self.pos < self.pat.len and self.pat[self.pos] == '{') {
                    RegexExt.emitCodePoint(self, try RegexExt.parseBracedUnicode(self.pat, &self.pos));
                } else {
                    _ = self.emit(.{ .char = RegexExt.parseHex(self.pat, &self.pos, 4) orelse 'u' });
                }
            },
            'k' => {
                if (self.has_named_groups or self.flags.isUnicode()) {
                    const gid = try RegexExt.parseBackrefName(self.pat, &self.pos, self.group_names);
                    _ = self.emit(.{ .backref = gid });
                } else {
                    _ = self.emit(.{ .char = 'k' });
                }
            },
            'p', 'P' => if (self.flags.unicode_sets) {
                try RegexVClass.parseAndEmitProp(self, c == 'P');
            } else if (self.flags.unicode) {
                var ranges: std.ArrayList(CharRange) = .empty;
                errdefer ranges.deinit(allocator);
                try RegexExt.parseUnicodeProp(self.pat, &self.pos, &ranges);
                const idx = self.classes.items.len;
                self.classes.append(allocator, .{
                    .negated = c == 'P',
                    .ranges = ranges.toOwnedSlice(allocator) catch @panic("out of memory"),
                }) catch @panic("out of memory");
                _ = self.emit(.{ .class = idx });
            } else {
                _ = self.emit(.{ .char = c });
            },
            'q' => {
                if (self.flags.unicode_sets) return error.InvalidPattern;
                _ = self.emit(.{ .char = 'q' });
            },
            '0' => _ = self.emit(.{ .char = 0 }),
            '1'...'9' => {
                var num_val: usize = c - '0';
                while (self.pos < self.pat.len and self.pat[self.pos] >= '0' and self.pat[self.pos] <= '9') {
                    const next = num_val * 10 + (self.pat[self.pos] - '0');
                    if (next > self.total_caps) break;
                    num_val = next;
                    self.pos += 1;
                }
                if (num_val <= self.total_caps) {
                    _ = self.emit(.{ .backref = num_val });
                } else if (self.flags.isUnicode()) {
                    return error.InvalidPattern;
                } else {
                    _ = self.emit(.{ .char = c });
                }
            },
            else => _ = self.emit(.{ .char = c }),
        }
    }
    fn parseBraceQuant(self: *RegexParser) ParseErr!?struct { min: usize, max: ?usize } {
        const saved = self.pos;
        if (self.pos >= self.pat.len or self.pat[self.pos] != '{') return null;
        self.pos += 1;
        var min_val: usize = 0;
        const start = self.pos;
        while (self.pos < self.pat.len and self.pat[self.pos] >= '0' and self.pat[self.pos] <= '9') : (self.pos += 1) {
            min_val = @min(min_val *| 10 +| (self.pat[self.pos] - '0'), 1_000_000);
        }
        if (self.pos == start or self.pos >= self.pat.len) {
            self.pos = saved;
            return null;
        }
        var max_val: ?usize = min_val;
        if (self.pat[self.pos] == ',') {
            self.pos += 1;
            if (self.pos < self.pat.len and self.pat[self.pos] == '}') {
                max_val = null;
            } else {
                var hi: usize = 0;
                const hi_start = self.pos;
                while (self.pos < self.pat.len and self.pat[self.pos] >= '0' and self.pat[self.pos] <= '9') : (self.pos += 1) {
                    hi = @min(hi *| 10 +| (self.pat[self.pos] - '0'), 1_000_000);
                }
                if (self.pos == hi_start) {
                    self.pos = saved;
                    return null;
                }
                max_val = hi;
            }
        }
        if (self.pos >= self.pat.len or self.pat[self.pos] != '}') {
            self.pos = saved;
            return null;
        }
        self.pos += 1;
        if (max_val) |m| if (m < min_val) return error.InvalidPattern;
        return .{ .min = min_val, .max = max_val };
    }
    fn parseCaptureBody(self: *RegexParser) ParseErr!void {
        const cap_id = self.next_cap;
        self.next_cap += 1;
        if (self.backward) {
            _ = self.emit(.{ .save_end = cap_id });
            try self.parseAlternation();
            _ = self.emit(.{ .save_start = cap_id });
        } else {
            _ = self.emit(.{ .save_start = cap_id });
            try self.parseAlternation();
            _ = self.emit(.{ .save_end = cap_id });
        }
    }
    fn parseGroup(self: *RegexParser) ParseErr!bool {
        self.pos += 1;
        var quantifiable = true;
        if (self.pos + 1 < self.pat.len and self.pat[self.pos] == '?') {
            const kind = self.pat[self.pos + 1];
            self.pos += 2;
            if (kind == ':') {
                try self.parseAlternation();
            } else if (kind == '=' or kind == '!') {
                quantifiable = false;
                const la_pc = self.emit(.{ .lookahead = .{ .positive = kind == '=', .body = 0, .next = 0 } });
                const body_pc = self.code.items.len;
                const prev_back = self.backward;
                self.backward = false;
                defer self.backward = prev_back;
                try self.parseAlternation();
                _ = self.emit(.match);
                self.code.items[la_pc] = .{ .lookahead = .{ .positive = kind == '=', .body = body_pc, .next = self.code.items.len } };
            } else if (kind == '<') {
                if (self.pos < self.pat.len and (self.pat[self.pos] == '=' or self.pat[self.pos] == '!')) {
                    const positive = self.pat[self.pos] == '=';
                    self.pos += 1;
                    quantifiable = false;
                    const lb_pc = self.emit(.{ .lookbehind = .{ .positive = positive, .body = 0, .next = 0 } });
                    const body_pc = self.code.items.len;
                    const prev_back = self.backward;
                    self.backward = true;
                    defer self.backward = prev_back;
                    try self.parseAlternation();
                    _ = self.emit(.match);
                    self.code.items[lb_pc] = .{ .lookbehind = .{ .positive = positive, .body = body_pc, .next = self.code.items.len } };
                } else {
                    try RegexExt.skipGroupName(self.pat, &self.pos);
                    try self.parseCaptureBody();
                }
            } else return error.InvalidPattern;
        } else {
            try self.parseCaptureBody();
        }
        if (self.pos >= self.pat.len or self.pat[self.pos] != ')') return error.InvalidPattern;
        self.pos += 1;
        return quantifiable;
    }
    fn applyQuantifier(self: *RegexParser, atom_start: usize, cap_before: usize) ParseErr!void {
        if (self.pos >= self.pat.len) return;
        const q = self.pat[self.pos];
        var min_q: usize = 0;
        var max_q: ?usize = null;
        if (q == '*' or q == '+' or q == '?') {
            self.pos += 1;
            min_q = if (q == '+') 1 else 0;
            max_q = if (q == '?') 1 else null;
        } else if (try self.parseBraceQuant()) |bq| {
            min_q = bq.min;
            max_q = bq.max;
        } else return;
        var greedy = true;
        if (self.pos < self.pat.len and self.pat[self.pos] == '?') {
            greedy = false;
            self.pos += 1;
        }
        const body_copy = allocator.dupe(RegInst, self.code.items[atom_start..]) catch @panic("out of memory");
        defer allocator.free(body_copy);
        self.code.items.len = atom_start;
        const slot = self.rep_slots;
        self.rep_slots += 1;
        _ = self.emit(.{ .rep_init = slot });
        const step_pc = self.emit(.{ .rep_step = .{
            .slot = slot,
            .min = min_q,
            .max = max_q,
            .greedy = greedy,
            .body = 0,
            .after = 0,
            .first_cap = cap_before,
            .cap_count = self.next_cap - cap_before,
        } });
        const body_pc = self.code.items.len;
        const delta: usize = body_pc - atom_start;
        for (body_copy) |inst| _ = self.emit(shiftPc(inst, delta));
        _ = self.emit(.{ .jmp = step_pc });
        self.code.items[step_pc].rep_step.body = body_pc;
        self.code.items[step_pc].rep_step.after = self.code.items.len;
    }
    fn parseTerm(self: *RegexParser) ParseErr!void {
        const c = self.pat[self.pos];
        if (c == '^' or c == '$') {
            self.pos += 1;
            _ = self.emit(if (c == '^') .anchor_start else .anchor_end);
            return;
        }
        if (c == '*' or c == '+' or c == '?') return error.InvalidPattern;
        if (c == '{') {
            if (try self.parseBraceQuant()) |_| return error.InvalidPattern;
        }
        const atom_start = self.code.items.len;
        const cap_before = self.next_cap;
        var quantifiable = true;
        if (c == '(') {
            quantifiable = try self.parseGroup();
        } else if (c == '[') {
            self.pos += 1;
            if (self.flags.unicode_sets) {
                try RegexVClass.parseAndEmit(self);
            } else {
                _ = self.emit(.{ .class = try self.parseClass() });
            }
        } else if (c == ']' and self.flags.unicode_sets) {
            return error.InvalidPattern;
        } else if (c == '.') {
            self.pos += 1;
            _ = self.emit(.any);
        } else if (c == '\\') {
            self.pos += 1;
            try self.parseEscape();
            if (self.code.items.len > atom_start and self.code.items[atom_start] == .word_boundary) quantifiable = false;
        } else {
            self.pos += 1;
            if (self.flags.isUnicode() and c >= 0xD800 and c <= 0xDBFF and self.pos < self.pat.len and self.pat[self.pos] >= 0xDC00 and self.pat[self.pos] <= 0xDFFF) {
                const lo = self.pat[self.pos];
                self.pos += 1;
                RegexExt.emitCodePoint(self, 0x10000 + ((@as(u32, c - 0xD800) << 10) | @as(u32, lo - 0xDC00)));
            } else {
                _ = self.emit(.{ .char = c });
            }
        }
        if (quantifiable) try self.applyQuantifier(atom_start, cap_before);
    }
    fn shiftPc(inst: RegInst, delta: usize) RegInst {
        return RegexExt.shiftPcSigned(inst, @intCast(delta));
    }
    fn parseSequence(self: *RegexParser) ParseErr!void {
        if (!self.backward) {
            while (self.pos < self.pat.len and self.pat[self.pos] != '|' and self.pat[self.pos] != ')') {
                try self.parseTerm();
            }
            return;
        }
        const seq_start = self.code.items.len;
        var spans: std.ArrayList(struct { start: usize, end: usize }) = .empty;
        defer spans.deinit(allocator);
        while (self.pos < self.pat.len and self.pat[self.pos] != '|' and self.pat[self.pos] != ')') {
            const t_start = self.code.items.len;
            try self.parseTerm();
            spans.append(allocator, .{ .start = t_start, .end = self.code.items.len }) catch @panic("out of memory");
        }
        if (spans.items.len <= 1) return;
        const orig = allocator.dupe(RegInst, self.code.items[seq_start..]) catch @panic("out of memory");
        defer allocator.free(orig);
        self.code.items.len = seq_start;
        var k = spans.items.len;
        while (k > 0) {
            k -= 1;
            const sp = spans.items[k];
            const new_start = self.code.items.len;
            const delta: isize = @as(isize, @intCast(new_start)) - @as(isize, @intCast(sp.start));
            for (orig[sp.start - seq_start .. sp.end - seq_start]) |inst| {
                _ = self.emit(RegexExt.shiftPcSigned(inst, delta));
            }
        }
    }
    fn parseAlternation(self: *RegexParser) ParseErr!void {
        var branch_jmps: std.ArrayList(usize) = .empty;
        defer branch_jmps.deinit(allocator);
        while (true) {
            const split_pc = self.code.items.len;
            if (!RegexExt.hasNextBranch(self.pat, self.pos, self.flags.unicode_sets)) {
                try self.parseSequence();
                break;
            }
            _ = self.emit(.{ .split = .{ .a = split_pc + 1, .b = 0 } });
            try self.parseSequence();
            const jmp_pc = self.emit(.{ .jmp = 0 });
            branch_jmps.append(allocator, jmp_pc) catch @panic("out of memory");
            self.code.items[split_pc].split.b = self.code.items.len;
            if (self.pos >= self.pat.len or self.pat[self.pos] != '|') break;
            self.pos += 1;
        }
        const end_pc = self.code.items.len;
        for (branch_jmps.items) |j| self.code.items[j].jmp = end_pc;
    }
    fn compileResult(pattern_utf8: []const u8, flags_utf8: []const u8) CompileErr!*RegexObject {
        const parsed_flags = RegexCache.parseFlags(flags_utf8) orelse return error.InvalidFlags;
        const pat_u16 = Builtins.units(pattern_utf8);
        defer allocator.free(pat_u16);
        errdefer allocator.free(parsed_flags.str);
        const scanned = RegexExt.scanGroups(pat_u16, parsed_flags.flags.unicode_sets) catch return error.InvalidPattern;
        var p = RegexParser{ .pat = pat_u16, .flags = parsed_flags.flags, .total_caps = scanned.names.len, .group_names = scanned.names, .has_named_groups = scanned.has_named };
        errdefer p.deinitOnError();
        try p.parseAlternation();
        if (p.pos != p.pat.len) return error.InvalidPattern;
        _ = p.emit(.match);
        const obj = allocator.create(RegexObject) catch @panic("out of memory");
        obj.* = .{
            .source = RegexCache.escapeSource(pattern_utf8, parsed_flags.flags.unicode_sets),
            .flags_str = parsed_flags.str,
            .flags = parsed_flags.flags,
            .code = p.code.toOwnedSlice(allocator) catch @panic("out of memory"),
            .classes = p.classes.toOwnedSlice(allocator) catch @panic("out of memory"),
            .capture_count = p.next_cap - 1,
            .rep_slots = p.rep_slots,
            .group_names = p.group_names,
            .has_named_groups = p.has_named_groups,
        };
        return obj;
    }
    fn compile(pattern_utf8: []const u8, flags_utf8: []const u8) ?*RegexObject {
        return compileResult(pattern_utf8, flags_utf8) catch null;
    }
};
