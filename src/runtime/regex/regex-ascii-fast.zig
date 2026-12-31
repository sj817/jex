// Pure ASCII fast scanning, quick-check, anchored prefix, replacePlain, and split helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const RegInst = _zls.RegInst;
const RegexAscii = _zls.RegexAscii;
const RegexCache = _zls.RegexCache;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexAsciiFast = struct {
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
            .char => |ch| if (ch >= 128) null else RegexAscii.foldByte(b, re.flags.ignore_case) == RegexAscii.foldByte(@intCast(ch), re.flags.ignore_case),
            .class => |cls_idx| RegexAscii.matchClass(re.classes[cls_idx], b),
            .shorthand => |sh| RegexAscii.matchShorthand(sh, b),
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
                    if (skipped_rep or pc + 1 >= re.code.len or re.code[pc + 1] != .rep_step) {
                        return true;
                    }

                    const r = re.code[pc + 1].rep_step;
                    const max_n = r.max orelse return true;
                    if (r.min != 0 or r.body >= re.code.len or re.code[r.body] != .char or re.code[r.body].char >= 128) {
                        return true;
                    }

                    if (r.body + 1 >= re.code.len or re.code[r.body + 1] != .jmp or re.code[r.body + 1].jmp != pc + 1) {
                        return true;
                    }

                    const rep_b = RegexAscii.foldByte(@intCast(re.code[r.body].char), ic);
                    var after_pc = r.after;
                    while (after_pc < re.code.len and (re.code[after_pc] == .save_start or re.code[after_pc] == .save_end)) after_pc += 1;
                    if (after_pc >= re.code.len) return true;
                    const after_accepts_rep = checkByteInst(re, re.code[after_pc], rep_b) orelse return true;
                    if (after_accepts_rep) return true;
                    const limit = @min(input.len, pos + off + max_n);
                    while (pos + off < limit and RegexAscii.foldByte(input[pos + off], ic) == rep_b) off += 1;
                    skipped_rep = true;
                    pc = after_pc;
                },
                else => return true,
            }
        }

        return true;
    }

    inline fn sliceV(input_v: V, bytes: []const u8, start: usize, end: usize) V {
        if (start == 0 and end == bytes.len) return input_v.read();
        if (input_v.isStr()) return String.sliceOf(input_v.asStr(), bytes[start..end]);
        return String.copy(bytes[start..end]);
    }

    fn replacePlain(base: V, bytes: []const u8, re: *const RegexObject, rep_bytes: []const u8, is_all: bool) V {
        const first = RegexAscii.testAt(re, bytes, 0, re.flags.sticky) orelse return base.read();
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
            const sp = RegexAscii.testAt(re, bytes, pos, re.flags.sticky) orelse break;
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
        if (bytes.len == 0) {
            return if (RegexAscii.testAt(re, bytes, 0, true) != null) Collection.make(true, &.{}) else Collection.make(true, &.{str("")});
        }

        const res = Collection.make(true, &.{});
        var last_end: usize = 0;
        var pos: usize = 0;
        while (pos < bytes.len) {
            if (re.capture_count == 0) {
                const sp = RegexAscii.testAt(re, bytes, pos, false) orelse break;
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

            const m = RegexAscii.execAt(re, bytes, pos, false) orelse break;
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
