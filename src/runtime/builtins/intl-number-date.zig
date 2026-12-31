// Intl NumberFormat, DateTimeFormat, and Collator implementations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IcuLoader = _zls.IcuLoader;
const IntlBuiltin = _zls.IntlBuiltin;
const IntlLocale = _zls.IntlLocale;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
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
            if (cs.len != 3 or !std.ascii.isAlphabetic(cs[0]) or !std.ascii.isAlphabetic(cs[1]) or !std.ascii.isAlphabetic(cs[2]))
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
                    if (ug.*.isBool()) use_grouping = ug.asBool() else if (ug.*.isStr()) {
                        if (eq(u8, ug.asStr().bytes, "false")) {
                            use_grouping = false;
                        } else if (eq(u8, ug.asStr().bytes, "always") or eq(u8, ug.asStr().bytes, "auto") or eq(u8, ug.asStr().bytes, "min2")) use_grouping = true else return throwErr("RangeError", "Invalid useGrouping option");
                    } else use_grouping = ug.truthy();
                }
            }
        }

        const min_int = try optIntRange(opts, "minimumIntegerDigits", 1, 21);
        const min_frac = try optIntRange(opts, "minimumFractionDigits", 0, 100);
        const max_frac = try optIntRange(opts, "maximumFractionDigits", 0, 100);
        if (min_frac != null and max_frac != null and max_frac.? < min_frac.?)
            return throwErr("RangeError", "maximumFractionDigits is less than minimumFractionDigits");
        return .{ .locale = locale, .style_idx = style_idx, .currency = currency, .has_curr = has_curr, .disp_idx = disp_idx, .use_grouping = use_grouping, .min_int = min_int, .min_frac = min_frac, .max_frac = max_frac };
    }

    fn appendSkeletonParts(skel: *std.ArrayList(u8), opts: ?*Collection, hc: u8) Err!bool {
        const c = opts orelse return false;
        var any = false;
        inline for (.{ .{ "weekday", &.{ "narrow", "short", "long" }, &.{ "EEEEE", "EEE", "EEEE" } }, .{ "era", &.{ "narrow", "short", "long" }, &.{ "GGGGG", "G", "GGGG" } }, .{ "year", &.{ "numeric", "2-digit" }, &.{ "y", "yy" } }, .{ "month", &.{ "numeric", "2-digit", "narrow", "short", "long" }, &.{ "M", "MM", "MMMMM", "MMM", "MMMM" } }, .{ "day", &.{ "numeric", "2-digit" }, &.{ "d", "dd" } }, .{ "minute", &.{ "numeric", "2-digit" }, &.{ "m", "mm" } }, .{ "second", &.{ "numeric", "2-digit" }, &.{ "s", "ss" } }, .{ "timeZoneName", &.{ "short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric" }, &.{ "z", "zzzz", "O", "OOOO", "v", "vvvv" } } }) |e| if (try appendPart(skel, c, e[0], e[1], e[2])) {
            any = true;
        };
        var buf: [64]u8 = undefined;
        if (try optText(c, "hour", &buf)) |hs| {
            if (eq(u8, hs, "numeric")) {
                skel.append(allocator, hc) catch @panic("out of memory");
            } else if (eq(u8, hs, "2-digit")) skel.appendSlice(allocator, &.{ hc, hc }) catch @panic("out of memory") else return throwErr("RangeError", "Invalid hour option");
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
        const hc: u8 = if (h12) |b| (if (b) 'h' else 'H') else switch (cy_u) {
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
            return throwErr("TypeError", "Invalid option: dateStyle/timeStyle cannot be combined with component options");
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

        return .{ .locale = locale, .tz = tz, .skeleton = skel_owned, .date_style = if (ds_u == 255) IcuLoader.UDAT_NONE else @intCast(ds_u), .time_style = if (ts_u == 255) IcuLoader.UDAT_NONE else @intCast(ts_u), .hour12 = h12 };
    }

    fn formatDateRaw(locale: []const u8, tz: ?[]const u8, skel: ?[]const u8, d_style: i32, t_style: i32, ms: f64) V {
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

    fn numberToLocaleString(base: V, args: []const V) V {
        const cfg = parseNumCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        defer allocator.free(cfg.locale);

        const curr: ?[]const u8 = if (cfg.style_idx == 1 and cfg.has_curr) cfg.currency[0..3] else null;
        return formatNumRaw(cfg.locale, cfg.style_idx, curr, cfg.disp_idx, cfg.use_grouping, cfg.min_int, cfg.min_frac, cfg.max_frac, NumberBuiltin.toNumber(base));
    }

    fn dateToLocaleString(base: V, args: []const V, comptime mode: DateMode) V {
        const ms = base.asCol().data.time_ms;
        if (!std.math.isFinite(ms)) return str("Invalid Date");
        var cfg = parseDateCfg(Builtins.arg(args, 0), Builtins.arg(args, 1), mode, mode != .time_only, mode != .date_only) catch return .undef;
        defer cfg.deinit();

        return formatDateRaw(cfg.locale, cfg.tz, cfg.skeleton, cfg.date_style, cfg.time_style, ms);
    }

    fn numFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const curr: ?[]const u8 = if (st[2].isStr() and st[2].asStr().bytes.len == 3) st[2].asStr().bytes else null;
        return formatNumRaw(st[0].asStr().bytes, asInt(u8, st[1]), curr, asInt(u8, st[3]), st[4].asBool(), if (st[5].isNum()) asInt(i32, st[5]) else null, if (st[6].isNum()) asInt(i32, st[6]) else null, if (st[7].isNum()) asInt(i32, st[7]) else null, NumberBuiltin.toNumber(Builtins.arg(frame.args, 0)));
    }

    fn numResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const si = asInt(usize, st[1]);
        const dmf: i32 = if (si == 1 and st[2].isStr()) currencyDefaultDigits(st[2].asStr().bytes) else 0;
        const dxf: i32 = if (si == 0) 3 else if (si == 1) dmf else 0;
        const mn: i32 = if (st[6].isNum()) asInt(i32, st[6]) else if (st[7].isNum()) @min(dmf, asInt(i32, st[7])) else dmf;
        const mx: i32 = if (st[7].isNum()) asInt(i32, st[7]) else @max(mn, dxf);
        const mi = if (st[5].isNum()) st[5] else num(1);
        if (si == 1) {
            return Collection.make(false, &.{ str("locale"), st[0].read(), str("numberingSystem"), str("latn"), str("style"), str(style_names[si]), str("currency"), st[2].read(), str("currencyDisplay"), str(curr_disp_names[asInt(usize, st[3])]), str("minimumIntegerDigits"), mi, str("minimumFractionDigits"), num(@floatFromInt(mn)), str("maximumFractionDigits"), num(@floatFromInt(mx)), str("useGrouping"), st[4] });
        }

        return Collection.make(false, &.{ str("locale"), st[0].read(), str("numberingSystem"), str("latn"), str("style"), str(style_names[si]), str("minimumIntegerDigits"), mi, str("minimumFractionDigits"), num(@floatFromInt(mn)), str("maximumFractionDigits"), num(@floatFromInt(mx)), str("useGrouping"), st[4] });
    }

    fn newNumberFormat(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseNumCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        const st = Collection.make(true, &.{ adoptOrEmpty(cfg.locale), num(@floatFromInt(cfg.style_idx)), if (cfg.style_idx == 1 and cfg.has_curr) RtHelpers.makeStr(&cfg.currency) else .undef, num(@floatFromInt(cfg.disp_idx)), boolean(cfg.use_grouping), if (cfg.min_int) |v| num(@floatFromInt(v)) else .undef, if (cfg.min_frac) |v| num(@floatFromInt(v)) else .undef, if (cfg.max_frac) |v| num(@floatFromInt(v)) else .undef });
        return makeIntlObj("IntlNumberFormat", "format", numFormatThunk, 1, numResolvedThunk, st);
    }

    fn dateFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const a0 = Builtins.arg(frame.args, 0);
        const ms: f64 = if (a0.isUndef()) @floatFromInt(std.Io.Clock.real.now(global_io).toMilliseconds()) else if (a0.isCol() and a0.asCol().kind == .date) a0.asCol().data.time_ms else NumberBuiltin.toNumber(a0);
        if (!std.math.isFinite(ms) or @abs(ms) > 8.64e15) {
            return Flow.throwError("RangeError", "Invalid time value");
        }

        return formatDateRaw(st[0].asStr().bytes, if (st[1].isStr()) st[1].asStr().bytes else null, if (st[2].isStr()) st[2].asStr().bytes else null, asInt(i32, st[3]), asInt(i32, st[4]), ms);
    }

    fn dateResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        var pack: Pack = .{};
        defer pack.free();

        for ([_]V{ str("locale"), st[0].read(), str("calendar"), str("gregory"), str("numberingSystem"), str("latn"), str("timeZone"), if (st[1].isStr()) st[1].read() else adoptOrEmpty(IcuLoader.defaultTimeZoneUtf8()) }) |v| pack.add(v);
        if (asInt(i32, st[3]) >= 0 and asInt(i32, st[3]) < 4) {
            for ([_]V{ str("dateStyle"), str(date_style_names[@intCast(asInt(i32, st[3]))]) }) |v| pack.add(v);
        }

        if (asInt(i32, st[4]) >= 0 and asInt(i32, st[4]) < 4) {
            for ([_]V{ str("timeStyle"), str(date_style_names[@intCast(asInt(i32, st[4]))]) }) |v| pack.add(v);
        }

        if (st[5].isBool()) for ([_]V{ str("hour12"), st[5] }) |v| pack.add(v);
        return Collection.make(false, pack.values.items);
    }

    fn newDateTimeFormat(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseDateCfg(Builtins.arg(args, 0), Builtins.arg(args, 1), .date_only, true, true) catch return .undef;
        const st = Collection.make(true, &.{ adoptOrEmpty(cfg.locale), if (cfg.tz) |t| adoptOrEmpty(t) else .undef, if (cfg.skeleton) |s| adoptOrEmpty(s) else .undef, num(@floatFromInt(cfg.date_style)), num(@floatFromInt(cfg.time_style)), if (cfg.hour12) |b| boolean(b) else .undef });
        return makeIntlObj("IntlDateTimeFormat", "format", dateFormatThunk, 1, dateResolvedThunk, st);
    }

    fn collatorCompareThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        var b1: [64]u8 = undefined;
        var b2: [64]u8 = undefined;
        const s1 = textOrThrow(Builtins.arg(frame.args, 0), &b1) catch return .undef;
        const s2 = textOrThrow(Builtins.arg(frame.args, 1), &b2) catch return .undef;
        var loc_z_buf: [260]u8 = undefined;
        return num(@floatFromInt(IcuLoader.strcollFullUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z_buf), s1, s2, asInt(u8, st[2]), st[4].asBool(), st[3].asBool(), asInt(u8, st[5]))));
    }

    fn collatorResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        return Collection.make(false, &.{ str("locale"), st[0].read(), str("usage"), str(usage_names[asInt(usize, st[1])]), str("sensitivity"), str(sens_names[asInt(usize, st[2])]), str("ignorePunctuation"), st[3], str("collation"), str("default"), str("numeric"), st[4], str("caseFirst"), str(case_first_names[asInt(usize, st[5])]) });
    }

    fn newCollator(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseColCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        const st = Collection.make(true, &.{ adoptOrEmpty(cfg.locale), num(@floatFromInt(cfg.usage_idx)), num(@floatFromInt(cfg.sens_idx)), boolean(cfg.ignore_punct), boolean(cfg.numeric), num(@floatFromInt(cfg.case_first_idx)) });
        return makeIntlObj("IntlCollator", "compare", collatorCompareThunk, 2, collatorResolvedThunk, st);
    }
};
