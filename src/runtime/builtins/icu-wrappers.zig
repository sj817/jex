// ICU pattern, plural, locale, segmenter, relative time, list, and display name wrappers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const IcuLoader = _zls.IcuLoader;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const IcuWrappers = struct {
    const LdnNameFn = IcuLoader.LdnNameFn;
    const RelFmtFn = IcuLoader.RelFmtFn;
    const SegmentItem = IcuLoader.SegmentItem;
    const callU16Buf = IcuLoader.callU16Buf;
    const callU16ToUtf8 = IcuLoader.callU16ToUtf8;
    const ensureLoaded = IcuLoader.ensureLoaded;
    const toIcuLocale = IcuLoader.toIcuLocale;
    const utf16ToUtf8 = IcuLoader.utf16ToUtf8;

    fn resolveBestPattern(icu_loc: [*:0]const u8, skel_utf8: []const u8) ?[]u16 {
        const pg_open = IcuLoader.api.udatpg_open orelse return null;
        const pg_best = IcuLoader.api.udatpg_getBestPattern orelse return null;
        const pg_close = IcuLoader.api.udatpg_close orelse return null;
        var err: i32 = 0;
        const pg = pg_open(icu_loc, &err) orelse return null;
        defer pg_close(pg);

        if (err > 0) return null;
        const skel = std.unicode.utf8ToUtf16LeAlloc(allocator, skel_utf8) catch return null;
        defer allocator.free(skel);

        const Ctx = struct {
            pg: *anyopaque,
            skel: []const u16,
            best: @TypeOf(pg_best),
        };
        return callU16Buf(Ctx{ .pg = pg, .skel = skel, .best = pg_best }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.best(c.pg, c.skel.ptr, @intCast(c.skel.len), dst, cap, e);
            }
        }.f);
    }

    fn selectPluralUtf8(locale_z: [*:0]const u8, value: f64, is_ordinal: bool) ?[]u8 {
        if (!std.math.isFinite(value)) {
            return allocator.dupe(u8, "other") catch @panic("out of memory");
        }

        if (!ensureLoaded()) {
            const lit: []const u8 = if (!is_ordinal and value == 1.0)
                "one"
            else
                "other";
            return allocator.dupe(u8, lit) catch @panic("out of memory");
        }

        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const pr = IcuLoader.api.uplrules_openForType.?(toIcuLocale(locale_z, &loc_buf), if (is_ordinal)
            1
        else
            0, &err) orelse return null;
        defer IcuLoader.api.uplrules_close.?(pr);

        if (err > 0) return null;
        var stack_buf: [64]u16 = undefined;
        err = 0;
        const n = IcuLoader.api.uplrules_select.?(pr, value, &stack_buf, stack_buf.len, &err);
        if (err > 0 or n < 0 or n > stack_buf.len) return null;
        return utf16ToUtf8(stack_buf[0..@intCast(n)]);
    }

    fn isAlnum(c: u8) bool {
        return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9');
    }

    fn isValidBcp47Shape(tag: []const u8) bool {
        if (tag.len < 2 or tag.len > 256) return false;
        var pos: usize = 0;
        var idx: usize = 0;
        var seen: [26]bool = @splat(false);
        var in_priv = false;
        var prev_sing = false;
        while (true) {
            const start = pos;
            while (pos < tag.len and tag[pos] != '-') pos += 1;
            const sub = tag[start..pos];
            if (sub.len == 0 or sub.len > 8) return false;
            for (sub) |c| if (!isAlnum(c)) return false;
            if (idx == 0) {
                if (sub.len < 2 or sub.len == 4) return false;
                for (sub) |c| if (!std.ascii.isAlphabetic(c)) return false;
            } else if (!in_priv and sub.len == 1) {
                if (prev_sing or pos >= tag.len) return false;
                const lc = std.ascii.toLower(sub[0]);
                if (lc == 'x')
                    in_priv = true
                else if (lc >= 'a' and lc <= 'z') {
                    if (seen[lc - 'a']) return false;
                    seen[lc - 'a'] = true;
                } else return false;
                prev_sing = true;
            } else prev_sing = false;
            idx += 1;
            if (pos >= tag.len) break;
            pos += 1;
            if (pos >= tag.len) return false;
        }

        return !prev_sing;
    }

    fn canonicalizeFallback(tag: []const u8) []u8 {
        const out = allocator.dupe(u8, tag) catch @panic("out of memory");
        var pos: usize = 0;
        var idx: usize = 0;
        var in_ext = false;
        while (pos < out.len) {
            const start = pos;
            while (pos < out.len and out[pos] != '-') pos += 1;
            const sub = out[start..pos];
            if (idx > 0 and sub.len == 1) in_ext = true;
            for (sub) |*c| c.* = std.ascii.toLower(c.*);
            if (idx > 0 and !in_ext and sub.len == 4 and std.ascii.isAlphabetic(sub[0]))
                sub[0] = std.ascii.toUpper(sub[0])
            else if (idx > 0 and !in_ext and sub.len == 2 and std.ascii.isAlphabetic(sub[0])) {
                for (sub) |*c| c.* = std.ascii.toUpper(c.*);
            }

            idx += 1;
            if (pos < out.len) pos += 1;
        }

        return out;
    }

    fn canonicalizeLocaleUtf8(tag: []const u8) ?[]u8 {
        if (!isValidBcp47Shape(tag)) return null;
        if (!ensureLoaded()) return canonicalizeFallback(tag);
        var tag_z: [260]u8 = undefined;
        @memcpy(tag_z[0..tag.len], tag);
        tag_z[tag.len] = 0;
        var loc_buf: [256]u8 = undefined;
        var parsed: i32 = 0;
        var err: i32 = 0;
        const loc_len = IcuLoader.api.uloc_forLanguageTag.?(
            @ptrCast(&tag_z),
            &loc_buf,
            loc_buf.len - 1,
            &parsed,
            &err,
        );
        if (err > 0 or loc_len < 0 or loc_len >= loc_buf.len or parsed != @as(i32, @intCast(tag.len))) {
            return null;
        }

        loc_buf[@intCast(loc_len)] = 0;
        var out_buf: [256]u8 = undefined;
        err = 0;
        const out_len = IcuLoader.api.uloc_toLanguageTag.?(
            @ptrCast(&loc_buf),
            &out_buf,
            out_buf.len - 1,
            1,
            &err,
        );
        if (err > 0 or out_len <= 0 or out_len >= out_buf.len) return null;
        return allocator.dupe(u8, out_buf[0..@intCast(out_len)]) catch @panic("out of memory");
    }

    fn advanceUtf8ToU16(text: []const u8, cur_u8: *usize, cur_u16: *usize, target_u16: usize) void {
        while (cur_u16.* < target_u16 and cur_u8.* < text.len) {
            const seq = std.unicode.utf8ByteSequenceLength(text[cur_u8.*]) catch 1;
            const step = @min(seq, text.len - cur_u8.*);
            cur_u8.* += step;
            cur_u16.* += if (step == 4) 2 else 1;
        }
    }

    fn segmentUtf8(locale_z: [*:0]const u8, text: []const u8, granularity: u8) ?[]SegmentItem {
        if (text.len == 0) {
            return allocator.alloc(SegmentItem, 0) catch @panic("out of memory");
        }

        var list: std.ArrayList(SegmentItem) = .empty;
        defer list.deinit(allocator);

        if (!ensureLoaded()) {
            var u8_p: usize = 0;
            var u16_p: usize = 0;
            while (u8_p < text.len) {
                const step = @min(std.unicode.utf8ByteSequenceLength(text[u8_p]) catch 1, text.len - u8_p);
                const u16_s: usize = if (step == 4) 2 else 1;
                list.append(
                    allocator,
                    .{
                        .start_u16 = u16_p,
                        .end_u16 = u16_p + u16_s,
                        .utf8_start = u8_p,
                        .utf8_end = u8_p + step,
                        .is_word_like = isAlnum(text[u8_p]),
                    },
                ) catch @panic("out of memory");
                u8_p += step;
                u16_p += u16_s;
            }

            return list.toOwnedSlice(allocator) catch @panic("out of memory");
        }

        const brk_type: i32 = switch (granularity) {
            1 => 1,
            2 => 3,
            else => 0,
        };
        const u16_text = std.unicode.utf8ToUtf16LeAlloc(allocator, text) catch return null;
        defer allocator.free(u16_text);

        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const bi = IcuLoader.api.ubrk_open.?(
            brk_type,
            toIcuLocale(locale_z, &loc_buf),
            u16_text.ptr,
            @intCast(u16_text.len),
            &err,
        ) orelse return null;
        defer IcuLoader.api.ubrk_close.?(bi);

        if (err > 0) return null;
        var cur_u8: usize = 0;
        var cur_u16: usize = 0;
        var prev = IcuLoader.api.ubrk_first.?(bi);
        while (prev != -1) {
            const next = IcuLoader.api.ubrk_next.?(bi);
            if (next == -1 or next < prev) break;
            const s_u16: usize = @intCast(prev);
            const e_u16: usize = @intCast(next);
            advanceUtf8ToU16(text, &cur_u8, &cur_u16, s_u16);
            const u8_start = cur_u8;
            advanceUtf8ToU16(text, &cur_u8, &cur_u16, e_u16);
            const status = if (granularity == 1)
                IcuLoader.api.ubrk_getRuleStatus.?(bi)
            else
                0;
            list.append(
                allocator,
                .{
                    .start_u16 = s_u16,
                    .end_u16 = e_u16,
                    .utf8_start = u8_start,
                    .utf8_end = cur_u8,
                    .is_word_like = granularity == 1 and status >= 100,
                },
            ) catch @panic("out of memory");
            prev = next;
        }

        return list.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn formatRelativeTimeUtf8(
        locale_z: [*:0]const u8,
        value: f64,
        unit: i32,
        style: i32,
        numeric_always: bool,
    ) ?[]u8 {
        if (!ensureLoaded()) return null;
        const open_fn = IcuLoader.api.ureldatefmt_open orelse return null;
        const close_fn = IcuLoader.api.ureldatefmt_close orelse return null;
        const fmt_fn = (if (numeric_always)
            IcuLoader.api.ureldatefmt_formatNumeric
        else
            IcuLoader.api.ureldatefmt_format) orelse return null;
        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const rtf = open_fn(toIcuLocale(locale_z, &loc_buf), null, style, 256, &err) orelse return null;
        defer close_fn(rtf);

        if (err > 0) return null;

        const Ctx = struct {
            rtf: *const anyopaque,
            val: f64,
            unit: i32,
            ffn: RelFmtFn,
        };
        return callU16ToUtf8(Ctx{ .rtf = rtf, .val = value, .unit = unit, .ffn = fmt_fn }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.ffn(c.rtf, c.val, c.unit, dst, cap, e);
            }
        }.f);
    }

    fn formatListUtf8(locale_z: [*:0]const u8, items: []const []const u8, list_type: i32, width: i32) ?[]u8 {
        if (items.len == 0) return allocator.dupe(u8, "") catch @panic("out of memory");
        if (items.len == 1) return allocator.dupe(u8, items[0]) catch @panic("out of memory");
        if (!ensureLoaded()) return null;
        const open_fn = IcuLoader.api.ulistfmt_openForType orelse return null;
        const fmt_fn = IcuLoader.api.ulistfmt_format orelse return null;
        const close_fn = IcuLoader.api.ulistfmt_close orelse return null;
        const u16s = allocator.alloc([]u16, items.len) catch return null;
        const ptrs = allocator.alloc([*]const u16, items.len) catch {
            allocator.free(u16s);
            return null;
        };
        const lens = allocator.alloc(i32, items.len) catch {
            allocator.free(ptrs);
            allocator.free(u16s);
            return null;
        };
        var n_init: usize = 0;
        defer {
            for (u16s[0..n_init]) |x| allocator.free(x);
            allocator.free(lens);
            allocator.free(ptrs);
            allocator.free(u16s);
        }

        const dummy = [_]u16{0};
        for (items, 0..) |it, i| {
            u16s[i] = std.unicode.utf8ToUtf16LeAlloc(allocator, it) catch return null;
            n_init = i + 1;
            ptrs[i] = if (u16s[i].len > 0) u16s[i].ptr else &dummy;
            lens[i] = @intCast(u16s[i].len);
        }

        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const lf = open_fn(toIcuLocale(locale_z, &loc_buf), list_type, width, &err) orelse return null;
        defer close_fn(lf);

        if (err > 0) return null;

        const Ctx = struct {
            lf: *const anyopaque,
            ptrs: [*]const [*]const u16,
            lens: [*]const i32,
            n: i32,
            ffn: @TypeOf(fmt_fn),
        };
        return callU16ToUtf8(Ctx{
            .lf = lf,
            .ptrs = ptrs.ptr,
            .lens = lens.ptr,
            .n = @intCast(items.len),
            .ffn = fmt_fn,
        }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.ffn(c.lf, c.ptrs, c.lens, c.n, dst, cap, e);
            }
        }.f);
    }

    fn displayNameUtf8(locale_z: [*:0]const u8, code: []const u8, kind: u8) ?[]u8 {
        if (!ensureLoaded() or code.len == 0 or code.len > 128) return null;
        var loc_buf: [128]u8 = undefined;
        const icu_loc = toIcuLocale(locale_z, &loc_buf);
        if (kind == 2) {
            const gfn = IcuLoader.api.ucurr_getName orelse return null;
            if (code.len != 3) return null;
            var cu: [
                4
            ]u16 = .{ std.ascii.toUpper(code[0]), std.ascii.toUpper(code[1]), std.ascii.toUpper(code[2]), 0 };
            var is_ch: i8 = 0;
            var out_len: i32 = 0;
            var err: i32 = 0;
            const p = gfn(&cu, icu_loc, 1, &is_ch, &out_len, &err) orelse return null;
            if (err > 0 or out_len <= 0) return null;
            return utf16ToUtf8(p[0..@intCast(out_len)]);
        }

        const open_fn = IcuLoader.api.uldn_open orelse return null;
        const close_fn = IcuLoader.api.uldn_close orelse return null;
        const name_fn = (switch (kind) {
            0 => IcuLoader.api.uldn_localeDisplayName,
            1 => IcuLoader.api.uldn_regionDisplayName,
            else => IcuLoader.api.uldn_scriptDisplayName,
        }) orelse return null;
        var code_z: [130]u8 = undefined;
        @memcpy(code_z[0..code.len], code);
        code_z[code.len] = 0;
        var norm_buf: [128]u8 = undefined;
        const arg_z: [*:0]const u8 = if (kind == 0)
            toIcuLocale(@ptrCast(&code_z), &norm_buf)
        else
            @ptrCast(&code_z);
        var err: i32 = 0;
        const ldn = open_fn(icu_loc, 0, &err) orelse return null;
        defer close_fn(ldn);

        if (err > 0) return null;

        const Ctx = struct {
            ldn: *const anyopaque,
            cz: [*:0]const u8,
            nfn: LdnNameFn,
        };
        return callU16ToUtf8(Ctx{ .ldn = ldn, .cz = arg_z, .nfn = name_fn }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.nfn(c.ldn, c.cz, dst, cap, e);
            }
        }.f);
    }
};
