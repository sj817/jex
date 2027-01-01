// Intl NumberFormat, DateTimeFormat, and Collator implementations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const IcuLoader = _zls.IcuLoader;
const IntlBuiltin = _zls.IntlBuiltin;
const IntlLocale = _zls.IntlLocale;
const IntlNumberDateThunks = _zls.IntlNumberDateThunks;
const NumberBuiltin = _zls.NumberBuiltin;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const IntlNumberDate = struct {
    const ColCfg = IntlBuiltin.ColCfg;
    const DateCfg = IntlBuiltin.DateCfg;
    const DateMode = IntlBuiltin.DateMode;
    const Err = IntlBuiltin.Err;
    const NumCfg = IntlBuiltin.NumCfg;
    const appendPart = IntlBuiltin.appendPart;
    const case_first_names = IntlBuiltin.case_first_names;
    const curr_disp_names = IntlBuiltin.curr_disp_names;
    const date_style_names = IntlBuiltin.date_style_names;
    const eq = IntlBuiltin.eq;
    const formatNumRaw = IntlBuiltin.formatNumRaw;
    const hcycle_names = IntlBuiltin.hcycle_names;
    const makeIntlObj = IntlBuiltin.makeIntlObj;
    const sens_names = IntlBuiltin.sens_names;
    const style_names = IntlBuiltin.style_names;
    const usage_names = IntlBuiltin.usage_names;
    const adoptOrEmpty = IntlLocale.adoptOrEmpty;
    const asInt = IntlLocale.asInt;
    const checkOptionsObj = IntlLocale.checkOptionsObj;
    const currencyDefaultDigits = IntlLocale.currencyDefaultDigits;
    const optBool = IntlLocale.optBool;
    const optEnum = IntlLocale.optEnum;
    const optIntRange = IntlLocale.optIntRange;
    const optText = IntlLocale.optText;
    const resolveLocale = IntlLocale.resolveLocale;
    const textOrThrow = IntlLocale.textOrThrow;
    const throwErr = IntlLocale.throwErr;
    const toLocaleZ = IntlLocale.toLocaleZ;

    fn parseNumCfg(locales_v: V, opts_v: V) Err!NumCfg {
        const locale = try resolveLocale(locales_v);
        errdefer allocator.free(locale);

        const opts = try checkOptionsObj(opts_v);
        const style_idx = try optEnum(opts, "style", &style_names, 0);
        var buf: [64]u8 = undefined;
        var currency: [3]u8 = .{ 0, 0, 0 };
        var has_curr = false;
        if (try optText(opts, "currency", &buf)) |cs| {
            const valid_cc = cs.len == 3 and std.ascii.isAlphabetic(cs[0]) and
                std.ascii.isAlphabetic(cs[1]) and std.ascii.isAlphabetic(cs[2]);
            if (!valid_cc)
                return throwErr("RangeError", "Invalid currency code");
            for (cs, 0..) |ch, i| currency[i] = std.ascii.toUpper(ch);
            has_curr = true;
        }

        if (style_idx == 1 and !has_curr) {
            return throwErr("TypeError", "Currency code is required with currency style");
        }

        const disp_idx = try optEnum(opts, "currencyDisplay", &curr_disp_names, 0);
        var use_grouping = true;
        if (opts) |c| {
            if (c.lookup("useGrouping")) |ug| {
                if (!ug.*.isUndef()) {
                    if (ug.*.isBool())
                        use_grouping = ug.asBool()
                    else if (ug.*.isStr()) {
                        if (eq(u8, ug.asStr().bytes, "false")) {
                            use_grouping = false;
                        } else if (eq(
                            u8,
                            ug.asStr().bytes,
                            "always",
                        ) or eq(u8, ug.asStr().bytes, "auto") or eq(u8, ug.asStr().bytes, "min2"))
                            use_grouping = true
                        else
                            return throwErr("RangeError", "Invalid useGrouping option");
                    } else use_grouping = ug.truthy();
                }
            }
        }

        const min_int = try optIntRange(opts, "minimumIntegerDigits", 1, 21);
        const min_frac = try optIntRange(opts, "minimumFractionDigits", 0, 100);
        const max_frac = try optIntRange(opts, "maximumFractionDigits", 0, 100);
        if (min_frac != null and max_frac != null and max_frac.? < min_frac.?)
            return throwErr("RangeError", "maximumFractionDigits is less than minimumFractionDigits");
        return .{
            .locale = locale,
            .style_idx = style_idx,
            .currency = currency,
            .has_curr = has_curr,
            .disp_idx = disp_idx,
            .use_grouping = use_grouping,
            .min_int = min_int,
            .min_frac = min_frac,
            .max_frac = max_frac,
        };
    }

    fn appendSkeletonParts(skel: *std.ArrayList(u8), opts: ?*Collection, hc: u8) Err!bool {
        const c = opts orelse return false;
        var any = false;
        inline for (.{
            .{ "weekday", &.{ "narrow", "short", "long" }, &.{ "EEEEE", "EEE", "EEEE" } },
            .{ "era", &.{ "narrow", "short", "long" }, &.{ "GGGGG", "G", "GGGG" } },
            .{ "year", &.{ "numeric", "2-digit" }, &.{ "y", "yy" } },
            .{
                "month",
                &.{ "numeric", "2-digit", "narrow", "short", "long" },
                &.{ "M", "MM", "MMMMM", "MMM", "MMMM" },
            },
            .{ "day", &.{ "numeric", "2-digit" }, &.{ "d", "dd" } },
            .{ "minute", &.{ "numeric", "2-digit" }, &.{ "m", "mm" } },
            .{ "second", &.{ "numeric", "2-digit" }, &.{ "s", "ss" } },
            .{
                "timeZoneName",
                &.{ "short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric" },
                &.{ "z", "zzzz", "O", "OOOO", "v", "vvvv" },
            },
        }) |e| if (try appendPart(skel, c, e[0], e[1], e[2])) {
            any = true;
        };
        var buf: [64]u8 = undefined;
        if (try optText(c, "hour", &buf)) |hs| {
            if (eq(u8, hs, "numeric")) {
                skel.append(allocator, hc) catch @panic("out of memory");
            } else if (eq(u8, hs, "2-digit"))
                skel.appendSlice(allocator, &.{ hc, hc }) catch @panic("out of memory")
            else
                return throwErr("RangeError", "Invalid hour option");
            any = true;
        }

        return any;
    }

    fn parseDateCfg(locales_v: V, opts_v: V, mode: DateMode, allow_ds: bool, allow_ts: bool) Err!DateCfg {
        const locale = try resolveLocale(locales_v);
        errdefer allocator.free(locale);

        const opts = try checkOptionsObj(opts_v);
        var tz: ?[]u8 = null;
        errdefer if (tz) |t| allocator.free(t);

        var buf: [64]u8 = undefined;
        if (try optText(opts, "timeZone", &buf)) |tz_s| {
            if (!IcuLoader.validateTimeZoneUtf8(tz_s)) {
                return throwErr("RangeError", "Invalid time zone specified");
            }

            tz = allocator.dupe(u8, tz_s) catch @panic("out of memory");
        }

        const ds_u = try optEnum(opts, "dateStyle", &date_style_names, 255);
        const ts_u = try optEnum(opts, "timeStyle", &date_style_names, 255);
        if ((ds_u != 255 and !allow_ds) or (ts_u != 255 and !allow_ts)) {
            return throwErr("TypeError", "Invalid option: dateStyle/timeStyle");
        }

        const h12 = optBool(opts, "hour12");
        const cy_u = try optEnum(opts, "hourCycle", &hcycle_names, 255);
        const hc: u8 = if (h12) |b|
            (if (b)
                'h'
            else
                'H')
        else switch (cy_u) {
            0 => 'K',
            1 => 'h',
            2 => 'H',
            3 => 'k',
            else => 'j',
        };
        var skel: std.ArrayList(u8) = .empty;
        defer skel.deinit(allocator);

        const has_comp = try appendSkeletonParts(&skel, opts, hc);
        if ((ds_u != 255 or ts_u != 255) and has_comp) {
            return throwErr(
                "TypeError",
                "Invalid option: dateStyle/timeStyle cannot be combined with component options",
            );
        }

        var skel_owned: ?[]u8 = null;
        if (has_comp) {
            skel_owned = skel.toOwnedSlice(allocator) catch @panic("out of memory");
        } else if (ds_u == 255 and ts_u == 255) {
            const t_buf = [_]u8{ hc, 'm', 's' };
            const f_buf = [_]u8{ 'y', 'M', 'd', hc, 'm', 's' };
            const def_s: []const u8 = switch (mode) {
                .date_only => "yMd",
                .time_only => &t_buf,
                .full => &f_buf,
            };
            skel_owned = allocator.dupe(u8, def_s) catch @panic("out of memory");
        }

        return .{ .locale = locale, .tz = tz, .skeleton = skel_owned, .date_style = if (ds_u == 255)
            IcuLoader.UDAT_NONE
        else
            @intCast(ds_u), .time_style = if (ts_u == 255)
            IcuLoader.UDAT_NONE
        else
            @intCast(ts_u), .hour12 = h12 };
    }

    fn formatDateRaw(
        locale: []const u8,
        tz: ?[]const u8,
        skel: ?[]const u8,
        d_style: i32,
        t_style: i32,
        ms: f64,
    ) V {
        var loc_z_buf: [260]u8 = undefined;
        if (IcuLoader.formatDateUtf8(toLocaleZ(locale, &loc_z_buf), ms, tz, skel, d_style, t_style)) |out| {
            return adoptOrEmpty(out);
        }

        if (comptime feat.date) return DateBuiltin.formatUtc(ms);
        return str("Invalid Date");
    }

    fn parseColCfg(locales_v: V, opts_v: V) Err!ColCfg {
        const locale = try resolveLocale(locales_v);
        errdefer allocator.free(locale);

        const opts = try checkOptionsObj(opts_v);
        return .{
            .locale = locale,
            .usage_idx = try optEnum(opts, "usage", &usage_names, 0),
            .sens_idx = try optEnum(opts, "sensitivity", &sens_names, 3),
            .ignore_punct = optBool(opts, "ignorePunctuation") orelse false,
            .numeric = optBool(opts, "numeric") orelse false,
            .case_first_idx = try optEnum(opts, "caseFirst", &case_first_names, 0),
        };
    }

    pub fn numberToLocaleString(base: V, args: []const V) V {
        const cfg = parseNumCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        defer allocator.free(cfg.locale);

        const curr: ?[]const u8 = if (cfg.style_idx == 1 and cfg.has_curr)
            cfg.currency[0..3]
        else
            null;
        return formatNumRaw(
            cfg.locale,
            cfg.style_idx,
            curr,
            cfg.disp_idx,
            cfg.use_grouping,
            cfg.min_int,
            cfg.min_frac,
            cfg.max_frac,
            NumberBuiltin.toNumber(base),
        );
    }

    pub fn dateToLocaleString(base: V, args: []const V, comptime mode: DateMode) V {
        const ms = base.asCol().data.time_ms;
        if (!std.math.isFinite(ms)) return str("Invalid Date");
        var cfg = parseDateCfg(
            Builtins.arg(args, 0),
            Builtins.arg(args, 1),
            mode,
            mode != .time_only,
            mode != .date_only,
        ) catch return .undef;
        defer cfg.deinit();

        return formatDateRaw(cfg.locale, cfg.tz, cfg.skeleton, cfg.date_style, cfg.time_style, ms);
    }

    const numFormatThunk = IntlNumberDateThunks.numFormatThunk;
    const numResolvedThunk = IntlNumberDateThunks.numResolvedThunk;
    const newNumberFormat = IntlNumberDateThunks.newNumberFormat;
    const dateFormatThunk = IntlNumberDateThunks.dateFormatThunk;
    const dateResolvedThunk = IntlNumberDateThunks.dateResolvedThunk;
    const newDateTimeFormat = IntlNumberDateThunks.newDateTimeFormat;
    const collatorCompareThunk = IntlNumberDateThunks.collatorCompareThunk;
    const collatorResolvedThunk = IntlNumberDateThunks.collatorResolvedThunk;
    const newCollator = IntlNumberDateThunks.newCollator;
};
