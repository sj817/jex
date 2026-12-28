// Native ECMAScript RegExp pattern parser & bytecode compiler (UTF-16 code units).
const RegexFlags = struct {
    global: bool = false,
    ignore_case: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
    unicode: bool = false,
    sticky: bool = false,
};

const Shorthand = enum { digit, not_digit, word, not_word, space, not_space };
const CharRange = struct { lo: u16, hi: u16 };
const CharClass = struct {
    negated: bool = false,
    ranges: []CharRange = &.{},
    digit: bool = false,
    not_digit: bool = false,
    word: bool = false,
    not_word: bool = false,
    space: bool = false,
    not_space: bool = false,
};

const RegInst = union(enum) {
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
    match,
};

const RegexObject = struct {
    source: []u8,
    flags_str: []u8,
    flags: RegexFlags,
    code: []RegInst,
    classes: []CharClass,
    capture_count: usize,
    rep_slots: usize,
    last_index: f64 = 0.0,

    fn deinit(self: *RegexObject) void {
        allocator.free(self.source);
        allocator.free(self.flags_str);
        allocator.free(self.code);
        for (self.classes) |cls| allocator.free(cls.ranges);
        allocator.free(self.classes);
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
            .last_index = self.last_index,
        };
        return copy;
    }
};

const RegexParser = struct {
    pat: []const u16,
    pos: usize = 0,
    flags: RegexFlags,
    total_caps: usize,
    next_cap: usize = 1,
    rep_slots: usize = 0,
    code: std.ArrayList(RegInst) = .empty,
    classes: std.ArrayList(CharClass) = .empty,

    const ParseErr = error{InvalidPattern};

    fn deinitOnError(self: *RegexParser) void {
        self.code.deinit(allocator);
        for (self.classes.items) |cls| allocator.free(cls.ranges);
        self.classes.deinit(allocator);
    }
    fn emit(self: *RegexParser, inst: RegInst) usize {
        const idx = self.code.items.len;
        self.code.append(allocator, inst) catch @panic("out of memory");
        return idx;
    }
    fn hexVal(u: u16) ?u16 {
        if (u >= '0' and u <= '9') return u - '0';
        if (u >= 'a' and u <= 'f') return u - 'a' + 10;
        if (u >= 'A' and u <= 'F') return u - 'A' + 10;
        return null;
    }
    fn parseHex(self: *RegexParser, count: usize) ?u16 {
        if (self.pos + count > self.pat.len) return null;
        var val: u16 = 0;
        for (self.pat[self.pos..][0..count]) |c| {
            const d = hexVal(c) orelse return null;
            val = (val << 4) | d;
        }
        self.pos += count;
        return val;
    }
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
    fn countCaptures(pat: []const u16) usize {
        var count: usize = 0;
        var in_class = false;
        var i: usize = 0;
        while (i < pat.len) : (i += 1) {
            if (pat[i] == '\\') {
                i += 1;
                continue;
            }
            if (pat[i] == '[' and !in_class) in_class = true else if (pat[i] == ']' and in_class) in_class = false else if (!in_class and pat[i] == '(') {
                if (i + 1 < pat.len and pat[i + 1] == '?') continue;
                count += 1;
            }
        }
        return count;
    }

    fn parseClassAtom(self: *RegexParser, cls: *CharClass) ParseErr!?u16 {
        const c = self.pat[self.pos];
        self.pos += 1;
        if (c != '\\') return c;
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
            'b' => return 0x08,
            'n' => return '\n',
            'r' => return '\r',
            't' => return '\t',
            'f' => return 0x0C,
            'v' => return 0x0B,
            '0' => return 0,
            'x' => return self.parseHex(2) orelse 'x',
            'u' => return self.parseHex(4) orelse 'u',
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
            const first = try self.parseClassAtom(&cls);
            if (first != null and self.pos + 1 < self.pat.len and self.pat[self.pos] == '-' and self.pat[self.pos + 1] != ']') {
                self.pos += 1;
                const second = try self.parseClassAtom(&cls) orelse return error.InvalidPattern;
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
            'x' => _ = self.emit(.{ .char = self.parseHex(2) orelse 'x' }),
            'u' => {
                if (self.flags.unicode and self.pos < self.pat.len and self.pat[self.pos] == '{') {
                    self.pos += 1;
                    var cp: u32 = 0;
                    const start = self.pos;
                    while (self.pos < self.pat.len and self.pat[self.pos] != '}') : (self.pos += 1) {
                        const d = hexVal(self.pat[self.pos]) orelse return error.InvalidPattern;
                        cp = (cp << 4) | d;
                        if (cp > 0x10FFFF) return error.InvalidPattern;
                    }
                    if (self.pos == start or self.pos >= self.pat.len) return error.InvalidPattern;
                    self.pos += 1;
                    if (cp <= 0xFFFF) {
                        _ = self.emit(.{ .char = @intCast(cp) });
                    } else {
                        const hi: u16 = @intCast(((cp - 0x10000) >> 10) + 0xD800);
                        const lo: u16 = @intCast(((cp - 0x10000) & 0x3FF) + 0xDC00);
                        _ = self.emit(.{ .char = hi });
                        _ = self.emit(.{ .char = lo });
                    }
                } else {
                    _ = self.emit(.{ .char = self.parseHex(4) orelse 'u' });
                }
            },
            'p', 'P' => if (self.flags.unicode) fail("unicode property escapes are not supported") else {
                _ = self.emit(.{ .char = c });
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
                } else if (self.flags.unicode) {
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
                try self.parseAlternation();
                _ = self.emit(.match);
                self.code.items[la_pc] = .{ .lookahead = .{ .positive = kind == '=', .body = body_pc, .next = self.code.items.len } };
            } else if (kind == '<') {
                fail("lookbehind and named capture groups are not supported");
            } else return error.InvalidPattern;
        } else {
            const cap_id = self.next_cap;
            self.next_cap += 1;
            _ = self.emit(.{ .save_start = cap_id });
            try self.parseAlternation();
            _ = self.emit(.{ .save_end = cap_id });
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
            _ = self.emit(.{ .class = try self.parseClass() });
        } else if (c == '.') {
            self.pos += 1;
            _ = self.emit(.any);
        } else if (c == '\\') {
            self.pos += 1;
            try self.parseEscape();
            if (self.code.items.len > atom_start and self.code.items[atom_start] == .word_boundary) quantifiable = false;
        } else {
            self.pos += 1;
            _ = self.emit(.{ .char = c });
        }
        if (quantifiable) try self.applyQuantifier(atom_start, cap_before);
    }

    fn shiftPc(inst: RegInst, delta: usize) RegInst {
        return switch (inst) {
            .split => |s| .{ .split = .{ .a = s.a + delta, .b = s.b + delta } },
            .jmp => |t| .{ .jmp = t + delta },
            .rep_step => |r| blk: {
                var copy = r;
                copy.body += delta;
                copy.after += delta;
                break :blk .{ .rep_step = copy };
            },
            .lookahead => |la| .{ .lookahead = .{ .positive = la.positive, .body = la.body + delta, .next = la.next + delta } },
            else => inst,
        };
    }

    fn parseSequence(self: *RegexParser) ParseErr!void {
        while (self.pos < self.pat.len and self.pat[self.pos] != '|' and self.pat[self.pos] != ')') {
            try self.parseTerm();
        }
    }

    fn parseAlternation(self: *RegexParser) ParseErr!void {
        var branch_jmps: std.ArrayList(usize) = .empty;
        defer branch_jmps.deinit(allocator);
        while (true) {
            const split_pc = self.code.items.len;
            const has_more_check = blk: {
                const start_pos = self.pos;
                var depth: usize = 0;
                var in_cls = false;
                var i = start_pos;
                while (i < self.pat.len) : (i += 1) {
                    if (self.pat[i] == '\\') {
                        i += 1;
                        continue;
                    }
                    if (self.pat[i] == '[' and !in_cls) in_cls = true else if (self.pat[i] == ']' and in_cls) in_cls = false else if (!in_cls) {
                        if (self.pat[i] == '(') depth += 1 else if (self.pat[i] == ')') {
                            if (depth == 0) break;
                            depth -= 1;
                        } else if (self.pat[i] == '|' and depth == 0) break :blk true;
                    }
                }
                break :blk false;
            };
            if (!has_more_check) {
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

    fn compile(pattern_utf8: []const u8, flags_utf8: []const u8) ?*RegexObject {
        const parsed_flags = parseFlags(flags_utf8) orelse return null;
        const pat_u16 = Builtins.units(pattern_utf8);
        defer allocator.free(pat_u16);
        var p = RegexParser{
            .pat = pat_u16,
            .flags = parsed_flags.flags,
            .total_caps = countCaptures(pat_u16),
        };
        p.parseAlternation() catch {
            allocator.free(parsed_flags.str);
            p.deinitOnError();
            return null;
        };
        if (p.pos != p.pat.len) {
            allocator.free(parsed_flags.str);
            p.deinitOnError();
            return null;
        }
        _ = p.emit(.match);
        const obj = allocator.create(RegexObject) catch @panic("out of memory");
        obj.* = .{
            .source = escapeSource(pattern_utf8),
            .flags_str = parsed_flags.str,
            .flags = parsed_flags.flags,
            .code = p.code.toOwnedSlice(allocator) catch @panic("out of memory"),
            .classes = p.classes.toOwnedSlice(allocator) catch @panic("out of memory"),
            .capture_count = p.next_cap - 1,
            .rep_slots = p.rep_slots,
        };
        return obj;
    }
};
