// Builtins math, indexing, array check, and core extra call dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const BufferVarInt = _zls.BufferVarInt;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const DisposableStackOps = _zls.DisposableStackOps;
const ErrorExtra = _zls.ErrorExtra;
const Es2025Disposable = _zls.Es2025Disposable;
const Es2025Extra = _zls.Es2025Extra;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const GeneratorOps = _zls.GeneratorOps;
const IntlBuiltin = _zls.IntlBuiltin;
const IteratorHelpers = _zls.IteratorHelpers;
const JsonBuiltin = _zls.JsonBuiltin;
const LangOps = _zls.LangOps;
const LegacyGlobals = _zls.LegacyGlobals;
const NavigatorOps = _zls.NavigatorOps;
const NodeDispatch = _zls.NodeDispatch;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const ObjectExtra = _zls.ObjectExtra;
const ObjectProtoOps = _zls.ObjectProtoOps;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
const StringExtra = _zls.StringExtra;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const boolean = _zls.boolean;
const fail = _zls.fail;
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
                if ((if (min) x < best else x > best) or
                    (x == 0 and best == 0 and std.math.signbit(x) == min)) best = x;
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
            return num(if (x > 0) 1 else if (x < 0) -1 else x);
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
        return if (std.math.isNan(n)) 0 else @trunc(n);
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
            inline for (.{ "Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError", "URIError", "EvalError" }) |en| {
                if (comptime eq(u8, name, "error_new_" ++ en)) {
                    return ErrorExtra.makeSpecificError(en, args);
                }
            }

            if (comptime eq(u8, name, "error_new_AggregateError")) {
                return ErrorExtra.makeAggregateError(args);
            }

            inline for (.{ .{ "error_new_SuppressedError", "makeSuppressedError" }, .{ "error_isError", "isError" }, .{ "object_defineProperties", "defineProperties" }, .{ "object_getOwnPropertyDescriptors", "getOwnPropertyDescriptors" }, .{ "object_call", "objectCall" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(Es2025Extra, p[1])(args);
            }

            inline for (.{ "create", "defineProperty", "getOwnPropertyNames", "getOwnPropertyDescriptor", "getPrototypeOf", "setPrototypeOf", "freeze", "isFrozen", "seal", "isSealed", "preventExtensions", "isExtensible", "groupBy" }) |fn_n| {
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
            inline for (.{ .{ "global_BigInt", "call" }, .{ "bigint_asIntN", "asIntN" }, .{ "bigint_asUintN", "asUintN" }, .{ "process_hrtime_bigint", "hrtimeBigInt" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(BigIntBuiltin, p[1])(args);
            }
        }

        if (comptime feat.symbol) {
            inline for (.{ .{ "global_Symbol", "call" }, .{ "symbol_for", "forKey" }, .{ "symbol_keyFor", "keyFor" }, .{ "object_getOwnPropertySymbols", "getOwnPropertySymbols" } }) |p| {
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

    fn call(comptime name: []const u8, args: []const V) V {
        if (callCoreExtra(name, args)) |res| return res;
        if (comptime eq(u8, name, "mapNew")) return Collections.mapNew(args);
        if (comptime eq(u8, name, "setNew")) return Collections.setNew(args);
        if (comptime feat.json) {
            inline for (.{ "parse", "stringify", "rawJSON", "isRawJSON" }) |fn_n| {
                if (comptime eq(u8, name, "json_" ++ fn_n)) {
                    return @field(JsonBuiltin, fn_n)(args);
                }
            }
        }

        if (comptime eq(u8, name, "object_keys")) return Objects.objectEnum(.keys, args);
        if (comptime eq(u8, name, "object_values")) return Objects.objectEnum(.values, args);
        if (comptime eq(u8, name, "object_entries")) return Objects.objectEnum(.entries, args);
        inline for (.{ .{ "object_fromEntries", "objectFromEntries" }, .{ "object_assign", "objectAssign" }, .{ "object_hasOwn", "objectHasOwn" }, .{ "object_is", "objectIs" }, .{ "array_from", "arrayFrom" }, .{ "array_of", "arrayOf" }, .{ "array_new", "arrayNew" }, .{ "template_obj", "templateObj" } }) |p| {
            if (comptime eq(u8, name, p[0])) return @field(Objects, p[1])(args);
        }

        if (Objects.protoBuiltin(name, args)) |pv| return pv;
        if (comptime eq(u8, name, "class_def_computed")) return Class.defineComputed(args);
        if (comptime eq(u8, name, "get_callable_member")) {
            return CallableProps.getCallableMember(args);
        }

        if (comptime eq(u8, name, "call_computed")) return CallableProps.callComputed(args);
        inline for (.{
            .{ "global_Function_disabled", "EvalError", "Dynamic code generation is disabled in Jex AOT" },
            .{ "global_addEventListener_stub", "ReferenceError", "addEventListener is not defined" },
        }) |st| if (comptime eq(u8, name, st[0])) {
            release(args);
            return Flow.throwError(st[1], st[2]);
        };
        if (comptime eq(u8, name, "noop_ctor")) {
            release(args);
            return .undef;
        }

        if (comptime eq(u8, name, "string_fromCharCode")) {
            return StringExtra.fromCharCode(args);
        }

        if (comptime eq(u8, name, "string_fromCodePoint")) {
            return StringExtra.fromCodePoint(args);
        }

        if (comptime feat.obj_extra) {
            if (comptime eq(u8, name, "string_raw")) {
                return NumberFmt.stringRaw(args);
            }
        }

        inline for (.{ .{ "global_Number", "numberCall" }, .{ "global_String", "stringCall" }, .{ "global_Boolean", "booleanCall" }, .{ "global_isNaN", "globalIsNaN" }, .{ "global_isFinite", "globalIsFinite" }, .{ "global_parseInt", "parseInt" }, .{ "number_parseInt", "parseInt" }, .{ "global_parseFloat", "parseFloat" }, .{ "number_parseFloat", "parseFloat" }, .{ "number_isNaN", "numberIsNaN" }, .{ "number_isFinite", "numberIsFinite" }, .{ "number_isInteger", "numberIsInteger" }, .{ "number_isSafeInteger", "numberIsSafeInteger" } }) |p| {
            if (comptime eq(u8, name, p[0])) return @field(NumberBuiltin, p[1])(args);
        }

        if (comptime feat.date) {
            inline for (.{ .{ "date_new", "dateNew" }, .{ "date_call", "dateCall" }, .{ "date_now", "dateNow" }, .{ "date_UTC", "dateUtc" }, .{ "date_parse", "dateParse" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(DateBuiltin, p[1])(args);
            }
        }

        if (regexCall(name, args)) |res| return res;
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "array_fromAsync")) {
                return AsyncIterOps.arrayFromAsync(args);
            }

            if (comptime eq(u8, name, "promise_new")) return PromiseBuiltin.newPromise(args);
            inline for (.{ .{ "promise_resolve", "resolve" }, .{ "promise_reject", "reject" }, .{ "promise_try", "tryCall" }, .{ "promise_withResolvers", "withResolvers" }, .{ "promise_all", "all" }, .{ "promise_allSettled", "allSettled" }, .{ "promise_race", "race" }, .{ "promise_any", "any" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(PromiseComb, p[1])(args);
            }

            if (comptime eq(u8, name, "global_queueMicrotask")) {
                return PromiseBuiltin.queueMicrotask(args);
            }

            if (comptime eq(u8, name, "global_setTimeout") or eq(u8, name, "global_setInterval")) {
                return EventLoop.scheduleTimerObj(args, comptime eq(u8, name, "global_setInterval"));
            }

            inline for (.{ .{ "global_clearTimeout", "clearTimer" }, .{ "global_clearInterval", "clearTimer" }, .{ "global_setImmediate", "scheduleImmediateObj" }, .{ "global_clearImmediate", "clearImmediate" }, .{ "perf_now", "performanceNow" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(EventLoop, p[1])(args);
            }
        }

        if (comptime feat.binary) {
            if (comptime eq(u8, name, "uint8_new")) return BufferBuiltin.uint8New(args);
            if (comptime eq(u8, name, "buffer_alloc")) {
                return BufferBuiltin.bufferAlloc(args, true);
            }

            if (comptime eq(u8, name, "buffer_allocUnsafe")) {
                return BufferBuiltin.bufferAlloc(args, false);
            }

            if (comptime eq(u8, name, "buffer_from")) return BufferBuiltin.bufferFrom(args);
            inline for (.{ .{ "uint8_from", "uint8From" }, .{ "uint8_of", "uint8Of" }, .{ "buffer_concat", "bufferConcat" }, .{ "buffer_isBuffer", "isBuffer" }, .{ "buffer_byteLength", "byteLength" }, .{ "buffer_compare", "bufferCompare" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(BufferOps, p[1])(args);
            }

            if (comptime eq(u8, name, "buffer_isEncoding")) {
                return BufferVarInt.isEncoding(args);
            }

            if (comptime eq(u8, name, "buffer_of")) return BufferVarInt.bufOf(args);
            if (comptime eq(u8, name, "buffer_poolSize")) {
                release(args);
                return num(BufferVarInt.pool_size);
            }
        }

        if (comptime feat.lang_ops and eq(u8, name, "forin_keys")) {
            return LangOps.forInKeys(args);
        }

        if (comptime feat.lang_ops and eq(u8, name, "error_ctor_call")) {
            return LangOps.errorCtorCall(args);
        }

        if (NodeDispatch.call(name, args)) |res| return res;
        fail("unknown built-in call");
    }

    fn dispatchCollectionMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.asCol().kind;
        const is_ih = comptime feat.obj_extra and inList(iter_helpers, name);
        if (comptime hasArrayMethod(name)) {
            if (k == .array) {
                return array(name, base, base.asCol(), args);
            }
        }

        if (comptime hasBytesMethod(name)) {
            if (k == .bytes) {
                return BufferOps.method(name, base, args);
            }
        }

        if (comptime hasDateMethod(name)) {
            if (k == .date) {
                if (comptime feat.intl and eq(u8, name, "toLocaleString")) {
                    return IntlBuiltin.dateToLocaleString(base, args, .full);
                }

                if (comptime feat.intl and eq(u8, name, "toLocaleDateString")) {
                    return IntlBuiltin.dateToLocaleString(base, args, .date_only);
                }

                if (comptime feat.intl and eq(u8, name, "toLocaleTimeString")) {
                    return IntlBuiltin.dateToLocaleString(base, args, .time_only);
                }

                return DateBuiltin.method(name, base, args);
            }
        }

        inline for (col_methods) |sp| if (comptime sp[1] and inList(sp[4], name)) if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
        if (comptime is_ih or eq(u8, name, "next")) {
            if (k == .iterator) {
                if (comptime is_ih) {
                    if (IteratorHelpers.method(name, base, args)) |res| {
                        return res;
                    }
                }

                if (comptime eq(u8, name, "next")) return Collections.iteratorMethod(name, base);
                CallableProps.failMethod(name, base);
            }
        }

        if (comptime feat.async_rt and (is_ih or inList("|next|return|throw|", name))) {
            if (k == .async_frame) {
                if (comptime is_ih) {
                    if (base.asCol().data.async_frame.?.gen_mode == .sync_gen) {
                        if (IteratorHelpers.method(name, base, args)) |res| {
                            return res;
                        }
                    }
                }

                if (comptime inList("|next|return|throw|", name)) {
                    return GeneratorOps.method(name, base, args);
                }

                CallableProps.failMethod(name, base);
            }
        }

        if (comptime feat.obj_extra and (is_ih or eq(u8, name, "toString"))) {
            if (k == .object) {
                if (comptime is_ih) {
                    if (IteratorHelpers.isHelperObj(base.asCol())) {
                        if (IteratorHelpers.method(name, base, args)) |res| {
                            return res;
                        }
                    }
                }

                if (comptime eq(u8, name, "toString")) {
                    return ObjectProtoOps.toStringCall(&.{base.read()});
                }

                CallableProps.failMethod(name, base);
            }
        }

        if (comptime eq(u8, name, "valueOf")) return base.read();
        if (comptime if (@hasDecl(NodeDispatch, "hasExtendedMethod")) NodeDispatch.hasExtendedMethod(name) else false) {
            return NodeDispatch.extendedMethod(name, base, args);
        }

        CallableProps.failMethod(name, base);
    }
};
