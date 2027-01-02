// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const BufferVarInt = _zls.BufferVarInt;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const NumberFmt = _zls.NumberFmt;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const PromiseComb = _zls.PromiseComb;
const StringExtra = _zls.StringExtra;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
// @jex-zls:end
pub const ErrorExtra = struct {
    fn extractCause(opt: V) ?V {
        if (opt.isCol() and opt.asCol().kind == .object) {
            if (opt.asCol().lookup("cause")) |slot| return slot.read();
        }
        return null;
    }

    fn finishError(err_name: []const u8, msg_v: V, errs: ?V, opt: V) V {
        var pack: Pack = .{};
        defer pack.free();
        const text = if (msg_v.isUndef())
            str("")
        else if (msg_v.isStr())
            msg_v.read()
        else
            plus(str(""), msg_v.read());
        for ([_]V{ str("name"), str(err_name), str("message"), text }) |v| pack.add(v);
        if (errs) |arr| for ([_]V{ str("errors"), arr }) |v| pack.add(v);
        if (extractCause(opt)) |c| for ([_]V{ str("cause"), c }) |v| pack.add(v);
        const value = Collection.make(false, pack.values.items);
        value.asCol().is_error = true;
        CallStack.attach(value.asCol());
        return value;
    }

    fn makeSpecificError(comptime err_name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        return finishError(err_name, Builtins.arg(args, 0), null, Builtins.arg(args, 1));
    }

    fn makeAggregateError(args: []const V) V {
        defer Builtins.release(args);
        const errors_src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(errors_src)) {
            return Flow.throwError("TypeError", "AggregateError errors is not iterable");
        }
        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(errors_src);
        defer iter.deinit();
        while (iter.next()) |item| pack.add(item);

        return finishError(
            "AggregateError",
            Builtins.arg(args, 1),
            Collection.make(true, pack.values.items),
            Builtins.arg(args, 2),
        );
    }

    fn isErrorNamed(comptime err_name: []const u8, value: V) V {
        defer value.drop();
        if (!value.isCol() or !value.asCol().is_error) return boolean(false);
        var cursor = value.asCol().class_id;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            if (Class.table[id].builtin_error) |bn| {
                if (std.mem.eql(u8, bn, err_name)) return boolean(true);
            }
        }

        if (value.asCol().lookup("name")) |slot| {
            if (slot.isStr() and std.mem.eql(u8, slot.asStr().bytes, err_name)) {
                return boolean(true);
            }
        }

        return boolean(false);
    }
};

