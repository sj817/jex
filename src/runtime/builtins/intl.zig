// Native ECMA-402 Intl built-ins and locale-aware prototype methods backed by IcuLoader.
// Formatters store immutable parsed config values; ICU handles are opened and closed per call.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IcuLoader = _zls.IcuLoader;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const IntlBuiltin = struct {
    const eq = std.mem.eql;
    const Err = error{Thrown};
    const DateMode = enum { full, date_only, time_only };
    const style_names = [_][]const u8{ "decimal", "currency", "percent" };
    const curr_disp_names = [_][]const u8{ "symbol", "narrowSymbol", "code", "name" };
    const date_style_names = [_][]const u8{ "full", "long", "medium", "short" };
    const sens_names = [_][]const u8{ "base", "accent", "case", "variant" };
    const usage_names = [_][]const u8{ "sort", "search" };
    const case_first_names = [_][]const u8{ "false", "upper", "lower" };
    const plural_type_names = [_][]const u8{ "cardinal", "ordinal" };
    const gran_names = [_][]const u8{ "grapheme", "word", "sentence" };
    const hcycle_names = [_][]const u8{ "h11", "h12", "h23", "h24" };
    const rtf_num_names = [_][]const u8{ "always", "auto" };
    const rtf_style_names = [_][]const u8{ "long", "short", "narrow" };
    const list_type_names = [_][]const u8{ "conjunction", "disjunction", "unit" };
    const dn_type_names = [_][]const u8{ "language", "region", "currency", "script" };
    const rtf_units = [_][]const u8{ "year", "quarter", "month", "week", "day", "hour", "minute", "second" };
    const NumCfg = struct { locale: []u8, style_idx: u8, currency: [3]u8, has_curr: bool, disp_idx: u8, use_grouping: bool, min_int: ?i32, min_frac: ?i32, max_frac: ?i32 };
    const DateCfg = struct {
        locale: []u8,
        tz: ?[]u8,
        skeleton: ?[]u8,
        date_style: i32,
        time_style: i32,
        hour12: ?bool,
        fn deinit(self: *DateCfg) void {
            allocator.free(self.locale);
            if (self.tz) |t| allocator.free(t);
            if (self.skeleton) |s| allocator.free(s);
        }
    };
    const ColCfg = struct { locale: []u8, usage_idx: u8, sens_idx: u8, ignore_punct: bool, numeric: bool, case_first_idx: u8 };
    fn throwErr(name: []const u8, msg: []const u8) Err {
        _ = Flow.throwError(name, msg);
        return error.Thrown;
    }
    fn adoptOrEmpty(bytes: []u8) V {
        if (bytes.len == 0) {
            allocator.free(bytes);
            return str("");
        }
        return String.adopt(bytes);
    }
    fn toLocaleZ(locale: []const u8, buf: *[260]u8) [*:0]const u8 {
        const len = @min(locale.len, buf.len - 1);
        @memcpy(buf[0..len], locale[0..len]);
        buf[len] = 0;
        return @ptrCast(buf);
    }
    fn asInt(comptime T: type, v: V) T {
        return @intFromFloat(v.asNum());
    }
    fn makeIntlObj(comptime tag: []const u8, comptime mname: []const u8, mfn: *const fn (Frame) V, arity: usize, rfn: *const fn (Frame) V, st: V) V {
        defer st.drop();
        return Collection.make(false, &.{ str("\x00tag"), str(tag), str(mname), Callable.make(mfn, arity, 0, &.{st.read()}), str("resolvedOptions"), Callable.make(rfn, 0, 0, &.{st.read()}) });
    }
    fn textOrThrow(v: V, buf: *[64]u8) Err![]const u8 {
        if (comptime feat.symbol) if (v.isCol() and v.asCol().kind == .symbol)
            return throwErr("TypeError", "Cannot convert a Symbol value to a string");
        return switch (v.view()) {
            .str => |s| s.bytes,
            .undef, .nil, .boolean, .num => Builtins.asText(v, buf),
            .collection => "[object Object]",
            .callable => "[function]",
        };
    }
    fn checkOptionsObj(v: V) Err!?*Collection {
        if (v.isUndef()) return null;
        if (v.isNil()) return throwErr("TypeError", "Cannot convert undefined or null to object");
        return if (v.isCol() and v.asCol().kind == .object) v.asCol() else null;
    }
    fn optText(opts: ?*Collection, key: []const u8, buf: *[64]u8) Err!?[]const u8 {
        const c = opts orelse return null;
        const slot = c.lookup(key) orelse return null;
        return if (slot.*.isUndef()) null else try textOrThrow(slot.*, buf);
    }
    fn optBool(opts: ?*Collection, key: []const u8) ?bool {
        const c = opts orelse return null;
        const slot = c.lookup(key) orelse return null;
        return if (slot.*.isUndef()) null else slot.truthy();
    }
    fn optEnum(opts: ?*Collection, key: []const u8, comptime vals: []const []const u8, default: u8) Err!u8 {
        var buf: [64]u8 = undefined;
        const s = (try optText(opts, key, &buf)) orelse return default;
        inline for (vals, 0..) |v, i| if (eq(u8, s, v)) return @intCast(i);
        return throwErr("RangeError", "Invalid option value");
    }
    fn optIntRange(opts: ?*Collection, key: []const u8, min_v: i32, max_v: i32) Err!?i32 {
        const c = opts orelse return null;
        const slot = c.lookup(key) orelse return null;
        if (slot.*.isUndef()) return null;
        const n = NumberBuiltin.toNumber(slot.*);
        if (!std.math.isFinite(n) or n < @as(f64, @floatFromInt(min_v)) or n > @as(f64, @floatFromInt(max_v)))
            return throwErr("RangeError", "Option value is out of range");
        return @intFromFloat(@floor(n));
    }
    fn canonicalizeLocaleList(locales_arg: V) Err!std.ArrayList(V) {
        var out: std.ArrayList(V) = .empty;
        errdefer {
            Builtins.release(out.items);
            out.deinit(allocator);
        }
        if (locales_arg.isUndef()) return out;
        if (locales_arg.isNil()) return throwErr("TypeError", "Cannot convert undefined or null to object");
        if (locales_arg.isStr()) {
            const c = IcuLoader.canonicalizeLocaleUtf8(locales_arg.asStr().bytes) orelse
                return throwErr("RangeError", "Incorrect locale information provided");
            out.append(allocator, adoptOrEmpty(c)) catch @panic("out of memory");
            return out;
        }
        if (locales_arg.isCol() and locales_arg.asCol().kind == .array) {
            for (locales_arg.asCol().items) |item| {
                if (!item.isStr()) return throwErr("TypeError", "Language ID should be string or object");
                const canon = IcuLoader.canonicalizeLocaleUtf8(item.asStr().bytes) orelse
                    return throwErr("RangeError", "Incorrect locale information provided");
                var dup = false;
                for (out.items) |prev| if (eq(u8, prev.asStr().bytes, canon)) {
                    dup = true;
                    break;
                };
                if (dup) allocator.free(canon) else out.append(allocator, adoptOrEmpty(canon)) catch @panic("out of memory");
            }
            return out;
        }
        if (locales_arg.isCol() and locales_arg.asCol().kind == .object) return out;
        return throwErr("TypeError", "Language ID should be string or object");
    }
    fn resolveLocale(locales_arg: V) Err![]u8 {
        var list = try canonicalizeLocaleList(locales_arg);
        defer {
            Builtins.release(list.items);
            list.deinit(allocator);
        }
        if (list.items.len > 0) return allocator.dupe(u8, list.items[0].asStr().bytes) catch @panic("out of memory");
        return IcuLoader.defaultLocaleUtf8();
    }
    fn currencyDefaultDigits(code: []const u8) i32 {
        inline for (.{ "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF" }) |z| if (eq(u8, code, z)) return 0;
        inline for (.{ "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND" }) |t| if (eq(u8, code, t)) return 3;
        return 2;
    }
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
        if (style_idx == 1 and !has_curr) return throwErr("TypeError", "Currency code is required with currency style");
        const disp_idx = try optEnum(opts, "currencyDisplay", &curr_disp_names, 0);
        var use_grouping = true;
        if (opts) |c| if (c.lookup("useGrouping")) |ug| if (!ug.*.isUndef()) {
            if (ug.*.isBool()) use_grouping = ug.asBool() else if (ug.*.isStr()) {
                if (eq(u8, ug.asStr().bytes, "false")) use_grouping = false else if (eq(u8, ug.asStr().bytes, "always") or eq(u8, ug.asStr().bytes, "auto") or eq(u8, ug.asStr().bytes, "min2")) use_grouping = true else return throwErr("RangeError", "Invalid useGrouping option");
            } else use_grouping = ug.truthy();
        };
        const min_int = try optIntRange(opts, "minimumIntegerDigits", 1, 21);
        const min_frac = try optIntRange(opts, "minimumFractionDigits", 0, 100);
        const max_frac = try optIntRange(opts, "maximumFractionDigits", 0, 100);
        if (min_frac != null and max_frac != null and max_frac.? < min_frac.?)
            return throwErr("RangeError", "maximumFractionDigits is less than minimumFractionDigits");
        return .{ .locale = locale, .style_idx = style_idx, .currency = currency, .has_curr = has_curr, .disp_idx = disp_idx, .use_grouping = use_grouping, .min_int = min_int, .min_frac = min_frac, .max_frac = max_frac };
    }
    fn formatNumRaw(locale: []const u8, style_idx: u8, curr: ?[]const u8, disp_idx: u8, use_grouping: bool, min_int: ?i32, min_frac: ?i32, max_frac: ?i32, n: f64) V {
        const icu_style: IcuLoader.NumStyle = switch (style_idx) {
            1 => if (disp_idx == 2) .currency_iso else if (disp_idx == 3) .currency_plural else .currency,
            2 => .percent,
            else => .decimal,
        };
        var loc_z_buf: [260]u8 = undefined;
        if (IcuLoader.formatNumberUtf8(toLocaleZ(locale, &loc_z_buf), n, icu_style, curr, use_grouping, min_int, min_frac, max_frac)) |out|
            return adoptOrEmpty(out);
        var buf: [64]u8 = undefined;
        return RtHelpers.makeStr(Builtins.asText(num(n), &buf));
    }
    fn appendPart(skel: *std.ArrayList(u8), c: *Collection, key: []const u8, comptime vals: []const []const u8, comptime pats: []const []const u8) Err!bool {
        var buf: [64]u8 = undefined;
        const s = (try optText(c, key, &buf)) orelse return false;
        inline for (vals, pats) |v, p| if (eq(u8, s, v)) {
            skel.appendSlice(allocator, p) catch @panic("out of memory");
            return true;
        };
        return throwErr("RangeError", "Invalid DateTimeFormat option");
    }
    fn appendSkeletonParts(skel: *std.ArrayList(u8), opts: ?*Collection, hc: u8) Err!bool {
        const c = opts orelse return false;
        var any = false;
        inline for (.{ .{ "weekday", &.{ "narrow", "short", "long" }, &.{ "EEEEE", "EEE", "EEEE" } }, .{ "era", &.{ "narrow", "short", "long" }, &.{ "GGGGG", "G", "GGGG" } }, .{ "year", &.{ "numeric", "2-digit" }, &.{ "y", "yy" } }, .{ "month", &.{ "numeric", "2-digit", "narrow", "short", "long" }, &.{ "M", "MM", "MMMMM", "MMM", "MMMM" } }, .{ "day", &.{ "numeric", "2-digit" }, &.{ "d", "dd" } }, .{ "minute", &.{ "numeric", "2-digit" }, &.{ "m", "mm" } }, .{ "second", &.{ "numeric", "2-digit" }, &.{ "s", "ss" } }, .{ "timeZoneName", &.{ "short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric" }, &.{ "z", "zzzz", "O", "OOOO", "v", "vvvv" } } }) |e| if (try appendPart(skel, c, e[0], e[1], e[2])) {
            any = true;
        };
        var buf: [64]u8 = undefined;
        if (try optText(c, "hour", &buf)) |hs| {
            if (eq(u8, hs, "numeric")) skel.append(allocator, hc) catch @panic("out of memory") else if (eq(u8, hs, "2-digit")) skel.appendSlice(allocator, &.{ hc, hc }) catch @panic("out of memory") else return throwErr("RangeError", "Invalid hour option");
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
            if (!IcuLoader.validateTimeZoneUtf8(tz_s)) return throwErr("RangeError", "Invalid time zone specified");
            tz = allocator.dupe(u8, tz_s) catch @panic("out of memory");
        }
        const ds_u = try optEnum(opts, "dateStyle", &date_style_names, 255);
        const ts_u = try optEnum(opts, "timeStyle", &date_style_names, 255);
        if ((ds_u != 255 and !allow_ds) or (ts_u != 255 and !allow_ts)) return throwErr("TypeError", "Invalid option: dateStyle/timeStyle");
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
        if ((ds_u != 255 or ts_u != 255) and has_comp) return throwErr("TypeError", "Invalid option: dateStyle/timeStyle cannot be combined with component options");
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
        if (IcuLoader.formatDateUtf8(toLocaleZ(locale, &loc_z_buf), ms, tz, skel, d_style, t_style)) |out| return adoptOrEmpty(out);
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
    fn stringNormalize(base: V, args: []const V) V {
        const form_arg = Builtins.arg(args, 0);
        var buf: [64]u8 = undefined;
        const form: IcuLoader.NormForm = if (form_arg.isUndef()) .nfc else blk: {
            const s = textOrThrow(form_arg, &buf) catch return .undef;
            inline for (.{ .{ "NFC", .nfc }, .{ "NFD", .nfd }, .{ "NFKC", .nfkc }, .{ "NFKD", .nfkd } }) |p| if (eq(u8, s, p[0])) break :blk p[1];
            return Flow.throwError("RangeError", "The normalization form should be one of NFC, NFD, NFKC, NFKD.");
        };
        const bytes = base.asStr().bytes;
        if (bytes.len == 0) return str("");
        var all_ascii = true;
        for (bytes) |b| if (b >= 0x80) {
            all_ascii = false;
            break;
        };
        if (all_ascii) return base.read();
        return if (IcuLoader.normalizeUtf8(form, bytes)) |out| adoptOrEmpty(out) else base.read();
    }
    fn stringLocaleCompare(base: V, args: []const V) V {
        var buf: [64]u8 = undefined;
        const other = textOrThrow(Builtins.arg(args, 0), &buf) catch return .undef;
        const cfg = parseColCfg(Builtins.arg(args, 1), Builtins.arg(args, 2)) catch return .undef;
        defer allocator.free(cfg.locale);
        var loc_z_buf: [260]u8 = undefined;
        return num(@floatFromInt(IcuLoader.strcollFullUtf8(toLocaleZ(cfg.locale, &loc_z_buf), base.asStr().bytes, other, cfg.sens_idx, cfg.numeric, cfg.ignore_punct, cfg.case_first_idx)));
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
    fn getCanonicalLocales(args: []const V) V {
        defer Builtins.release(args);
        var list = canonicalizeLocaleList(Builtins.arg(args, 0)) catch return .undef;
        defer list.deinit(allocator);
        return Collection.make(true, list.items);
    }
    fn strArrayV(comptime list: []const []const u8) V {
        var items: [list.len]V = undefined;
        inline for (list, 0..) |s, i| items[i] = str(s);
        return Collection.make(true, &items);
    }
    fn supportedValuesOf(args: []const V) V {
        defer Builtins.release(args);
        var buf: [64]u8 = undefined;
        const key = textOrThrow(Builtins.arg(args, 0), &buf) catch return .undef;
        if (eq(u8, key, "calendar")) return strArrayV(&.{ "buddhist", "chinese", "coptic", "dangi", "ethioaa", "ethiopic", "gregory", "hebrew", "indian", "islamic-civil", "islamic-tbla", "islamic-umalqura", "iso8601", "japanese", "persian", "roc" });
        if (eq(u8, key, "collation")) return strArrayV(&.{ "compat", "dict", "emoji", "eor", "phonebk", "phonetic", "pinyin", "searchjl", "stroke", "trad", "unihan", "zhuyin" });
        if (eq(u8, key, "currency")) return strArrayV(&.{ "AUD", "BRL", "CAD", "CHF", "CNY", "EUR", "GBP", "HKD", "INR", "JPY", "KRW", "MXN", "NOK", "NZD", "PLN", "RUB", "SEK", "SGD", "TRY", "TWD", "USD", "ZAR" });
        if (eq(u8, key, "numberingSystem")) return strArrayV(&.{ "arab", "arabext", "beng", "deva", "fullwide", "hanidec", "latn", "thai" });
        if (eq(u8, key, "timeZone")) return strArrayV(&.{ "Africa/Cairo", "Africa/Johannesburg", "America/Chicago", "America/Denver", "America/Los_Angeles", "America/New_York", "America/Sao_Paulo", "America/Toronto", "Asia/Dubai", "Asia/Hong_Kong", "Asia/Kolkata", "Asia/Seoul", "Asia/Shanghai", "Asia/Singapore", "Asia/Tokyo", "Australia/Sydney", "Europe/Berlin", "Europe/London", "Europe/Moscow", "Europe/Paris", "Pacific/Auckland", "Pacific/Honolulu", "UTC" });
        if (eq(u8, key, "unit")) return strArrayV(&.{ "acre", "bit", "byte", "celsius", "centimeter", "day", "degree", "fahrenheit", "fluid-ounce", "foot", "gallon", "gigabit", "gigabyte", "gram", "hectare", "hour", "inch", "kilobit", "kilobyte", "kilogram", "kilometer", "liter", "megabit", "megabyte", "meter", "microsecond", "mile", "mile-scandinavian", "milliliter", "millimeter", "millisecond", "minute", "month", "nanosecond", "ounce", "percent", "petabyte", "pound", "second", "stone", "terabit", "terabyte", "week", "yard", "year" });
        return Flow.throwError("RangeError", "Invalid key");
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
        if (si == 1) return Collection.make(false, &.{ str("locale"), st[0].read(), str("numberingSystem"), str("latn"), str("style"), str(style_names[si]), str("currency"), st[2].read(), str("currencyDisplay"), str(curr_disp_names[asInt(usize, st[3])]), str("minimumIntegerDigits"), mi, str("minimumFractionDigits"), num(@floatFromInt(mn)), str("maximumFractionDigits"), num(@floatFromInt(mx)), str("useGrouping"), st[4] });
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
        if (!std.math.isFinite(ms) or @abs(ms) > 8.64e15) return Flow.throwError("RangeError", "Invalid time value");
        return formatDateRaw(st[0].asStr().bytes, if (st[1].isStr()) st[1].asStr().bytes else null, if (st[2].isStr()) st[2].asStr().bytes else null, asInt(i32, st[3]), asInt(i32, st[4]), ms);
    }
    fn dateResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        var pack: Pack = .{};
        defer pack.free();
        for ([_]V{ str("locale"), st[0].read(), str("calendar"), str("gregory"), str("numberingSystem"), str("latn"), str("timeZone"), if (st[1].isStr()) st[1].read() else adoptOrEmpty(IcuLoader.defaultTimeZoneUtf8()) }) |v| pack.add(v);
        if (asInt(i32, st[3]) >= 0 and asInt(i32, st[3]) < 4) for ([_]V{ str("dateStyle"), str(date_style_names[@intCast(asInt(i32, st[3]))]) }) |v| pack.add(v);
        if (asInt(i32, st[4]) >= 0 and asInt(i32, st[4]) < 4) for ([_]V{ str("timeStyle"), str(date_style_names[@intCast(asInt(i32, st[4]))]) }) |v| pack.add(v);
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
    fn pluralSelectThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        const n = NumberBuiltin.toNumber(Builtins.arg(frame.args, 0));
        if (!std.math.isFinite(n)) return str("other");
        var loc_z_buf: [260]u8 = undefined;
        return if (IcuLoader.selectPluralUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z_buf), n, st[1].asNum() != 0)) |out| adoptOrEmpty(out) else str("other");
    }
    fn pluralResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        return Collection.make(false, &.{ str("locale"), st[0].read(), str("type"), str(plural_type_names[asInt(usize, st[1])]), str("minimumIntegerDigits"), num(1), str("minimumFractionDigits"), num(0), str("maximumFractionDigits"), num(3) });
    }
    fn newPluralRules(args: []const V) V {
        defer Builtins.release(args);
        const cfg = parseTwoOpts(args, "type", &plural_type_names, 0, null, &.{}) catch return .undef;
        return makeIntlObj("IntlPluralRules", "select", pluralSelectThunk, 1, pluralResolvedThunk, Collection.make(true, &.{ adoptOrEmpty(cfg.loc), num(@floatFromInt(cfg.a)) }));
    }
    fn segmentsContainingThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const raw = Builtins.integer(Builtins.arg(frame.args, 0));
        if (!std.math.isFinite(raw) or raw < 0 or raw >= frame.env[1].asNum()) return .undef;
        const items = frame.env[0].asCol().items;
        if (items.len == 0 or items[0].asCol().items[3].asNum() > raw) return .undef;
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (items[mid].asCol().items[3].asNum() <= raw) lo = mid else hi = mid;
        }
        const src = items[lo].asCol().items;
        if (src.len == 8) return Collection.make(false, &.{ str("segment"), src[1].read(), str("index"), src[3], str("input"), src[5].read(), str("isWordLike"), src[7] });
        return Collection.make(false, &.{ str("segment"), src[1].read(), str("index"), src[3], str("input"), src[5].read() });
    }
    fn segmenterSegmentThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        var buf: [64]u8 = undefined;
        const text = textOrThrow(Builtins.arg(frame.args, 0), &buf) catch return .undef;
        const gran = asInt(u8, st[1]);
        var loc_z_buf: [260]u8 = undefined;
        const segs = IcuLoader.segmentUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z_buf), text, gran) orelse return Flow.throwError("Error", "ICU segmentation failed");
        defer allocator.free(segs);
        const input_v = RtHelpers.makeStr(text);
        defer input_v.drop();
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (segs) |sg| {
            const piece = RtHelpers.makeStr(text[sg.utf8_start..sg.utf8_end]);
            const item = if (gran == 1) Collection.make(false, &.{ str("segment"), piece, str("index"), num(@floatFromInt(sg.start_u16)), str("input"), input_v.read(), str("isWordLike"), boolean(sg.is_word_like) }) else Collection.make(false, &.{ str("segment"), piece, str("index"), num(@floatFromInt(sg.start_u16)), str("input"), input_v.read() });
            out.append(allocator, item) catch @panic("out of memory");
        }
        const total_u16: usize = if (segs.len > 0) segs[segs.len - 1].end_u16 else 0;
        const items_arr = Collection.make(true, out.items);
        defer items_arr.drop();
        const cont_fn = Callable.make(segmentsContainingThunk, 1, 0, &.{ items_arr.read(), num(@floatFromInt(total_u16)) });
        if (comptime feat.symbol) {
            return Collection.make(false, &.{ str("\x00tag"), str("IntlSegments"), str("containing"), cont_fn, SymbolRuntime.makeWellKnown(SymbolRuntime.ITERATOR_ID, "Symbol.iterator"), Callable.make(struct {
                fn f(fr: Frame) V {
                    defer Builtins.release(fr.args);
                    return Collection.makeIterator(fr.env[0].asCol(), .values);
                }
            }.f, 0, 0, &.{items_arr.read()}) });
        }
        return Collection.make(false, &.{ str("\x00tag"), str("IntlSegments"), str("containing"), cont_fn });
    }
    fn segmenterResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        return Collection.make(false, &.{ str("locale"), st[0].read(), str("granularity"), str(gran_names[asInt(usize, st[1])]) });
    }
    fn newSegmenter(args: []const V) V {
        defer Builtins.release(args);
        const cfg = parseTwoOpts(args, "granularity", &gran_names, 0, null, &.{}) catch return .undef;
        return makeIntlObj("IntlSegmenter", "segment", segmenterSegmentThunk, 1, segmenterResolvedThunk, Collection.make(true, &.{ adoptOrEmpty(cfg.loc), num(@floatFromInt(cfg.a)) }));
    }
    fn rtfFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        const val = NumberBuiltin.toNumber(Builtins.arg(frame.args, 0));
        if (!std.math.isFinite(val)) return Flow.throwError("RangeError", "Invalid value");
        var buf: [64]u8 = undefined;
        const us = textOrThrow(Builtins.arg(frame.args, 1), &buf) catch return .undef;
        var uid: i32 = -1;
        inline for (rtf_units, 0..) |nm, i| if (eq(u8, us, nm) or (us.len == nm.len + 1 and us[nm.len] == 's' and eq(u8, us[0..nm.len], nm))) {
            uid = @intCast(i);
        };
        if (uid < 0) return Flow.throwError("RangeError", "Invalid unit argument");
        var loc_z: [260]u8 = undefined;
        if (IcuLoader.formatRelativeTimeUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z), val, uid, asInt(i32, st[2]), st[1].asNum() == 0)) |out| return adoptOrEmpty(out);
        var fbuf: [128]u8 = undefined;
        const un = rtf_units[@intCast(uid)];
        const out = if (val < 0) std.fmt.bufPrint(&fbuf, "{d} {s}{s} ago", .{ -val, un, if (-val == 1) "" else "s" }) else std.fmt.bufPrint(&fbuf, "in {d} {s}{s}", .{ val, un, if (val == 1) "" else "s" });
        return RtHelpers.makeStr(out catch un);
    }
    fn parseTwoOpts(args: []const V, k1: []const u8, comptime v1: []const []const u8, d1: u8, k2: ?[]const u8, comptime v2: []const []const u8) Err!struct { loc: []u8, a: u8, b: u8 } {
        const loc = try resolveLocale(Builtins.arg(args, 0));
        errdefer allocator.free(loc);
        const opts = try checkOptionsObj(Builtins.arg(args, 1));
        const a = try optEnum(opts, k1, v1, d1);
        const b = if (k2) |k| try optEnum(opts, k, v2, 0) else 0;
        return .{ .loc = loc, .a = a, .b = b };
    }
    fn newRelativeTimeFormat(args: []const V) V {
        defer Builtins.release(args);
        const p = parseTwoOpts(args, "numeric", &rtf_num_names, 0, "style", &rtf_style_names) catch return .undef;
        return makeIntlObj("IntlRelativeTimeFormat", "format", rtfFormatThunk, 2, struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);
                const st = fr.env[0].asCol().items;
                return Collection.make(false, &.{ str("locale"), st[0].read(), str("style"), str(rtf_style_names[asInt(usize, st[2])]), str("numeric"), str(rtf_num_names[asInt(usize, st[1])]), str("numberingSystem"), str("latn") });
            }
        }.f, Collection.make(true, &.{ adoptOrEmpty(p.loc), num(@floatFromInt(p.a)), num(@floatFromInt(p.b)) }));
    }
    fn listFormatImpl(frame: Frame, to_parts: bool) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        var items: std.ArrayList([]const u8) = .empty;
        defer items.deinit(allocator);
        const arg = Builtins.arg(frame.args, 0);
        if (!arg.isUndef()) {
            if (!arg.isCol() or arg.asCol().kind != .array) return Flow.throwError("TypeError", "List must be array");
            for (arg.asCol().items) |it| {
                if (!it.isStr()) return Flow.throwError("TypeError", "List elements must be strings");
                items.append(allocator, it.asStr().bytes) catch @panic("out of memory");
            }
        }
        var loc_z: [260]u8 = undefined;
        const out = IcuLoader.formatListUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z), items.items, asInt(i32, st[1]), asInt(i32, st[2])) orelse blk: {
            var fb: std.ArrayList(u8) = .empty;
            for (items.items, 0..) |it, i| {
                if (i > 0) fb.appendSlice(allocator, ", ") catch @panic("out of memory");
                fb.appendSlice(allocator, it) catch @panic("out of memory");
            }
            break :blk fb.toOwnedSlice(allocator) catch @panic("out of memory");
        };
        if (!to_parts) return adoptOrEmpty(out);
        defer allocator.free(out);
        var parts: std.ArrayList(V) = .empty;
        defer parts.deinit(allocator);
        var pos: usize = 0;
        for (items.items) |it| {
            const idx = std.mem.indexOfPos(u8, out, pos, it) orelse continue;
            if (idx > pos) parts.append(allocator, Collection.make(false, &.{ str("type"), str("literal"), str("value"), RtHelpers.makeStr(out[pos..idx]) })) catch @panic("out of memory");
            parts.append(allocator, Collection.make(false, &.{ str("type"), str("element"), str("value"), RtHelpers.makeStr(it) })) catch @panic("out of memory");
            pos = idx + it.len;
        }
        if (pos < out.len) parts.append(allocator, Collection.make(false, &.{ str("type"), str("literal"), str("value"), RtHelpers.makeStr(out[pos..]) })) catch @panic("out of memory");
        return Collection.make(true, parts.items);
    }
    fn newListFormat(args: []const V) V {
        defer Builtins.release(args);
        const p = parseTwoOpts(args, "type", &list_type_names, 0, "style", &rtf_style_names) catch return .undef;
        const st = Collection.make(true, &.{ adoptOrEmpty(p.loc), num(@floatFromInt(p.a)), num(@floatFromInt(p.b)) });
        defer st.drop();
        return Collection.make(false, &.{ str("\x00tag"), str("IntlListFormat"), str("format"), Callable.make(struct {
            fn f(fr: Frame) V {
                return listFormatImpl(fr, false);
            }
        }.f, 1, 0, &.{st.read()}), str("formatToParts"), Callable.make(struct {
            fn f(fr: Frame) V {
                return listFormatImpl(fr, true);
            }
        }.f, 1, 0, &.{st.read()}), str("resolvedOptions"), Callable.make(struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);
                const cf = fr.env[0].asCol().items;
                return Collection.make(false, &.{ str("locale"), cf[0].read(), str("type"), str(list_type_names[asInt(usize, cf[1])]), str("style"), str(rtf_style_names[asInt(usize, cf[2])]) });
            }
        }.f, 0, 0, &.{st.read()}) });
    }
    fn dnOfThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol().items;
        var buf: [64]u8 = undefined;
        const code = textOrThrow(Builtins.arg(frame.args, 0), &buf) catch return .undef;
        var loc_z: [260]u8 = undefined;
        return if (IcuLoader.displayNameUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z), code, asInt(u8, st[1]))) |out| adoptOrEmpty(out) else RtHelpers.makeStr(code);
    }
    fn newDisplayNames(args: []const V) V {
        defer Builtins.release(args);
        const p = parseTwoOpts(args, "type", &dn_type_names, 255, null, &.{}) catch return .undef;
        if (p.a == 255) {
            allocator.free(p.loc);
            return Flow.throwError("TypeError", "Option type is required");
        }
        return makeIntlObj("IntlDisplayNames", "of", dnOfThunk, 1, struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);
                const st = fr.env[0].asCol().items;
                return Collection.make(false, &.{ str("locale"), st[0].read(), str("style"), str("long"), str("type"), str(dn_type_names[asInt(usize, st[1])]), str("fallback"), str("code") });
            }
        }.f, Collection.make(true, &.{ adoptOrEmpty(p.loc), num(@floatFromInt(p.a)) }));
    }
};
