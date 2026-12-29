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
            if (comptime eq(u8, name, "error_new_SuppressedError")) return Es2025Extra.makeSuppressedError(args);
            if (comptime eq(u8, name, "error_isError")) return Es2025Extra.isError(args);
            if (comptime eq(u8, name, "object_create")) return ObjectExtra.create(args);
            if (comptime eq(u8, name, "object_defineProperty")) return ObjectExtra.defineProperty(args);
            if (comptime eq(u8, name, "object_defineProperties")) return Es2025Extra.defineProperties(args);
            if (comptime eq(u8, name, "object_getOwnPropertyNames")) return ObjectExtra.getOwnPropertyNames(args);
            if (comptime eq(u8, name, "object_getOwnPropertyDescriptor")) return ObjectExtra.getOwnPropertyDescriptor(args);
            if (comptime eq(u8, name, "object_getOwnPropertyDescriptors")) return Es2025Extra.getOwnPropertyDescriptors(args);
            if (comptime eq(u8, name, "object_getPrototypeOf")) return ObjectExtra.getPrototypeOf(args);
            if (comptime eq(u8, name, "object_setPrototypeOf")) return ObjectExtra.setPrototypeOf(args);
            if (comptime eq(u8, name, "object_call")) return Es2025Extra.objectCall(args);
            if (comptime eq(u8, name, "dispose_check")) {
                const is_a = arg(args, 1).truthy();
                const val = arg(args, 0).read();
                release(args);
                return Es2025Extra.checkDisposable(val, is_a);
            }
            if (comptime eq(u8, name, "dispose_sync")) {
                Es2025Extra.disposeSync(arg(args, 0));
                release(args);
                return .undef;
            }
            if (comptime eq(u8, name, "dispose_async")) {
                const p = Es2025Extra.disposeAsync(arg(args, 0));
                release(args);
                return p;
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
            if (comptime eq(u8, name, "object_freeze")) return ObjectExtra.freeze(args);
            if (comptime eq(u8, name, "object_isFrozen")) return ObjectExtra.isFrozen(args);
            if (comptime eq(u8, name, "object_seal")) return ObjectExtra.seal(args);
            if (comptime eq(u8, name, "object_isSealed")) return ObjectExtra.isSealed(args);
            if (comptime eq(u8, name, "object_preventExtensions")) return ObjectExtra.preventExtensions(args);
            if (comptime eq(u8, name, "object_isExtensible")) return ObjectExtra.isExtensible(args);
            if (comptime eq(u8, name, "object_groupBy")) return ObjectExtra.groupBy(args);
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
            if (comptime eq(u8, name, "global_BigInt")) return BigIntBuiltin.call(args);
            if (comptime eq(u8, name, "bigint_asIntN")) return BigIntBuiltin.asIntN(args);
            if (comptime eq(u8, name, "bigint_asUintN")) return BigIntBuiltin.asUintN(args);
            if (comptime eq(u8, name, "process_hrtime_bigint")) return BigIntBuiltin.hrtimeBigInt(args);
        }
        if (comptime feat.symbol) {
            if (comptime eq(u8, name, "global_Symbol")) return SymbolRuntime.call(args);
            if (comptime eq(u8, name, "symbol_for")) return SymbolRuntime.forKey(args);
            if (comptime eq(u8, name, "symbol_keyFor")) return SymbolRuntime.keyFor(args);
            if (comptime eq(u8, name, "object_getOwnPropertySymbols")) return SymbolRuntime.getOwnPropertySymbols(args);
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
            if (comptime eq(u8, name, "json_parse")) return JsonBuiltin.parse(args);
            if (comptime eq(u8, name, "json_stringify")) return JsonBuiltin.stringify(args);
            if (comptime eq(u8, name, "json_rawJSON")) return JsonBuiltin.rawJSON(args);
            if (comptime eq(u8, name, "json_isRawJSON")) return JsonBuiltin.isRawJSON(args);
        }
        if (comptime eq(u8, name, "object_keys")) return Objects.objectEnum(.keys, args);
        if (comptime eq(u8, name, "object_values")) return Objects.objectEnum(.values, args);
        if (comptime eq(u8, name, "object_entries")) return Objects.objectEnum(.entries, args);
        if (comptime eq(u8, name, "object_fromEntries")) return Objects.objectFromEntries(args);
        if (comptime eq(u8, name, "object_assign")) return Objects.objectAssign(args);
        if (comptime eq(u8, name, "object_hasOwn")) return Objects.objectHasOwn(args);
        if (comptime eq(u8, name, "object_is")) return Objects.objectIs(args);
        if (comptime eq(u8, name, "array_from")) return Objects.arrayFrom(args);
        if (comptime eq(u8, name, "array_of")) return Objects.arrayOf(args);
        if (comptime eq(u8, name, "array_new")) return Objects.arrayNew(args);
        if (comptime eq(u8, name, "proto_object")) return Objects.protoSentinel(0, args);
        if (comptime eq(u8, name, "proto_array")) return Objects.protoSentinel(1, args);
        if (comptime eq(u8, name, "proto_string")) return Objects.protoSentinel(2, args);
        if (comptime eq(u8, name, "proto_number")) return Objects.protoSentinel(3, args);
        if (comptime eq(u8, name, "proto_function")) return Objects.protoSentinel(4, args);
        if (comptime eq(u8, name, "global_this_obj")) return Objects.protoSentinel(5, args);
        if (comptime eq(u8, name, "class_def_computed")) return Class.defineComputed(args);
        if (comptime eq(u8, name, "get_callable_member")) return CallableProps.getCallableMember(args);
        if (comptime eq(u8, name, "call_computed")) return CallableProps.callComputed(args);
        inline for (.{
            .{ "global_Function_disabled", "EvalError", "Dynamic code generation is disabled in Jex AOT" },
            .{ "global_addEventListener_stub", "ReferenceError", "addEventListener is not defined" },
            .{ "process_binding_stub", "Error", "process.binding is not supported in Jex" },
        }) |st| if (comptime eq(u8, name, st[0])) {
            release(args);
            return Flow.throwError(st[1], st[2]);
        };
        if (comptime eq(u8, name, "noop_ctor")) {
            release(args);
            return .undef;
        }
        if (comptime eq(u8, name, "template_obj")) return Objects.templateObj(args);
        if (comptime eq(u8, name, "string_fromCharCode")) return StringExtra.fromCharCode(args);
        if (comptime eq(u8, name, "string_fromCodePoint")) return StringExtra.fromCodePoint(args);
        if (comptime feat.obj_extra) if (comptime eq(u8, name, "string_raw")) return NumberFmt.stringRaw(args);
        if (comptime eq(u8, name, "global_Number")) return NumberBuiltin.numberCall(args);
        if (comptime eq(u8, name, "global_String")) return NumberBuiltin.stringCall(args);
        if (comptime eq(u8, name, "global_Boolean")) return NumberBuiltin.booleanCall(args);
        if (comptime eq(u8, name, "global_isNaN")) return NumberBuiltin.globalIsNaN(args);
        if (comptime eq(u8, name, "global_isFinite")) return NumberBuiltin.globalIsFinite(args);
        if (comptime eq(u8, name, "global_parseInt") or eq(u8, name, "number_parseInt")) return NumberBuiltin.parseInt(args);
        if (comptime eq(u8, name, "global_parseFloat") or eq(u8, name, "number_parseFloat")) return NumberBuiltin.parseFloat(args);
        if (comptime eq(u8, name, "number_isNaN")) return NumberBuiltin.numberIsNaN(args);
        if (comptime eq(u8, name, "number_isFinite")) return NumberBuiltin.numberIsFinite(args);
        if (comptime eq(u8, name, "number_isInteger")) return NumberBuiltin.numberIsInteger(args);
        if (comptime eq(u8, name, "number_isSafeInteger")) return NumberBuiltin.numberIsSafeInteger(args);
        if (comptime feat.date) {
            if (comptime eq(u8, name, "date_new")) return DateBuiltin.dateNew(args);
            if (comptime eq(u8, name, "date_call")) return DateBuiltin.dateCall(args);
            if (comptime eq(u8, name, "date_now")) return DateBuiltin.dateNow(args);
            if (comptime eq(u8, name, "date_UTC")) return DateBuiltin.dateUtc(args);
            if (comptime eq(u8, name, "date_parse")) return DateBuiltin.dateParse(args);
        }
        if (comptime feat.regex) {
            if (comptime eq(u8, name, "regex_new")) return RegexBuiltin.create(args, true);
            if (comptime eq(u8, name, "regex_call")) return RegexBuiltin.create(args, false);
        }
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "array_fromAsync")) return AsyncIterOps.arrayFromAsync(args);
            if (comptime eq(u8, name, "promise_new")) return PromiseBuiltin.newPromise(args);
            if (comptime eq(u8, name, "promise_resolve")) return PromiseComb.resolve(args);
            if (comptime eq(u8, name, "promise_reject")) return PromiseComb.reject(args);
            if (comptime eq(u8, name, "promise_try")) return PromiseComb.tryCall(args);
            if (comptime eq(u8, name, "promise_withResolvers")) return PromiseComb.withResolvers(args);
            if (comptime eq(u8, name, "promise_all")) return PromiseComb.all(args);
            if (comptime eq(u8, name, "promise_allSettled")) return PromiseComb.allSettled(args);
            if (comptime eq(u8, name, "promise_race")) return PromiseComb.race(args);
            if (comptime eq(u8, name, "promise_any")) return PromiseComb.any(args);
            if (comptime eq(u8, name, "global_queueMicrotask")) return PromiseBuiltin.queueMicrotask(args);
            if (comptime eq(u8, name, "global_setTimeout")) return EventLoop.scheduleTimer(args, false);
            if (comptime eq(u8, name, "global_clearTimeout")) return EventLoop.clearTimer(args);
            if (comptime eq(u8, name, "global_setInterval")) return EventLoop.scheduleTimer(args, true);
            if (comptime eq(u8, name, "global_clearInterval")) return EventLoop.clearTimer(args);
            if (comptime eq(u8, name, "global_setImmediate")) return EventLoop.scheduleImmediate(args);
            if (comptime eq(u8, name, "global_clearImmediate")) return EventLoop.clearImmediate(args);
            if (comptime eq(u8, name, "perf_now")) return EventLoop.performanceNow(args);
        }
        if (comptime feat.binary) {
            if (comptime eq(u8, name, "uint8_new")) return BufferBuiltin.uint8New(args);
            if (comptime eq(u8, name, "uint8_from")) return BufferOps.uint8From(args);
            if (comptime eq(u8, name, "uint8_of")) return BufferOps.uint8Of(args);
            if (comptime eq(u8, name, "buffer_alloc")) return BufferBuiltin.bufferAlloc(args, true);
            if (comptime eq(u8, name, "buffer_allocUnsafe")) return BufferBuiltin.bufferAlloc(args, false);
            if (comptime eq(u8, name, "buffer_from")) return BufferBuiltin.bufferFrom(args);
            if (comptime eq(u8, name, "buffer_concat")) return BufferOps.bufferConcat(args);
            if (comptime eq(u8, name, "buffer_isBuffer")) return BufferOps.isBuffer(args);
            if (comptime eq(u8, name, "buffer_isEncoding")) return BufferVarInt.isEncoding(args);
            if (comptime eq(u8, name, "buffer_of")) return BufferVarInt.bufOf(args);
            if (comptime eq(u8, name, "buffer_poolSize")) {
                release(args);
                return num(BufferVarInt.pool_size);
            }
            if (comptime eq(u8, name, "buffer_byteLength")) return BufferOps.byteLength(args);
            if (comptime eq(u8, name, "buffer_compare")) return BufferOps.bufferCompare(args);
        }
        if (comptime feat.lang_ops) if (comptime eq(u8, name, "forin_keys")) return LangOps.forInKeys(args);
        if (NodeDispatch.call(name, args)) |res| return res;
        fail("unknown built-in call");
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyHooks.callProxyMethod(name, base, args);
        if (base == .collection and base.collection.kind == .object) {
            if (base.collection.lookup(name)) |slot| return CallableProps.invokeSlot(slot, base, args);
            if (LangOps.lookupAccessor(base.collection, "\x00g:", name)) |g| {
                const fv = if (g.* == .callable) g.callable.callWithReceiver(base, &.{}) else V.undef;
                return CallableProps.invokeVal(fv, base, args);
            }
            if (base.collection.class_id != null) {
                if (Class.tryCall(name, base.collection.class_id.?, base, args)) |res| return res;
                if (CallableProps.lookupProtoProp(base, base.collection, name)) |fv| return CallableProps.invokeVal(fv, base, args);
                base.drop();
                release(args);
                fail("unknown class method");
            }
            if (CallableProps.lookupProtoProp(base, base.collection, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        }
        if (base == .callable) {
            if (CallableProps.lookupCallableMethodVal(base, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        }
        if (base == .collection and base.collection.props != null) {
            if (CallableProps.lookupMethodVal(base, base.collection.props.?, name)) |fv| return CallableProps.invokeVal(fv, base, args);
        }
        defer base.drop();
        defer release(args);
        if (comptime eq(u8, name, "hasOwnProperty")) return Objects.objectHasOwn(&.{ base.read(), arg(args, 0).read() });
        if (base == .str) {
            if (comptime feat.intl) {
                if (comptime eq(u8, name, "normalize")) return IntlBuiltin.stringNormalize(base, args);
                if (comptime eq(u8, name, "localeCompare")) return IntlBuiltin.stringLocaleCompare(base, args);
            }
            return string(name, base, args);
        }
        if (base == .num) {
            if (comptime feat.intl) if (comptime eq(u8, name, "toLocaleString")) return IntlBuiltin.numberToLocaleString(base, args);
            return NumberBuiltin.numberMethod(name, base.num, args);
        }
        if (base == .boolean and comptime eq(u8, name, "toString")) return str(if (base.boolean) "true" else "false");
        if (base == .callable) {
            if (comptime feat.obj_extra) return FuncProtoOps.method(name, base, args);
        }
        if (base == .collection) {
            return switch (base.collection.kind) {
                .array => array(name, base, base.collection, args),
                .map => Collections.mapMethod(name, base, args),
                .set => Collections.setMethod(name, base, args),
                .weak_map => if (comptime feat.weak) WeakCollections.weakMapMethod(name, base, args) else unreachable,
                .weak_set => if (comptime feat.weak) WeakCollections.weakSetMethod(name, base, args) else unreachable,
                .bigint => if (comptime feat.bigint) BigIntBuiltin.method(name, base, args) else unreachable,
                .symbol => if (comptime feat.symbol) SymbolRuntime.method(name, base, args) else unreachable,
                .iterator => blk: {
                    if (comptime feat.obj_extra) if (IteratorHelpers.method(name, base, args)) |res| break :blk res;
                    break :blk Collections.iteratorMethod(name, base);
                },
                .date => if (comptime feat.date) blk: {
                    if (comptime feat.intl) {
                        if (comptime eq(u8, name, "toLocaleString")) break :blk IntlBuiltin.dateToLocaleString(base, args, .full);
                        if (comptime eq(u8, name, "toLocaleDateString")) break :blk IntlBuiltin.dateToLocaleString(base, args, .date_only);
                        if (comptime eq(u8, name, "toLocaleTimeString")) break :blk IntlBuiltin.dateToLocaleString(base, args, .time_only);
                    }
                    break :blk DateBuiltin.method(name, base, args);
                } else unreachable,
                .regexp => if (comptime feat.regex) RegexBuiltin.method(name, base, args) else unreachable,
                .promise => if (comptime feat.async_rt) PromiseBuiltin.method(name, base, args) else unreachable,
                .bytes => if (comptime feat.binary) BufferOps.method(name, base, args) else unreachable,
                .url => if (comptime feat.url) UrlBuiltin.method(name, base, args) else unreachable,
                .search_params => if (comptime feat.url) UrlParamsBuiltin.method(name, base, args) else unreachable,
                .text_codec => if (comptime feat.binary) TextCodecBuiltin.method(name, base, args) else unreachable,
                .crypto_hash => if (comptime feat.crypto) NodeCrypto.method(name, base, args) else unreachable,
                .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params => NodeDispatch.extendedMethod(name, base, args),
                .async_frame => if (comptime feat.async_rt) blk: {
                    if (comptime feat.obj_extra) if (base.collection.async_frame.?.gen_mode == .sync_gen) {
                        if (IteratorHelpers.method(name, base, args)) |res| break :blk res;
                    };
                    break :blk GeneratorOps.method(name, base, args);
                } else unreachable,
                .proxy => unreachable,
                .object => blk: {
                    if (comptime feat.obj_extra) {
                        if (IteratorHelpers.isHelperObj(base.collection)) {
                            if (IteratorHelpers.method(name, base, args)) |res| break :blk res;
                        }
                        if (comptime eq(u8, name, "toString")) break :blk ObjectProtoOps.toStringCall(&.{base.read()});
                        if (comptime eq(u8, name, "valueOf")) break :blk base.read();
                    }
                    fail("method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance");
                },
            };
        }
        fail("method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance");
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
            result.collection.items = allocator.alloc(V, end -| start) catch @panic("out of memory");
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
            var sep_buf: [64]u8 = undefined;
            const sep = if (first == .undef) "," else asText(first, &sep_buf);
            var buf: std.ArrayList(u8) = .empty;
            for (items, 0..) |v, i| {
                if (i > 0) buf.appendSlice(allocator, sep) catch @panic("out of memory");
                if (v == .nil or v == .undef) continue;
                var tmp: [64]u8 = undefined;
                buf.appendSlice(allocator, asText(v, &tmp)) catch @panic("out of memory");
            }
            return String.adopt(buf.toOwnedSlice(allocator) catch @panic("out of memory"));
        }
        if (comptime eq(u8, name, "push")) {
            if (a.is_frozen or !a.is_extensible) return Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            for (args) |v| if (v.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(a)) fail("cyclic reference");
            };
            a.items = allocator.realloc(items, items.len + args.len) catch @panic("out of memory");
            for (args, items.len..) |v, i| a.items[i] = v.read();
            return size(a.items.len);
        }
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(a, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(a, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(a, .entries);
        if (comptime eq(u8, name, "pop")) {
            if (a.is_frozen or a.is_sealed) return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed array");
            if (items.len == 0) return .undef;
            const last = items[items.len - 1];
            a.items = allocator.realloc(items, items.len - 1) catch @panic("out of memory");
            return last;
        }
        fail("unsupported array method");
    }

    // Text is stored as UTF-8. JavaScript offsets count UTF-16 code units.
    fn units(bytes: []const u8) []u16 {
        return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail("invalid UTF-8");
    }
    fn fromUnits(s: []const u16) V {
        return String.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, s) catch fail("isolated UTF-16 surrogate"));
    }
    fn stringProperty(bytes: []const u8, key: []const u8) V {
        if (eq(u8, key, "length")) return size(std.unicode.calcUtf16LeLen(bytes) catch fail("invalid UTF-8"));
        if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef;
        for (key) |c| if (c < '0' or c > '9') return .undef;
        const i = std.fmt.parseInt(usize, key, 10) catch return .undef;
        const s = units(bytes);
        defer allocator.free(s);
        return if (i < s.len) fromUnits(s[i..][0..1]) else .undef;
    }
    fn string(comptime name: []const u8, base: V, args: []const V) V {
        const bytes = base.str.bytes;
        const first = arg(args, 0);
        const second = arg(args, 1);
        if (comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toUpperCase") or eq(u8, name, "toLocaleLowerCase") or eq(u8, name, "toLocaleUpperCase")) {
            const lower = comptime eq(u8, name, "toLowerCase") or eq(u8, name, "toLocaleLowerCase");
            for (bytes) |byte| if (!std.ascii.isAscii(byte)) fail("case conversion requires ASCII");
            const out = allocator.dupe(u8, bytes) catch @panic("out of memory");
            for (out) |*b| b.* = if (lower) std.ascii.toLower(b.*) else std.ascii.toUpper(b.*);
            return String.adopt(out);
        }
        const s = units(bytes);
        defer allocator.free(s);
        if (StringExtra.method(name, base, s, args)) |res| return res;
        if (comptime eq(u8, name, "trim")) {
            return fromUnits(std.mem.trim(u16, s, &NumberBuiltin.spaces));
        }
        if (comptime eq(u8, name, "slice") or eq(u8, name, "substring")) {
            const slice = comptime eq(u8, name, "slice");
            const start = position(first, s.len, 0, slice);
            const end = position(second, s.len, s.len, slice);
            return fromUnits(s[if (slice) start else @min(start, end)..@max(start, end)]);
        }
        if (comptime eq(u8, name, "at") or eq(u8, name, "charAt") or eq(u8, name, "charCodeAt")) {
            if (comptime !eq(u8, name, "at")) {
                const n = integer(first);
                if (n < 0 or n >= @as(f64, @floatFromInt(s.len))) return if (comptime eq(u8, name, "charAt")) str("") else num(nan);
            }
            const i = at(first, s.len) orelse return .undef;
            if (comptime eq(u8, name, "charCodeAt")) return size(s[i]);
            return fromUnits(s[i..][0..1]);
        }
        if (comptime eq(u8, name, "split")) {
            const raw_limit = if (second == .undef) 4294967295.0 else integer(second);
            const limit: usize = if (std.math.isFinite(raw_limit)) @intFromFloat(@mod(raw_limit, 4294967296.0)) else 0;
            if (limit == 0) return Collection.make(true, &.{});
            if (first == .undef) return Collection.make(true, &.{String.concat(bytes, "")});
            if (comptime feat.regex) if (first == .collection and first.collection.kind == .regexp)
                return RegexBuiltin.stringSplit(s, first.collection.regex.?, limit);
            var sbuf: [64]u8 = undefined;
            const sep = units(asText(first, &sbuf));
            defer allocator.free(sep);
            var fields: std.ArrayList(V) = .empty;
            if (sep.len == 0) {
                for (0..@min(s.len, limit)) |i| fields.append(allocator, fromUnits(s[i..][0..1])) catch @panic("out of memory");
            } else {
                var iter = std.mem.splitSequence(u16, s, sep);
                while (iter.next()) |field| {
                    fields.append(allocator, fromUnits(field)) catch @panic("out of memory");
                    if (fields.items.len == limit) break;
                }
            }
            defer fields.deinit(allocator);
            return Collection.make(true, fields.items);
        }
        if (first == .collection and first.collection.kind == .regexp) {
            if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes"))
                return Flow.throwError("TypeError", "First argument must not be a regular expression");
        }
        var buf: [64]u8 = undefined;
        const needle = units(asText(first, &buf));
        defer allocator.free(needle);
        const start = position(second, s.len, 0, false);
        if (comptime eq(u8, name, "startsWith")) return boolean(std.mem.startsWith(u16, s[start..], needle));
        if (comptime eq(u8, name, "endsWith")) return boolean(std.mem.endsWith(u16, s[0..position(second, s.len, s.len, false)], needle));
        if (comptime eq(u8, name, "includes") or eq(u8, name, "indexOf")) {
            const found = if (needle.len == 0) start else std.mem.findPos(u16, s, start, needle);
            if (comptime eq(u8, name, "includes")) return boolean(found != null);
            return if (found) |i| size(i) else num(-1);
        }
        fail("unsupported string method: " ++ name);
    }
};
