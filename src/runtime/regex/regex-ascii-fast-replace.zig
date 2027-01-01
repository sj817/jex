// Pure ASCII fast replacePlain, callback replace, and tryReplaceAscii helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const RegexAscii = _zls.RegexAscii;
const RegexAsciiFast = _zls.RegexAsciiFast;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexPrefilter = _zls.RegexPrefilter;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const RegexAsciiFastReplace = struct {
    const findMaskPos = RegexAsciiFast.findMaskPos;
    const findLeadPos = RegexAsciiFast.findLeadPos;
    const findQuickCheck = RegexAsciiFast.findQuickCheck;
    const skipToAnchor = RegexAsciiFast.skipToAnchor;
    const matchFastAlt = RegexAsciiFast.matchFastAlt;
    const matchAnchoredPrefix = RegexAsciiFast.matchAnchoredPrefix;

    inline fn sliceV(input_v: V, bytes: []const u8, start: usize, end: usize) V {
        if (start == 0 and end == bytes.len) return input_v.read();
        if (input_v.isStr()) return String.sliceAscii(input_v.asStr(), bytes[start..end]);
        return String.copy(bytes[start..end]);
    }

    const StackGrowBuf = struct {
        stack: [512]u8 = undefined,
        buf: []u8 = &.{},
        len: usize = 0,
        heap: bool = false,

        inline fn init(self: *StackGrowBuf) void {
            self.buf = &self.stack;
            self.len = 0;
            self.heap = false;
        }

        inline fn deinit(self: *StackGrowBuf) void {
            if (self.heap) allocator.free(self.buf);
        }

        fn appendSlice(self: *StackGrowBuf, s: []const u8) void {
            if (s.len == 0) return;
            if (self.len + s.len > self.buf.len) {
                const new_cap = @max(self.buf.len * 2, self.len + s.len);
                const next = allocator.alloc(u8, new_cap) catch @panic("out of memory");
                if (self.len > 0) @memcpy(next[0..self.len], self.buf[0..self.len]);
                if (self.heap) allocator.free(self.buf);
                self.buf = next;
                self.heap = true;
            }
            @memcpy(self.buf[self.len..][0..s.len], s);
            self.len += s.len;
        }

        inline fn toString(self: *const StackGrowBuf) V {
            return String.copy(self.buf[0..self.len]);
        }
    };

    inline fn singleLiteralByte(re: *const RegexObject) ?u8 {
        if (re.flags.ignore_case or re.code.len != 2 or
            re.code[0] != .char or re.code[1] != .match)
        {
            return null;
        }
        const ch = re.code[0].char;
        if (ch < 128) return @intCast(ch);
        return null;
    }

    pub fn replacePlain(
        base: V,
        bytes: []const u8,
        re: *const RegexObject,
        rep_bytes: []const u8,
        is_all: bool,
    ) V {
        const lit_b = singleLiteralByte(re);
        const first: RegexVm.Span = if (lit_b) |b| blk: {
            const hit = hit_blk: {
                if (re.flags.sticky) {
                    if (bytes.len > 0 and bytes[0] == b) break :hit_blk @as(usize, 0);
                    return base.read();
                }
                break :hit_blk std.mem.indexOfScalarPos(u8, bytes, 0, b) orelse return base.read();
            };
            break :blk .{ .start = hit, .end = hit + 1 };
        } else (RegexAscii.testAt(re, bytes, 0, re.flags.sticky) orelse return base.read());
        if (!is_all) {
            const total = first.start + rep_bytes.len + (bytes.len - first.end);
            var stack: [256]u8 = undefined;
            const dst = if (total <= 256)
                stack[0..total]
            else
                allocator.alloc(u8, total) catch @panic("out of memory");
            @memcpy(dst[0..first.start], bytes[0..first.start]);
            @memcpy(dst[first.start..][0..rep_bytes.len], rep_bytes);
            @memcpy(dst[first.start + rep_bytes.len .. total], bytes[first.end..]);
            if (total <= 256) return String.copy(dst);
            return String.adopt(dst);
        }

        var out: StackGrowBuf = .{};
        out.init();
        defer out.deinit();

        out.appendSlice(bytes[0..first.start]);
        out.appendSlice(rep_bytes);
        var last_end = first.end;
        var pos = if (first.end == first.start) first.end + 1 else first.end;
        while (pos <= bytes.len) {
            const sp: RegexVm.Span = if (lit_b) |b| blk: {
                const hit = hit_blk: {
                    if (re.flags.sticky) {
                        if (pos < bytes.len and bytes[pos] == b) break :hit_blk pos;
                        break;
                    }
                    break :hit_blk std.mem.indexOfScalarPos(u8, bytes, pos, b) orelse break;
                };
                break :blk .{ .start = hit, .end = hit + 1 };
            } else (RegexAscii.testAt(re, bytes, pos, re.flags.sticky) orelse break);
            out.appendSlice(bytes[last_end..sp.start]);
            out.appendSlice(rep_bytes);
            last_end = sp.end;
            pos = if (sp.end == sp.start) sp.end + 1 else sp.end;
        }

        out.appendSlice(bytes[last_end..]);
        return out.toString();
    }

    fn buildGroupsAscii(re: *const RegexObject, base: V, bytes: []const u8, m: RegexVm.Match) V {
        const obj = Collection.make(false, &.{});
        for (re.group_names, 0..) |gn, i| {
            const name = gn orelse continue;
            const gv: V = if (m.groups[i]) |sp|
                sliceV(base, bytes, sp.start, sp.end)
            else
                .undef;
            obj.asCol().appendPair(String.copy(name), gv);
        }
        return obj;
    }

    fn invokeReplaceCb(out: *StackGrowBuf, base: V, bytes: []const u8, m: RegexVm.Match, rep_arg: V) bool {
        var cb_stack: [16]V = undefined;
        const need = 3 + m.groups.len + @intFromBool(m.re.has_named_groups);
        const cb_args = if (need <= cb_stack.len)
            cb_stack[0..need]
        else
            allocator.alloc(V, need) catch @panic("out of memory");
        defer if (need > cb_stack.len) allocator.free(cb_args);

        cb_args[0] = sliceV(base, bytes, m.start, m.end);
        for (m.groups, 0..) |g, i| {
            cb_args[1 + i] = if (g) |sp|
                sliceV(base, bytes, sp.start, sp.end)
            else
                .undef;
        }
        cb_args[1 + m.groups.len] = Builtins.size(m.start);
        cb_args[2 + m.groups.len] = base.read();
        if (m.re.has_named_groups) {
            cb_args[3 + m.groups.len] = buildGroupsAscii(m.re, base, bytes, m);
        }
        defer Builtins.release(cb_args);

        const res = rep_arg.asCall().callback(cb_args);
        defer res.drop();

        if (pending != null) return false;
        var rbuf: [64]u8 = undefined;
        out.appendSlice(Builtins.asText(res, &rbuf));
        return true;
    }

    fn replaceCallback(
        base: V,
        bytes: []const u8,
        re: *const RegexObject,
        rep_arg: V,
        is_all: bool,
        start_pos: usize,
    ) V {
        const lit_b = singleLiteralByte(re);
        const single_cls = lit_b == null and re.code.len == 2 and
            re.code[0] == .class and re.code[1] == .match and re.capture_count == 0;
        var out: StackGrowBuf = .{};
        out.init();
        defer out.deinit();

        var last_end: usize = 0;
        var pos: usize = start_pos;
        var matched = false;
        while (pos <= bytes.len) {
            if (lit_b) |b| {
                const hit = blk: {
                    if (re.flags.sticky) {
                        if (pos < bytes.len and bytes[pos] == b) break :blk pos;
                        break;
                    }
                    break :blk std.mem.indexOfScalarPos(u8, bytes, pos, b) orelse break;
                };
                matched = true;
                out.appendSlice(bytes[last_end..hit]);
                const m: RegexVm.Match = .{ .re = re, .start = hit, .end = hit + 1, .groups = &.{} };
                if (!invokeReplaceCb(&out, base, bytes, m, rep_arg)) return .undef;
                last_end = hit + 1;
                pos = hit + 1;
                if (!is_all) break;
                continue;
            }

            if (single_cls) {
                const mask = re.classes[re.code[0].class].ascii_mask;
                const hit = blk: {
                    if (re.flags.sticky) {
                        if (pos < bytes.len and ((mask >> @intCast(bytes[pos])) & 1) != 0) break :blk pos;
                        break;
                    }
                    break :blk findMaskPos(bytes, pos, mask) orelse break;
                };
                matched = true;
                out.appendSlice(bytes[last_end..hit]);
                const m: RegexVm.Match = .{ .re = re, .start = hit, .end = hit + 1, .groups = &.{} };
                if (!invokeReplaceCb(&out, base, bytes, m, rep_arg)) return .undef;
                last_end = hit + 1;
                pos = hit + 1;
                if (!is_all) break;
                continue;
            }

            var gbuf: [RegexVm.max_stack_caps]?RegexVm.Span = undefined;
            const m = RegexAscii.execAtBuf(re, bytes, pos, re.flags.sticky, &gbuf) orelse break;
            defer if (re.capture_count > gbuf.len) m.deinit();

            matched = true;
            out.appendSlice(bytes[last_end..m.start]);
            if (!invokeReplaceCb(&out, base, bytes, m, rep_arg)) return .undef;
            last_end = m.end;
            pos = if (m.end == m.start) m.end + 1 else m.end;
            if (!is_all) break;
        }

        if (!matched) return base.read();
        out.appendSlice(bytes[last_end..]);
        return out.toString();
    }

    pub fn tryReplaceAscii(
        re: *RegexObject,
        base: V,
        bytes: []const u8,
        repl_v: V,
        is_all: bool,
        mutate_last_index: bool,
    ) ?V {
        if (!RegexAscii.canUse(re, bytes)) return null;
        if (is_all) {
            if (mutate_last_index and use_arc) re.last_index = 0.0;
            _ = blk: {
                if (singleLiteralByte(re)) |b| {
                    if (re.flags.sticky) {
                        if (bytes.len > 0 and bytes[0] == b) break :blk @as(usize, 0);
                        return base.read();
                    }
                    break :blk std.mem.indexOfScalarPos(u8, bytes, 0, b) orelse return base.read();
                }
                if (re.flags.sticky) break :blk @as(usize, 0);
                break :blk RegexPrefilter.findFirstStartByte(re, bytes, 0) orelse return base.read();
            };
            if (!repl_v.isCall()) {
                var rbuf: [64]u8 = undefined;
                const rep_bytes = Builtins.asText(repl_v, &rbuf);
                if (std.mem.indexOfScalar(u8, rep_bytes, '$') != null) return null;
                return replacePlain(base, bytes, re, rep_bytes, true);
            }

            const start_pos: usize = if (re.flags.sticky)
                0
            else
                RegexPrefilter.findFirstStartByte(re, bytes, 0) orelse return base.read();
            return replaceCallback(base, bytes, re, repl_v, true, start_pos);
        }

        if (re.flags.sticky) {
            const start_idx: usize = if (mutate_last_index)
                RegexBuiltin.startIndexFor(re, bytes.len) orelse return base.read()
            else
                0;
            if (RegexPrefilter.anyStartBitmap(re)) |bm| {
                if (start_idx >= bytes.len or !RegexPrefilter.hasStartBit(bm, bytes[start_idx])) {
                    if (mutate_last_index and use_arc) re.last_index = 0.0;
                    return base.read();
                }
            }
            if (mutate_last_index) return null;
        } else if (RegexPrefilter.findFirstStartByte(re, bytes, 0) == null) {
            return base.read();
        }

        if (!repl_v.isCall()) {
            var rbuf: [64]u8 = undefined;
            const rep_bytes = Builtins.asText(repl_v, &rbuf);
            if (std.mem.indexOfScalar(u8, rep_bytes, '$') != null) return null;
            return replacePlain(base, bytes, re, rep_bytes, false);
        }

        const start_pos: usize = if (re.flags.sticky)
            0
        else
            RegexPrefilter.findFirstStartByte(re, bytes, 0) orelse return base.read();
        return replaceCallback(base, bytes, re, repl_v, false, start_pos);
    }
};
