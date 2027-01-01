// String RegExp methods (search/match/matchAll/replace/split) and Unicode property tables.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexAscii = _zls.RegexAscii;
const RegexAsciiFast = _zls.RegexAsciiFast;
const RegexAsciiFastReplace = _zls.RegexAsciiFastReplace;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexCache = _zls.RegexCache;
const RegexExt = _zls.RegexExt;
const RegexObject = _zls.RegexObject;
const RegexPrefilter = _zls.RegexPrefilter;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const RegexStrMethods = struct {
    pub fn tryAsciiRegexMethod(comptime name: []const u8, base: V, bytes: []const u8, args: []const V) ?V {
        const is_rep = comptime std.mem.eql(u8, name, "replace") or std.mem.eql(u8, name, "replaceAll");
        const is_search = comptime std.mem.eql(u8, name, "search");
        const is_split = comptime std.mem.eql(u8, name, "split");
        const is_match = comptime std.mem.eql(u8, name, "match");
        if (comptime !is_rep and !is_search and !is_split and !is_match) return null;
        if (args.len < 1 or !args[0].isCol() or args[0].asCol().kind != .regexp) return null;
        const re = args[0].asCol().data.regex.?;
        if (!RegexAscii.canUse(re, bytes)) return null;

        if (comptime is_rep) {
            if (comptime std.mem.eql(u8, name, "replaceAll")) {
                if (!re.flags.global) {
                    const msg = "String.prototype.replaceAll called with a non-global RegExp argument";
                    return Flow.throwError("TypeError", msg);
                }
            }
            return RegexAsciiFastReplace.tryReplaceAscii(
                re,
                base,
                bytes,
                Builtins.arg(args, 1),
                re.flags.global,
                true,
            );
        }

        if (comptime is_search) {
            if (RegexPrefilter.findFirstStartByte(re, bytes, 0) == null) return num(-1);
            const sp = RegexAscii.testAt(re, bytes, 0, false) orelse return num(-1);
            return Builtins.size(sp.start);
        }

        if (comptime is_split) {
            const second = Builtins.arg(args, 1);
            const raw = if (second.isUndef())
                4294967295.0
            else
                Builtins.integer(second);
            const limit: usize = if (std.math.isFinite(raw))
                @intFromFloat(@mod(raw, 4294967296.0))
            else
                0;
            return RegexAsciiFast.split(base, bytes, re, limit);
        }

        if (!re.flags.global) {
            return RegexBuiltin.method("exec", args[0], &.{base});
        }
        if (use_arc) re.last_index = 0.0;
        if (!re.flags.sticky and RegexPrefilter.findFirstStartByte(re, bytes, 0) == null) return V.nil;
        var stack: [16]V = undefined;
        var count: usize = 0;
        var res: ?V = null;
        var pos: usize = 0;
        while (pos <= bytes.len) {
            const sp = RegexAscii.testAt(re, bytes, pos, re.flags.sticky) orelse break;
            const item = if (sp.start == 0 and sp.end == bytes.len)
                base.read()
            else
                String.sliceAscii(base.asStr(), bytes[sp.start..sp.end]);
            if (res) |r| {
                r.asCol().pushItem(item);
            } else if (count < stack.len) {
                stack[count] = item;
                count += 1;
            } else {
                const col = Collection.make(true, stack[0..count]);
                col.asCol().pushItem(item);
                res = col;
            }
            pos = if (sp.end == sp.start)
                sp.end + 1
            else
                sp.end;
        }
        if (res) |r| return r;
        if (count == 0) return V.nil;
        return Collection.make(true, stack[0..count]);
    }

    fn compileFromArg(arg: V, extra_flags: []const u8) ?*RegexObject {
        if (arg.isCol() and arg.asCol().kind == .regexp) {
            return arg.asCol().data.regex.?.clone();
        }

        var buf: [64]u8 = undefined;
        const pat: []const u8 = if (arg.isUndef())
            ""
        else
            Builtins.asText(arg, &buf);
        if (RegexCache.get(pat, extra_flags) catch null) |cached| return cached.clone();
        return null;
    }

    fn stringSearch(s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        if (arg.isCol() and arg.asCol().kind == .regexp) {
            const sp = RegexVm.testAt(arg.asCol().data.regex.?, s, 0, false) orelse return num(-1);
            return Builtins.size(sp.start);
        }

        const temp = compileFromArg(arg, "") orelse
            return Flow.throwError("SyntaxError", "Invalid regular expression");
        defer temp.deinit();

        const sp = RegexVm.testAt(temp, s, 0, false) orelse return num(-1);
        return Builtins.size(sp.start);
    }

    fn stringMatch(base: V, s: []const u16, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var temp: ?*RegexObject = null;
        defer if (temp) |t| t.deinit();

        const re: *RegexObject = if (arg.isCol() and arg.asCol().kind == .regexp)
            arg.asCol().data.regex.?
        else blk: {
            temp = compileFromArg(arg, "") orelse
                return Flow.throwError("SyntaxError", "Invalid regular expression");
            break :blk temp.?;
        };
        if (!re.flags.global) {
            const m = RegexBuiltin.execRegex(re, s) orelse return V.nil;
            defer m.deinit();

            return RegexBuiltin.buildMatchArray(base, s, m);
        }

        if (use_arc and temp == null) re.last_index = 0;
        const ascii = base.asStr().bytes.len == s.len;
        var res: ?V = null;
        var pos: usize = 0;
        while (pos <= s.len) {
            const sp = RegexVm.testAt(re, s, pos, re.flags.sticky) orelse break;
            if (res == null) res = Collection.make(true, &.{});
            res.?.asCol().pushItem(RegexBuiltin.sliceToV(base, s, ascii, sp.start, sp.end));
            pos = if (sp.end == sp.start)
                RegexBuiltin.advanceIndex(s, sp.end, re.flags.isUnicode())
            else
                sp.end;
        }

        return res orelse V.nil;
    }

    fn stringMatchAll(base: V, args: []const V) V {
        const arg = Builtins.arg(args, 0);
        var cloned: *RegexObject = undefined;
        var start_pos: usize = 0;
        if (arg.isCol() and arg.asCol().kind == .regexp) {
            const orig = arg.asCol().data.regex.?;
            if (!orig.flags.global) {
                const msg = "String.prototype.matchAll called with a non-global RegExp argument";
                return Flow.throwError("TypeError", msg);
            }
            cloned = orig.clone();
            const raw = if (std.math.isNan(orig.last_index))
                0.0
            else
                @trunc(orig.last_index);
            const u16_len = if (String.isAscii(base.asStr()))
                base.asStr().bytes.len
            else
                std.unicode.calcUtf16LeLen(base.asStr().bytes) catch fail("invalid UTF-8 string");
            if (raw <= 0) {
                start_pos = 0;
            } else if (raw > @as(f64, @floatFromInt(u16_len))) {
                start_pos = u16_len + 1;
            } else {
                start_pos = @intFromFloat(raw);
            }
        } else {
            cloned = compileFromArg(arg, "g") orelse
                return Flow.throwError("SyntaxError", "Invalid regular expression");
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
                        if (m.groups[gid]) |sp| {
                            out.appendSlice(allocator, s[sp.start..sp.end]) catch @panic("out of memory");
                        }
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
                    if (m.groups[idx - 1]) |sp| {
                        out.appendSlice(allocator, s[sp.start..sp.end]) catch @panic("out of memory");
                    }

                    i += consumed;
                } else {
                    out.append(allocator, '$') catch @panic("out of memory");
                }
            } else {
                out.append(allocator, '$') catch @panic("out of memory");
            }
        }
    }

    fn applyRegexReplace(
        out: *std.ArrayList(u16),
        base: V,
        s: []const u16,
        ascii: bool,
        m: RegexVm.Match,
        rep_arg: V,
        rep_units: ?[]const u16,
    ) bool {
        if (rep_units) |ru| {
            appendRegexSub(out, s, m, ru);
            return true;
        }

        var cb_stack: [16]V = undefined;
        const need = 3 + m.groups.len + @intFromBool(m.re.has_named_groups);
        const cb_args = if (need <= cb_stack.len)
            cb_stack[0..need]
        else
            allocator.alloc(V, need) catch @panic("out of memory");
        defer if (need > cb_stack.len) allocator.free(cb_args);

        cb_args[0] = RegexBuiltin.sliceToV(base, s, ascii, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            cb_args[1 + i] = if (g) |sp|
                RegexBuiltin.sliceToV(base, s, ascii, sp.start, sp.end)
            else
                .undef;
        }

        cb_args[1 + m.groups.len] = Builtins.size(m.start);
        cb_args[2 + m.groups.len] = base.read();
        if (m.re.has_named_groups) {
            cb_args[3 + m.groups.len] = RegexBuiltin.buildGroupsObject(m.re, base, s, ascii, m);
        }

        defer Builtins.release(cb_args);

        const res = rep_arg.asCall().callback(cb_args);
        defer res.drop();

        if (pending != null) return false;
        var buf: [64]u8 = undefined;
        var pbuf: RegexBuiltin.UnitsBuf = .{};
        defer pbuf.deinit();

        out.appendSlice(allocator, pbuf.fill(Builtins.asText(res, &buf))) catch @panic("out of memory");
        return true;
    }

    fn replaceSinglePlain(s: []const u16, sp: RegexVm.Span, rep: []const u16) V {
        const total = sp.start + rep.len + (s.len - sp.end);
        var stack: [256]u16 = undefined;
        const dst = if (total <= 256)
            stack[0..total]
        else
            allocator.alloc(u16, total) catch @panic("out of memory");
        defer if (total > 256) allocator.free(dst);

        @memcpy(dst[0..sp.start], s[0..sp.start]);
        @memcpy(dst[sp.start..][0..rep.len], rep);
        @memcpy(dst[sp.start + rep.len ..], s[sp.end..]);
        return RegexBuiltin.unitsToV(dst);
    }

    fn stringReplace(base: V, s: []const u16, re: *RegexObject, rep_arg: V, require_global: bool) V {
        if (require_global and !re.flags.global) {
            const msg = "String.prototype.replaceAll called with a non-global RegExp argument";
            return Flow.throwError("TypeError", msg);
        }
        const ascii = base.asStr().bytes.len == s.len;
        if (ascii) {
            if (RegexAsciiFastReplace.tryReplaceAscii(
                re,
                base,
                base.asStr().bytes,
                rep_arg,
                re.flags.global,
                true,
            )) |fast_res| {
                return fast_res;
            }
        }

        var rep_buf: RegexBuiltin.UnitsBuf = .{};
        defer rep_buf.deinit();

        const rep_units: ?[]const u16 = if (!rep_arg.isCall()) blk: {
            var rbuf: [64]u8 = undefined;
            break :blk rep_buf.fill(Builtins.asText(rep_arg, &rbuf));
        } else null;
        const plain_rep = rep_units != null and std.mem.indexOfScalar(u16, rep_units.?, '$') == null;
        if (!re.flags.global) {
            if (plain_rep) {
                const sp = RegexBuiltin.testRegexSpan(re, s) orelse return base.read();
                return replaceSinglePlain(s, sp, rep_units.?);
            }

            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const start_idx = RegexBuiltin.startIndexFor(re, s.len) orelse return base.read();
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
            return RegexBuiltin.unitsToV(out.items);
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
                pos = if (sp.end == sp.start)
                    RegexBuiltin.advanceIndex(s, sp.end, re.flags.isUnicode())
                else
                    sp.end;
                continue;
            }

            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const m = RegexVm.execAtBuf(re, s, pos, re.flags.sticky, &gbuf) orelse break;
            defer if (re.capture_count > gbuf.len) m.deinit();

            matched = true;
            out.appendSlice(allocator, s[last_end..m.start]) catch @panic("out of memory");
            if (!applyRegexReplace(&out, base, s, ascii, m, rep_arg, rep_units)) return .undef;
            last_end = m.end;
            pos = if (m.end == m.start)
                RegexBuiltin.advanceIndex(s, m.end, re.flags.isUnicode())
            else
                m.end;
        }

        if (!matched) return base.read();
        out.appendSlice(allocator, s[last_end..]) catch @panic("out of memory");
        return RegexBuiltin.unitsToV(out.items);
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
                pos = RegexBuiltin.advanceIndex(s, m.end, re.flags.isUnicode());
                continue;
            }

            res.asCol().pushItem(RegexBuiltin.unitsToV(s[last_end..m.start]));
            if (res.asCol().items.len == limit) return res;
            for (m.groups) |g| {
                var gv: V = .undef;
                if (g) |sp| gv = RegexBuiltin.unitsToV(s[sp.start..sp.end]);
                res.asCol().pushItem(gv);
                if (res.asCol().items.len == limit) return res;
            }

            last_end = m.end;
            pos = if (m.end == m.start)
                RegexBuiltin.advanceIndex(s, m.end, re.flags.isUnicode())
            else
                m.end;
        }

        res.asCol().pushItem(RegexBuiltin.unitsToV(s[last_end..]));
        return res;
    }
};
