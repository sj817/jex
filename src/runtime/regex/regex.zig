// Native RegExp runtime built-in and String regex methods (match/matchAll/search/replace/split).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const CharRange = _zls.CharRange;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexAscii = _zls.RegexAscii;
const RegexCache = _zls.RegexCache;
const RegexExt = _zls.RegexExt;
const RegexObject = _zls.RegexObject;
const RegexSet = _zls.RegexSet;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const RegexBuiltin = struct {
    const eq = std.mem.eql;
    const UnitsBuf = struct {
        stack: [256]u16 = undefined,
        owned: ?[]u16 = null,
        ascii: bool = false,
        fn fill(self: *UnitsBuf, bytes: []const u8) []const u16 {
            self.owned = null;
            self.ascii = Builtins.isAscii(bytes);
            if (!self.ascii) {
                self.owned = Builtins.units(bytes);
                return self.owned.?;
            }
            const dst = if (bytes.len <= self.stack.len) self.stack[0..bytes.len] else blk: {
                const heap = allocator.alloc(u16, bytes.len) catch @panic("out of memory");
                self.owned = heap;
                break :blk heap;
            };
            for (bytes, 0..) |b, i| dst[i] = b;
            return dst;
        }
        fn deinit(self: *UnitsBuf) void {
            if (self.owned) |buf| allocator.free(buf);
        }
    };
    inline fn sliceToV(input_v: V, units: []const u16, ascii: bool, start: usize, end: usize) V {
        if (start == 0 and end == units.len) return input_v.read();
        return if (ascii) String.sliceOf(input_v.asStr(), input_v.asStr().bytes[start..end]) else Builtins.fromUnits(units[start..end]);
    }
    fn unitsToV(units: []const u16) V {
        if (units.len == 0) return str("");
        if (units.len == 1 and units[0] < 128) return str(ascii_chars[units[0]..][0..1]);
        if (units.len <= 256) {
            var stack: [256]u8 = undefined;
            for (units, 0..) |u, i| {
                if (u >= 128) return Builtins.fromUnits(units);
                stack[i] = @intCast(u);
            }
            return String.copy(stack[0..units.len]);
        }
        return Builtins.fromUnits(units);
    }
    fn compileOrThrow(pat: []const u8, flags: []const u8) V {
        const cached = RegexCache.get(pat, flags) catch |err| switch (err) {
            error.InvalidFlags => return Flow.throwError("SyntaxError", "Invalid flags supplied to RegExp constructor"),
            error.InvalidPattern => return Flow.throwError("SyntaxError", "Invalid regular expression"),
        };
        return Collection.makeRegex(cached.clone());
    }
    fn create(args: []const V, is_new: bool) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        const second = Builtins.arg(args, 1);
        if (first.isCol() and first.asCol().kind == .regexp) {
            const orig = first.asCol().data.regex.?;
            if (!is_new and second.isUndef()) return first.read();
            if (second.isUndef()) return Collection.makeRegex(orig.clone());
            var fbuf: [64]u8 = undefined;
            const flags = Builtins.asText(second, &fbuf);
            return compileOrThrow(orig.source, flags);
        }
        var pbuf: [64]u8 = undefined;
        var fbuf: [64]u8 = undefined;
        const pat: []const u8 = if (first.isUndef()) "" else Builtins.asText(first, &pbuf);
        const flags: []const u8 = if (second.isUndef()) "" else Builtins.asText(second, &fbuf);
        return compileOrThrow(pat, flags);
    }
    fn buildGroupsObject(re: *const RegexObject, input_v: V, input_u16: []const u16, ascii: bool, m: RegexVm.Match) V {
        const obj = Collection.make(false, &.{});
        for (re.group_names, 0..) |gn, i| {
            const name = gn orelse continue;
            obj.asCol().appendPair(String.copy(name), if (m.groups[i]) |sp| sliceToV(input_v, input_u16, ascii, sp.start, sp.end) else .undef);
        }
        return obj;
    }
    fn makeIndexPair(start: usize, end: usize) V {
        return Collection.make(true, &.{ Builtins.size(start), Builtins.size(end) });
    }
    fn buildIndicesArray(m: RegexVm.Match) V {
        const idx_arr = Collection.make(true, &.{});
        idx_arr.asCol().allocItems(1 + m.groups.len);
        idx_arr.asCol().items[0] = makeIndexPair(m.start, m.end);
        const has_named = m.re.has_named_groups;
        const idx_groups: V = if (has_named) Collection.make(false, &.{ str("\x00proto"), V.nil }) else .undef;
        for (m.groups, 0..) |g, i| {
            const pair: V = if (g) |sp| makeIndexPair(sp.start, sp.end) else .undef;
            idx_arr.asCol().items[1 + i] = pair;
            if (has_named) if (m.re.group_names[i]) |name| idx_groups.asCol().appendPair(String.copy(name), pair.read());
        }
        idx_arr.asCol().props = Collection.make(false, &.{ str("groups"), idx_groups }).asCol();
        return idx_arr;
    }
    fn buildMatchArrayAscii(input_v: V, bytes: []const u8, m: RegexVm.Match) V {
        const arr = Collection.make(true, &.{});
        arr.asCol().allocItems(1 + m.groups.len);
        arr.asCol().items[0] = RegexAscii.sliceV(input_v, bytes, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            arr.asCol().items[1 + i] = if (g) |sp| RegexAscii.sliceV(input_v, bytes, sp.start, sp.end) else .undef;
        }
        const ex = arr.asCol().ensureArrayExtras();
        ex.match_index = m.start;
        ex.match_input = input_v.read();
        if (m.re.has_named_groups) {
            const obj = Collection.make(false, &.{});
            for (m.re.group_names, 0..) |gn, i| {
                const name = gn orelse continue;
                obj.asCol().appendPair(String.copy(name), if (m.groups[i]) |sp| RegexAscii.sliceV(input_v, bytes, sp.start, sp.end) else .undef);
            }
            ex.match_groups = obj;
        } else ex.match_groups = null;
        if (m.re.flags.has_indices) arr.asCol().props = Collection.make(false, &.{ str("indices"), buildIndicesArray(m) }).asCol();
        return arr;
    }
    fn buildMatchArray(input_v: V, input_u16: []const u16, m: RegexVm.Match) V {
        const ascii = input_v.asStr().bytes.len == input_u16.len;
        const arr = Collection.make(true, &.{});
        arr.asCol().allocItems(1 + m.groups.len);
        arr.asCol().items[0] = sliceToV(input_v, input_u16, ascii, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            arr.asCol().items[1 + i] = if (g) |sp| sliceToV(input_v, input_u16, ascii, sp.start, sp.end) else .undef;
        }
        const ex = arr.asCol().ensureArrayExtras();
        ex.match_index = m.start;
        ex.match_input = input_v.read();
        ex.match_groups = if (m.re.has_named_groups) buildGroupsObject(m.re, input_v, input_u16, ascii, m) else null;
        if (m.re.flags.has_indices) arr.asCol().props = Collection.make(false, &.{ str("indices"), buildIndicesArray(m) }).asCol();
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
    fn startIndexFor(re: *RegexObject, len: usize) ?usize {
        if (!re.flags.global and !re.flags.sticky) return 0;
        if (!use_arc) fail("stateful RegExp exec/test requires ARC");
        const raw = if (std.math.isNan(re.last_index)) 0.0 else @trunc(re.last_index);
        if (raw < 0) return 0;
        if (raw > @as(f64, @floatFromInt(len))) {
            re.last_index = 0;
            return null;
        }
        return @intFromFloat(raw);
    }
    fn testRegexSpan(re: *RegexObject, input_u16: []const u16) ?RegexVm.Span {
        const start_idx = startIndexFor(re, input_u16.len) orelse return null;
        const found = RegexVm.testAt(re, input_u16, start_idx, re.flags.sticky);
        if (re.flags.global or re.flags.sticky) re.last_index = if (found) |sp| @floatFromInt(sp.end) else 0.0;
        return found;
    }
    fn execRegex(re: *RegexObject, input_u16: []const u16) ?RegexVm.Match {
        const start_idx = startIndexFor(re, input_u16.len) orelse return null;
        const found = RegexVm.execAt(re, input_u16, start_idx, re.flags.sticky);
        if (re.flags.global or re.flags.sticky) re.last_index = if (found) |m| @floatFromInt(m.end) else 0.0;
        return found;
    }
    fn formatRegex(re: *const RegexObject) V {
        const total = 2 + re.source.len + re.flags_str.len;
        var stack: [256]u8 = undefined;
        const out = if (total <= 256) stack[0..total] else allocator.alloc(u8, total) catch @panic("out of memory");
        out[0] = '/';
        @memcpy(out[1..][0..re.source.len], re.source);
        out[1 + re.source.len] = '/';
        @memcpy(out[2 + re.source.len ..], re.flags_str);
        return if (total <= 256) String.copy(out) else String.adopt(out);
    }
    fn getProperty(re: *const RegexObject, name: []const u8) V {
        if (eq(u8, name, "source")) return String.copy(re.source);
        if (eq(u8, name, "flags")) return String.copy(re.flags_str);
        if (eq(u8, name, "hasIndices")) return boolean(re.flags.has_indices);
        if (eq(u8, name, "global")) return boolean(re.flags.global);
        if (eq(u8, name, "ignoreCase")) return boolean(re.flags.ignore_case);
        if (eq(u8, name, "multiline")) return boolean(re.flags.multiline);
        if (eq(u8, name, "dotAll")) return boolean(re.flags.dot_all);
        if (eq(u8, name, "unicode")) return boolean(re.flags.unicode);
        if (eq(u8, name, "unicodeSets")) return boolean(re.flags.unicode_sets);
        if (eq(u8, name, "sticky")) return boolean(re.flags.sticky);
        if (eq(u8, name, "lastIndex")) return num(re.last_index);
        if (eq(u8, name, "test") or eq(u8, name, "exec")) fail("regexp methods require direct calls");
        return .undef;
    }
    inline fn testFast(base: V, input: V) V {
        if (base.isCol() and base.asCol().kind == .regexp and input.isStr()) {
            const re = base.asCol().data.regex.?;
            if (!re.flags.isUnicode() and String.isAscii(input.asStr())) {
                const start_idx = startIndexFor(re, input.asStr().bytes.len) orelse return boolean(false);
                if (start_idx == 0 and !re.flags.sticky and re.capture_count <= 15) if (re.aot_fn) |afn| {
                    var caps: [32]isize = @splat(-2);
                    const r = afn(input.asStr().bytes, &caps);
                    if (r != -2) {
                        if (re.flags.global) re.last_index = if (r >= 0) @floatFromInt(caps[1]) else 0.0;
                        return boolean(r >= 0);
                    }
                };
                const found = RegexAscii.testAt(re, input.asStr().bytes, start_idx, re.flags.sticky);
                if (re.flags.global or re.flags.sticky) re.last_index = if (found) |sp| @floatFromInt(sp.end) else 0.0;
                return boolean(found != null);
            }
        }
        return Builtins.method("test", base.read(), &.{input.read()});
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const re = base.asCol().data.regex.?;
        if (comptime eq(u8, name, "toString")) return formatRegex(re);
        if (comptime eq(u8, name, "test")) {
            var buf: [64]u8 = undefined;
            const raw_in = Builtins.arg(args, 0);
            const bytes = Builtins.asText(raw_in, &buf);
            if (!re.flags.isUnicode() and (if (raw_in.isStr()) String.isAscii(raw_in.asStr()) else Builtins.isAscii(bytes))) {
                const start_idx = startIndexFor(re, bytes.len) orelse return boolean(false);
                if (start_idx == 0 and !re.flags.sticky and re.capture_count <= 15) if (re.aot_fn) |afn| {
                    var caps: [32]isize = @splat(-2);
                    const r = afn(bytes, &caps);
                    if (r != -2) {
                        if (re.flags.global) re.last_index = if (r >= 0) @floatFromInt(caps[1]) else 0.0;
                        return boolean(r >= 0);
                    }
                };
                const found = RegexAscii.testAt(re, bytes, start_idx, re.flags.sticky);
                if (re.flags.global or re.flags.sticky) re.last_index = if (found) |sp| @floatFromInt(sp.end) else 0.0;
                return boolean(found != null);
            }
            var ubuf: UnitsBuf = .{};
            defer ubuf.deinit();
            return boolean(testRegexSpan(re, ubuf.fill(bytes)) != null);
        }
        if (comptime eq(u8, name, "exec")) {
            const raw_in = Builtins.arg(args, 0);
            var owned_in: ?V = null;
            defer if (owned_in) |v| v.drop();
            const in_v: V = if (raw_in.isStr()) raw_in else blk: {
                var buf: [64]u8 = undefined;
                const s = String.copy(Builtins.asText(raw_in, &buf));
                owned_in = s;
                break :blk s;
            };
            const bytes = in_v.asStr().bytes;
            if (!re.flags.isUnicode() and String.isAscii(in_v.asStr())) {
                const start_idx = startIndexFor(re, bytes.len) orelse return V.nil;
                if (start_idx == 0 and !re.flags.sticky and !re.flags.has_indices and !re.has_named_groups and re.capture_count <= 15) if (re.aot_fn) |afn| {
                    var caps: [32]isize = @splat(-2);
                    const r = afn(bytes, &caps);
                    if (r == -1) {
                        if (re.flags.global) re.last_index = 0.0;
                        return V.nil;
                    }
                    if (r >= 0 and caps[0] >= 0 and caps[1] >= caps[0] and @as(usize, @intCast(caps[1])) <= bytes.len) {
                        if (re.flags.global) re.last_index = @floatFromInt(caps[1]);
                        return RegexCache.buildAotMatch(in_v, bytes, &caps);
                    }
                };
                var gbuf: [RegexAscii.max_stack_caps]?RegexVm.Span = undefined;
                const found = RegexAscii.execAtBuf(re, bytes, start_idx, re.flags.sticky, &gbuf) orelse {
                    if (re.flags.global or re.flags.sticky) re.last_index = 0.0;
                    return V.nil;
                };
                defer if (re.capture_count > gbuf.len) found.deinit();
                if (re.flags.global or re.flags.sticky) re.last_index = @floatFromInt(found.end);
                return buildMatchArrayAscii(in_v, bytes, found);
            }
            var ubuf: UnitsBuf = .{};
            defer ubuf.deinit();
            const units = ubuf.fill(bytes);
            const found = execRegex(re, units) orelse return V.nil;
            defer found.deinit();
            return buildMatchArray(in_v, units, found);
        }
        fail("unsupported RegExp method");
    }
    fn compileFromArg(arg: V, extra_flags: []const u8) ?*RegexObject {
        if (arg.isCol() and arg.asCol().kind == .regexp) return arg.asCol().data.regex.?.clone();
        var buf: [64]u8 = undefined;
        const pat: []const u8 = if (arg.isUndef()) "" else Builtins.asText(arg, &buf);
        return if (RegexCache.get(pat, extra_flags)) |cached| cached.clone() else |_| null;
    }
    fn stringSearch(s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        if (arg.isCol() and arg.asCol().kind == .regexp) {
            const sp = RegexVm.testAt(arg.asCol().data.regex.?, s, 0, false) orelse return num(-1);
            return Builtins.size(sp.start);
        }
        const temp = compileFromArg(arg, "") orelse return Flow.throwError("SyntaxError", "Invalid regular expression");
        defer temp.deinit();
        const sp = RegexVm.testAt(temp, s, 0, false) orelse return num(-1);
        return Builtins.size(sp.start);
    }
    fn stringMatch(base: V, s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var temp: ?*RegexObject = null;
        defer if (temp) |t| t.deinit();
        const re: *RegexObject = if (arg.isCol() and arg.asCol().kind == .regexp) arg.asCol().data.regex.? else blk: {
            temp = compileFromArg(arg, "") orelse return Flow.throwError("SyntaxError", "Invalid regular expression");
            break :blk temp.?;
        };
        if (!re.flags.global) {
            const m = execRegex(re, s) orelse return V.nil;
            defer m.deinit();
            return buildMatchArray(base, s, m);
        }
        if (use_arc and temp == null) re.last_index = 0;
        const ascii = base.asStr().bytes.len == s.len;
        var res: ?V = null;
        var pos: usize = 0;
        while (pos <= s.len) {
            const sp = RegexVm.testAt(re, s, pos, re.flags.sticky) orelse break;
            if (res == null) res = Collection.make(true, &.{});
            res.?.asCol().pushItem(sliceToV(base, s, ascii, sp.start, sp.end));
            pos = if (sp.end == sp.start) advanceIndex(s, sp.end, re.flags.isUnicode()) else sp.end;
        }
        return res orelse V.nil;
    }
    fn stringMatchAll(base: V, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var cloned: *RegexObject = undefined;
        var start_pos: usize = 0;
        if (arg.isCol() and arg.asCol().kind == .regexp) {
            const orig = arg.asCol().data.regex.?;
            if (!orig.flags.global)
                return Flow.throwError("TypeError", "String.prototype.matchAll called with a non-global RegExp argument");
            cloned = orig.clone();
            const raw = if (std.math.isNan(orig.last_index)) 0.0 else @trunc(orig.last_index);
            const u16_len = if (String.isAscii(base.asStr())) base.asStr().bytes.len else std.unicode.calcUtf16LeLen(base.asStr().bytes) catch fail("invalid UTF-8");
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
    fn applyRegexReplace(out: *std.ArrayList(u16), base: V, s: []const u16, ascii: bool, m: RegexVm.Match, rep_arg: V, rep_units: ?[]const u16) bool {
        if (rep_units) |ru| {
            appendRegexSub(out, s, m, ru);
            return true;
        }
        var cb_stack: [16]V = undefined;
        const need = 3 + m.groups.len + @intFromBool(m.re.has_named_groups);
        const cb_args = if (need <= cb_stack.len) cb_stack[0..need] else allocator.alloc(V, need) catch @panic("out of memory");
        defer if (need > cb_stack.len) allocator.free(cb_args);
        cb_args[0] = sliceToV(base, s, ascii, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            cb_args[1 + i] = if (g) |sp| sliceToV(base, s, ascii, sp.start, sp.end) else .undef;
        }
        cb_args[1 + m.groups.len] = Builtins.size(m.start);
        cb_args[2 + m.groups.len] = base.read();
        if (m.re.has_named_groups) cb_args[3 + m.groups.len] = buildGroupsObject(m.re, base, s, ascii, m);
        defer Builtins.release(cb_args);
        const res = rep_arg.asCall().callback(cb_args);
        defer res.drop();
        if (pending != null) return false;
        var buf: [64]u8 = undefined;
        var pbuf: UnitsBuf = .{};
        defer pbuf.deinit();
        out.appendSlice(allocator, pbuf.fill(Builtins.asText(res, &buf))) catch @panic("out of memory");
        return true;
    }
    fn replaceSinglePlain(s: []const u16, sp: RegexVm.Span, rep: []const u16) V {
        const total = sp.start + rep.len + (s.len - sp.end);
        var stack: [256]u16 = undefined;
        const dst = if (total <= 256) stack[0..total] else allocator.alloc(u16, total) catch @panic("out of memory");
        defer if (total > 256) allocator.free(dst);
        @memcpy(dst[0..sp.start], s[0..sp.start]);
        @memcpy(dst[sp.start..][0..rep.len], rep);
        @memcpy(dst[sp.start + rep.len ..], s[sp.end..]);
        return unitsToV(dst);
    }
    fn stringReplace(base: V, s: []const u16, re: *RegexObject, rep_arg: V, require_global: bool) V {
        if (require_global and !re.flags.global)
            return Flow.throwError("TypeError", "String.prototype.replaceAll called with a non-global RegExp argument");
        const ascii = base.asStr().bytes.len == s.len;
        var rep_buf: UnitsBuf = .{};
        defer rep_buf.deinit();
        const rep_units: ?[]const u16 = if (!rep_arg.isCall()) blk: {
            var rbuf: [64]u8 = undefined;
            break :blk rep_buf.fill(Builtins.asText(rep_arg, &rbuf));
        } else null;
        const plain_rep = rep_units != null and std.mem.indexOfScalar(u16, rep_units.?, '$') == null;
        if (!re.flags.global) {
            if (plain_rep) {
                const sp = testRegexSpan(re, s) orelse return base.read();
                return replaceSinglePlain(s, sp, rep_units.?);
            }
            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const start_idx = startIndexFor(re, s.len) orelse return base.read();
            const m = RegexVm.execAtBuf(re, s, start_idx, re.flags.sticky, &gbuf) orelse {
                if (re.flags.global or re.flags.sticky) re.last_index = 0.0;
                return base.read();
            };
            if (re.flags.global or re.flags.sticky) re.last_index = @floatFromInt(m.end);
            defer if (re.capture_count > gbuf.len) m.deinit();
            var out: std.ArrayList(u16) = .empty;
            defer out.deinit(allocator);
            out.appendSlice(allocator, s[0..m.start]) catch @panic("out of memory");
            if (!applyRegexReplace(&out, base, s, ascii, m, rep_arg, rep_units)) return .undef;
            out.appendSlice(allocator, s[m.end..]) catch @panic("out of memory");
            return unitsToV(out.items);
        }
        if (use_arc) re.last_index = 0;
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        var last_end: usize = 0;
        var pos: usize = 0;
        var matched = false;
        while (pos <= s.len) {
            if (plain_rep) {
                const sp = RegexVm.testAt(re, s, pos, re.flags.sticky) orelse break;
                matched = true;
                out.appendSlice(allocator, s[last_end..sp.start]) catch @panic("out of memory");
                out.appendSlice(allocator, rep_units.?) catch @panic("out of memory");
                last_end = sp.end;
                pos = if (sp.end == sp.start) advanceIndex(s, sp.end, re.flags.isUnicode()) else sp.end;
                continue;
            }
            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const m = RegexVm.execAtBuf(re, s, pos, re.flags.sticky, &gbuf) orelse break;
            defer if (re.capture_count > gbuf.len) m.deinit();
            matched = true;
            out.appendSlice(allocator, s[last_end..m.start]) catch @panic("out of memory");
            if (!applyRegexReplace(&out, base, s, ascii, m, rep_arg, rep_units)) return .undef;
            last_end = m.end;
            pos = if (m.end == m.start) advanceIndex(s, m.end, re.flags.isUnicode()) else m.end;
        }
        if (!matched) return base.read();
        out.appendSlice(allocator, s[last_end..]) catch @panic("out of memory");
        return unitsToV(out.items);
    }
    fn stringSplit(s: []const u16, re: *RegexObject, limit: usize) V {
        if (limit == 0) return Collection.make(true, &.{});
        if (s.len == 0) {
            if (RegexVm.testAt(re, s, 0, true) != null) return Collection.make(true, &.{});
            return Collection.make(true, &.{str("")});
        }
        const res = Collection.make(true, &.{});
        var last_end: usize = 0;
        var pos: usize = 0;
        while (pos < s.len) {
            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const m = RegexVm.execAtBuf(re, s, pos, false, &gbuf) orelse break;
            defer if (re.capture_count > gbuf.len) m.deinit();
            if (m.start == s.len) break;
            if (m.end == last_end and m.start == last_end) {
                pos = advanceIndex(s, m.end, re.flags.isUnicode());
                continue;
            }
            res.asCol().pushItem(unitsToV(s[last_end..m.start]));
            if (res.asCol().items.len == limit) return res;
            for (m.groups) |g| {
                res.asCol().pushItem(if (g) |sp| unitsToV(s[sp.start..sp.end]) else .undef);
                if (res.asCol().items.len == limit) return res;
            }
            last_end = m.end;
            pos = if (m.end == m.start) advanceIndex(s, m.end, re.flags.isUnicode()) else m.end;
        }
        res.asCol().pushItem(unitsToV(s[last_end..]));
        return res;
    }
};
// Unicode character property and ES2024 string property tables for \p{...} / \P{...}.
pub const RegexProps = struct {
    const eq = std.mem.eql;
    fn appendScriptProp(prop: []const u8, out: *std.ArrayList(CharRange)) bool {
        const sc: []const CharRange = if (eq(u8, prop, "Latin") or eq(u8, prop, "Latn")) &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0x00C0, .hi = 0x00D6 }, .{ .lo = 0x00D8, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x024F } } else if (eq(u8, prop, "Greek") or eq(u8, prop, "Grek")) &.{.{ .lo = 0x0370, .hi = 0x03FF }} else if (eq(u8, prop, "Cyrillic") or eq(u8, prop, "Cyrl")) &.{.{ .lo = 0x0400, .hi = 0x052F }} else if (eq(u8, prop, "Han") or eq(u8, prop, "Hani")) &.{.{ .lo = 0x4E00, .hi = 0x9FFF }} else if (eq(u8, prop, "Hiragana") or eq(u8, prop, "Hira")) &.{.{ .lo = 0x3041, .hi = 0x3096 }} else if (eq(u8, prop, "Katakana") or eq(u8, prop, "Kana")) &.{.{ .lo = 0x30A1, .hi = 0x30FA }} else if (eq(u8, prop, "Hangul") or eq(u8, prop, "Hang")) &.{.{ .lo = 0xAC00, .hi = 0xD7A3 }} else return false;
        out.appendSlice(allocator, sc) catch @panic("out of memory");
        return true;
    }
    fn appendPropRanges(name: []const u8, out: *std.ArrayList(CharRange)) bool {
        for ([_][]const u8{ "sc=", "Script=", "scx=", "Script_Extensions=" }) |pfx| {
            if (std.mem.startsWith(u8, name, pfx)) return appendScriptProp(name[pfx.len..], out);
        }
        const prop = if (std.mem.startsWith(u8, name, "gc=")) name[3..] else if (std.mem.startsWith(u8, name, "General_Category=")) name[17..] else name;
        const id_start: []const CharRange = &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0x00AA, .hi = 0x00AA }, .{ .lo = 0x00B5, .hi = 0x00B5 }, .{ .lo = 0x00BA, .hi = 0x00BA }, .{ .lo = 0x00C0, .hi = 0x00D6 }, .{ .lo = 0x00D8, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x02C1 }, .{ .lo = 0x0370, .hi = 0x0377 }, .{ .lo = 0x0386, .hi = 0x03FF }, .{ .lo = 0x0400, .hi = 0x052F }, .{ .lo = 0x3041, .hi = 0x3096 }, .{ .lo = 0x30A1, .hi = 0x30FA }, .{ .lo = 0x4E00, .hi = 0x9FFF }, .{ .lo = 0xAC00, .hi = 0xD7A3 } };
        const id_extra: []const CharRange = &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 0x0300, .hi = 0x036F }, .{ .lo = 0x200C, .hi = 0x200D } };
        const slices: []const CharRange = if (eq(u8, prop, "Any"))
            &.{.{ .lo = 0x00, .hi = RegexSet.max_cp }}
        else if (eq(u8, prop, "ASCII"))
            &.{.{ .lo = 0x00, .hi = 0x7F }}
        else if (eq(u8, prop, "ASCII_Hex_Digit") or eq(u8, prop, "AHex") or eq(u8, prop, "Hex_Digit") or eq(u8, prop, "Hex"))
            &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'F' }, .{ .lo = 'a', .hi = 'f' } }
        else if (eq(u8, prop, "White_Space") or eq(u8, prop, "space") or eq(u8, prop, "Z") or eq(u8, prop, "Separator"))
            &.{ .{ .lo = 0x09, .hi = 0x0D }, .{ .lo = 0x20, .hi = 0x20 }, .{ .lo = 0xA0, .hi = 0xA0 }, .{ .lo = 0x1680, .hi = 0x1680 }, .{ .lo = 0x2000, .hi = 0x200A }, .{ .lo = 0x2028, .hi = 0x2029 }, .{ .lo = 0x202F, .hi = 0x202F }, .{ .lo = 0x205F, .hi = 0x205F }, .{ .lo = 0x3000, .hi = 0x3000 }, .{ .lo = 0xFEFF, .hi = 0xFEFF } }
        else if (eq(u8, prop, "Lu") or eq(u8, prop, "Uppercase_Letter") or eq(u8, prop, "Uppercase") or eq(u8, prop, "Upper"))
            &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 0x00C0, .hi = 0x00D6 }, .{ .lo = 0x00D8, .hi = 0x00DE } }
        else if (eq(u8, prop, "Ll") or eq(u8, prop, "Lowercase_Letter") or eq(u8, prop, "Lowercase") or eq(u8, prop, "Lower"))
            &.{ .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0x00DF, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x00FF } }
        else if (eq(u8, prop, "N") or eq(u8, prop, "Number") or eq(u8, prop, "Nd") or eq(u8, prop, "Decimal_Number"))
            &.{.{ .lo = '0', .hi = '9' }}
        else if (eq(u8, prop, "P") or eq(u8, prop, "Punctuation"))
            &.{ .{ .lo = 0x21, .hi = 0x23 }, .{ .lo = 0x25, .hi = 0x2A }, .{ .lo = 0x2C, .hi = 0x2F }, .{ .lo = 0x3A, .hi = 0x3B }, .{ .lo = 0x3F, .hi = 0x40 }, .{ .lo = 0x5B, .hi = 0x5D }, .{ .lo = 0x5F, .hi = 0x5F }, .{ .lo = 0x7B, .hi = 0x7B }, .{ .lo = 0x7D, .hi = 0x7D }, .{ .lo = 0x2010, .hi = 0x2027 }, .{ .lo = 0x3001, .hi = 0x3003 }, .{ .lo = 0x3008, .hi = 0x3011 } }
        else if (eq(u8, prop, "M") or eq(u8, prop, "Mark") or eq(u8, prop, "Mn") or eq(u8, prop, "Mc") or eq(u8, prop, "Me"))
            &.{ .{ .lo = 0x0300, .hi = 0x036F }, .{ .lo = 0x1AB0, .hi = 0x1AFF }, .{ .lo = 0x1DC0, .hi = 0x1DFF }, .{ .lo = 0x20D0, .hi = 0x20FF }, .{ .lo = 0xFE20, .hi = 0xFE2F } }
        else if (eq(u8, prop, "Cf") or eq(u8, prop, "Format"))
            &.{ .{ .lo = 0x00AD, .hi = 0x00AD }, .{ .lo = 0x0600, .hi = 0x0605 }, .{ .lo = 0x061C, .hi = 0x061C }, .{ .lo = 0x200B, .hi = 0x200F }, .{ .lo = 0x202A, .hi = 0x202E }, .{ .lo = 0x2060, .hi = 0x206F }, .{ .lo = 0xFEFF, .hi = 0xFEFF } }
        else if (eq(u8, prop, "Pi") or eq(u8, prop, "Initial_Punctuation"))
            &.{ .{ .lo = 0x00AB, .hi = 0x00AB }, .{ .lo = 0x2018, .hi = 0x2018 }, .{ .lo = 0x201B, .hi = 0x201C }, .{ .lo = 0x201F, .hi = 0x201F }, .{ .lo = 0x2039, .hi = 0x2039 } }
        else if (eq(u8, prop, "Ps") or eq(u8, prop, "Open_Punctuation"))
            &.{ .{ .lo = '(', .hi = '(' }, .{ .lo = '[', .hi = '[' }, .{ .lo = '{', .hi = '{' }, .{ .lo = 0x201A, .hi = 0x201A }, .{ .lo = 0x201E, .hi = 0x201E }, .{ .lo = 0x3008, .hi = 0x3008 }, .{ .lo = 0x300A, .hi = 0x300A }, .{ .lo = 0x300C, .hi = 0x300C }, .{ .lo = 0x300E, .hi = 0x300E }, .{ .lo = 0x3010, .hi = 0x3010 }, .{ .lo = 0xFF08, .hi = 0xFF08 }, .{ .lo = 0xFF3B, .hi = 0xFF3B }, .{ .lo = 0xFF5B, .hi = 0xFF5B } }
        else if (eq(u8, prop, "Pe") or eq(u8, prop, "Close_Punctuation") or eq(u8, prop, "Pf") or eq(u8, prop, "Final_Punctuation"))
            &.{ .{ .lo = ')', .hi = ')' }, .{ .lo = ']', .hi = ']' }, .{ .lo = '}', .hi = '}' }, .{ .lo = 0x00BB, .hi = 0x00BB }, .{ .lo = 0x2019, .hi = 0x2019 }, .{ .lo = 0x201D, .hi = 0x201D }, .{ .lo = 0x203A, .hi = 0x203A }, .{ .lo = 0x3009, .hi = 0x3009 }, .{ .lo = 0x300B, .hi = 0x300B }, .{ .lo = 0x300D, .hi = 0x300D }, .{ .lo = 0x300F, .hi = 0x300F }, .{ .lo = 0x3011, .hi = 0x3011 }, .{ .lo = 0xFF09, .hi = 0xFF09 }, .{ .lo = 0xFF3D, .hi = 0xFF3D }, .{ .lo = 0xFF5D, .hi = 0xFF5D } }
        else if (eq(u8, prop, "S") or eq(u8, prop, "Symbol"))
            &.{ .{ .lo = '$', .hi = '$' }, .{ .lo = '+', .hi = '+' }, .{ .lo = '<', .hi = '>' }, .{ .lo = '^', .hi = '^' }, .{ .lo = '`', .hi = '`' }, .{ .lo = '|', .hi = '|' }, .{ .lo = '~', .hi = '~' }, .{ .lo = 0x00A2, .hi = 0x00A6 }, .{ .lo = 0x20A0, .hi = 0x20CF } }
        else if (eq(u8, prop, "Emoji"))
            &.{ .{ .lo = 0x231A, .hi = 0x231B }, .{ .lo = 0x2600, .hi = 0x27BF }, .{ .lo = 0x1F300, .hi = 0x1FAFF } }
        else if (eq(u8, prop, "L") or eq(u8, prop, "Letter") or eq(u8, prop, "Alphabetic") or eq(u8, prop, "Alpha") or eq(u8, prop, "ID_Start") or eq(u8, prop, "IDS") or eq(u8, prop, "XID_Start"))
            id_start
        else if (eq(u8, prop, "ID_Continue") or eq(u8, prop, "IDC") or eq(u8, prop, "XID_Continue")) {
            out.appendSlice(allocator, id_start) catch @panic("out of memory");
            out.appendSlice(allocator, id_extra) catch @panic("out of memory");
            return true;
        } else return false;
        out.appendSlice(allocator, slices) catch @panic("out of memory");
        return true;
    }
    fn appendStringProp(name: []const u8, out: *RegexSet.ClassSet, ignore_case: bool) bool {
        const is_keycap = eq(u8, name, "Emoji_Keycap_Sequence");
        const is_basic = eq(u8, name, "Basic_Emoji") or eq(u8, name, "RGI_Emoji");
        const is_other = eq(u8, name, "RGI_Emoji_Modifier_Sequence") or eq(u8, name, "RGI_Emoji_Flag_Sequence") or eq(u8, name, "RGI_Emoji_Tag_Sequence") or eq(u8, name, "RGI_Emoji_ZWJ_Sequence");
        if (!is_keycap and !is_basic and !is_other) return false;
        out.may_contain_strings = true;
        if (is_keycap or eq(u8, name, "RGI_Emoji")) {
            for ([_]u16{ '#', '*', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' }) |ch| {
                RegexSet.addStrUnique(&out.strings, &.{ ch, 0xFE0F, 0x20E3 }, ignore_case);
            }
        }
        if (is_basic) {
            out.chars.appendSlice(allocator, &.{ .{ .lo = 0x231A, .hi = 0x231B }, .{ .lo = 0x2600, .hi = 0x27BF }, .{ .lo = 0x1F300, .hi = 0x1FAFF } }) catch @panic("out of memory");
            RegexSet.addStrUnique(&out.strings, &.{ 0x2764, 0xFE0F }, ignore_case);
            RegexSet.normalizeRanges(&out.chars);
        }
        return true;
    }
};
