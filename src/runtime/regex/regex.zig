// Native RegExp runtime built-in and String regex methods (match/matchAll/search/replace/split).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexAscii = _zls.RegexAscii;
const RegexAsciiFastReplace = _zls.RegexAsciiFastReplace;
const RegexCache = _zls.RegexCache;
const RegexObject = _zls.RegexObject;
const RegexPrefilter = _zls.RegexPrefilter;
const RegexStrMethods = _zls.RegexStrMethods;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexBuiltin = struct {
    const eq = std.mem.eql;

    const NonAsciiSlot = struct {
        ptr: usize = 0,
        len: usize = 0,
        fp: u64 = 0,
        u16_len: usize = 0,
        buf: [1024]u16 = undefined,
    };
    var non_ascii_cache: [4]NonAsciiSlot = @splat(.{});
    var non_ascii_next: u2 = 0;

    fn bytesFp(b: []const u8) u64 {
        if (b.len == 0) return 0;
        const m: u64 = @as(u64, b[0]) | (@as(u64, b[b.len >> 1]) << 8) | (@as(u64, b[b.len - 1]) << 16);
        return (@as(u64, b.len) *% 0x9e3779b97f4a7c15) ^ m;
    }

    const UnitsBuf = struct {
        stack: [256]u16 = undefined,
        owned: ?[]u16 = null,
        ascii: bool = false,

        fn fill(self: *UnitsBuf, bytes: []const u8) []const u16 {
            self.owned = null;
            self.ascii = Builtins.isAscii(bytes);
            if (!self.ascii) {
                if (bytes.len <= 1024) {
                    const ptr_addr = @intFromPtr(bytes.ptr);
                    const fp = bytesFp(bytes);
                    inline for (0..4) |k| {
                        const slot = &non_ascii_cache[k];
                        if (slot.ptr == ptr_addr and slot.len == bytes.len and slot.fp == fp) {
                            return slot.buf[0..slot.u16_len];
                        }
                    }
                    const dec = Builtins.units(bytes);
                    if (dec.len <= 1024) {
                        const slot = &non_ascii_cache[non_ascii_next];
                        non_ascii_next +%= 1;
                        @memcpy(slot.buf[0..dec.len], dec);
                        slot.ptr, slot.len, slot.fp, slot.u16_len = .{ ptr_addr, bytes.len, fp, dec.len };
                        allocator.free(dec);
                        return slot.buf[0..slot.u16_len];
                    }
                    self.owned = dec;
                    return dec;
                }
                self.owned = Builtins.units(bytes);
                return self.owned.?;
            }

            const dst = if (bytes.len <= self.stack.len)
                self.stack[0..bytes.len]
            else blk: {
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
        if (ascii) {
            return String.sliceAscii(input_v.asStr(), input_v.asStr().bytes[start..end]);
        }
        return Builtins.fromUnits(units[start..end]);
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
            error.InvalidFlags => {
                const msg = "Invalid flags supplied to RegExp constructor";
                return Flow.throwError("SyntaxError", msg);
            },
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
        const pat: []const u8 = if (first.isUndef())
            ""
        else
            Builtins.asText(first, &pbuf);
        const flags: []const u8 = if (second.isUndef())
            ""
        else
            Builtins.asText(second, &fbuf);
        return compileOrThrow(pat, flags);
    }

    fn buildGroupsObject(
        re: *const RegexObject,
        input_v: V,
        input_u16: []const u16,
        ascii: bool,
        m: RegexVm.Match,
    ) V {
        const obj = Collection.make(false, &.{});
        for (re.group_names, 0..) |gn, i| {
            const name = gn orelse continue;
            const gv: V = if (m.groups[i]) |sp|
                sliceToV(input_v, input_u16, ascii, sp.start, sp.end)
            else
                .undef;
            obj.asCol().appendPair(String.copy(name), gv);
        }

        return obj;
    }

    fn makeIndexPair(start: usize, end: usize) V {
        return Collection.make(true, &.{ Builtins.size(start), Builtins.size(end) });
    }

    fn buildIndicesArray(m: RegexVm.Match) V {
        Collection.next_id += 1;
        const idx_col = Collection.create(.array, 1 + m.groups.len, Collection.next_id);
        idx_col.items[0] = makeIndexPair(m.start, m.end);
        const has_named = m.re.has_named_groups;
        const idx_groups: V = if (has_named)
            Collection.make(false, &.{ str("\x00proto"), V.nil })
        else
            .undef;
        for (m.groups, 0..) |g, i| {
            const pair: V = if (g) |sp| makeIndexPair(sp.start, sp.end) else .undef;
            idx_col.items[1 + i] = pair;
            if (has_named) {
                if (m.re.group_names[i]) |name| {
                    idx_groups.asCol().appendPair(String.copy(name), pair.read());
                }
            }
        }

        idx_col.props = Collection.make(false, &.{ str("groups"), idx_groups }).asCol();
        return V.makeCol(idx_col);
    }

    fn buildMatchArrayAscii(input_v: V, bytes: []const u8, m: RegexVm.Match) V {
        Collection.next_id += 1;
        const col = Collection.create(.array, 1 + m.groups.len, Collection.next_id);
        col.items[0] = RegexAsciiFastReplace.sliceV(input_v, bytes, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            col.items[1 + i] = if (g) |sp|
                RegexAsciiFastReplace.sliceV(input_v, bytes, sp.start, sp.end)
            else
                .undef;
        }

        const ex = col.ensureArrayExtras();
        ex.match_index = m.start;
        ex.match_input = input_v.read();
        if (m.re.has_named_groups) {
            const obj = Collection.make(false, &.{});
            for (m.re.group_names, 0..) |gn, i| {
                const name = gn orelse continue;
                const gv: V = if (m.groups[i]) |sp|
                    RegexAsciiFastReplace.sliceV(input_v, bytes, sp.start, sp.end)
                else
                    .undef;
                obj.asCol().appendPair(String.copy(name), gv);
            }

            ex.match_groups = obj;
        } else ex.match_groups = null;
        if (m.re.flags.has_indices) {
            col.props = Collection.make(false, &.{ str("indices"), buildIndicesArray(m) }).asCol();
        }

        return V.makeCol(col);
    }

    fn buildMatchArray(input_v: V, input_u16: []const u16, m: RegexVm.Match) V {
        const ascii = input_v.asStr().bytes.len == input_u16.len;
        Collection.next_id += 1;
        const col = Collection.create(.array, 1 + m.groups.len, Collection.next_id);
        col.items[0] = sliceToV(input_v, input_u16, ascii, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            col.items[1 + i] = if (g) |sp|
                sliceToV(input_v, input_u16, ascii, sp.start, sp.end)
            else
                .undef;
        }

        const ex = col.ensureArrayExtras();
        ex.match_index = m.start;
        ex.match_input = input_v.read();
        ex.match_groups = if (m.re.has_named_groups)
            buildGroupsObject(m.re, input_v, input_u16, ascii, m)
        else
            null;
        if (m.re.flags.has_indices) {
            col.props = Collection.make(false, &.{ str("indices"), buildIndicesArray(m) }).asCol();
        }

        return V.makeCol(col);
    }

    fn advanceIndex(input: []const u16, pos: usize, unicode: bool) usize {
        if (unicode and pos + 1 < input.len and
            input[pos] >= 0xD800 and input[pos] <= 0xDBFF and
            input[pos + 1] >= 0xDC00 and input[pos + 1] <= 0xDFFF)
        {
            return pos + 2;
        }
        return pos + 1;
    }

    fn retreatIndex(input: []const u16, pos: usize, unicode: bool) usize {
        if (unicode and pos >= 2 and
            input[pos - 2] >= 0xD800 and input[pos - 2] <= 0xDBFF and
            input[pos - 1] >= 0xDC00 and input[pos - 1] <= 0xDFFF)
        {
            return pos - 2;
        }
        return pos - 1;
    }

    fn startIndexFor(re: *RegexObject, len: usize) ?usize {
        if (!re.flags.global and !re.flags.sticky) return 0;
        if (!use_arc) fail("stateful RegExp exec/test requires ARC");
        const raw = if (std.math.isNan(re.last_index))
            0.0
        else
            @trunc(re.last_index);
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
        if (re.flags.global or re.flags.sticky) {
            re.last_index = if (found) |sp|
                @floatFromInt(sp.end)
            else
                0.0;
        }

        return found;
    }

    fn execRegex(re: *RegexObject, input_u16: []const u16) ?RegexVm.Match {
        const start_idx = startIndexFor(re, input_u16.len) orelse return null;
        const found = RegexVm.execAt(re, input_u16, start_idx, re.flags.sticky);
        if (re.flags.global or re.flags.sticky) {
            re.last_index = if (found) |m| @floatFromInt(m.end) else 0.0;
        }

        return found;
    }

    fn formatRegex(re: *const RegexObject) V {
        const total = 2 + re.source.len + re.flags_str.len;
        var stack: [256]u8 = undefined;
        const out = if (total <= 256)
            stack[0..total]
        else
            allocator.alloc(u8, total) catch @panic("out of memory");
        out[0] = '/';
        @memcpy(out[1..][0..re.source.len], re.source);
        out[1 + re.source.len] = '/';
        @memcpy(out[2 + re.source.len ..], re.flags_str);
        if (total <= 256) return String.copy(out);
        return String.adopt(out);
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
        if (eq(u8, name, "test") or eq(u8, name, "exec")) {
            fail("regexp methods require direct calls");
        }

        return .undef;
    }

    inline fn testFast(base: V, input: V) V {
        if (base.isCol() and base.asCol().kind == .regexp and input.isStr()) {
            const re = base.asCol().data.regex.?;
            if (!re.flags.isUnicode() and String.isAscii(input.asStr())) {
                if (!re.flags.global and !re.flags.sticky) {
                    if (RegexPrefilter.testFast(re, input.asStr().bytes)) |hit| {
                        return boolean(hit);
                    }
                }

                const start_idx = startIndexFor(re, input.asStr().bytes.len) orelse return boolean(false);
                if (re.capture_count <= 15) {
                    if (re.aot_fn) |afn| {
                        var caps: [32]isize = undefined;
                        const r = afn(input.asStr().bytes, start_idx, re.flags.sticky, &caps);
                        if (r != -2) {
                            if (re.flags.global or re.flags.sticky) {
                                re.last_index = if (r >= 0)
                                    @floatFromInt(caps[1])
                                else
                                    0.0;
                            }

                            return boolean(r >= 0);
                        }
                    }
                }

                const found = RegexAscii.testAt(re, input.asStr().bytes, start_idx, re.flags.sticky);
                if (re.flags.global or re.flags.sticky) {
                    re.last_index = if (found) |sp| @floatFromInt(sp.end) else 0.0;
                }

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
            var in_ascii = false;
            if (raw_in.isStr()) {
                in_ascii = String.isAscii(raw_in.asStr());
            } else {
                in_ascii = Builtins.isAscii(bytes);
            }
            if (!re.flags.isUnicode() and in_ascii) {
                if (!re.flags.global and !re.flags.sticky) {
                    if (RegexPrefilter.testFast(re, bytes)) |hit| {
                        return boolean(hit);
                    }
                }

                const start_idx = startIndexFor(re, bytes.len) orelse return boolean(false);
                if (re.capture_count <= 15) {
                    if (re.aot_fn) |afn| {
                        var caps: [32]isize = undefined;
                        const r = afn(bytes, start_idx, re.flags.sticky, &caps);
                        if (r != -2) {
                            if (re.flags.global or re.flags.sticky) {
                                re.last_index = if (r >= 0)
                                    @floatFromInt(caps[1])
                                else
                                    0.0;
                            }

                            return boolean(r >= 0);
                        }
                    }
                }

                const found = RegexAscii.testAt(re, bytes, start_idx, re.flags.sticky);
                if (re.flags.global or re.flags.sticky) {
                    re.last_index = if (found) |sp| @floatFromInt(sp.end) else 0.0;
                }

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
                if (!re.flags.global and !re.flags.sticky and RegexPrefilter.rejectStart(re, bytes)) {
                    return V.nil;
                }

                const start_idx = startIndexFor(re, bytes.len) orelse return V.nil;
                if (!re.flags.has_indices and !re.has_named_groups and re.capture_count <= 15) {
                    if (re.aot_fn) |afn| {
                        var caps: [32]isize = undefined;
                        const r = afn(bytes, start_idx, re.flags.sticky, &caps);
                        if (r == -1) {
                            if (re.flags.global or re.flags.sticky) re.last_index = 0.0;
                            return V.nil;
                        }

                        if (r >= 0 and caps[0] >= 0 and caps[1] >= caps[0] and
                            @as(usize, @intCast(caps[1])) <= bytes.len)
                        {
                            if (re.flags.global or re.flags.sticky) re.last_index = @floatFromInt(caps[1]);
                            return RegexCache.buildAotMatchN(in_v, bytes, &caps, re.capture_count);
                        }
                    }
                }

                var gbuf: [RegexAscii.max_stack_caps]?RegexVm.Span = undefined;
                const found = RegexAscii.execAtBuf(re, bytes, start_idx, re.flags.sticky, &gbuf) orelse {
                    if (re.flags.global or re.flags.sticky) re.last_index = 0.0;
                    return V.nil;
                };
                defer if (re.capture_count > gbuf.len) found.deinit();

                if (re.flags.global or re.flags.sticky) {
                    re.last_index = @floatFromInt(found.end);
                }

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

    const compileFromArg = RegexStrMethods.compileFromArg;
    const stringSearch = RegexStrMethods.stringSearch;
    const stringMatch = RegexStrMethods.stringMatch;
    const stringMatchAll = RegexStrMethods.stringMatchAll;
    const stringReplace = RegexStrMethods.stringReplace;
    const stringSplit = RegexStrMethods.stringSplit;
};
