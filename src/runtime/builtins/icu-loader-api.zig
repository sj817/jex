// Dynamic ICU C API function-pointer table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const IcuLoader = _zls.IcuLoader;
// @jex-zls:end
pub const IcuLoaderApi = struct {
    const LdnNameFn = IcuLoader.LdnNameFn;
    const RelFmtFn = IcuLoader.RelFmtFn;
    const BrkPosFn = IcuLoader.BrkPosFn;
    const CloseFn = IcuLoader.CloseFn;
    const GetNormFn = IcuLoader.GetNormFn;
    const Api = struct {
        unorm2_getNFCInstance: ?GetNormFn = null,

        unorm2_getNFDInstance: ?GetNormFn = null,

        unorm2_getNFKCInstance: ?GetNormFn = null,

        unorm2_getNFKDInstance: ?GetNormFn = null,
        unorm2_normalize: ?*const fn (
            *const anyopaque,
            [*]const u16,
            i32,
            ?[*]u16,
            i32,
            *i32,
        ) callconv(.c) i32 = null,

        ucol_open: ?*const fn ([*:0]const u8, *i32) callconv(.c) ?*anyopaque = null,
        ucol_setAttribute: ?*const fn (*anyopaque, i32, i32, *i32) callconv(.c) void = null,

        ucol_strcoll: ?*const fn (
            *const anyopaque,
            [*]const u16,
            i32,
            [*]const u16,
            i32,
        ) callconv(.c) i32 = null,
        ucol_close: ?CloseFn = null,

        unum_open: ?*const fn (
            i32,
            ?[*]const u16,
            i32,
            [*:0]const u8,
            ?*anyopaque,
            *i32,
        ) callconv(.c) ?*anyopaque = null,
        unum_setAttribute: ?*const fn (*anyopaque, i32, i32) callconv(.c) void = null,
        unum_setTextAttribute: ?*const fn (*anyopaque, i32, [*]const u16, i32, *i32) callconv(.c) void = null,

        unum_formatDouble: ?*const fn (
            *const anyopaque,
            f64,
            ?[*]u16,
            i32,
            ?*anyopaque,
            *i32,
        ) callconv(.c) i32 = null,
        unum_formatDoubleCurrency: ?*const fn (
            *const anyopaque,
            f64,
            [*]const u16,
            ?[*]u16,
            i32,
            ?*anyopaque,
            *i32,
        ) callconv(.c) i32 = null,
        unum_close: ?CloseFn = null,
        udatpg_open: ?*const fn ([*:0]const u8, *i32) callconv(.c) ?*anyopaque = null,
        udatpg_getBestPattern: ?*const fn (
            *anyopaque,
            [*]const u16,
            i32,
            ?[*]u16,
            i32,
            *i32,
        ) callconv(.c) i32 = null,
        udatpg_close: ?CloseFn = null,

        udat_open: ?*const fn (
            i32,
            i32,
            [*:0]const u8,
            ?[*]const u16,
            i32,
            ?[*]const u16,
            i32,
            *i32,
        ) callconv(.c) ?*anyopaque = null,

        udat_format: ?*const fn (
            *const anyopaque,
            f64,
            ?[*]u16,
            i32,
            ?*anyopaque,
            *i32,
        ) callconv(.c) i32 = null,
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
        ucal_getCanonicalTimeZoneID: ?*const fn (
            [*]const u16,
            i32,
            ?[*]u16,
            i32,
            ?*i8,
            *i32,
        ) callconv(.c) i32 = null,
        ucal_getDefaultTimeZone: ?*const fn (?[*]u16, i32, *i32) callconv(.c) i32 = null,
        ureldatefmt_open: ?*const fn (
            [*:0]const u8,
            ?*anyopaque,
            i32,
            i32,
            *i32,
        ) callconv(.c) ?*anyopaque = null,
        ureldatefmt_format: ?RelFmtFn = null,
        ureldatefmt_formatNumeric: ?RelFmtFn = null,
        ureldatefmt_close: ?CloseFn = null,
        ulistfmt_openForType: ?*const fn ([*:0]const u8, i32, i32, *i32) callconv(.c) ?*anyopaque = null,
        ulistfmt_format: ?*const fn (
            *const anyopaque,
            [*]const [*]const u16,
            [*]const i32,
            i32,
            ?[*]u16,
            i32,
            *i32,
        ) callconv(.c) i32 = null,
        ulistfmt_close: ?CloseFn = null,
        uldn_open: ?*const fn ([*:0]const u8, i32, *i32) callconv(.c) ?*anyopaque = null,
        uldn_localeDisplayName: ?LdnNameFn = null,
        uldn_regionDisplayName: ?LdnNameFn = null,
        uldn_scriptDisplayName: ?LdnNameFn = null,
        uldn_close: ?CloseFn = null,
        ucurr_getName: ?*const fn (
            [*]const u16,
            [*:0]const u8,
            i32,
            ?*i8,
            *i32,
            *i32,
        ) callconv(.c) ?[*]const u16 = null,
    };
};
