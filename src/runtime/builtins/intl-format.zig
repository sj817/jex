// Intl RelativeTimeFormat, ListFormat, and DisplayNames.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IcuLoader = _zls.IcuLoader;
const IntlBuiltin = _zls.IntlBuiltin;
const IntlLocale = _zls.IntlLocale;
const IntlNumberDate = _zls.IntlNumberDate;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const IntlFormat = struct {
    const eq = std.mem.eql;
    const rtf_style_names = IntlBuiltin.rtf_style_names;
    const makeIntlObj = IntlBuiltin.makeIntlObj;
    const Err = IntlBuiltin.Err;
    const rtf_units = IntlBuiltin.rtf_units;
    const rtf_num_names = IntlBuiltin.rtf_num_names;
    const list_type_names = IntlBuiltin.list_type_names;
    const dn_type_names = IntlBuiltin.dn_type_names;
    fn rtfFormatThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        const val = NumberBuiltin.toNumber(Builtins.arg(frame.args, 0));
        if (!std.math.isFinite(val)) return Flow.throwError("RangeError", "Invalid value");
        var buf: [64]u8 = undefined;
        const us = textOrThrow(Builtins.arg(frame.args, 1), &buf) catch return .undef;
        var uid: i32 = -1;
        inline for (rtf_units, 0..) |nm, i|
            if (eq(u8, us, nm) or (us.len == nm.len + 1 and us[nm.len] == 's' and eq(
                u8,
                us[0..nm.len],
                nm,
            ))) {
                uid = @intCast(i);
            };
        if (uid < 0) return Flow.throwError("RangeError", "Invalid unit argument");
        var loc_z: [260]u8 = undefined;
        if (IcuLoader.formatRelativeTimeUtf8(
            toLocaleZ(st[0].asStr().bytes, &loc_z),
            val,
            uid,
            asInt(i32, st[2]),
            st[1].asNum() == 0,
        )) |out| {
            return adoptOrEmpty(out);
        }

        var fbuf: [128]u8 = undefined;
        const un = rtf_units[@intCast(uid)];
        const out = if (val < 0)
            std.fmt.bufPrint(&fbuf, "{d} {s}{s} ago", .{ -val, un, if (-val == 1)
                ""
            else
                "s" })
        else
            std.fmt.bufPrint(&fbuf, "in {d} {s}{s}", .{ val, un, if (val == 1)
                ""
            else
                "s" });
        return RtHelpers.makeStr(out catch un);
    }

    fn parseTwoOpts(
        args: []const V,
        k1: []const u8,
        comptime v1: []const []const u8,
        d1: u8,
        k2: ?[]const u8,
        comptime v2: []const []const u8,
    ) Err!struct { loc: []u8, a: u8, b: u8 } {
        const loc = try resolveLocale(Builtins.arg(args, 0));
        errdefer allocator.free(loc);

        const opts = try checkOptionsObj(Builtins.arg(args, 1));
        const a = try optEnum(opts, k1, v1, d1);
        const b = if (k2) |k| try optEnum(opts, k, v2, 0) else 0;
        return .{ .loc = loc, .a = a, .b = b };
    }

    fn newRelativeTimeFormat(args: []const V) V {
        defer Builtins.release(args);

        const p = parseTwoOpts(
            args,
            "numeric",
            &rtf_num_names,
            0,
            "style",
            &rtf_style_names,
        ) catch return .undef;
        return makeIntlObj("IntlRelativeTimeFormat", "format", rtfFormatThunk, 2, struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);

                const st = fr.env[0].asCol().items;
                return Collection.make(
                    false,
                    &.{
                        str("locale"),
                        st[0].read(),
                        str("style"),
                        str(rtf_style_names[
                            asInt(usize, st[2])
                        ]),
                        str("numeric"),
                        str(rtf_num_names[
                            asInt(usize, st[1])
                        ]),
                        str("numberingSystem"),
                        str("latn"),
                    },
                );
            }
        }.f, Collection.make(
            true,
            &.{ adoptOrEmpty(p.loc), num(@floatFromInt(p.a)), num(@floatFromInt(p.b)) },
        ));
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
        const out = IcuLoader.formatListUtf8(
            toLocaleZ(st[0].asStr().bytes, &loc_z),
            items.items,
            asInt(i32, st[1]),
            asInt(i32, st[2]),
        ) orelse blk: {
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
                parts.append(
                    allocator,
                    Collection.make(false, &.{
                        str("type"),
                        str("literal"),
                        str("value"),
                        RtHelpers.makeStr(out[pos..idx]),
                    }),
                ) catch @panic("out of memory");
            }

            parts.append(
                allocator,
                Collection.make(false, &.{
                    str("type"),
                    str("element"),
                    str("value"),
                    RtHelpers.makeStr(it),
                }),
            ) catch @panic("out of memory");
            pos = idx + it.len;
        }

        if (pos < out.len) {
            parts.append(
                allocator,
                Collection.make(false, &.{
                    str("type"),
                    str("literal"),
                    str("value"),
                    RtHelpers.makeStr(out[pos..]),
                }),
            ) catch @panic("out of memory");
        }

        return Collection.make(true, parts.items);
    }

    fn newListFormat(args: []const V) V {
        defer Builtins.release(args);

        const p = parseTwoOpts(
            args,
            "type",
            &list_type_names,
            0,
            "style",
            &rtf_style_names,
        ) catch return .undef;
        const st = Collection.make(
            true,
            &.{ adoptOrEmpty(p.loc), num(@floatFromInt(p.a)), num(@floatFromInt(p.b)) },
        );
        defer st.drop();

        const fmt_fn = Callable.make(struct {
            fn f(fr: Frame) V {
                return listFormatImpl(fr, false);
            }
        }.f, 1, 0, &.{st.read()});
        return Collection.make(false, &.{
            str("\x00tag"),         str("IntlListFormat"), str("format"), fmt_fn, str("formatToParts"),
            Callable.make(struct {
                fn f(fr: Frame) V {
                    return listFormatImpl(fr, true);
                }
            }.f, 1, 0, &.{st.read()}),
            str("resolvedOptions"),
            Callable.make(struct {
                fn f(fr: Frame) V {
                    defer Builtins.release(fr.args);

                    const cf = fr.env[0].asCol().items;
                    return Collection.make(
                        false,
                        &.{
                            str("locale"),
                            cf[0].read(),
                            str("type"),
                            str(list_type_names[
                                asInt(usize, cf[1])
                            ]),
                            str("style"),
                            str(rtf_style_names[
                                asInt(usize, cf[2])
                            ]),
                        },
                    );
                }
            }.f, 0, 0, &.{st.read()}),
        });
    }

    fn dnOfThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol().items;
        var buf: [64]u8 = undefined;
        const code = textOrThrow(Builtins.arg(frame.args, 0), &buf) catch return .undef;
        var loc_z: [260]u8 = undefined;
        return if (IcuLoader.displayNameUtf8(
            toLocaleZ(st[0].asStr().bytes, &loc_z),
            code,
            asInt(u8, st[1]),
        )) |out|
            adoptOrEmpty(out)
        else
            RtHelpers.makeStr(code);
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
                return Collection.make(
                    false,
                    &.{
                        str("locale"),
                        st[0].read(),
                        str("style"),
                        str("long"),
                        str("type"),
                        str(dn_type_names[
                            asInt(usize, st[1])
                        ]),
                        str("fallback"),
                        str("code"),
                    },
                );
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
