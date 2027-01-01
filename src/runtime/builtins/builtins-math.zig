// Builtins math, indexing, array check, and core extra call dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Builtins = _zls.Builtins;
const BuiltinsMathCall = _zls.BuiltinsMathCall;
const DisposableStackOps = _zls.DisposableStackOps;
const ErrorExtra = _zls.ErrorExtra;
const Es2025Disposable = _zls.Es2025Disposable;
const Es2025Extra = _zls.Es2025Extra;
const IteratorHelpers = _zls.IteratorHelpers;
const LegacyGlobals = _zls.LegacyGlobals;
const NavigatorOps = _zls.NavigatorOps;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const ObjectProtoOps = _zls.ObjectProtoOps;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const boolean = _zls.boolean;
const log = _zls.log;
const num = _zls.num;
// @jex-zls:end
pub const BuiltinsMath = struct {
    const array = Builtins.array;
    const col_methods = Builtins.col_methods;
    const hasArrayMethod = Builtins.hasArrayMethod;
    const hasBytesMethod = Builtins.hasBytesMethod;
    const hasDateMethod = Builtins.hasDateMethod;
    const inList = Builtins.inList;
    const iter_helpers = Builtins.iter_helpers;
    const regexCall = Builtins.regexCall;
    const arg = Builtins.arg;
    const eq = Builtins.eq;
    const inf = Builtins.inf;
    const nan = Builtins.nan;
    const release = Builtins.release;

    fn math(comptime name: []const u8, args: []const V) V {
        defer release(args);

        if (comptime eq(u8, name, "min") or eq(u8, name, "max")) {
            const min = comptime eq(u8, name, "min");
            var best: f64 = if (min) inf else -inf;
            for (args) |v| {
                const x = v.numeric();
                if (std.math.isNan(x)) return num(nan);
                const is_better = if (min) x < best else x > best;
                const zero_tie = x == 0 and best == 0 and std.math.signbit(x) == min;
                if (is_better or zero_tie) best = x;
            }

            return num(best);
        }

        const x = arg(args, 0).numeric();
        if (comptime eq(u8, name, "abs")) return num(@abs(x));
        if (comptime eq(u8, name, "ceil")) return num(@ceil(x));
        if (comptime eq(u8, name, "floor")) return num(@floor(x));
        if (comptime eq(u8, name, "trunc")) return num(@trunc(x));
        if (comptime eq(u8, name, "round")) {
            if (x >= -0.5 and x < 0) return num(-0.0);
            const low = @floor(x);
            return num(if (x - low >= 0.5) low + 1 else low);
        }

        if (comptime eq(u8, name, "sign")) {
            return num(if (x > 0)
                1
            else if (x < 0)
                -1
            else
                x);
        }

        if (comptime eq(u8, name, "sqrt")) return num(@sqrt(x));
        if (comptime eq(u8, name, "pow")) {
            const y = arg(args, 1).numeric();
            if (std.math.isNan(y) or (@abs(x) == 1 and std.math.isInf(y))) return num(nan);
            return num(std.math.pow(f64, x, y));
        }

        if (comptime eq(u8, name, "sin")) return num(@sin(x));
        if (comptime eq(u8, name, "cos")) return num(@cos(x));
        if (comptime eq(u8, name, "exp")) return num(@exp(x));
        if (comptime eq(u8, name, "log")) return num(@log(x));
        if (comptime eq(u8, name, "log2")) return num(@log2(x));
        if (comptime eq(u8, name, "log10")) return num(@log10(x));
        return NumberBuiltin.mathExtra(name, args);
    }

    fn integer(v: V) f64 {
        const n = v.numeric();
        return if (std.math.isNan(n))
            0
        else
            @trunc(n);
    }

    fn position(v: V, len: usize, fallback: usize, relative: bool) usize {
        if (v.isUndef()) return fallback;
        const limit: f64 = @floatFromInt(len);
        var n = integer(v);
        if (relative and n < 0) n += limit;
        if (n <= 0) return 0;
        if (n >= limit) return len;
        return @intFromFloat(n);
    }

    fn at(v: V, len: usize) ?usize {
        const n = integer(v);
        const limit: f64 = @floatFromInt(len);
        if (n < -limit or n >= limit) return null;
        return @intFromFloat(if (n < 0) n + limit else n);
    }

    fn isArray(args: []const V) V {
        defer release(args);

        const v = arg(args, 0);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(v)) {
                return ProxyOps.isArray(v);
            }
        }

        return boolean(v.isCol() and v.asCol().kind == .array);
    }

    fn callCoreExtra(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.obj_extra) {
            inline for (.{
                "Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError", "URIError", "EvalError",
            }) |en| {
                if (comptime eq(u8, name, "error_new_" ++ en)) {
                    return ErrorExtra.makeSpecificError(en, args);
                }
            }

            if (comptime eq(u8, name, "error_new_AggregateError")) {
                return ErrorExtra.makeAggregateError(args);
            }

            inline for (.{
                .{ "error_new_SuppressedError", "makeSuppressedError" },
                .{ "error_isError", "isError" },
                .{ "object_defineProperties", "defineProperties" },
                .{ "object_getOwnPropertyDescriptors", "getOwnPropertyDescriptors" },
                .{ "object_call", "objectCall" },
            }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(Es2025Extra, p[1])(args);
            }

            inline for (.{
                "create",
                "defineProperty",
                "getOwnPropertyNames",
                "getOwnPropertyDescriptor",
                "getPrototypeOf",
                "setPrototypeOf",
                "freeze",
                "isFrozen",
                "seal",
                "isSealed",
                "preventExtensions",
                "isExtensible",
                "groupBy",
            }) |fn_n| {
                if (comptime eq(u8, name, "object_" ++ fn_n)) {
                    return @field(ObjectExtra, fn_n)(args);
                }
            }

            if (comptime feat.obj_core and eq(u8, name, "dispose_check")) {
                const is_a = arg(args, 1).truthy();
                const val = arg(args, 0).read();
                release(args);
                return Es2025Disposable.checkDisposable(val, is_a);
            }

            if (comptime feat.obj_core and eq(u8, name, "dispose_sync")) {
                defer release(args);

                Es2025Disposable.disposeSync(arg(args, 0));
                return .undef;
            }

            if (comptime feat.obj_core and eq(u8, name, "dispose_async")) {
                defer release(args);

                return Es2025Disposable.disposeAsync(arg(args, 0));
            }

            if (comptime feat.obj_core and eq(u8, name, "dispose_suppressed")) {
                const e1 = arg(args, 0).read();
                const e2 = arg(args, 1).read();
                release(args);
                return Es2025Disposable.combineSuppressed(e1, e2);
            }

            if (comptime eq(u8, name, "dstack_new")) {
                return DisposableStackOps.createSync(args);
            }

            if (comptime eq(u8, name, "adstack_new")) {
                return DisposableStackOps.createAsync(args);
            }

            if (comptime eq(u8, name, "iter_from")) return IteratorHelpers.from(args);
            if (comptime std.mem.startsWith(u8, name, "reflect_")) {
                return ReflectOps.call(name[8..], args);
            }

            if (comptime eq(u8, name, "objproto_toString_call")) {
                return ObjectProtoOps.toStringCall(args);
            }

            if (comptime eq(u8, name, "objproto_hasOwn_call")) {
                return ObjectProtoOps.hasOwnCall(args);
            }

            if (comptime eq(u8, name, "global_escape")) return LegacyGlobals.escape(args);
            if (comptime eq(u8, name, "global_unescape")) return LegacyGlobals.unescape(args);
            if (comptime std.mem.startsWith(u8, name, "nav_")) {
                return NavigatorOps.getProperty(name[4..], args);
            }

            if (comptime eq(u8, name, "map_groupBy")) return SetExtra.mapGroupBy(args);
            if (comptime eq(u8, name, "regex_escape")) return RegexEscape.escape(args);
        }

        if (comptime feat.proxy) {
            if (comptime eq(u8, name, "proxy_new")) return ProxyOps.newProxy(args);
            if (comptime eq(u8, name, "proxy_revocable")) return ProxyOps.revocable(args);
        }

        if (comptime feat.weak) {
            if (comptime eq(u8, name, "weakmap_new")) return WeakCollections.weakMapNew(args);
            if (comptime eq(u8, name, "weakset_new")) return WeakCollections.weakSetNew(args);
            if (comptime eq(u8, name, "weakref_new")) return WeakCollections.weakRefNew(args);
            if (comptime eq(u8, name, "finalization_registry_new")) {
                return WeakCollections.finalizationRegistryNew(args);
            }
        }

        if (comptime feat.bigint) {
            inline for (.{
                .{ "global_BigInt", "call" },
                .{ "bigint_asIntN", "asIntN" },
                .{ "bigint_asUintN", "asUintN" },
                .{ "process_hrtime_bigint", "hrtimeBigInt" },
            }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(BigIntBuiltin, p[1])(args);
            }
        }

        if (comptime feat.symbol) {
            inline for (.{
                .{ "global_Symbol", "call" },
                .{ "symbol_for", "forKey" },
                .{ "symbol_keyFor", "keyFor" },
                .{ "object_getOwnPropertySymbols", "getOwnPropertySymbols" },
            }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(SymbolRuntime, p[1])(args);
            }

            inline for (.{
                .{ "iterator", SymbolRuntime.ITERATOR_ID, "Symbol.iterator" },
                .{ "asyncIterator", SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator" },
                .{ "toStringTag", SymbolRuntime.TO_STRING_TAG_ID, "Symbol.toStringTag" },
                .{ "dispose", SymbolRuntime.DISPOSE_ID, "Symbol.dispose" },
                .{ "asyncDispose", SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose" },
                .{ "hasInstance", SymbolRuntime.HAS_INSTANCE_ID, "Symbol.hasInstance" },
                .{ "species", SymbolRuntime.SPECIES_ID, "Symbol.species" },
                .{ "toPrimitive", SymbolRuntime.TO_PRIMITIVE_ID, "Symbol.toPrimitive" },
            }) |wk| {
                if (comptime eq(u8, name, "symbol_wk_" ++ wk[0])) {
                    release(args);
                    return SymbolRuntime.makeWellKnown(wk[1], wk[2]);
                }
            }
        }

        return null;
    }

    const call = BuiltinsMathCall.call;
    const dispatchCollectionMethod = BuiltinsMathCall.dispatchCollectionMethod;
};
