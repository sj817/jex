// Builtin global call dispatch and collection method routing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const BufferVarInt = _zls.BufferVarInt;
const BuiltinArray = _zls.BuiltinArray;
const Builtins = _zls.Builtins;
const BuiltinsMath = _zls.BuiltinsMath;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const GeneratorOps = _zls.GeneratorOps;
const IntlBuiltin = _zls.IntlBuiltin;
const IteratorHelpers = _zls.IteratorHelpers;
const JsonBuiltin = _zls.JsonBuiltin;
const LangOps = _zls.LangOps;
const NodeDispatch = _zls.NodeDispatch;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const ObjectProtoOps = _zls.ObjectProtoOps;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
// @jex-zls:end
pub const BuiltinsMathCall = struct {
    const col_methods = Builtins.col_methods;
    const hasDateMethod = Builtins.hasDateMethod;
    const hasBytesMethod = Builtins.hasBytesMethod;
    const array = BuiltinArray.array;
    const regexCall = BuiltinsMath.regexCall;
    const hasArrayMethod = Builtins.hasArrayMethod;
    const release = Builtins.release;
    const iter_helpers = Builtins.iter_helpers;
    const eq = std.mem.eql;
    const inList = Builtins.inList;
    const callCoreExtra = BuiltinsMath.callCoreExtra;

    fn callCoreAndObjects(comptime name: []const u8, args: []const V) ?V {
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
        inline for (.{
            .{ "object_fromEntries", "objectFromEntries" },
            .{ "object_assign", "objectAssign" },
            .{ "object_hasOwn", "objectHasOwn" },
            .{ "object_is", "objectIs" },
            .{ "array_from", "arrayFrom" },
            .{ "array_of", "arrayOf" },
            .{ "array_new", "arrayNew" },
            .{ "template_obj", "templateObj" },
        }) |p| {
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

        inline for (.{
            .{ "global_Number", "numberCall" },
            .{ "global_String", "stringCall" },
            .{ "global_Boolean", "booleanCall" },
            .{ "global_isNaN", "globalIsNaN" },
            .{ "global_isFinite", "globalIsFinite" },
            .{ "global_parseInt", "parseInt" },
            .{ "number_parseInt", "parseInt" },
            .{ "global_parseFloat", "parseFloat" },
            .{ "number_parseFloat", "parseFloat" },
            .{ "number_isNaN", "numberIsNaN" },
            .{ "number_isFinite", "numberIsFinite" },
            .{ "number_isInteger", "numberIsInteger" },
            .{ "number_isSafeInteger", "numberIsSafeInteger" },
        }) |p| {
            if (comptime eq(u8, name, p[0])) return @field(NumberBuiltin, p[1])(args);
        }

        if (comptime feat.date) {
            inline for (.{
                .{ "date_new", "dateNew" },
                .{ "date_call", "dateCall" },
                .{ "date_now", "dateNow" },
                .{ "date_UTC", "dateUtc" },
                .{ "date_parse", "dateParse" },
            }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(DateBuiltin, p[1])(args);
            }
        }
        return null;
    }

    fn callAsyncAndBinary(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "array_fromAsync")) {
                return AsyncIterOps.arrayFromAsync(args);
            }

            if (comptime eq(u8, name, "promise_new")) return PromiseBuiltin.newPromise(args);
            inline for (.{
                .{ "promise_resolve", "resolve" },
                .{ "promise_reject", "reject" },
                .{ "promise_try", "tryCall" },
                .{ "promise_withResolvers", "withResolvers" },
                .{ "promise_all", "all" },
                .{ "promise_allSettled", "allSettled" },
                .{ "promise_race", "race" },
                .{ "promise_any", "any" },
            }) |p| {
                if (comptime eq(u8, name, p[0])) return @field(PromiseComb, p[1])(args);
            }

            if (comptime eq(u8, name, "global_queueMicrotask")) {
                return PromiseBuiltin.queueMicrotask(args);
            }

            if (comptime eq(u8, name, "global_setTimeout") or eq(u8, name, "global_setInterval")) {
                return EventLoop.scheduleTimerObj(args, comptime eq(u8, name, "global_setInterval"));
            }

            inline for (.{
                .{ "global_clearTimeout", "clearTimer" },
                .{ "global_clearInterval", "clearTimer" },
                .{ "global_setImmediate", "scheduleImmediateObj" },
                .{ "global_clearImmediate", "clearImmediate" },
                .{ "perf_now", "performanceNow" },
            }) |p| {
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
            inline for (.{
                .{ "uint8_from", "uint8From" },
                .{ "uint8_of", "uint8Of" },
                .{ "buffer_concat", "bufferConcat" },
                .{ "buffer_isBuffer", "isBuffer" },
                .{ "buffer_byteLength", "byteLength" },
                .{ "buffer_compare", "bufferCompare" },
            }) |p| {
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
        return null;
    }

    fn call(comptime name: []const u8, args: []const V) V {
        if (callCoreAndObjects(name, args)) |res| return res;
        if (regexCall(name, args)) |res| return res;
        if (callAsyncAndBinary(name, args)) |res| return res;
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

        inline for (col_methods) |sp| if (comptime sp[1] and inList(sp[4], name))
            if (k == sp[0])
                return @field(sp[2], sp[3])(name, base, args);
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
        const has_ext = comptime if (@hasDecl(NodeDispatch, "hasExtendedMethod"))
            NodeDispatch.hasExtendedMethod(name)
        else
            false;
        if (has_ext) {
            return NodeDispatch.extendedMethod(name, base, args);
        }

        CallableProps.failMethod(name, base);
    }
};