pub const GlobalStatics = struct {
    const BASE_ID: u32 = 0x7F00_0000;
    const OBJ_ID: u32 = BASE_ID + 1;

    fn wrapFn(comptime f: *const fn ([]const V) V, comptime arity: u16, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                return f(frame.args);
            }
        };

        return V.makeCall(.{ .code = S.run, .arity = arity, .named = BASE_ID + id, .env = null });
    }

    fn wrapTag(comptime f: anytype, comptime tag: anytype, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                if (@TypeOf(tag) == IterMode) {
                    return f(tag, frame.args);
                }
                return f(frame.args, tag);
            }
        };

        return V.makeCall(.{ .code = S.run, .arity = 1, .named = BASE_ID + id, .env = null });
    }

    fn objHasOwnStatic(frame: Frame) V {
        const key = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        return Objects.objectHasOwn(&.{ frame.receiver.read(), key });
    }

    fn objToStringStatic(frame: Frame) V {
        Builtins.release(frame.args);
        return str("function Object() { [native code] }");
    }

    fn attachObject(p: *Collection) void {
        inline for (.{
            .{ "keys", .keys, 100 },
            .{ "values", .values, 101 },
            .{ "entries", .entries, 102 },
        }) |e| CallableProps.appendRaw(p, str(e[0]), wrapTag(Objects.objectEnum, @as(IterMode, e[1]), e[2]));
        inline for (.{
            .{ "fromEntries", Objects.objectFromEntries, 1, 103 },
            .{ "assign", Objects.objectAssign, 2, 104 },
            .{ "hasOwn", Objects.objectHasOwn, 2, 105 },
            .{ "is", Objects.objectIs, 2, 106 },
            .{ "create", ObjectExtra.create, 2, 107 },
            .{ "defineProperty", ObjectExtra.defineProperty, 3, 108 },
            .{ "defineProperties", Es2025Extra.defineProperties, 2, 109 },
            .{ "getOwnPropertyNames", ObjectExtra.getOwnPropertyNames, 1, 110 },
            .{ "getOwnPropertyDescriptor", ObjectExtra.getOwnPropertyDescriptor, 2, 111 },
            .{ "getOwnPropertyDescriptors", Es2025Extra.getOwnPropertyDescriptors, 1, 112 },
            .{ "getPrototypeOf", ObjectExtra.getPrototypeOf, 1, 113 },
            .{ "setPrototypeOf", ObjectExtra.setPrototypeOf, 2, 114 },
            .{ "freeze", ObjectExtra.freeze, 1, 115 },
            .{ "isFrozen", ObjectExtra.isFrozen, 1, 116 },
            .{ "seal", ObjectExtra.seal, 1, 117 },
            .{ "isSealed", ObjectExtra.isSealed, 1, 118 },
            .{ "preventExtensions", ObjectExtra.preventExtensions, 1, 119 },
            .{ "isExtensible", ObjectExtra.isExtensible, 1, 120 },
            .{ "groupBy", ObjectExtra.groupBy, 2, 121 },
        }) |e| CallableProps.appendRaw(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
        if (comptime feat.symbol) {
            CallableProps.appendRaw(p, str("getOwnPropertySymbols"), wrapFn(SymbolRuntime.getOwnPropertySymbols, 1, 122));
        }
        inline for (.{
            .{ "hasOwnProperty", objHasOwnStatic, 1, 123 },
            .{ "propertyIsEnumerable", objHasOwnStatic, 1, 124 },
            .{ "toString", objToStringStatic, 0, 125 },
        }) |e| {
            const fn_v = V.makeCall(.{ .code = e[1], .arity = e[2], .named = BASE_ID + e[3], .env = null });
            CallableProps.appendRaw(p, str(e[0]), fn_v);
        }
    }

    fn attachCommon(
        p: *Collection,
        comptime kind: enum { arr, str_t, num_t, sym, date, buf, u8a, prom },
    ) void {
        const put = CallableProps.appendRaw;
        switch (comptime kind) {
            .arr => inline for (.{
                .{ "isArray", Builtins.isArray, 1, 130 },
                .{ "from", Objects.arrayFrom, 1, 131 },
                .{ "of", Objects.arrayOf, 0, 132 },
            }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .str_t => inline for (.{
                .{ "fromCharCode", StringExtra.fromCharCode, 1, 135 },
                .{ "fromCodePoint", StringExtra.fromCodePoint, 1, 136 },
                .{ "raw", NumberFmt.stringRaw, 1, 137 },
            }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .num_t => {
                inline for (.{
                    .{ "isNaN", NumberBuiltin.numberIsNaN, 1, 140 },
                    .{ "isFinite", NumberBuiltin.numberIsFinite, 1, 141 },
                    .{ "isInteger", NumberBuiltin.numberIsInteger, 1, 142 },
                    .{ "isSafeInteger", NumberBuiltin.numberIsSafeInteger, 1, 143 },
                    .{ "parseInt", NumberBuiltin.parseInt, 2, 144 },
                    .{ "parseFloat", NumberBuiltin.parseFloat, 1, 145 },
                }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
                inline for (.{
                    .{ "MAX_VALUE", std.math.floatMax(f64) },
                    .{ "MIN_VALUE", 5e-324 },
                    .{ "MAX_SAFE_INTEGER", 9007199254740991.0 },
                    .{ "MIN_SAFE_INTEGER", -9007199254740991.0 },
                    .{ "EPSILON", std.math.floatEps(f64) },
                    .{ "NaN", std.math.nan(f64) },
                    .{ "POSITIVE_INFINITY", std.math.inf(f64) },
                    .{ "NEGATIVE_INFINITY", -std.math.inf(f64) },
                }) |c| put(p, str(c[0]), num(c[1]));
            },
            .sym => if (comptime feat.symbol) {
                inline for (.{
                    .{ "for", SymbolRuntime.forKey, 1, 150 },
                    .{ "keyFor", SymbolRuntime.keyFor, 1, 151 },
                }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
                inline for (.{
                    .{ "iterator", SymbolRuntime.ITERATOR_ID, "Symbol.iterator" },
                    .{ "asyncIterator", SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator" },
                    .{ "toStringTag", SymbolRuntime.TO_STRING_TAG_ID, "Symbol.toStringTag" },
                    .{ "dispose", SymbolRuntime.DISPOSE_ID, "Symbol.dispose" },
                    .{ "asyncDispose", SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose" },
                    .{ "hasInstance", SymbolRuntime.HAS_INSTANCE_ID, "Symbol.hasInstance" },
                    .{ "species", SymbolRuntime.SPECIES_ID, "Symbol.species" },
                    .{ "toPrimitive", SymbolRuntime.TO_PRIMITIVE_ID, "Symbol.toPrimitive" },
                }) |wk| put(p, str(wk[0]), SymbolRuntime.makeWellKnown(wk[1], wk[2]));
            },
            .date => if (comptime feat.date) inline for (.{
                .{ "now", DateBuiltin.dateNow, 0, 155 },
                .{ "UTC", DateBuiltin.dateUtc, 7, 156 },
                .{ "parse", DateBuiltin.dateParse, 1, 157 },
            }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .buf => if (comptime feat.binary) {
                inline for (.{
                    .{ "alloc", true, 160 },
                    .{ "allocUnsafe", false, 161 },
                }) |e| put(p, str(e[0]), wrapTag(BufferBuiltin.bufferAlloc, @as(bool, e[1]), e[2]));
                inline for (.{
                    .{ "from", BufferBuiltin.bufferFrom, 1, 162 },
                    .{ "isBuffer", BufferOps.isBuffer, 1, 163 },
                    .{ "concat", BufferOps.bufferConcat, 1, 164 },
                    .{ "byteLength", BufferOps.byteLength, 1, 165 },
                    .{ "compare", BufferOps.bufferCompare, 2, 166 },
                    .{ "isEncoding", BufferVarInt.isEncoding, 1, 167 },
                    .{ "of", BufferVarInt.bufOf, 0, 168 },
                }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3]));
            },
            .u8a => if (comptime feat.binary) inline for (.{
                .{ "from", BufferOps.uint8From, 1, 170 },
                .{ "of", BufferOps.uint8Of, 0, 171 },
            }) |e| put(p, str(e[0]), wrapFn(e[1], e[2], e[3])),
            .prom => if (comptime feat.async_rt) inline for (.{
                .{ "resolve", "resolve", 1, 175 },
                .{ "reject", "reject", 1, 176 },
                .{ "all", "all", 1, 177 },
                .{ "allSettled", "allSettled", 1, 178 },
                .{ "race", "race", 1, 179 },
                .{ "any", "any", 1, 180 },
                .{ "try", "tryCall", 1, 181 },
                .{ "withResolvers", "withResolvers", 0, 182 },
            }) |e| if (comptime @hasDecl(PromiseComb, e[1]))
                put(p, str(e[0]), wrapFn(@field(PromiseComb, e[1]), e[2], e[3])),
        }
    }
};
