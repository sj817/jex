// Dynamic cross-platform ICU loader (Windows icu.dll, Linux libicui18n/libicuuc, macOS libicucore).
// Every per-operation ICU handle is opened and closed via defer within each call.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const IcuLoader = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const U_BUFFER_OVERFLOW_ERROR: i32 = 15;
    const UDAT_NONE: i32 = -1;
    const UDAT_PATTERN: i32 = -2;
    const NormForm = enum { nfc, nfd, nfkc, nfkd };
    const NumStyle = enum { decimal, currency, percent, currency_iso, currency_plural };
    const SegmentItem = struct { start_u16: usize, end_u16: usize, utf8_start: usize, utf8_end: usize, is_word_like: bool };
    const WinApi = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    } else struct {};
    const GetNormFn = *const fn (*i32) callconv(.c) ?*const anyopaque;
    const CloseFn = *const fn (*anyopaque) callconv(.c) void;
    const BrkPosFn = *const fn (*anyopaque) callconv(.c) i32;
    const RelFmtFn = *const fn (*const anyopaque, f64, i32, ?[*]u16, i32, *i32) callconv(.c) i32;
    const LdnNameFn = *const fn (*const anyopaque, [*:0]const u8, ?[*]u16, i32, *i32) callconv(.c) i32;
    const Api = struct {
        unorm2_getNFCInstance: ?GetNormFn = null,
        unorm2_getNFDInstance: ?GetNormFn = null,
        unorm2_getNFKCInstance: ?GetNormFn = null,
        unorm2_getNFKDInstance: ?GetNormFn = null,
        unorm2_normalize: ?*const fn (*const anyopaque, [*]const u16, i32, ?[*]u16, i32, *i32) callconv(.c) i32 = null,
        ucol_open: ?*const fn ([*:0]const u8, *i32) callconv(.c) ?*anyopaque = null,
        ucol_setAttribute: ?*const fn (*anyopaque, i32, i32, *i32) callconv(.c) void = null,
        ucol_strcoll: ?*const fn (*const anyopaque, [*]const u16, i32, [*]const u16, i32) callconv(.c) i32 = null,
        ucol_close: ?CloseFn = null,
        unum_open: ?*const fn (i32, ?[*]const u16, i32, [*:0]const u8, ?*anyopaque, *i32) callconv(.c) ?*anyopaque = null,
        unum_setAttribute: ?*const fn (*anyopaque, i32, i32) callconv(.c) void = null,
        unum_setTextAttribute: ?*const fn (*anyopaque, i32, [*]const u16, i32, *i32) callconv(.c) void = null,
        unum_formatDouble: ?*const fn (*const anyopaque, f64, ?[*]u16, i32, ?*anyopaque, *i32) callconv(.c) i32 = null,
        unum_formatDoubleCurrency: ?*const fn (*const anyopaque, f64, [*]const u16, ?[*]u16, i32, ?*anyopaque, *i32) callconv(.c) i32 = null,
        unum_close: ?CloseFn = null,
        udatpg_open: ?*const fn ([*:0]const u8, *i32) callconv(.c) ?*anyopaque = null,
        udatpg_getBestPattern: ?*const fn (*anyopaque, [*]const u16, i32, ?[*]u16, i32, *i32) callconv(.c) i32 = null,
        udatpg_close: ?CloseFn = null,
        udat_open: ?*const fn (i32, i32, [*:0]const u8, ?[*]const u16, i32, ?[*]const u16, i32, *i32) callconv(.c) ?*anyopaque = null,
        udat_format: ?*const fn (*const anyopaque, f64, ?[*]u16, i32, ?*anyopaque, *i32) callconv(.c) i32 = null,
        udat_close: ?CloseFn = null,
        uplrules_openForType: ?*const fn ([*:0]const u8, i32, *i32) callconv(.c) ?*anyopaque = null,
        uplrules_select: ?*const fn (*const anyopaque, f64, ?[*]u16, i32, *i32) callconv(.c) i32 = null,
        uplrules_close: ?CloseFn = null,
        ubrk_open: ?*const fn (i32, [*:0]const u8, ?[*]const u16, i32, *i32) callconv(.c) ?*anyopaque = null,
        ubrk_first: ?BrkPosFn = null,
        ubrk_next: ?BrkPosFn = null,
        ubrk_getRuleStatus: ?BrkPosFn = null,
        ubrk_close: ?CloseFn = null,
        uloc_forLanguageTag: ?*const fn ([*:0]const u8, [*]u8, i32, ?*i32, *i32) callconv(.c) i32 = null,
        uloc_toLanguageTag: ?*const fn ([*:0]const u8, [*]u8, i32, i8, *i32) callconv(.c) i32 = null,
        uloc_getDefault: ?*const fn () callconv(.c) [*:0]const u8 = null,
        ucal_getCanonicalTimeZoneID: ?*const fn ([*]const u16, i32, ?[*]u16, i32, ?*i8, *i32) callconv(.c) i32 = null,
        ucal_getDefaultTimeZone: ?*const fn (?[*]u16, i32, *i32) callconv(.c) i32 = null,
        ureldatefmt_open: ?*const fn ([*:0]const u8, ?*anyopaque, i32, i32, *i32) callconv(.c) ?*anyopaque = null,
        ureldatefmt_format: ?RelFmtFn = null,
        ureldatefmt_formatNumeric: ?RelFmtFn = null,
        ureldatefmt_close: ?CloseFn = null,
        ulistfmt_openForType: ?*const fn ([*:0]const u8, i32, i32, *i32) callconv(.c) ?*anyopaque = null,
        ulistfmt_format: ?*const fn (*const anyopaque, [*]const [*]const u16, [*]const i32, i32, ?[*]u16, i32, *i32) callconv(.c) i32 = null,
        ulistfmt_close: ?CloseFn = null,
        uldn_open: ?*const fn ([*:0]const u8, i32, *i32) callconv(.c) ?*anyopaque = null,
        uldn_localeDisplayName: ?LdnNameFn = null,
        uldn_regionDisplayName: ?LdnNameFn = null,
        uldn_scriptDisplayName: ?LdnNameFn = null,
        uldn_close: ?CloseFn = null,
        ucurr_getName: ?*const fn ([*]const u16, [*:0]const u8, i32, ?*i8, *i32, *i32) callconv(.c) ?[*]const u16 = null,
    };
    var init_done: bool = false;
    var loaded: bool = false;
    var api: Api = .{};
    var posix_libs: [2]?std.DynLib = .{ null, null };
    fn openPosixLib(base: []const u8) ?std.DynLib {
        if (std.DynLib.open(base)) |l| return l else |_| {}
        var buf: [64]u8 = undefined;
        var ver: u32 = 78;
        while (ver >= 70) : (ver -= 1) if (std.DynLib.open(std.fmt.bufPrint(&buf, "{s}.{d}", .{ base, ver }) catch continue)) |l| return l else |_| {};
        return null;
    }
    fn lookupPosixSym(comptime name: [:0]const u8) ?*anyopaque {
        inline for (0..2) |i| if (posix_libs[i]) |*lib| if (lib.lookup(*anyopaque, name)) |p| return p;
        var buf: [96]u8 = undefined;
        var ver: u32 = 78;
        while (ver >= 70) : (ver -= 1) {
            const sym = std.fmt.bufPrintZ(&buf, "{s}_{d}", .{ name, ver }) catch continue;
            inline for (0..2) |i| if (posix_libs[i]) |*lib| if (lib.lookup(*anyopaque, sym)) |p| return p;
        }
        return null;
    }
    fn ensureLoaded() bool {
        if (init_done) return loaded;
        init_done = true;
        if (comptime builtin.os.tag == .windows) {
            const lib = WinApi.LoadLibraryA("icu.dll") orelse return false;
            inline for (@typeInfo(Api).@"struct".fields) |fld| if (WinApi.GetProcAddress(lib, fld.name.ptr)) |raw| {
                @field(api, fld.name) = @ptrCast(@alignCast(raw));
            };
        } else {
            if (comptime builtin.os.tag == .macos) {
                posix_libs[0] = std.DynLib.open("libicucore.A.dylib") catch std.DynLib.open("/usr/lib/libicucore.A.dylib") catch null;
            } else {
                posix_libs[0] = openPosixLib("libicui18n.so");
                posix_libs[1] = openPosixLib("libicuuc.so");
            }
            if (posix_libs[0] == null and posix_libs[1] == null) return false;
            inline for (@typeInfo(Api).@"struct".fields) |fld| if (lookupPosixSym(fld.name)) |raw| {
                @field(api, fld.name) = @ptrCast(@alignCast(raw));
            };
        }
        loaded = api.unorm2_normalize != null and api.ucol_open != null and api.ucol_close != null and api.ucol_strcoll != null and api.unum_open != null and api.unum_formatDouble != null and api.unum_close != null and api.udat_open != null and api.udat_format != null and api.udat_close != null and api.uplrules_openForType != null and api.uplrules_select != null and api.uplrules_close != null and api.ubrk_open != null and api.ubrk_first != null and api.ubrk_next != null and api.ubrk_getRuleStatus != null and api.ubrk_close != null and api.uloc_forLanguageTag != null and api.uloc_toLanguageTag != null;
        return loaded;
    }
    fn toIcuLocale(locale_z: [*:0]const u8, buf: *[128]u8) [*:0]const u8 {
        if (api.uloc_forLanguageTag) |for_tag| {
            var err: i32 = 0;
            var parsed: i32 = 0;
            const n = for_tag(locale_z, buf, buf.len - 1, &parsed, &err);
            if (err <= 0 and n >= 0 and n < buf.len) {
                buf[@intCast(n)] = 0;
                return @ptrCast(buf);
            }
        }
        return locale_z;
    }
    fn utf16ToUtf8(slice: []const u16) ?[]u8 {
        return std.unicode.utf16LeToUtf8Alloc(allocator, slice) catch null;
    }
    fn callU16Buf(ctx: anytype, comptime invoke: anytype) ?[]u16 {
        var stack_buf: [256]u16 = undefined;
        var err: i32 = 0;
        const needed = invoke(ctx, &stack_buf, stack_buf.len, &err);
        if (needed >= 0 and (err == U_BUFFER_OVERFLOW_ERROR or (err <= 0 and needed > stack_buf.len))) {
            const heap = allocator.alloc(u16, @intCast(needed + 1)) catch @panic("out of memory");
            err = 0;
            const actual = invoke(ctx, heap.ptr, needed + 1, &err);
            if (err > 0 or actual < 0 or actual > needed + 1) {
                allocator.free(heap);
                return null;
            }
            const out = allocator.dupe(u16, heap[0..@intCast(actual)]) catch @panic("out of memory");
            allocator.free(heap);
            return out;
        }
        if (err > 0 or needed < 0 or needed > stack_buf.len) return null;
        return allocator.dupe(u16, stack_buf[0..@intCast(needed)]) catch @panic("out of memory");
    }
    fn callU16ToUtf8(ctx: anytype, comptime invoke: anytype) ?[]u8 {
        const u16_out = callU16Buf(ctx, invoke) orelse return null;
        defer allocator.free(u16_out);
        return utf16ToUtf8(u16_out);
    }
    fn defaultLocaleUtf8() []u8 {
        if (ensureLoaded()) {
            if (api.uloc_getDefault) |get_def| {
                const raw_z = get_def();
                const raw = std.mem.span(raw_z);
                if (raw.len > 0 and !eq(u8, raw, "C") and !eq(u8, raw, "POSIX") and !eq(u8, raw, "en_US_POSIX")) {
                    var buf: [128]u8 = undefined;
                    var err: i32 = 0;
                    const n = api.uloc_toLanguageTag.?(raw_z, &buf, buf.len - 1, 0, &err);
                    if (err <= 0 and n > 0 and n < buf.len)
                        return allocator.dupe(u8, buf[0..@intCast(n)]) catch @panic("out of memory");
                }
            }
        }
        return allocator.dupe(u8, "en-US") catch @panic("out of memory");
    }
    fn defaultTimeZoneUtf8() []u8 {
        if (ensureLoaded()) {
            if (api.ucal_getDefaultTimeZone) |get_tz| {
                var buf: [128]u16 = undefined;
                var err: i32 = 0;
                const n = get_tz(&buf, buf.len, &err);
                if (err <= 0 and n > 0 and n <= buf.len) {
                    if (utf16ToUtf8(buf[0..@intCast(n)])) |s| return s;
                }
            }
        }
        return allocator.dupe(u8, "UTC") catch @panic("out of memory");
    }
    fn validateTimeZoneUtf8(tz: []const u8) bool {
        if (tz.len == 0 or tz.len > 128) return false;
        if (!ensureLoaded()) return true;
        const canon_fn = api.ucal_getCanonicalTimeZoneID orelse return true;
        const tz_u16 = std.unicode.utf8ToUtf16LeAlloc(allocator, tz) catch return false;
        defer allocator.free(tz_u16);
        var out: [128]u16 = undefined;
        var is_sys: i8 = 0;
        var err: i32 = 0;
        const n = canon_fn(tz_u16.ptr, @intCast(tz_u16.len), &out, out.len, &is_sys, &err);
        if (err > 0 or n <= 0 or n > out.len) return false;
        if (is_sys != 0) return true;
        const res = utf16ToUtf8(out[0..@intCast(n)]) orelse return false;
        defer allocator.free(res);
        return !eq(u8, res, "Etc/Unknown");
    }
    fn normalizeUtf8(form: NormForm, input: []const u8) ?[]u8 {
        if (input.len == 0) return allocator.dupe(u8, "") catch @panic("out of memory");
        if (!ensureLoaded()) return null;
        const get_inst = switch (form) {
            .nfc => api.unorm2_getNFCInstance,
            .nfd => api.unorm2_getNFDInstance,
            .nfkc => api.unorm2_getNFKCInstance,
            .nfkd => api.unorm2_getNFKDInstance,
        } orelse return null;
        var err: i32 = 0;
        const inst = get_inst(&err) orelse return null;
        if (err > 0) return null;
        const src = std.unicode.utf8ToUtf16LeAlloc(allocator, input) catch return null;
        defer allocator.free(src);
        const Ctx = struct { inst: *const anyopaque, src: []const u16 };
        return callU16ToUtf8(Ctx{ .inst = inst, .src = src }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return api.unorm2_normalize.?(c.inst, c.src.ptr, @intCast(c.src.len), dst, cap, e);
            }
        }.f);
    }
    fn strcollFullUtf8(locale_z: [*:0]const u8, a: []const u8, b: []const u8, sensitivity: u8, numeric: bool, ignore_punct: bool, case_first: u8) i32 {
        if (!ensureLoaded()) return switch (std.mem.order(u8, a, b)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const coll = api.ucol_open.?(toIcuLocale(locale_z, &loc_buf), &err) orelse return 0;
        defer api.ucol_close.?(coll);
        if (err > 0) return 0;
        if (api.ucol_setAttribute) |set_attr| {
            var ae: i32 = 0;
            switch (sensitivity) {
                0 => set_attr(coll, 5, 0, &ae),
                1 => set_attr(coll, 5, 1, &ae),
                2 => {
                    set_attr(coll, 5, 0, &ae);
                    ae = 0;
                    set_attr(coll, 3, 17, &ae);
                },
                else => set_attr(coll, 5, 2, &ae),
            }
            if (numeric) {
                ae = 0;
                set_attr(coll, 7, 17, &ae);
            }
            if (ignore_punct) {
                ae = 0;
                set_attr(coll, 1, 20, &ae);
            }
            if (case_first == 1 or case_first == 2) {
                ae = 0;
                set_attr(coll, 2, if (case_first == 1) 25 else 24, &ae);
            }
        }
        const w1 = std.unicode.utf8ToUtf16LeAlloc(allocator, a) catch return 0;
        defer allocator.free(w1);
        const w2 = std.unicode.utf8ToUtf16LeAlloc(allocator, b) catch return 0;
        defer allocator.free(w2);
        const dummy = [_]u16{0};
        return api.ucol_strcoll.?(coll, if (w1.len > 0) w1.ptr else &dummy, @intCast(w1.len), if (w2.len > 0) w2.ptr else &dummy, @intCast(w2.len));
    }
    fn strcollUtf8(locale_z: [*:0]const u8, a: []const u8, b: []const u8, sensitivity: u8, numeric: bool, ignore_punct: bool) i32 {
        return strcollFullUtf8(locale_z, a, b, sensitivity, numeric, ignore_punct, 0);
    }
    fn formatNumberUtf8(locale_z: [*:0]const u8, value: f64, style: NumStyle, currency: ?[]const u8, use_grouping: bool, min_int: ?i32, min_frac: ?i32, max_frac: ?i32) ?[]u8 {
        if (!ensureLoaded()) return null;
        const icu_style: i32 = switch (style) {
            .decimal => 1,
            .currency => 2,
            .percent => 3,
            .currency_iso => 10,
            .currency_plural => 11,
        };
        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const fmt = api.unum_open.?(icu_style, null, 0, toIcuLocale(locale_z, &loc_buf), null, &err) orelse return null;
        defer api.unum_close.?(fmt);
        if (err > 0) return null;
        var curr_u16: [4]u16 = .{ 0, 0, 0, 0 };
        const has_curr = style != .decimal and style != .percent and currency != null and currency.?.len == 3;
        if (has_curr) {
            for (currency.?, 0..) |ch, i| curr_u16[i] = ch;
            if (api.unum_setTextAttribute) |set_txt| {
                var terr: i32 = 0;
                set_txt(fmt, 5, &curr_u16, 3, &terr);
            }
        }
        if (api.unum_setAttribute) |set_attr| {
            set_attr(fmt, 1, if (use_grouping) 1 else 0);
            if (min_int) |mi| set_attr(fmt, 4, mi);
            if (min_frac) |mn| set_attr(fmt, 7, mn);
            if (max_frac) |mx| set_attr(fmt, 6, mx);
        }
        const Ctx = struct { fmt: *const anyopaque, val: f64, curr: [*]const u16, use_curr: bool };
        return callU16ToUtf8(Ctx{
            .fmt = fmt,
            .val = value,
            .curr = &curr_u16,
            .use_curr = has_curr and min_frac == null and max_frac == null and api.unum_formatDoubleCurrency != null,
        }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                if (c.use_curr) return api.unum_formatDoubleCurrency.?(c.fmt, c.val, c.curr, dst, cap, null, e);
                return api.unum_formatDouble.?(c.fmt, c.val, dst, cap, null, e);
            }
        }.f);
    }
    fn resolveBestPattern(icu_loc: [*:0]const u8, skel_utf8: []const u8) ?[]u16 {
        const pg_open = api.udatpg_open orelse return null;
        const pg_best = api.udatpg_getBestPattern orelse return null;
        const pg_close = api.udatpg_close orelse return null;
        var err: i32 = 0;
        const pg = pg_open(icu_loc, &err) orelse return null;
        defer pg_close(pg);
        if (err > 0) return null;
        const skel = std.unicode.utf8ToUtf16LeAlloc(allocator, skel_utf8) catch return null;
        defer allocator.free(skel);
        const Ctx = struct { pg: *anyopaque, skel: []const u16, best: @TypeOf(pg_best) };
        return callU16Buf(Ctx{ .pg = pg, .skel = skel, .best = pg_best }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.best(c.pg, c.skel.ptr, @intCast(c.skel.len), dst, cap, e);
            }
        }.f);
    }
    fn formatDateUtf8(locale_z: [*:0]const u8, date_ms: f64, tz_utf8: ?[]const u8, skeleton_utf8: ?[]const u8, date_style: i32, time_style: i32) ?[]u8 {
        if (!ensureLoaded()) return null;
        var loc_buf: [128]u8 = undefined;
        const icu_loc = toIcuLocale(locale_z, &loc_buf);
        var tz_u16: ?[]u16 = null;
        defer if (tz_u16) |t| allocator.free(t);
        if (tz_utf8) |tz| if (tz.len > 0) {
            tz_u16 = std.unicode.utf8ToUtf16LeAlloc(allocator, tz) catch return null;
        };
        var pat_u16: ?[]u16 = null;
        defer if (pat_u16) |p| allocator.free(p);
        if (skeleton_utf8) |skel| pat_u16 = resolveBestPattern(icu_loc, skel) orelse return null;
        var err: i32 = 0;
        const fmt = api.udat_open.?(if (pat_u16 != null) UDAT_PATTERN else time_style, if (pat_u16 != null) UDAT_PATTERN else date_style, icu_loc, if (tz_u16) |t| t.ptr else null, if (tz_u16) |t| @intCast(t.len) else 0, if (pat_u16) |p| p.ptr else null, if (pat_u16) |p| @intCast(p.len) else 0, &err) orelse return null;
        defer api.udat_close.?(fmt);
        if (err > 0) return null;
        const Ctx = struct { fmt: *const anyopaque, ms: f64 };
        return callU16ToUtf8(Ctx{ .fmt = fmt, .ms = date_ms }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return api.udat_format.?(c.fmt, c.ms, dst, cap, null, e);
            }
        }.f);
    }
    fn selectPluralUtf8(locale_z: [*:0]const u8, value: f64, is_ordinal: bool) ?[]u8 {
        if (!std.math.isFinite(value)) return allocator.dupe(u8, "other") catch @panic("out of memory");
        if (!ensureLoaded()) {
            const lit: []const u8 = if (!is_ordinal and value == 1.0) "one" else "other";
            return allocator.dupe(u8, lit) catch @panic("out of memory");
        }
        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const pr = api.uplrules_openForType.?(toIcuLocale(locale_z, &loc_buf), if (is_ordinal) 1 else 0, &err) orelse return null;
        defer api.uplrules_close.?(pr);
        if (err > 0) return null;
        var stack_buf: [64]u16 = undefined;
        err = 0;
        const n = api.uplrules_select.?(pr, value, &stack_buf, stack_buf.len, &err);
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
                if (lc == 'x') in_priv = true else if (lc >= 'a' and lc <= 'z') {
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
            if (idx > 0 and !in_ext and sub.len == 4 and std.ascii.isAlphabetic(sub[0])) sub[0] = std.ascii.toUpper(sub[0]) else if (idx > 0 and !in_ext and sub.len == 2 and std.ascii.isAlphabetic(sub[0])) {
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
        const loc_len = api.uloc_forLanguageTag.?(@ptrCast(&tag_z), &loc_buf, loc_buf.len - 1, &parsed, &err);
        if (err > 0 or loc_len < 0 or loc_len >= loc_buf.len or parsed != @as(i32, @intCast(tag.len))) return null;
        loc_buf[@intCast(loc_len)] = 0;
        var out_buf: [256]u8 = undefined;
        err = 0;
        const out_len = api.uloc_toLanguageTag.?(@ptrCast(&loc_buf), &out_buf, out_buf.len - 1, 1, &err);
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
        if (text.len == 0) return allocator.alloc(SegmentItem, 0) catch @panic("out of memory");
        var list: std.ArrayList(SegmentItem) = .empty;
        defer list.deinit(allocator);
        if (!ensureLoaded()) {
            var u8_p: usize = 0;
            var u16_p: usize = 0;
            while (u8_p < text.len) {
                const step = @min(std.unicode.utf8ByteSequenceLength(text[u8_p]) catch 1, text.len - u8_p);
                const u16_s: usize = if (step == 4) 2 else 1;
                list.append(allocator, .{ .start_u16 = u16_p, .end_u16 = u16_p + u16_s, .utf8_start = u8_p, .utf8_end = u8_p + step, .is_word_like = isAlnum(text[u8_p]) }) catch @panic("out of memory");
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
        const bi = api.ubrk_open.?(brk_type, toIcuLocale(locale_z, &loc_buf), u16_text.ptr, @intCast(u16_text.len), &err) orelse return null;
        defer api.ubrk_close.?(bi);
        if (err > 0) return null;
        var cur_u8: usize = 0;
        var cur_u16: usize = 0;
        var prev = api.ubrk_first.?(bi);
        while (prev != -1) {
            const next = api.ubrk_next.?(bi);
            if (next == -1 or next < prev) break;
            const s_u16: usize = @intCast(prev);
            const e_u16: usize = @intCast(next);
            advanceUtf8ToU16(text, &cur_u8, &cur_u16, s_u16);
            const u8_start = cur_u8;
            advanceUtf8ToU16(text, &cur_u8, &cur_u16, e_u16);
            const status = if (granularity == 1) api.ubrk_getRuleStatus.?(bi) else 0;
            list.append(allocator, .{ .start_u16 = s_u16, .end_u16 = e_u16, .utf8_start = u8_start, .utf8_end = cur_u8, .is_word_like = granularity == 1 and status >= 100 }) catch @panic("out of memory");
            prev = next;
        }
        return list.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn formatRelativeTimeUtf8(locale_z: [*:0]const u8, value: f64, unit: i32, style: i32, numeric_always: bool) ?[]u8 {
        if (!ensureLoaded()) return null;
        const open_fn = api.ureldatefmt_open orelse return null;
        const close_fn = api.ureldatefmt_close orelse return null;
        const fmt_fn = (if (numeric_always) api.ureldatefmt_formatNumeric else api.ureldatefmt_format) orelse return null;
        var loc_buf: [128]u8 = undefined;
        var err: i32 = 0;
        const rtf = open_fn(toIcuLocale(locale_z, &loc_buf), null, style, 256, &err) orelse return null;
        defer close_fn(rtf);
        if (err > 0) return null;
        const Ctx = struct { rtf: *const anyopaque, val: f64, unit: i32, ffn: RelFmtFn };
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
        const open_fn = api.ulistfmt_openForType orelse return null;
        const fmt_fn = api.ulistfmt_format orelse return null;
        const close_fn = api.ulistfmt_close orelse return null;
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
        const Ctx = struct { lf: *const anyopaque, ptrs: [*]const [*]const u16, lens: [*]const i32, n: i32, ffn: @TypeOf(fmt_fn) };
        return callU16ToUtf8(Ctx{ .lf = lf, .ptrs = ptrs.ptr, .lens = lens.ptr, .n = @intCast(items.len), .ffn = fmt_fn }, struct {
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
            const gfn = api.ucurr_getName orelse return null;
            if (code.len != 3) return null;
            var cu: [4]u16 = .{ std.ascii.toUpper(code[0]), std.ascii.toUpper(code[1]), std.ascii.toUpper(code[2]), 0 };
            var is_ch: i8 = 0;
            var out_len: i32 = 0;
            var err: i32 = 0;
            const p = gfn(&cu, icu_loc, 1, &is_ch, &out_len, &err) orelse return null;
            if (err > 0 or out_len <= 0) return null;
            return utf16ToUtf8(p[0..@intCast(out_len)]);
        }
        const open_fn = api.uldn_open orelse return null;
        const close_fn = api.uldn_close orelse return null;
        const name_fn = (switch (kind) {
            0 => api.uldn_localeDisplayName,
            1 => api.uldn_regionDisplayName,
            else => api.uldn_scriptDisplayName,
        }) orelse return null;
        var code_z: [130]u8 = undefined;
        @memcpy(code_z[0..code.len], code);
        code_z[code.len] = 0;
        var norm_buf: [128]u8 = undefined;
        const arg_z: [*:0]const u8 = if (kind == 0) toIcuLocale(@ptrCast(&code_z), &norm_buf) else @ptrCast(&code_z);
        var err: i32 = 0;
        const ldn = open_fn(icu_loc, 0, &err) orelse return null;
        defer close_fn(ldn);
        if (err > 0) return null;
        const Ctx = struct { ldn: *const anyopaque, cz: [*:0]const u8, nfn: LdnNameFn };
        return callU16ToUtf8(Ctx{ .ldn = ldn, .cz = arg_z, .nfn = name_fn }, struct {
            fn f(c: Ctx, dst: ?[*]u16, cap: i32, e: *i32) i32 {
                return c.nfn(c.ldn, c.cz, dst, cap, e);
            }
        }.f);
    }
};
