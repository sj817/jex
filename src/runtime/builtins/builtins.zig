// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const jex_re_aot_dispatch = _zls.jex_re_aot_dispatch;
const AsyncIterOps = _zls.AsyncIterOps;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const BufferVarInt = _zls.BufferVarInt;
const BuiltinArray = _zls.BuiltinArray;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const DisposableStackOps = _zls.DisposableStackOps;
const ErrorExtra = _zls.ErrorExtra;
const Es2025Extra = _zls.Es2025Extra;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const FuncProtoOps = _zls.FuncProtoOps;
const GeneratorOps = _zls.GeneratorOps;
const IntlBuiltin = _zls.IntlBuiltin;
const IteratorHelpers = _zls.IteratorHelpers;
const JsonBuiltin = _zls.JsonBuiltin;
const LangOps = _zls.LangOps;
const LegacyGlobals = _zls.LegacyGlobals;
const NavigatorOps = _zls.NavigatorOps;
const NodeCrypto = _zls.NodeCrypto;
const NodeDispatch = _zls.NodeDispatch;
const NodeEvents = _zls.NodeEvents;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const ObjectExtra = _zls.ObjectExtra;
const ObjectProtoOps = _zls.ObjectProtoOps;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexCache = _zls.RegexCache;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const SymbolRuntime = _zls.SymbolRuntime;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlParamsBuiltin = _zls.UrlParamsBuiltin;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const log = _zls.log;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Builtins = struct {
    const eq = std.mem.eql;
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    fn arg(args: []const V, i: usize) V {
        return if (i < args.len) args[i] else .undef;
    }
    fn release(args: []const V) void {
        for (args) |v| v.drop();
    }
    fn size(n: usize) V {
        return num(@floatFromInt(n));
    }
    fn asText(v: V, buf: *[64]u8) []const u8 {
        if (v.isNum() and v.asNum() == 0) return "0";
        return v.text(buf);
    }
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
        if (comptime eq(u8, name, "sign")) return num(if (x > 0) 1 else if (x < 0) -1 else x);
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
        if (comptime feat.proxy) if (ProxyOps.isProxy(v)) return ProxyOps.isArray(v);
        return boolean(v.isCol() and v.asCol().kind == .array);
    }
    fn callCoreExtra(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.obj_extra) {
            inline for (.{ "Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError", "URIError", "EvalError" }) |en| {
                if (comptime eq(u8, name, "error_new_" ++ en)) return ErrorExtra.makeSpecificError(en, args);
            }
            if (comptime eq(u8, name, "error_new_AggregateError")) return ErrorExtra.makeAggregateError(args);
            inline for (.{ .{ "error_new_SuppressedError", "makeSuppressedError" }, .{ "error_isError", "isError" }, .{ "object_defineProperties", "defineProperties" }, .{ "object_getOwnPropertyDescriptors", "getOwnPropertyDescriptors" }, .{ "object_call", "objectCall" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(Es2025Extra, p[1])(args);
            }
            inline for (.{ "create", "defineProperty", "getOwnPropertyNames", "getOwnPropertyDescriptor", "getPrototypeOf", "setPrototypeOf", "freeze", "isFrozen", "seal", "isSealed", "preventExtensions", "isExtensible", "groupBy" }) |fn_n| {
                if (comptime eq(u8, name, "object_" ++ fn_n)) return @field(ObjectExtra, fn_n)(args);
            }
            if (comptime eq(u8, name, "dispose_check")) {
                const is_a = arg(args, 1).truthy();
                const val = arg(args, 0).read();
                release(args);
                return Es2025Extra.checkDisposable(val, is_a);
            }
            if (comptime eq(u8, name, "dispose_sync")) {
                defer release(args);
                Es2025Extra.disposeSync(arg(args, 0));
                return .undef;
            }
            if (comptime eq(u8, name, "dispose_async")) {
                defer release(args);
                return Es2025Extra.disposeAsync(arg(args, 0));
            }
            if (comptime eq(u8, name, "dispose_suppressed")) {
                const e1 = arg(args, 0).read();
                const e2 = arg(args, 1).read();
                release(args);
                return Es2025Extra.combineSuppressed(e1, e2);
            }
            if (comptime eq(u8, name, "dstack_new")) return DisposableStackOps.createSync(args);
            if (comptime eq(u8, name, "adstack_new")) return DisposableStackOps.createAsync(args);
            if (comptime eq(u8, name, "iter_from")) return IteratorHelpers.from(args);
            if (comptime std.mem.startsWith(u8, name, "reflect_")) return ReflectOps.call(name[8..], args);
            if (comptime eq(u8, name, "objproto_toString_call")) return ObjectProtoOps.toStringCall(args);
            if (comptime eq(u8, name, "objproto_hasOwn_call")) return ObjectProtoOps.hasOwnCall(args);
            if (comptime eq(u8, name, "global_escape")) return LegacyGlobals.escape(args);
            if (comptime eq(u8, name, "global_unescape")) return LegacyGlobals.unescape(args);
            if (comptime std.mem.startsWith(u8, name, "nav_")) return NavigatorOps.getProperty(name[4..], args);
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
            if (comptime eq(u8, name, "finalization_registry_new")) return WeakCollections.finalizationRegistryNew(args);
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
    fn regexCall(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.regex) return null;
        if (comptime eq(u8, name, "regex_new")) return RegexBuiltin.create(args, true);
        if (comptime eq(u8, name, "regex_call")) return RegexBuiltin.create(args, false);
        if (comptime eq(u8, name, "regex_lit_test")) return RegexCache.litTest(args);
        if (comptime eq(u8, name, "regex_lit_exec")) return RegexCache.litExec(args);
        if (comptime eq(u8, name, "regex_lit_search")) return RegexCache.litSearch(args);
        if (comptime eq(u8, name, "regex_lit_replace")) return RegexCache.litReplace(args);
        if (comptime eq(u8, name, "regex_lit_split")) return RegexCache.litSplit(args);

        if (comptime eq(u8, name, "regex_aot_test")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res != .fallback_utf8) {
                    release(args);
                    return boolean(res == .matched);
                }
            }
            return RegexCache.litTest(args[1..]);
        }
        if (comptime eq(u8, name, "regex_aot_search")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res != .fallback_utf8) {
                    release(args);
                    return if (res == .matched) size(@intCast(caps[0])) else num(-1);
                }
            }
            return RegexCache.litSearch(args[1..]);
        }
        if (comptime eq(u8, name, "regex_aot_exec")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = @splat(-2);
                const rid: usize = @intFromFloat(args[0].asNum());
                const res = jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps);
                if (res == .missed) {
                    release(args);
                    return V.nil;
                }
                if (res == .matched and caps[0] >= 0 and caps[1] >= caps[0]) {
                    var n_groups: usize = 0;
                    while (n_groups < 15 and caps[(1 + n_groups) * 2] != -2) : (n_groups += 1) {}
                    const in_v = args[3];
                    const s = in_v.asStr();
                    const arr = Collection.make(true, &.{});
                    arr.asCol().allocItems(1 + n_groups);
                    const s0: usize = @intCast(caps[0]);
                    const e0: usize = @intCast(caps[1]);
                    arr.asCol().items[0] = String.sliceOf(s, s.bytes[s0..e0]);
                    var gi: usize = 0;
                    while (gi < n_groups) : (gi += 1) {
                        const cs = caps[(1 + gi) * 2];
                        const ce = caps[(1 + gi) * 2 + 1];
                        arr.asCol().items[1 + gi] = if (cs >= 0 and ce >= cs) String.sliceOf(s, s.bytes[@intCast(cs)..@intCast(ce)]) else .undef;
                    }
                    const ex = arr.asCol().ensureArrayExtras();
                    ex.match_index = s0;
                    ex.match_input = in_v.read();
                    ex.match_groups = null;
                    release(args);
                    return arr;
                }
            }
            return RegexCache.litExec(args[1..]);
        }
        if (comptime eq(u8, name, "regex_aot_replace")) {
            if (args.len >= 6 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                const req_g = args[5].isBool() and args[5].asBool();
                if (!req_g or (args[2].isStr() and std.mem.indexOfScalar(u8, args[2].asStr().bytes, 'g') != null)) {
                    var caps: [32]isize = undefined;
                    const rid: usize = @intFromFloat(args[0].asNum());
                    if (jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps) == .missed) {
                        const out_v = args[3].read();
                        release(args);
                        return out_v;
                    }
                }
            }
            return RegexCache.litReplace(args[1..]);
        }
        if (comptime eq(u8, name, "regex_aot_split")) {
            if (args.len >= 4 and args[0].isNum() and args[0].asNum() >= 0 and args[3].isStr()) {
                var caps: [32]isize = undefined;
                const rid: usize = @intFromFloat(args[0].asNum());
                if (jex_re_aot_dispatch(rid, args[3].asStr().bytes, 0, false, &caps) == .missed) {
                    const raw_lim = if (args.len < 5 or args[4].isUndef()) 4294967295.0 else integer(args[4]);
                    const lim: usize = if (std.math.isFinite(raw_lim)) @intFromFloat(@mod(raw_lim, 4294967296.0)) else 0;
                    if (lim == 0) {
                        release(args);
                        return Collection.make(true, &.{});
                    }
                    const item = args[3].read();
                    release(args);
                    return Collection.make(true, &.{item});
                }
            }
            return RegexCache.litSplit(args[1..]);
        }
        return null;
    }
    fn call(comptime name: []const u8, args: []const V) V {
        if (callCoreExtra(name, args)) |res| return res;
        if (comptime eq(u8, name, "mapNew")) return Collections.mapNew(args);
        if (comptime eq(u8, name, "setNew")) return Collections.setNew(args);
        if (comptime feat.json) {
            inline for (.{ "parse", "stringify", "rawJSON", "isRawJSON" }) |fn_n| {
                if (comptime eq(u8, name, "json_" ++ fn_n)) return @field(JsonBuiltin, fn_n)(args);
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
        if (comptime eq(u8, name, "get_callable_member")) return CallableProps.getCallableMember(args);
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
        if (comptime eq(u8, name, "string_fromCharCode")) return StringExtra.fromCharCode(args);
        if (comptime eq(u8, name, "string_fromCodePoint")) return StringExtra.fromCodePoint(args);
        if (comptime feat.obj_extra) if (comptime eq(u8, name, "string_raw")) return NumberFmt.stringRaw(args);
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
            if (comptime eq(u8, name, "array_fromAsync")) return AsyncIterOps.arrayFromAsync(args);
            if (comptime eq(u8, name, "promise_new")) return PromiseBuiltin.newPromise(args);
            inline for (.{ .{ "promise_resolve", "resolve" }, .{ "promise_reject", "reject" }, .{ "promise_try", "tryCall" }, .{ "promise_withResolvers", "withResolvers" }, .{ "promise_all", "all" }, .{ "promise_allSettled", "allSettled" }, .{ "promise_race", "race" }, .{ "promise_any", "any" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(PromiseComb, p[1])(args);
            }
            if (comptime eq(u8, name, "global_queueMicrotask")) return PromiseBuiltin.queueMicrotask(args);
            if (comptime eq(u8, name, "global_setTimeout") or eq(u8, name, "global_setInterval")) return EventLoop.scheduleTimerObj(args, comptime eq(u8, name, "global_setInterval"));
            inline for (.{ .{ "global_clearTimeout", "clearTimer" }, .{ "global_clearInterval", "clearTimer" }, .{ "global_setImmediate", "scheduleImmediateObj" }, .{ "global_clearImmediate", "clearImmediate" }, .{ "perf_now", "performanceNow" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(EventLoop, p[1])(args);
            }
        }
        if (comptime feat.binary) {
            if (comptime eq(u8, name, "uint8_new")) return BufferBuiltin.uint8New(args);
            if (comptime eq(u8, name, "buffer_alloc")) return BufferBuiltin.bufferAlloc(args, true);
            if (comptime eq(u8, name, "buffer_allocUnsafe")) return BufferBuiltin.bufferAlloc(args, false);
            if (comptime eq(u8, name, "buffer_from")) return BufferBuiltin.bufferFrom(args);
            inline for (.{ .{ "uint8_from", "uint8From" }, .{ "uint8_of", "uint8Of" }, .{ "buffer_concat", "bufferConcat" }, .{ "buffer_isBuffer", "isBuffer" }, .{ "buffer_byteLength", "byteLength" }, .{ "buffer_compare", "bufferCompare" } }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(BufferOps, p[1])(args);
            }
            if (comptime eq(u8, name, "buffer_isEncoding")) return BufferVarInt.isEncoding(args);
            if (comptime eq(u8, name, "buffer_of")) return BufferVarInt.bufOf(args);
            if (comptime eq(u8, name, "buffer_poolSize")) {
                release(args);
                return num(BufferVarInt.pool_size);
            }
        }
        if (comptime feat.lang_ops and eq(u8, name, "forin_keys")) return LangOps.forInKeys(args);
        if (comptime feat.lang_ops and eq(u8, name, "error_ctor_call")) return LangOps.errorCtorCall(args);
        if (NodeDispatch.call(name, args)) |res| return res;
        fail("unknown built-in call");
    }
    const iter_helpers = "|drop|every|filter|find|flatMap|forEach|map|reduce|some|take|toArray|";
    fn failMethod() noreturn {
        fail("method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance");
    }
    fn inList(comptime list: []const u8, comptime name: []const u8) bool {
        return comptime blk: {
            @setEvalBranchQuota(list.len * 8 + 4000);
            if (name.len == 0) break :blk false;
            var i: usize = 1;
            while (i < list.len) {
                var j = i;
                while (j < list.len and list[j] != '|') : (j += 1) {}
                if (j - i == name.len and eq(u8, list[i..j], name)) break :blk true;
                i = j + 1;
            }
            break :blk false;
        };
    }
    fn hasStringMethod(comptime name: []const u8) bool {
        if (comptime feat.intl and (eq(u8, name, "normalize") or eq(u8, name, "localeCompare"))) return true;
        if (comptime feat.regex and inList("|match|matchAll|search|", name)) return true;
        if (comptime feat.obj_extra and eq(u8, name, "substr")) return true;
        return comptime inList("|at|charAt|charCodeAt|codePointAt|concat|endsWith|includes|indexOf|isWellFormed|lastIndexOf|padEnd|padStart|repeat|replace|replaceAll|slice|split|startsWith|substring|toLocaleLowerCase|toLocaleUpperCase|toLowerCase|toString|toUpperCase|toWellFormed|trim|trimEnd|trimLeft|trimRight|trimStart|valueOf|", name);
    }
    fn hasArrayMethod(comptime name: []const u8) bool {
        if (comptime inList("|at|entries|every|filter|find|findIndex|forEach|includes|indexOf|join|keys|map|pop|push|reduce|slice|some|values|", name)) return true;
        return comptime feat.array_extra and inList("|concat|copyWithin|fill|findLast|findLastIndex|flat|flatMap|lastIndexOf|reduceRight|reverse|shift|sort|splice|toReversed|toSorted|toSpliced|unshift|with|", name);
    }
    fn hasDateMethod(comptime name: []const u8) bool {
        if (comptime !feat.date) return false;
        if (comptime (feat.intl and inList("|toLocaleDateString|toLocaleString|toLocaleTimeString|", name)) or inList("|getDay|getTime|getTimezoneOffset|getUTCDay|setTime|toDateString|toISOString|toJSON|toString|toTimeString|toUTCString|valueOf|", name)) return true;
        const d = "|FullYear|Month|Date|Hours|Minutes|Seconds|Milliseconds|";
        return comptime (name.len > 6 and (std.mem.startsWith(u8, name, "getUTC") or std.mem.startsWith(u8, name, "setUTC")) and inList(d, name[6..])) or
            (name.len > 3 and (std.mem.startsWith(u8, name, "get") or std.mem.startsWith(u8, name, "set")) and inList(d, name[3..]));
    }
    fn hasBytesMethod(comptime name: []const u8) bool {
        if (comptime !feat.binary) return false;
        if (comptime inList("|at|compare|copy|entries|equals|fill|includes|indexOf|join|keys|lastIndexOf|set|slice|subarray|swap16|swap32|swap64|toJSON|toString|values|write|", name)) return true;
        const n = "|Int8|Int16BE|Int16LE|Int32BE|Int32LE|IntBE|IntLE|UInt8|Uint8|UInt16BE|Uint16BE|UInt16LE|Uint16LE|UInt32BE|Uint32BE|UInt32LE|Uint32LE|UIntBE|UintBE|UIntLE|UintLE|FloatBE|FloatLE|DoubleBE|DoubleLE|BigInt64BE|BigInt64LE|BigUInt64BE|BigUint64BE|BigUInt64LE|BigUint64LE|";
        if (comptime name.len > 4 and std.mem.startsWith(u8, name, "read") and inList(n, name[4..])) return true;
        if (comptime name.len > 5 and std.mem.startsWith(u8, name, "write") and inList(n, name[5..])) return true;
        return comptime name.len > 5 and (std.mem.endsWith(u8, name, "Slice") or std.mem.endsWith(u8, name, "Write")) and inList("|utf8|ascii|latin1|hex|base64|base64url|ucs2|", name[0 .. name.len - 5]);
    }
    const col_methods = .{
        .{ .map, true, Collections, "mapMethod", "|clear|delete|entries|forEach|get|has|keys|set|values|" },
        .{ .set, true, Collections, "setMethod", "|add|clear|delete|entries|forEach|has|keys|values|" ++ if (feat.obj_extra) "difference|intersection|isDisjointFrom|isSubsetOf|isSupersetOf|symmetricDifference|union|" else "" },
        .{ .weak_map, feat.weak, WeakCollections, "weakMapMethod", "|delete|get|has|set|" },
        .{ .weak_set, feat.weak, WeakCollections, "weakSetMethod", "|add|delete|deref|has|register|unregister|" },
        .{ .bigint, feat.bigint, BigIntBuiltin, "method", "|toString|valueOf|" },
        .{ .symbol, feat.symbol, SymbolRuntime, "method", "|toString|valueOf|" },
        .{ .regexp, feat.regex, RegexBuiltin, "method", "|exec|test|toString|" },
        .{ .promise, feat.async_rt, PromiseBuiltin, "method", "|catch|finally|then|" },
        .{ .url, feat.url, UrlBuiltin, "method", "|toJSON|toString|" },
        .{ .search_params, feat.url, UrlParamsBuiltin, "method", "|append|delete|entries|forEach|get|getAll|has|keys|set|sort|toString|values|" },
        .{ .text_codec, feat.binary, TextCodecBuiltin, "method", "|decode|encode|encodeInto|" },
        .{ .crypto_hash, feat.crypto, NodeCrypto, "method", "|copy|digest|update|" },
    };
    fn hasCollectionMethod(comptime name: []const u8) bool {
        if (comptime hasArrayMethod(name) or hasDateMethod(name) or hasBytesMethod(name)) return true;
        inline for (col_methods) |sp| if (comptime sp[1] and inList(sp[4], name)) return true;
        if (comptime eq(u8, name, "next") or (feat.async_rt and inList("|return|throw|", name)) or (feat.obj_extra and (eq(u8, name, "toString") or eq(u8, name, "valueOf") or inList(iter_helpers, name)))) return true;
        return comptime if (@hasDecl(NodeDispatch, "hasExtendedMethod")) NodeDispatch.hasExtendedMethod(name) else false;
    }
    inline fn dispatchKey(name: []const u8) u16 {
        return if (name.len == 0 or name.len > 255) 0 else (@as(u16, @intCast(name.len)) << 8) | name[0];
    }
    fn dispatchEmitterMethod(name: []const u8, base: V, ee: V, args: []const V) V {
        return switch (dispatchKey(name)) {
            dispatchKey("on") => if (name[1] == 'n') NodeEvents.emitterSubMethod("on", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("off") => if (eq(u8, name, "off")) NodeEvents.emitterSubMethod("off", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("once") => if (eq(u8, name, "once")) NodeEvents.emitterSubMethod("once", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("emit") => if (eq(u8, name, "emit")) NodeEvents.emitterSubMethod("emit", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("listeners") => if (eq(u8, name, "listeners")) NodeEvents.emitterSubMethod("listeners", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("eventNames") => if (eq(u8, name, "eventNames")) NodeEvents.emitterSubMethod("eventNames", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("addListener") => if (eq(u8, name, "addListener")) NodeEvents.emitterSubMethod("addListener", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("rawListeners") => if (eq(u8, name, "rawListeners")) NodeEvents.emitterSubMethod("rawListeners", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("listenerCount") => if (eq(u8, name, "listenerCount")) NodeEvents.emitterSubMethod("listenerCount", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("removeListener") => if (eq(u8, name, "removeListener")) NodeEvents.emitterSubMethod("removeListener", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("prependListener") => if (eq(u8, name, "prependListener")) NodeEvents.emitterSubMethod("prependListener", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("setMaxListeners") => if (eq(u8, name, "setMaxListeners")) NodeEvents.emitterSubMethod("setMaxListeners", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("getMaxListeners") => if (eq(u8, name, "getMaxListeners")) NodeEvents.emitterSubMethod("getMaxListeners", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("removeAllListeners") => if (eq(u8, name, "removeAllListeners")) NodeEvents.emitterSubMethod("removeAllListeners", base, ee, args) else fail("unsupported EventEmitter method"),
            dispatchKey("prependOnceListener") => if (eq(u8, name, "prependOnceListener")) NodeEvents.emitterSubMethod("prependOnceListener", base, ee, args) else fail("unsupported EventEmitter method"),
            else => fail("unsupported EventEmitter method"),
        };
    }
    fn dispatchClassMethod(name: []const u8, base: V, args: []const V) V {
        const c = base.asCol();
        const kind: Class.Kind = if (c.is_class) .static_method else .method;
        var cursor = c.class_id;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (Class.find(slot, kind, name)) |m| {
                defer base.drop();
                return m.code(.{ .receiver = base, .args = args });
            }
            if (!c.is_class) if (globalSlot(slot).asCol().props) |p| if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, base, args);
        }
        if (comptime feat.events) if (!c.is_class) if (c.lookup("\x00ee")) |ee_sl| {
            defer base.drop();
            defer release(args);
            return dispatchEmitterMethod(name, base, ee_sl.*, args);
        };
        if (c.has_proto) if (CallableProps.lookupProtoProp(base, c, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        base.drop();
        release(args);
        fail("unknown class method");
    }
    fn dispatchDynamicMethod(name: []const u8, base: V, args: []const V) ?V {
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) {
            defer base.drop();
            const prop = ProxyOps.trapGet(base, str(name), base);
            defer prop.drop();
            if (pending != null) {
                release(args);
                return .undef;
            }
            if (prop.isCall()) return prop.asCall().callWithReceiver(base, args);
            if (ProxyOps.isProxy(prop)) return ProxyOps.trapApply(prop, base, args);
            release(args);
            return Flow.throwError("TypeError", "Property is not a function");
        };
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .object) {
                if (c.lookup(name)) |slot| return CallableProps.invokeSlot(slot, base, args);
                if (c.has_accessor) if (LangOps.lookupAccessor(c, "\x00g:", name)) |g| {
                    const gf = g.read();
                    defer gf.drop();
                    return CallableProps.invokeVal(if (gf.isCall()) gf.asCall().callWithReceiver(base, &.{}) else V.undef, base, args);
                };
                if (c.class_id != null) return dispatchClassMethod(name, base, args);
                if (c.has_proto) if (CallableProps.lookupProtoProp(base, c, name)) |fv| return CallableProps.invokeVal(fv, base, args);
            }
            if (c.props) |p| if (CallableProps.lookupMethodVal(base, p, name)) |fv| return CallableProps.invokeVal(fv, base, args);
            if (comptime @hasDecl(Class, "tryCallArrayMethod")) if (c.kind == .array and c.class_id != null) if (Class.tryCallArrayMethod(name, base, args)) |res| return res;
        } else if (base.isCall()) {
            if (CallableProps.lookupCallableMethodVal(base, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        }
        return null;
    }
    fn dispatchUserMethod(name: []const u8, base: V, args: []const V) V {
        if (dispatchDynamicMethod(name, base, args)) |res| return res;
        CallableProps.failMethod(name, base);
    }
    fn dispatchCollectionMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.asCol().kind;
        const is_ih = comptime feat.obj_extra and inList(iter_helpers, name);
        if (comptime hasArrayMethod(name)) if (k == .array) return array(name, base, base.asCol(), args);
        if (comptime hasBytesMethod(name)) if (k == .bytes) return BufferOps.method(name, base, args);
        if (comptime hasDateMethod(name)) if (k == .date) {
            if (comptime feat.intl and eq(u8, name, "toLocaleString")) return IntlBuiltin.dateToLocaleString(base, args, .full);
            if (comptime feat.intl and eq(u8, name, "toLocaleDateString")) return IntlBuiltin.dateToLocaleString(base, args, .date_only);
            if (comptime feat.intl and eq(u8, name, "toLocaleTimeString")) return IntlBuiltin.dateToLocaleString(base, args, .time_only);
            return DateBuiltin.method(name, base, args);
        };
        inline for (col_methods) |sp| if (comptime sp[1] and inList(sp[4], name)) if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
        if (comptime is_ih or eq(u8, name, "next")) if (k == .iterator) {
            if (comptime is_ih) if (IteratorHelpers.method(name, base, args)) |res| return res;
            if (comptime eq(u8, name, "next")) return Collections.iteratorMethod(name, base);
            CallableProps.failMethod(name, base);
        };
        if (comptime feat.async_rt and (is_ih or inList("|next|return|throw|", name))) if (k == .async_frame) {
            if (comptime is_ih) if (base.asCol().data.async_frame.?.gen_mode == .sync_gen) if (IteratorHelpers.method(name, base, args)) |res| return res;
            if (comptime inList("|next|return|throw|", name)) return GeneratorOps.method(name, base, args);
            CallableProps.failMethod(name, base);
        };
        if (comptime feat.obj_extra and (is_ih or eq(u8, name, "toString"))) if (k == .object) {
            if (comptime is_ih) if (IteratorHelpers.isHelperObj(base.asCol())) if (IteratorHelpers.method(name, base, args)) |res| return res;
            if (comptime eq(u8, name, "toString")) return ObjectProtoOps.toStringCall(&.{base.read()});
            CallableProps.failMethod(name, base);
        };
        if (comptime eq(u8, name, "valueOf")) return base.read();
        if (comptime if (@hasDecl(NodeDispatch, "hasExtendedMethod")) NodeDispatch.hasExtendedMethod(name) else false) return NodeDispatch.extendedMethod(name, base, args);
        CallableProps.failMethod(name, base);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const has_has_own = comptime eq(u8, name, "hasOwnProperty");
        const has_str = comptime hasStringMethod(name);
        const has_num = comptime inList("|toFixed|toString|", name) or (feat.obj_extra and inList("|toExponential|toPrecision|", name)) or (feat.intl and eq(u8, name, "toLocaleString"));
        const has_bool = comptime eq(u8, name, "toString");
        const has_fn = comptime feat.obj_extra and inList("|apply|bind|call|toString|", name);
        const has_col = comptime hasCollectionMethod(name);
        if (comptime !has_has_own and !has_str and !has_num and !has_bool and !has_fn and !has_col)
            return @call(.never_inline, dispatchUserMethod, .{ name, base, args });
        const may_have_dyn = base.isCall() or (base.isCol() and (((comptime feat.proxy) and base.asCol().kind == .proxy) or base.asCol().kind == .object or base.asCol().props != null or base.asCol().class_id != null));
        if (may_have_dyn) if (@call(.never_inline, dispatchDynamicMethod, .{ name, base, args })) |res| return res;
        defer base.drop();
        defer release(args);
        if (comptime has_has_own) return Objects.objectHasOwn(&.{ base.read(), arg(args, 0).read() });
        if (comptime has_str) if (base.isStr()) return if (comptime feat.intl and eq(u8, name, "normalize")) IntlBuiltin.stringNormalize(base, args) else if (comptime feat.intl and eq(u8, name, "localeCompare")) IntlBuiltin.stringLocaleCompare(base, args) else string(name, base, args);
        if (comptime has_num) if (base.isNum()) return if (comptime feat.intl and eq(u8, name, "toLocaleString")) IntlBuiltin.numberToLocaleString(base, args) else NumberBuiltin.numberMethod(name, base.asNum(), args);
        if (comptime has_bool) if (base.isBool()) return str(if (base.asBool()) "true" else "false");
        if (comptime has_fn) if (base.isCall()) return FuncProtoOps.method(name, base, args);
        if (comptime has_col) if (base.isCol()) return dispatchCollectionMethod(name, base, args);
        @call(.never_inline, CallableProps.failMethod, .{ name, base });
    }
    const iterate = BuiltinArray.iterate;
    const array = BuiltinArray.array;
    fn isAscii(bytes: []const u8) bool {
        var i: usize = 0;
        while (i + 8 <= bytes.len) : (i += 8) if ((std.mem.readInt(u64, bytes[i..][0..8], .little) & 0x8080808080808080) != 0) return false;
        while (i < bytes.len) : (i += 1) if (bytes[i] >= 0x80) return false;
        return true;
    }
    fn units(bytes: []const u8) []u16 {
        return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail("invalid UTF-8");
    }
    fn fromUnits(s: []const u16) V {
        if (s.len == 0) return str("");
        if (s.len == 1 and s[0] < 128) return str(ascii_chars[s[0]..][0..1]);
        return String.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, s) catch fail("isolated UTF-16 surrogate"));
    }
    inline fn charCodeAtFast(base: V, idx: V, comptime own_idx: bool) V {
        if (base.isStr() and idx.isNum() and String.isAscii(base.asStr())) {
            const n = if (std.math.isNan(idx.asNum())) 0.0 else @trunc(idx.asNum());
            if (n < 0.0 or n >= @as(f64, @floatFromInt(base.asStr().bytes.len))) return num(nan);
            return size(base.asStr().bytes[@intFromFloat(n)]);
        }
        return method("charCodeAt", base.read(), &.{if (own_idx) idx else idx.read()});
    }
    inline fn pushFast(base: V, val: V) V {
        if (base.isCol() and base.asCol().kind == .array and !val.isCol() and !base.asCol().is_frozen and base.asCol().is_extensible) {
            base.asCol().resizeItems(base.asCol().items.len + 1);
            base.asCol().items[base.asCol().items.len - 1] = val;
            return size(base.asCol().items.len);
        }
        return method("push", base.read(), &.{val});
    }
    fn stringProperty(s_val: String, key: []const u8) V {
        const bytes = s_val.bytes;
        if (eq(u8, key, "length")) return size(if (String.isAscii(s_val)) bytes.len else std.unicode.calcUtf16LeLen(bytes) catch fail("invalid UTF-8"));
        if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef;
        for (key) |c| if (c < '0' or c > '9') return .undef;
        const i = std.fmt.parseInt(usize, key, 10) catch return .undef;
        if (String.isAscii(s_val)) return if (i < bytes.len) str(ascii_chars[bytes[i]..][0..1]) else .undef;
        const s = units(bytes);
        defer allocator.free(s);
        return if (i < s.len) fromUnits(s[i..][0..1]) else .undef;
    }
    fn stringUtf16(comptime name: []const u8, base: V, bytes: []const u8, args: []const V) V {
        const s = units(bytes);
        defer allocator.free(s);
        if (StringExtra.unitMethod(u16, name, base, s, args)) |res| return res;
        if (StringExtra.method(name, base, s, args)) |res| return res;
        fail("unsupported string method: " ++ name);
    }
    fn string(comptime name: []const u8, base: V, args: []const V) V {
        const bytes = base.asStr().bytes;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "valueOf") or eq(u8, name, "toWellFormed")) return base.read();
        if (comptime eq(u8, name, "isWellFormed")) return boolean(true);
        if (comptime eq(u8, name, "repeat")) return StringExtra.repeat(base, args);
        if (comptime eq(u8, name, "concat")) return StringExtra.concat(base, args);
        if (comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toUpperCase") or eq(u8, name, "toLocaleLowerCase") or eq(u8, name, "toLocaleUpperCase")) return StringExtra.changeCase(base, comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toLocaleLowerCase"));
        if (comptime eq(u8, name, "trim") or eq(u8, name, "trimStart") or eq(u8, name, "trimLeft") or eq(u8, name, "trimEnd") or eq(u8, name, "trimRight")) return StringExtra.trimUtf8(name, base);
        if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes")) if (args.len <= 1 or args[1].isUndef()) return StringExtra.searchUtf8NoPos(name, bytes, arg(args, 0));
        if (comptime eq(u8, name, "split")) if (StringExtra.splitUtf8(base, arg(args, 0), arg(args, 1))) |res| return res;
        if (String.isAscii(base.asStr())) if (StringExtra.unitMethod(u8, name, base, bytes, args)) |res| return res;
        return @call(.never_inline, stringUtf16, .{ name, base, bytes, args });
    }
};
