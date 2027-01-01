// Intl locale canonicalization, option parsing, and string helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const IcuLoader = _zls.IcuLoader;
const IntlBuiltin = _zls.IntlBuiltin;
const IntlNumberDate = _zls.IntlNumberDate;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const IntlLocale = struct {
    const Err = IntlBuiltin.Err;
    const eq = IntlBuiltin.eq;
    const parseColCfg = IntlNumberDate.parseColCfg;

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

    fn textOrThrow(v: V, buf: *[64]u8) Err![]const u8 {
        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol) {
                return throwErr("TypeError", "Cannot convert a Symbol value to a string");
            }
        }
        return switch (v.view()) {
            .str => |s| s.bytes,
            .undef, .nil, .boolean, .num => Builtins.asText(v, buf),
            .collection => "[object Object]",
            .callable => "[function]",
        };
    }

    fn checkOptionsObj(v: V) Err!?*Collection {
        if (v.isUndef()) return null;
        if (v.isNil()) {
            return throwErr("TypeError", "Cannot convert undefined or null to object");
        }

        return if (v.isCol() and v.asCol().kind == .object)
            v.asCol()
        else
            null;
    }

    fn optText(opts: ?*Collection, key: []const u8, buf: *[64]u8) Err!?[]const u8 {
        const c = opts orelse return null;
        const slot = c.lookup(key) orelse return null;
        return if (slot.*.isUndef())
            null
        else
            try textOrThrow(slot.*, buf);
    }

    fn optBool(opts: ?*Collection, key: []const u8) ?bool {
        const c = opts orelse return null;
        const slot = c.lookup(key) orelse return null;
        return if (slot.*.isUndef())
            null
        else
            slot.truthy();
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
        if (locales_arg.isNil()) {
            return throwErr("TypeError", "Cannot convert undefined or null to object");
        }

        if (locales_arg.isStr()) {
            const c = IcuLoader.canonicalizeLocaleUtf8(locales_arg.asStr().bytes) orelse
                return throwErr("RangeError", "Incorrect locale information provided");
            out.append(allocator, adoptOrEmpty(c)) catch @panic("out of memory");
            return out;
        }

        if (locales_arg.isCol() and locales_arg.asCol().kind == .array) {
            for (locales_arg.asCol().items) |item| {
                if (!item.isStr()) {
                    return throwErr("TypeError", "Language ID should be string or object");
                }

                const canon = IcuLoader.canonicalizeLocaleUtf8(item.asStr().bytes) orelse
                    return throwErr("RangeError", "Incorrect locale information provided");
                var dup = false;
                for (out.items) |prev| if (eq(u8, prev.asStr().bytes, canon)) {
                    dup = true;
                    break;
                };
                if (dup) {
                    allocator.free(canon);
                } else {
                    out.append(allocator, adoptOrEmpty(canon)) catch @panic("out of memory");
                }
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

        if (list.items.len > 0) {
            return allocator.dupe(u8, list.items[0].asStr().bytes) catch @panic("out of memory");
        }

        return IcuLoader.defaultLocaleUtf8();
    }

    fn currencyDefaultDigits(code: []const u8) i32 {
        inline for (.{
            "BIF",
            "CLP",
            "DJF",
            "GNF",
            "ISK",
            "JPY",
            "KMF",
            "KRW",
            "PYG",
            "RWF",
            "UGX",
            "VND",
            "VUV",
            "XAF",
            "XOF",
            "XPF",
        }) |z| if (eq(u8, code, z)) return 0;
        inline for (.{ "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND" }) |t| if (eq(u8, code, t)) return 3;
        return 2;
    }

    pub fn stringNormalize(base: V, args: []const V) V {
        const form_arg = Builtins.arg(args, 0);
        var buf: [64]u8 = undefined;
        const form: IcuLoader.NormForm = if (form_arg.isUndef()) .nfc else blk: {
            const s = textOrThrow(form_arg, &buf) catch return .undef;
            inline for (.{
                .{ "NFC", .nfc }, .{ "NFD", .nfd }, .{ "NFKC", .nfkc }, .{ "NFKD", .nfkd },
            }) |p| if (eq(u8, s, p[0])) break :blk p[1];
            return Flow.throwError(
                "RangeError",
                "The normalization form should be one of NFC, NFD, NFKC, NFKD.",
            );
        };
        const bytes = base.asStr().bytes;
        if (bytes.len == 0) return str("");
        var all_ascii = true;
        for (bytes) |b| if (b >= 0x80) {
            all_ascii = false;
            break;
        };
        if (all_ascii) return base.read();
        return if (IcuLoader.normalizeUtf8(form, bytes)) |out|
            adoptOrEmpty(out)
        else
            base.read();
    }

    pub fn stringLocaleCompare(base: V, args: []const V) V {
        var buf: [64]u8 = undefined;
        const other = textOrThrow(Builtins.arg(args, 0), &buf) catch return .undef;
        const cfg = parseColCfg(Builtins.arg(args, 1), Builtins.arg(args, 2)) catch return .undef;
        defer allocator.free(cfg.locale);

        var loc_z_buf: [260]u8 = undefined;
        return num(@floatFromInt(IcuLoader.strcollFullUtf8(
            toLocaleZ(cfg.locale, &loc_z_buf),
            base.asStr().bytes,
            other,
            cfg.sens_idx,
            cfg.numeric,
            cfg.ignore_punct,
            cfg.case_first_idx,
        )));
    }

    pub fn getCanonicalLocales(args: []const V) V {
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

    pub fn supportedValuesOf(args: []const V) V {
        defer Builtins.release(args);

        var buf: [64]u8 = undefined;
        const key = textOrThrow(Builtins.arg(args, 0), &buf) catch return .undef;
        if (eq(u8, key, "calendar")) {
            return strArrayV(&.{
                "buddhist",
                "chinese",
                "coptic",
                "dangi",
                "ethioaa",
                "ethiopic",
                "gregory",
                "hebrew",
                "indian",
                "islamic-civil",
                "islamic-tbla",
                "islamic-umalqura",
                "iso8601",
                "japanese",
                "persian",
                "roc",
            });
        }

        if (eq(u8, key, "collation")) {
            return strArrayV(&.{
                "compat",
                "dict",
                "emoji",
                "eor",
                "phonebk",
                "phonetic",
                "pinyin",
                "searchjl",
                "stroke",
                "trad",
                "unihan",
                "zhuyin",
            });
        }

        if (eq(u8, key, "currency")) {
            return strArrayV(&.{
                "AUD",
                "BRL",
                "CAD",
                "CHF",
                "CNY",
                "EUR",
                "GBP",
                "HKD",
                "INR",
                "JPY",
                "KRW",
                "MXN",
                "NOK",
                "NZD",
                "PLN",
                "RUB",
                "SEK",
                "SGD",
                "TRY",
                "TWD",
                "USD",
                "ZAR",
            });
        }

        if (eq(u8, key, "numberingSystem")) {
            return strArrayV(&.{ "arab", "arabext", "beng", "deva", "fullwide", "hanidec", "latn", "thai" });
        }

        if (eq(u8, key, "timeZone")) {
            return strArrayV(&.{
                "Africa/Cairo",
                "Africa/Johannesburg",
                "America/Chicago",
                "America/Denver",
                "America/Los_Angeles",
                "America/New_York",
                "America/Sao_Paulo",
                "America/Toronto",
                "Asia/Dubai",
                "Asia/Hong_Kong",
                "Asia/Kolkata",
                "Asia/Seoul",
                "Asia/Shanghai",
                "Asia/Singapore",
                "Asia/Tokyo",
                "Australia/Sydney",
                "Europe/Berlin",
                "Europe/London",
                "Europe/Moscow",
                "Europe/Paris",
                "Pacific/Auckland",
                "Pacific/Honolulu",
                "UTC",
            });
        }

        if (eq(u8, key, "unit")) {
            return strArrayV(&.{
                "acre",
                "bit",
                "byte",
                "celsius",
                "centimeter",
                "day",
                "degree",
                "fahrenheit",
                "fluid-ounce",
                "foot",
                "gallon",
                "gigabit",
                "gigabyte",
                "gram",
                "hectare",
                "hour",
                "inch",
                "kilobit",
                "kilobyte",
                "kilogram",
                "kilometer",
                "liter",
                "megabit",
                "megabyte",
                "meter",
                "microsecond",
                "mile",
                "mile-scandinavian",
                "milliliter",
                "millimeter",
                "millisecond",
                "minute",
                "month",
                "nanosecond",
                "ounce",
                "percent",
                "petabyte",
                "pound",
                "second",
                "stone",
                "terabit",
                "terabyte",
                "week",
                "yard",
                "year",
            });
        }

        return Flow.throwError("RangeError", "Invalid key");
    }
};
