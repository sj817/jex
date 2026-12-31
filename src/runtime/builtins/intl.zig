// Native ECMA-402 Intl built-ins and locale-aware prototype methods backed by IcuLoader.
// Formatters store immutable parsed config values; ICU handles are opened and closed per call.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IcuLoader = _zls.IcuLoader;
const IntlLocale = _zls.IntlLocale;
const IntlNumberDate = _zls.IntlNumberDate;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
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

    const NumCfg = struct {
        locale: []u8,
        style_idx: u8,
        currency: [3]u8,
        has_curr: bool,
        disp_idx: u8,
        use_grouping: bool,
        min_int: ?i32,
        min_frac: ?i32,
        max_frac: ?i32,
    };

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

    const ColCfg = struct {
        locale: []u8,
        usage_idx: u8,
        sens_idx: u8,
        ignore_punct: bool,
        numeric: bool,
        case_first_idx: u8,
    };

    fn makeIntlObj(comptime tag: []const u8, comptime mname: []const u8, mfn: *const fn (Frame) V, arity: usize, rfn: *const fn (Frame) V, st: V) V {
        defer st.drop();

        return Collection.make(false, &.{ str("\x00tag"), str(tag), str(mname), Callable.make(mfn, arity, 0, &.{st.read()}), str("resolvedOptions"), Callable.make(rfn, 0, 0, &.{st.read()}) });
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
        if (items.len == 0) return .undef;
        const idx_slot: usize = if (items[0].asCol().isDense()) 1 else 3;
        if (items[0].asCol().items[idx_slot].asNum() > raw) return .undef;
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (items[mid].asCol().items[idx_slot].asNum() <= raw) lo = mid else hi = mid;
        }

        const c = items[lo].asCol();
        const src = c.items;
        if (c.isDense()) {
            if (src.len == 4) {
                return Collection.make(false, &.{ str("segment"), src[0].read(), str("index"), src[1], str("input"), src[2].read(), str("isWordLike"), src[3] });
            }
            return Collection.make(false, &.{ str("segment"), src[0].read(), str("index"), src[1], str("input"), src[2].read() });
        }
        if (src.len == 8) {
            return Collection.make(false, &.{ str("segment"), src[1].read(), str("index"), src[3], str("input"), src[5].read(), str("isWordLike"), src[7] });
        }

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
        if (IcuLoader.formatRelativeTimeUtf8(toLocaleZ(st[0].asStr().bytes, &loc_z), val, uid, asInt(i32, st[2]), st[1].asNum() == 0)) |out| {
            return adoptOrEmpty(out);
        }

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
            if (!arg.isCol() or arg.asCol().kind != .array) {
                return Flow.throwError("TypeError", "List must be array");
            }

            for (arg.asCol().items) |it| {
                if (!it.isStr()) {
                    return Flow.throwError("TypeError", "List elements must be strings");
                }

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
            if (idx > pos) {
                parts.append(allocator, Collection.make(false, &.{ str("type"), str("literal"), str("value"), RtHelpers.makeStr(out[pos..idx]) })) catch @panic("out of memory");
            }

            parts.append(allocator, Collection.make(false, &.{ str("type"), str("element"), str("value"), RtHelpers.makeStr(it) })) catch @panic("out of memory");
            pos = idx + it.len;
        }

        if (pos < out.len) {
            parts.append(allocator, Collection.make(false, &.{ str("type"), str("literal"), str("value"), RtHelpers.makeStr(out[pos..]) })) catch @panic("out of memory");
        }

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

    const adoptOrEmpty = IntlLocale.adoptOrEmpty;
    const appendSkeletonParts = IntlNumberDate.appendSkeletonParts;
    const asInt = IntlLocale.asInt;
    const canonicalizeLocaleList = IntlLocale.canonicalizeLocaleList;
    const checkOptionsObj = IntlLocale.checkOptionsObj;
    const collatorCompareThunk = IntlNumberDate.collatorCompareThunk;
    const collatorResolvedThunk = IntlNumberDate.collatorResolvedThunk;
    const currencyDefaultDigits = IntlLocale.currencyDefaultDigits;
    const dateFormatThunk = IntlNumberDate.dateFormatThunk;
    const dateResolvedThunk = IntlNumberDate.dateResolvedThunk;
    const dateToLocaleString = IntlNumberDate.dateToLocaleString;
    const formatDateRaw = IntlNumberDate.formatDateRaw;
    const getCanonicalLocales = IntlLocale.getCanonicalLocales;
    const newCollator = IntlNumberDate.newCollator;
    const newDateTimeFormat = IntlNumberDate.newDateTimeFormat;
    const newNumberFormat = IntlNumberDate.newNumberFormat;
    const numFormatThunk = IntlNumberDate.numFormatThunk;
    const numResolvedThunk = IntlNumberDate.numResolvedThunk;
    const numberToLocaleString = IntlNumberDate.numberToLocaleString;
    const optBool = IntlLocale.optBool;
    const optEnum = IntlLocale.optEnum;
    const optIntRange = IntlLocale.optIntRange;
    const optText = IntlLocale.optText;
    const parseColCfg = IntlNumberDate.parseColCfg;
    const parseDateCfg = IntlNumberDate.parseDateCfg;
    const parseNumCfg = IntlNumberDate.parseNumCfg;
    const resolveLocale = IntlLocale.resolveLocale;
    const strArrayV = IntlLocale.strArrayV;
    const stringLocaleCompare = IntlLocale.stringLocaleCompare;
    const stringNormalize = IntlLocale.stringNormalize;
    const supportedValuesOf = IntlLocale.supportedValuesOf;
    const textOrThrow = IntlLocale.textOrThrow;
    const throwErr = IntlLocale.throwErr;
    const toLocaleZ = IntlLocale.toLocaleZ;
};
