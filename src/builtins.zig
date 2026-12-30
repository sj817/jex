// Embedded into the generated Zig program. Calls consume their arguments.
// Helpers borrow values and acquire an independent owner for each result.
const Builtins = struct {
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
        if (v == .num and v.num == 0) return "0";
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
        if (v == .undef) return fallback;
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
        return boolean(v == .collection and v.collection.kind == .array);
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
        if (comptime feat.regex) {
            if (comptime eq(u8, name, "regex_new")) return RegexBuiltin.create(args, true);
            if (comptime eq(u8, name, "regex_call")) return RegexBuiltin.create(args, false);
        }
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
        .{ .weak_set, feat.weak, WeakCollections, "weakSetMethod", "|add|delete|has|" },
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
    fn dispatchClassMethod(name: []const u8, base: V, args: []const V) V {
        const c = base.collection;
        const kind: Class.Kind = if (c.is_class) .static_method else .method;
        var cursor = c.class_id;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (Class.find(slot, kind, name)) |m| {
                defer base.drop();
                return m.code(.{ .receiver = base, .args = args });
            }
            if (!c.is_class) if (globalSlot(slot).collection.props) |p| if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, base, args);
        }
        if (comptime feat.events) if (!c.is_class) if (c.lookup("\x00ee")) |ee_sl| {
            defer base.drop();
            defer release(args);
            inline for (.{ "on", "addListener", "once", "prependListener", "prependOnceListener", "off", "removeListener", "removeAllListeners", "emit", "listenerCount", "eventNames", "listeners", "rawListeners", "setMaxListeners", "getMaxListeners" }) |em| {
                if (eq(u8, name, em)) return NodeEvents.emitterSubMethod(em, base, ee_sl.*, args);
            }
            fail("unsupported EventEmitter method");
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
            if (prop == .callable) return prop.callable.callWithReceiver(base, args);
            if (ProxyOps.isProxy(prop)) return ProxyOps.trapApply(prop, base, args);
            release(args);
            return Flow.throwError("TypeError", "Property is not a function");
        };
        if (base == .collection) {
            const c = base.collection;
            if (c.kind == .object) {
                if (c.lookup(name)) |slot| return CallableProps.invokeSlot(slot, base, args);
                if (c.has_accessor) if (LangOps.lookupAccessor(c, "\x00g:", name)) |g| {
                    const gf = g.read();
                    defer gf.drop();
                    return CallableProps.invokeVal(if (gf == .callable) gf.callable.callWithReceiver(base, &.{}) else V.undef, base, args);
                };
                if (c.class_id != null) return dispatchClassMethod(name, base, args);
                if (c.has_proto) if (CallableProps.lookupProtoProp(base, c, name)) |fv| return CallableProps.invokeVal(fv, base, args);
            }
            if (c.props) |p| if (CallableProps.lookupMethodVal(base, p, name)) |fv| return CallableProps.invokeVal(fv, base, args);
            if (comptime @hasDecl(Class, "tryCallArrayMethod")) if (c.kind == .array and c.class_id != null) if (Class.tryCallArrayMethod(name, base, args)) |res| return res;
        } else if (base == .callable) {
            if (CallableProps.lookupCallableMethodVal(base, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        }
        return null;
    }
    fn dispatchUserMethod(name: []const u8, base: V, args: []const V) V {
        if (dispatchDynamicMethod(name, base, args)) |res| return res;
        CallableProps.failMethod(name, base);
    }
    fn dispatchCollectionMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.collection.kind;
        const is_ih = comptime feat.obj_extra and inList(iter_helpers, name);
        if (comptime hasArrayMethod(name)) if (k == .array) return array(name, base, base.collection, args);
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
            if (comptime is_ih) if (base.collection.data.async_frame.?.gen_mode == .sync_gen) if (IteratorHelpers.method(name, base, args)) |res| return res;
            if (comptime inList("|next|return|throw|", name)) return GeneratorOps.method(name, base, args);
            CallableProps.failMethod(name, base);
        };
        if (comptime feat.obj_extra and (is_ih or eq(u8, name, "toString"))) if (k == .object) {
            if (comptime is_ih) if (IteratorHelpers.isHelperObj(base.collection)) if (IteratorHelpers.method(name, base, args)) |res| return res;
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
        if (@call(.never_inline, dispatchDynamicMethod, .{ name, base, args })) |res| return res;
        defer base.drop();
        defer release(args);
        if (comptime has_has_own) return Objects.objectHasOwn(&.{ base.read(), arg(args, 0).read() });
        if (comptime has_str) if (base == .str) {
            if (comptime feat.intl and eq(u8, name, "normalize")) return IntlBuiltin.stringNormalize(base, args);
            if (comptime feat.intl and eq(u8, name, "localeCompare")) return IntlBuiltin.stringLocaleCompare(base, args);
            return string(name, base, args);
        };
        if (comptime has_num) if (base == .num) {
            if (comptime feat.intl and eq(u8, name, "toLocaleString")) return IntlBuiltin.numberToLocaleString(base, args);
            return NumberBuiltin.numberMethod(name, base.num, args);
        };
        if (comptime has_bool) if (base == .boolean) return str(if (base.boolean) "true" else "false");
        if (comptime has_fn) if (base == .callable) return FuncProtoOps.method(name, base, args);
        if (comptime has_col) if (base == .collection) return dispatchCollectionMethod(name, base, args);
        CallableProps.failMethod(name, base);
    }

    // Capture the initial length, never a backing slice. A callback can
    // reallocate the array or remove the item currently being processed.
    fn iterate(comptime name: []const u8, a: *Collection, args: []const V) V {
        if (arg(args, 0) != .callable) fail("array callback must be a function");
        const fn_value = args[0].callable;
        const original = V{ .collection = a };
        const len = a.items.len;
        var start: usize = 0;
        var acc: V = .undef;
        if (comptime eq(u8, name, "reduce")) {
            if (args.len > 1) acc = args[1].read() else {
                if (len == 0) fail("empty reduce without initial value");
                acc = a.items[0].read();
                start = 1;
            }
        }
        var output_items: std.ArrayList(V) = .empty;
        defer output_items.deinit(allocator);
        for (start..len) |i| {
            const finding = comptime eq(u8, name, "find") or eq(u8, name, "findIndex");
            if (i >= a.items.len and !finding) {
                if (comptime eq(u8, name, "map")) fail("sparse map output");
                continue;
            }
            const item: V = if (i < a.items.len) a.items[i].read() else .undef;
            defer item.drop();
            if (comptime eq(u8, name, "reduce")) {
                const next = fn_value.callback(&.{ acc, item, size(i), original });
                acc.replace(next);
                if (pending != null) {
                    acc.drop();
                    return .undef;
                }
                continue;
            }
            const value = fn_value.callback(&.{ item, size(i), original });
            if (pending != null) {
                value.drop();
                release(output_items.items);
                return .undef;
            }
            if (comptime eq(u8, name, "map")) {
                output_items.append(allocator, value) catch @panic("out of memory");
            } else if (comptime eq(u8, name, "forEach")) {
                value.drop();
            } else {
                const pass = value.truth();
                if (comptime eq(u8, name, "filter")) {
                    if (pass) output_items.append(allocator, item.read()) catch @panic("out of memory");
                } else if (comptime eq(u8, name, "every")) {
                    if (!pass) return boolean(false);
                } else if (pass) {
                    if (comptime eq(u8, name, "some")) return boolean(true);
                    if (comptime eq(u8, name, "find")) return item.read();
                    return size(i);
                }
            }
        }
        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) return Collection.make(true, output_items.items);
        if (comptime eq(u8, name, "some")) return boolean(false);
        if (comptime eq(u8, name, "every")) return boolean(true);
        if (comptime eq(u8, name, "findIndex")) return num(-1);
        return acc;
    }
    fn array(comptime name: []const u8, base: V, a: *Collection, args: []const V) V {
        inline for (.{ "map", "filter", "reduce", "forEach", "some", "every", "find", "findIndex" }) |method_name| {
            if (comptime eq(u8, name, method_name)) return iterate(name, a, args);
        }
        if (ArrayExtra.method(name, base, a, args)) |res| return res;
        const items = a.items;
        const first = arg(args, 0);
        if (comptime eq(u8, name, "at")) {
            const i = at(first, items.len) orelse return .undef;
            return items[i].read();
        }
        if (comptime eq(u8, name, "slice")) {
            const start = position(first, items.len, 0, true);
            const end = position(arg(args, 1), items.len, items.len, true);
            const result = Collection.make(true, &.{});
            result.collection.allocItems(end -| start);
            for (result.collection.items, 0..) |*slot, i| slot.* = items[start + i].read();
            return result;
        }
        if (comptime eq(u8, name, "indexOf") or eq(u8, name, "includes")) {
            const includes = comptime eq(u8, name, "includes");
            const start = position(arg(args, 1), items.len, 0, true);
            for (items[start..], start..) |v, i| {
                if (v.same(first) or (includes and v == .num and first == .num and std.math.isNan(v.num) and std.math.isNan(first.num)))
                    return if (includes) boolean(true) else size(i);
            }
            return if (includes) boolean(false) else num(-1);
        }
        if (comptime eq(u8, name, "join")) {
            if (items.len == 0) return str("");
            var sep_buf: [64]u8 = undefined;
            const sep = if (first == .undef) "," else asText(first, &sep_buf);
            if (items.len == 1) return if (items[0] == .nil or items[0] == .undef) str("") else if (items[0] == .str) items[0].read() else String.copy(asText(items[0], &sep_buf));
            var est = std.math.mul(usize, sep.len, items.len - 1) catch @panic("out of memory");
            for (items) |v| est +|= if (v == .str) v.str.bytes.len else if (v == .nil or v == .undef) 0 else 8;
            var buf: std.ArrayList(u8) = .empty;
            buf.ensureTotalCapacity(allocator, @min(est, 1024 * 1024)) catch @panic("out of memory");
            for (items, 0..) |v, i| {
                if (i > 0) buf.appendSlice(allocator, sep) catch @panic("out of memory");
                if (v == .nil or v == .undef) continue;
                var tmp: [64]u8 = undefined;
                buf.appendSlice(allocator, asText(v, &tmp)) catch @panic("out of memory");
            }
            if (buf.items.len <= 1) {
                const res = String.copy(buf.items);
                buf.deinit(allocator);
                return res;
            }
            return String.adopt(buf.toOwnedSlice(allocator) catch @panic("out of memory"));
        }
        if (comptime eq(u8, name, "push")) {
            if (a.is_frozen or !a.is_extensible) return Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            for (args) |v| CollectionOps.checkCycle(a, v);
            const old_len = a.items.len;
            a.resizeItems(old_len + args.len);
            for (args, old_len..) |v, i| a.items[i] = v.read();
            return size(a.items.len);
        }
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(a, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(a, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(a, .entries);
        if (comptime eq(u8, name, "pop")) {
            if (a.is_frozen or a.is_sealed) return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed array");
            if (items.len == 0) return .undef;
            const last = items[items.len - 1];
            a.resizeItems(items.len - 1);
            return last;
        }
        fail("unsupported array method");
    }

    inline fn isAscii(bytes: []const u8) bool {
        for (bytes) |b| if (b >= 0x80) return false;
        return true;
    }
    // Text is stored as UTF-8. JavaScript offsets count UTF-16 code units.
    fn units(bytes: []const u8) []u16 {
        return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail("invalid UTF-8");
    }
    fn fromUnits(s: []const u16) V {
        if (s.len == 0) return str("");
        if (s.len == 1 and s[0] < 128) return str(ascii_chars[s[0]..][0..1]);
        return String.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, s) catch fail("isolated UTF-16 surrogate"));
    }
    fn stringProperty(bytes: []const u8, key: []const u8) V {
        if (eq(u8, key, "length")) return size(if (isAscii(bytes)) bytes.len else std.unicode.calcUtf16LeLen(bytes) catch fail("invalid UTF-8"));
        if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef;
        for (key) |c| if (c < '0' or c > '9') return .undef;
        const i = std.fmt.parseInt(usize, key, 10) catch return .undef;
        if (isAscii(bytes)) return if (i < bytes.len) str(ascii_chars[bytes[i]..][0..1]) else .undef;
        const s = units(bytes);
        defer allocator.free(s);
        return if (i < s.len) fromUnits(s[i..][0..1]) else .undef;
    }
    fn string(comptime name: []const u8, base: V, args: []const V) V {
        const bytes = base.str.bytes;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "valueOf") or eq(u8, name, "toWellFormed")) return base.read();
        if (comptime eq(u8, name, "isWellFormed")) return boolean(true);
        if (comptime eq(u8, name, "repeat")) return StringExtra.repeat(base, args);
        if (comptime eq(u8, name, "concat")) return StringExtra.concat(base, args);
        if (comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toUpperCase") or eq(u8, name, "toLocaleLowerCase") or eq(u8, name, "toLocaleUpperCase"))
            return StringExtra.changeCase(base, comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toLocaleLowerCase"));
        if (isAscii(bytes)) if (StringExtra.unitMethod(u8, name, base, bytes, args)) |res| return res;
        const s = units(bytes);
        defer allocator.free(s);
        if (StringExtra.unitMethod(u16, name, base, s, args)) |res| return res;
        if (StringExtra.method(name, base, s, args)) |res| return res;
        fail("unsupported string method: " ++ name);
    }
};
