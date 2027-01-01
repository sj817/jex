// RegExp character class, escape, and brace quantifier parsing helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharClass = _zls.CharClass;
const CharRange = _zls.CharRange;
const RegexExt = _zls.RegexExt;
const RegexParser = _zls.RegexParser;
const RegexSet = _zls.RegexSet;
const RegexVClass = _zls.RegexVClass;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexParseClass = struct {
    const ParseErr = RegexParser.ParseErr;

    fn parseClassAtom(self: *RegexParser, cls: *CharClass, ranges: *std.ArrayList(CharRange)) ParseErr!?u32 {
        const c = self.pat[self.pos];
        self.pos += 1;
        if (c != '\\') {
            const has_lo = self.pos < self.pat.len and
                self.pat[self.pos] >= 0xDC00 and self.pat[self.pos] <= 0xDFFF;
            if (self.flags.isUnicode() and c >= 0xD800 and c <= 0xDBFF and has_lo) {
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
            const has_dash = self.pos + 1 < self.pat.len and
                self.pat[self.pos] == '-' and self.pat[self.pos + 1] != ']';
            if (first != null and has_dash) {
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
        while (self.pos < self.pat.len and
            self.pat[self.pos] >= '0' and self.pat[self.pos] <= '9') : (self.pos += 1)
        {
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
                while (self.pos < self.pat.len and
                    self.pat[self.pos] >= '0' and self.pat[self.pos] <= '9') : (self.pos += 1)
                {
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
        if (max_val) |m| {
            if (m < min_val) {
                return error.InvalidPattern;
            }
        }

        return .{ .min = min_val, .max = max_val };
    }
};
