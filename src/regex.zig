// Native RegExp runtime built-in and String regex methods (match/matchAll/search/replace/split).
const RegexBuiltin = struct {
    const eq = std.mem.eql;

    fn create(args: []const V, is_new: bool) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        const second = Builtins.arg(args, 1);
        if (first == .collection and first.collection.kind == .regexp) {
            const orig = first.collection.regex.?;
            if (!is_new and second == .undef) return first.read();
            if (second == .undef) return Collection.makeRegex(orig.clone());
            var fbuf: [64]u8 = undefined;
            const flags = Builtins.asText(second, &fbuf);
            const obj = RegexParser.compile(orig.source, flags) orelse
                return Flow.throwError("SyntaxError", "Invalid regular expression");
            return Collection.makeRegex(obj);
        }
        var pbuf: [64]u8 = undefined;
        var fbuf: [64]u8 = undefined;
        const pat: []const u8 = if (first == .undef) "" else Builtins.asText(first, &pbuf);
        const flags: []const u8 = if (second == .undef) "" else Builtins.asText(second, &fbuf);
        const obj = RegexParser.compile(pat, flags) orelse
            return Flow.throwError("SyntaxError", "Invalid regular expression");
        return Collection.makeRegex(obj);
    }

    fn buildGroupsObject(re: *const RegexObject, input_u16: []const u16, m: RegexVm.Match) V {
        var pack: Pack = .{};
        defer pack.free();
        for (re.group_names, 0..) |gn, i| {
            const name = gn orelse continue;
            pack.add(RtHelpers.makeStr(name));
            pack.add(if (m.groups[i]) |sp| Builtins.fromUnits(input_u16[sp.start..sp.end]) else .undef);
        }
        return Collection.make(false, pack.values.items);
    }

    fn buildMatchArray(input_v: V, input_u16: []const u16, m: RegexVm.Match) V {
        var pack: Pack = .{};
        defer pack.free();
        pack.add(Builtins.fromUnits(input_u16[m.start..m.end]));
        for (m.groups) |g| {
            if (g) |sp| pack.add(Builtins.fromUnits(input_u16[sp.start..sp.end])) else pack.add(.undef);
        }
        const arr = Collection.make(true, pack.values.items);
        arr.collection.match_index = m.start;
        arr.collection.match_input = input_v.read();
        arr.collection.match_groups = if (m.re.has_named_groups) buildGroupsObject(m.re, input_u16, m) else null;
        return arr;
    }

    fn advanceIndex(input: []const u16, pos: usize, unicode: bool) usize {
        if (unicode and pos + 1 < input.len and input[pos] >= 0xD800 and input[pos] <= 0xDBFF and input[pos + 1] >= 0xDC00 and input[pos + 1] <= 0xDFFF)
            return pos + 2;
        return pos + 1;
    }

    fn retreatIndex(input: []const u16, pos: usize, unicode: bool) usize {
        if (unicode and pos >= 2 and input[pos - 2] >= 0xD800 and input[pos - 2] <= 0xDBFF and input[pos - 1] >= 0xDC00 and input[pos - 1] <= 0xDFFF)
            return pos - 2;
        return pos - 1;
    }

    fn execRegex(re: *RegexObject, input_v: V, input_u16: []const u16) ?RegexVm.Match {
        const stateful = re.flags.global or re.flags.sticky;
        if (stateful and !use_arc) fail("stateful RegExp exec/test requires ARC");
        var start_idx: usize = 0;
        if (stateful) {
            const raw = if (std.math.isNan(re.last_index)) 0.0 else @trunc(re.last_index);
            if (raw < 0) start_idx = 0 else if (raw > @as(f64, @floatFromInt(input_u16.len))) {
                re.last_index = 0;
                return null;
            } else start_idx = @intFromFloat(raw);
        }
        _ = input_v;
        const found = RegexVm.execAt(re, input_u16, start_idx, re.flags.sticky);
        if (stateful) {
            re.last_index = if (found) |m| @floatFromInt(m.end) else 0.0;
        }
        return found;
    }

    fn formatRegex(re: *const RegexObject) V {
        const total = 2 + re.source.len + re.flags_str.len;
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        out[0] = '/';
        @memcpy(out[1..][0..re.source.len], re.source);
        out[1 + re.source.len] = '/';
        @memcpy(out[2 + re.source.len ..], re.flags_str);
        return String.adopt(out);
    }

    fn getProperty(re: *const RegexObject, name: []const u8) V {
        if (eq(u8, name, "source")) return String.adopt(allocator.dupe(u8, re.source) catch @panic("out of memory"));
        if (eq(u8, name, "flags")) return String.adopt(allocator.dupe(u8, re.flags_str) catch @panic("out of memory"));
        if (eq(u8, name, "global")) return boolean(re.flags.global);
        if (eq(u8, name, "ignoreCase")) return boolean(re.flags.ignore_case);
        if (eq(u8, name, "multiline")) return boolean(re.flags.multiline);
        if (eq(u8, name, "dotAll")) return boolean(re.flags.dot_all);
        if (eq(u8, name, "unicode")) return boolean(re.flags.unicode);
        if (eq(u8, name, "sticky")) return boolean(re.flags.sticky);
        if (eq(u8, name, "lastIndex")) return num(re.last_index);
        if (eq(u8, name, "test") or eq(u8, name, "exec")) fail("regexp methods require direct calls");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const re = base.collection.regex.?;
        if (comptime eq(u8, name, "toString")) return formatRegex(re);
        if (comptime eq(u8, name, "test") or eq(u8, name, "exec")) {
            const raw_in = Builtins.arg(args, 0);
            const in_v: V = if (raw_in == .str) raw_in.read() else blk: {
                var buf: [64]u8 = undefined;
                break :blk String.adopt(allocator.dupe(u8, Builtins.asText(raw_in, &buf)) catch @panic("out of memory"));
            };
            defer in_v.drop();
            const units = Builtins.units(in_v.str.bytes);
            defer allocator.free(units);
            const found = execRegex(re, in_v, units) orelse return if (comptime eq(u8, name, "test")) boolean(false) else V.nil;
            defer found.deinit();
            if (comptime eq(u8, name, "test")) return boolean(true);
            return buildMatchArray(in_v, units, found);
        }
        fail("unsupported RegExp method");
    }

    fn compileFromArg(arg: V, extra_flags: []const u8) ?*RegexObject {
        if (arg == .collection and arg.collection.kind == .regexp) return arg.collection.regex.?.clone();
        var buf: [64]u8 = undefined;
        const pat: []const u8 = if (arg == .undef) "" else Builtins.asText(arg, &buf);
        return RegexParser.compile(pat, extra_flags);
    }

    fn stringSearch(s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        if (arg == .collection and arg.collection.kind == .regexp) {
            const m = RegexVm.execAt(arg.collection.regex.?, s, 0, false) orelse return num(-1);
            defer m.deinit();
            return Builtins.size(m.start);
        }
        const temp = compileFromArg(arg, "") orelse return Flow.throwError("SyntaxError", "Invalid regular expression");
        defer temp.deinit();
        const m = RegexVm.execAt(temp, s, 0, false) orelse return num(-1);
        defer m.deinit();
        return Builtins.size(m.start);
    }

    fn stringMatch(base: V, s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var temp: ?*RegexObject = null;
        defer if (temp) |t| t.deinit();
        const re: *RegexObject = if (arg == .collection and arg.collection.kind == .regexp) arg.collection.regex.? else blk: {
            temp = compileFromArg(arg, "") orelse return Flow.throwError("SyntaxError", "Invalid regular expression");
            break :blk temp.?;
        };
        if (!re.flags.global) {
            const m = execRegex(re, base, s) orelse return V.nil;
            defer m.deinit();
            return buildMatchArray(base, s, m);
        }
        if (use_arc and temp == null) re.last_index = 0;
        var pack: Pack = .{};
        defer pack.free();
        var pos: usize = 0;
        while (pos <= s.len) {
            const m = RegexVm.execAt(re, s, pos, re.flags.sticky) orelse break;
            defer m.deinit();
            pack.add(Builtins.fromUnits(s[m.start..m.end]));
            pos = if (m.end == m.start) advanceIndex(s, m.end, re.flags.unicode) else m.end;
        }
        if (pack.values.items.len == 0) return V.nil;
        return Collection.make(true, pack.values.items);
    }

    fn stringMatchAll(base: V, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var cloned: *RegexObject = undefined;
        var start_pos: usize = 0;
        if (arg == .collection and arg.collection.kind == .regexp) {
            const orig = arg.collection.regex.?;
            if (!orig.flags.global)
                return Flow.throwError("TypeError", "String.prototype.matchAll called with a non-global RegExp argument");
            cloned = orig.clone();
            const raw = if (std.math.isNan(orig.last_index)) 0.0 else @trunc(orig.last_index);
            const u16_len = std.unicode.calcUtf16LeLen(base.str.bytes) catch fail("invalid UTF-8");
            start_pos = if (raw <= 0) 0 else if (raw > @as(f64, @floatFromInt(u16_len))) u16_len + 1 else @intFromFloat(raw);
        } else {
            cloned = compileFromArg(arg, "g") orelse return Flow.throwError("SyntaxError", "Invalid regular expression");
        }
        return Collection.makeRegexIterator(cloned, base, start_pos);
    }

    fn appendRegexSub(out: *std.ArrayList(u16), s: []const u16, m: RegexVm.Match, rep: []const u16) void {
        var i: usize = 0;
        while (i < rep.len) : (i += 1) {
            if (rep[i] != '$' or i + 1 >= rep.len) {
                out.append(allocator, rep[i]) catch @panic("out of memory");
                continue;
            }
            const next = rep[i + 1];
            if (next == '$') {
                out.append(allocator, '$') catch @panic("out of memory");
                i += 1;
            } else if (next == '&') {
                out.appendSlice(allocator, s[m.start..m.end]) catch @panic("out of memory");
                i += 1;
            } else if (next == '`') {
                out.appendSlice(allocator, s[0..m.start]) catch @panic("out of memory");
                i += 1;
            } else if (next == '\'') {
                out.appendSlice(allocator, s[m.end..]) catch @panic("out of memory");
                i += 1;
            } else if (next == '<' and m.re.has_named_groups) {
                if (std.mem.indexOfScalarPos(u16, rep, i + 2, '>')) |gt| {
                    if (RegexExt.findNamedGroupU16(m.re.group_names, rep[i + 2 .. gt])) |gid| {
                        if (m.groups[gid]) |sp| out.appendSlice(allocator, s[sp.start..sp.end]) catch @panic("out of memory");
                    }
                    i = gt;
                } else {
                    out.append(allocator, '$') catch @panic("out of memory");
                }
            } else if (next >= '0' and next <= '9' and m.groups.len > 0) {
                var idx: usize = next - '0';
                var consumed: usize = 1;
                if (i + 2 < rep.len and rep[i + 2] >= '0' and rep[i + 2] <= '9') {
                    const two = idx * 10 + (rep[i + 2] - '0');
                    if (two >= 1 and two <= m.groups.len) {
                        idx = two;
                        consumed = 2;
                    }
                }
                if (idx >= 1 and idx <= m.groups.len) {
                    if (m.groups[idx - 1]) |sp| out.appendSlice(allocator, s[sp.start..sp.end]) catch @panic("out of memory");
                    i += consumed;
                } else {
                    out.append(allocator, '$') catch @panic("out of memory");
                }
            } else {
                out.append(allocator, '$') catch @panic("out of memory");
            }
        }
    }

    fn applyRegexReplace(out: *std.ArrayList(u16), base: V, s: []const u16, m: RegexVm.Match, rep_arg: V, rep_units: ?[]const u16) bool {
        if (rep_units) |ru| {
            appendRegexSub(out, s, m, ru);
            return true;
        }
        var cb_args: std.ArrayList(V) = .empty;
        defer {
            Builtins.release(cb_args.items);
            cb_args.deinit(allocator);
        }
        cb_args.append(allocator, Builtins.fromUnits(s[m.start..m.end])) catch @panic("out of memory");
        for (m.groups) |g| {
            cb_args.append(allocator, if (g) |sp| Builtins.fromUnits(s[sp.start..sp.end]) else .undef) catch @panic("out of memory");
        }
        cb_args.append(allocator, Builtins.size(m.start)) catch @panic("out of memory");
        cb_args.append(allocator, base.read()) catch @panic("out of memory");
        if (m.re.has_named_groups) {
            cb_args.append(allocator, buildGroupsObject(m.re, s, m)) catch @panic("out of memory");
        }
        const res = rep_arg.callable.callback(cb_args.items);
        defer res.drop();
        if (pending != null) return false;
        var buf: [64]u8 = undefined;
        const piece = Builtins.units(Builtins.asText(res, &buf));
        defer allocator.free(piece);
        out.appendSlice(allocator, piece) catch @panic("out of memory");
        return true;
    }

    fn stringReplace(base: V, s: []const u16, re: *RegexObject, rep_arg: V, require_global: bool) V {
        if (require_global and !re.flags.global)
            return Flow.throwError("TypeError", "String.prototype.replaceAll called with a non-global RegExp argument");
        var rep_units: ?[]u16 = null;
        defer if (rep_units) |ru| allocator.free(ru);
        if (rep_arg != .callable) {
            var rbuf: [64]u8 = undefined;
            rep_units = Builtins.units(Builtins.asText(rep_arg, &rbuf));
        }
        if (!re.flags.global) {
            const m = execRegex(re, base, s) orelse return Builtins.fromUnits(s);
            defer m.deinit();
            var out: std.ArrayList(u16) = .empty;
            defer out.deinit(allocator);
            out.appendSlice(allocator, s[0..m.start]) catch @panic("out of memory");
            if (!applyRegexReplace(&out, base, s, m, rep_arg, rep_units)) return .undef;
            out.appendSlice(allocator, s[m.end..]) catch @panic("out of memory");
            return Builtins.fromUnits(out.items);
        }
        if (use_arc) re.last_index = 0;
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        var last_end: usize = 0;
        var pos: usize = 0;
        while (pos <= s.len) {
            const m = RegexVm.execAt(re, s, pos, re.flags.sticky) orelse break;
            defer m.deinit();
            out.appendSlice(allocator, s[last_end..m.start]) catch @panic("out of memory");
            if (!applyRegexReplace(&out, base, s, m, rep_arg, rep_units)) return .undef;
            last_end = m.end;
            pos = if (m.end == m.start) advanceIndex(s, m.end, re.flags.unicode) else m.end;
        }
        out.appendSlice(allocator, s[last_end..]) catch @panic("out of memory");
        return Builtins.fromUnits(out.items);
    }

    fn stringSplit(s: []const u16, re: *RegexObject, limit: usize) V {
        if (limit == 0) return Collection.make(true, &.{});
        var fields: std.ArrayList(V) = .empty;
        defer fields.deinit(allocator);
        if (s.len == 0) {
            if (RegexVm.execAt(re, s, 0, true)) |m| {
                m.deinit();
                return Collection.make(true, &.{});
            }
            return Collection.make(true, &.{str("")});
        }
        var last_end: usize = 0;
        var pos: usize = 0;
        while (pos < s.len) {
            const m = RegexVm.execAt(re, s, pos, false) orelse break;
            defer m.deinit();
            if (m.start == s.len) break;
            if (m.end == last_end and m.start == last_end) {
                pos = advanceIndex(s, m.end, re.flags.unicode);
                continue;
            }
            fields.append(allocator, Builtins.fromUnits(s[last_end..m.start])) catch @panic("out of memory");
            if (fields.items.len == limit) return Collection.make(true, fields.items);
            for (m.groups) |g| {
                fields.append(allocator, if (g) |sp| Builtins.fromUnits(s[sp.start..sp.end]) else .undef) catch @panic("out of memory");
                if (fields.items.len == limit) return Collection.make(true, fields.items);
            }
            last_end = m.end;
            pos = if (m.end == m.start) advanceIndex(s, m.end, re.flags.unicode) else m.end;
        }
        fields.append(allocator, Builtins.fromUnits(s[last_end..])) catch @panic("out of memory");
        return Collection.make(true, fields.items);
    }
};
