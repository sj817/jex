// Intl NumberFormat, DateTimeFormat, and Collator thunks.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IcuLoader = _zls.IcuLoader;
const IntlBuiltin = _zls.IntlBuiltin;
const IntlLocale = _zls.IntlLocale;
const IntlNumberDate = _zls.IntlNumberDate;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const IntlNumberDateThunks = struct {
    const curr_disp_names = IntlNumberDate.curr_disp_names;
    const style_names = IntlNumberDate.style_names;
    const case_first_names = IntlNumberDate.case_first_names;
    const currencyDefaultDigits = IntlLocale.currencyDefaultDigits;
    const makeIntlObj = IntlBuiltin.makeIntlObj;
    const date_style_names = IntlNumberDate.date_style_names;
    const toLocaleZ = IntlNumberDate.toLocaleZ;
    const sens_names = IntlNumberDate.sens_names;
    const formatNumRaw = IntlBuiltin.formatNumRaw;
    const asInt = IntlNumberDate.asInt;
    const parseNumCfg = IntlNumberDate.parseNumCfg;
    const formatDateRaw = IntlNumberDate.formatDateRaw;
    const adoptOrEmpty = IntlNumberDate.adoptOrEmpty;
    const parseDateCfg = IntlNumberDate.parseDateCfg;
    const textOrThrow = IntlNumberDate.textOrThrow;
    const usage_names = IntlNumberDate.usage_names;
    const parseColCfg = IntlNumberDate.parseColCfg;
    fn numFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const curr: ?[]const u8 = if (st[2].isStr() and st[2].asStr().bytes.len == 3)
            st[2].asStr().bytes
        else
            null;
        return formatNumRaw(st[0].asStr().bytes, asInt(
            u8,
            st[1],
        ), curr, asInt(u8, st[3]), st[4].asBool(), if (st[5].isNum())
            asInt(i32, st[5])
        else
            null, if (st[6].isNum())
            asInt(i32, st[6])
        else
            null, if (st[7].isNum())
            asInt(i32, st[7])
        else
            null, NumberBuiltin.toNumber(Builtins.arg(frame.args, 0)));
    }

    fn numResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const si = asInt(usize, st[1]);
        const dmf: i32 = if (si == 1 and st[2].isStr())
            currencyDefaultDigits(st[2].asStr().bytes)
        else
            0;
        const dxf: i32 = if (si == 0)
            3
        else if (si == 1)
            dmf
        else
            0;
        const mn: i32 = if (st[6].isNum())
            asInt(i32, st[6])
        else if (st[7].isNum())
            @min(dmf, asInt(i32, st[7]))
        else
            dmf;
        const mx: i32 = if (st[7].isNum()) asInt(i32, st[7]) else @max(mn, dxf);
        const mi = if (st[5].isNum()) st[5] else num(1);
        if (si == 1) {
            return Collection.make(
                false,
                &.{
                    str("locale"),
                    st[0].read(),
                    str("numberingSystem"),
                    str("latn"),
                    str("style"),
                    str(style_names[si]),
                    str("currency"),
                    st[2].read(),
                    str("currencyDisplay"),
                    str(curr_disp_names[
                        asInt(usize, st[3])
                    ]),
                    str("minimumIntegerDigits"),
                    mi,
                    str("minimumFractionDigits"),
                    num(@floatFromInt(mn)),
                    str("maximumFractionDigits"),
                    num(@floatFromInt(mx)),
                    str("useGrouping"),
                    st[4],
                },
            );
        }

        return Collection.make(
            false,
            &.{
                str("locale"),
                st[0].read(),
                str("numberingSystem"),
                str("latn"),
                str("style"),
                str(style_names[si]),
                str("minimumIntegerDigits"),
                mi,
                str("minimumFractionDigits"),
                num(@floatFromInt(mn)),
                str("maximumFractionDigits"),
                num(@floatFromInt(mx)),
                str("useGrouping"),
                st[4],
            },
        );
    }

    pub fn newNumberFormat(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseNumCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        const curr_v: V = if (cfg.style_idx == 1 and cfg.has_curr)
            RtHelpers.makeStr(&cfg.currency)
        else
            .undef;
        const min_int_v: V = if (cfg.min_int) |v| num(@floatFromInt(v)) else .undef;
        const min_frac_v: V = if (cfg.min_frac) |v|
            num(@floatFromInt(v))
        else
            .undef;
        const max_frac_v: V = if (cfg.max_frac) |v|
            num(@floatFromInt(v))
        else
            .undef;
        const st = Collection.make(true, &.{
            adoptOrEmpty(cfg.locale),
            num(@floatFromInt(cfg.style_idx)),
            curr_v,
            num(@floatFromInt(cfg.disp_idx)),
            boolean(cfg.use_grouping),
            min_int_v,
            min_frac_v,
            max_frac_v,
        });
        return makeIntlObj("IntlNumberFormat", "format", numFormatThunk, 1, numResolvedThunk, st);
    }

    fn dateFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const a0 = Builtins.arg(frame.args, 0);
        const ms: f64 = if (a0.isUndef())
            @floatFromInt(std.Io.Clock.real.now(global_io).toMilliseconds())
        else if (a0.isCol() and a0.asCol().kind == .date)
            a0.asCol().data.time_ms
        else
            NumberBuiltin.toNumber(a0);
        if (!std.math.isFinite(ms) or @abs(ms) > 8.64e15) {
            return Flow.throwError("RangeError", "Invalid time value");
        }

        return formatDateRaw(st[0].asStr().bytes, if (st[1].isStr())
            st[1].asStr().bytes
        else
            null, if (st[2].isStr())
            st[2].asStr().bytes
        else
            null, asInt(i32, st[3]), asInt(i32, st[4]), ms);
    }

    fn dateResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        var pack: Pack = .{};
        defer pack.free();

        const tz_v = if (st[1].isStr())
            st[1].read()
        else
            adoptOrEmpty(IcuLoader.defaultTimeZoneUtf8());
        const base_pairs = [_]V{
            str("locale"),
            st[0].read(),
            str("calendar"),
            str("gregory"),
            str("numberingSystem"),
            str("latn"),
            str("timeZone"),
            tz_v,
        };
        for (base_pairs) |v| pack.add(v);
        if (asInt(i32, st[3]) >= 0 and asInt(i32, st[3]) < 4) {
            for ([_]V{
                str("dateStyle"), str(date_style_names[@intCast(asInt(i32, st[3]))]),
            }) |v| pack.add(v);
        }

        if (asInt(i32, st[4]) >= 0 and asInt(i32, st[4]) < 4) {
            for ([_]V{
                str("timeStyle"), str(date_style_names[@intCast(asInt(i32, st[4]))]),
            }) |v| pack.add(v);
        }

        if (st[5].isBool()) for ([_]V{ str("hour12"), st[5] }) |v| pack.add(v);
        return Collection.make(false, pack.values.items);
    }

    pub fn newDateTimeFormat(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseDateCfg(
            Builtins.arg(args, 0),
            Builtins.arg(args, 1),
            .date_only,
            true,
            true,
        ) catch return .undef;
        const tz_v: V = if (cfg.tz) |t| adoptOrEmpty(t) else .undef;
        const skel_v: V = if (cfg.skeleton) |s| adoptOrEmpty(s) else .undef;
        const h12_v: V = if (cfg.hour12) |b| boolean(b) else .undef;
        const st = Collection.make(true, &.{
            adoptOrEmpty(cfg.locale),
            tz_v,
            skel_v,
            num(@floatFromInt(cfg.date_style)),
            num(@floatFromInt(cfg.time_style)),
            h12_v,
        });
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
        return num(@floatFromInt(IcuLoader.strcollFullUtf8(
            toLocaleZ(st[0].asStr().bytes, &loc_z_buf),
            s1,
            s2,
            asInt(u8, st[2]),
            st[4].asBool(),
            st[3].asBool(),
            asInt(u8, st[5]),
        )));
    }

    fn collatorResolvedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        return Collection.make(
            false,
            &.{
                str("locale"),
                st[0].read(),
                str("usage"),
                str(usage_names[
                    asInt(usize, st[1])
                ]),
                str("sensitivity"),
                str(sens_names[
                    asInt(usize, st[2])
                ]),
                str("ignorePunctuation"),
                st[3],
                str("collation"),
                str("default"),
                str("numeric"),
                st[4],
                str("caseFirst"),
                str(case_first_names[
                    asInt(usize, st[5])
                ]),
            },
        );
    }

    pub fn newCollator(args: []const V) V {
        defer Builtins.release(args);

        const cfg = parseColCfg(Builtins.arg(args, 0), Builtins.arg(args, 1)) catch return .undef;
        const st = Collection.make(
            true,
            &.{
                adoptOrEmpty(cfg.locale),
                num(@floatFromInt(cfg.usage_idx)),
                num(@floatFromInt(cfg.sens_idx)),
                boolean(cfg.ignore_punct),
                boolean(cfg.numeric),
                num(@floatFromInt(cfg.case_first_idx)),
            },
        );
        return makeIntlObj("IntlCollator", "compare", collatorCompareThunk, 2, collatorResolvedThunk, st);
    }
};
