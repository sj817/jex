// Native ES2015 Reflect.*, Function/Object prototype methods,
// Annex B escape/unescape, and global navigator.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AtomicsBuiltin = _zls.AtomicsBuiltin;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const ErrorExtra = _zls.ErrorExtra;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const JsonBuiltin = _zls.JsonBuiltin;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
const SharedArrayBufferBuiltin = _zls.SharedArrayBufferBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const LegacyGlobals = struct {
    const hex_upper = "0123456789ABCDEF";

    fn isEscapeSafe(u: u16) bool {
        return (u >= 'A' and u <= 'Z') or
            (u >= 'a' and u <= 'z') or
            (u >= '0' and u <= '9') or
            u == '@' or u == '*' or u == '_' or u == '+' or u == '-' or u == '.' or u == '/';
    }

    fn hexVal(u: u16) ?u16 {
        if (u >= '0' and u <= '9') return u - '0';
        if (u >= 'a' and u <= 'f') return u - 'a' + 10;
        if (u >= 'A' and u <= 'F') return u - 'A' + 10;
        return null;
    }

    fn toStringArg(v: V) ?V {
        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol) {
                _ = Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
                return null;
            }
        }
        return NumberBuiltin.stringCall(&.{v.read()});
    }

    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const s_v = toStringArg(Builtins.arg(args, 0)) orelse return .undef;
        defer s_v.drop();
        const units = Builtins.units(s_v.asStr().bytes);
        defer allocator.free(units);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (units) |u| {
            if (isEscapeSafe(u)) {
                out.append(allocator, @intCast(u)) catch @panic("out of memory");
            } else if (u < 0x100) {
                out.appendSlice(
                    allocator,
                    &.{ '%', hex_upper[(u >> 4) & 0xF], hex_upper[u & 0xF] },
                ) catch @panic("out of memory");
            } else {
                out.appendSlice(allocator, &.{
                    '%',
                    'u',
                    hex_upper[(u >> 12) & 0xF],
                    hex_upper[(u >> 8) & 0xF],
                    hex_upper[(u >> 4) & 0xF],
                    hex_upper[u & 0xF],
                }) catch @panic("out of memory");
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn unescape(args: []const V) V {
        defer Builtins.release(args);
        const s_v = toStringArg(Builtins.arg(args, 0)) orelse return .undef;
        defer s_v.drop();
        const units = Builtins.units(s_v.asStr().bytes);
        defer allocator.free(units);
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < units.len) {
            if (units[i] == '%') {
                if (i + 5 < units.len and units[i + 1] == 'u') {
                    if (hexVal(units[i + 2])) |h0| {
                        if (hexVal(units[i + 3])) |h1| {
                            if (hexVal(units[i + 4])) |h2| {
                                if (hexVal(units[i + 5])) |h3| {
                                    const code_u16 = (h0 << 12) | (h1 << 8) | (h2 << 4) | h3;
                                    out.append(allocator, code_u16) catch @panic("out of memory");
                                    i += 6;
                                    continue;
                                }
                            }
                        }
                    }
                } else if (i + 2 < units.len) {
                    if (hexVal(units[i + 1])) |h0| {
                        if (hexVal(units[i + 2])) |h1| {
                            out.append(allocator, (h0 << 4) | h1) catch @panic("out of memory");
                            i += 3;
                            continue;
                        }
                    }
                }
            }
            out.append(allocator, units[i]) catch @panic("out of memory");
            i += 1;
        }
        return Builtins.fromUnits(out.items);
    }
};
pub const NavigatorOps = struct {
    const eq = std.mem.eql;
    const os_tag = @import("builtin").os.tag;

    fn getProperty(comptime prop: []const u8, args: []const V) V {
        defer Builtins.release(args);
        if (comptime eq(u8, prop, "hardwareConcurrency")) {
            return num(@floatFromInt(std.Thread.getCpuCount() catch 1));
        }
        if (comptime eq(u8, prop, "platform")) {
            const plat = if (os_tag == .windows)
                "Win32"
            else if (os_tag == .macos)
                "MacIntel"
            else
                "Linux x86_64";
            return str(plat);
        }
        if (comptime eq(u8, prop, "userAgent")) return str("Node.js/24");
        if (comptime eq(u8, prop, "language")) return str("en-US");
        if (comptime eq(u8, prop, "languages")) return Collection.make(true, &.{str("en-US")});
        return .undef;
    }
};
pub const GlobalThisOps = struct {
    const BASE_ID = GlobalStatics.BASE_ID;
    const wrapFn = GlobalStatics.wrapFn;

    fn wrapNamed(comptime is_math: bool, comptime name: []const u8, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                if (comptime is_math) return Builtins.math(name, frame.args);
                return ErrorExtra.makeSpecificError(name, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = 1, .named = BASE_ID + id, .env = null });
    }

    fn regexCtor(frame: Frame) V {
        return RegexBuiltin.create(frame.args, true);
    }

    fn getGlobal(frame: Frame) V {
        Builtins.release(frame.args);
        return Objects.protoSentinel(5, &.{});
    }

    fn addCtor(col: *Collection, comptime name: []const u8, ctor: V, comptime proto_idx: usize) *Collection {
        CallableProps.appendRaw(col, str(name), ctor);
        const p = CallableProps.ensurePropsFor(ctor);
        if (p.lookup("prototype") == null) {
            CallableProps.appendRaw(p, str("prototype"), Objects.protoSentinel(proto_idx, &.{}));
        }
        return p;
    }

    fn populateSabAndAtomics(col: *Collection) void {
        const put = CallableProps.appendRaw;
        _ = addCtor(col, "SharedArrayBuffer", wrapFn(SharedArrayBufferBuiltin.create, 1, 18), 0);
        const at = Collection.make(false, &.{});
        inline for (.{
            .{ "load", AtomicsBuiltin.load, 2, 240 },
            .{ "store", AtomicsBuiltin.store, 3, 241 },
            .{ "add", AtomicsBuiltin.add, 3, 242 },
            .{ "sub", AtomicsBuiltin.sub, 3, 243 },
            .{ "and", AtomicsBuiltin.andOp, 3, 244 },
            .{ "or", AtomicsBuiltin.orOp, 3, 245 },
            .{ "xor", AtomicsBuiltin.xor, 3, 246 },
            .{ "exchange", AtomicsBuiltin.exchange, 3, 247 },
            .{ "compareExchange", AtomicsBuiltin.compareExchange, 4, 248 },
            .{ "isLockFree", AtomicsBuiltin.isLockFree, 1, 249 },
            .{ "wait", AtomicsBuiltin.wait, 4, 250 },
            .{ "notify", AtomicsBuiltin.notify, 3, 251 },
        }) |e| put(at.asCol(), str(e[0]), wrapFn(e[1], e[2], e[3]));
        put(col, str("Atomics"), at);
    }

    fn populate(col: *Collection) void {
        const put = CallableProps.appendRaw;
        const gfn: V = V.makeCall(.{ .code = getGlobal, .arity = 0, .named = 0, .env = null });
        inline for (.{
            .{ "\x00g:globalThis", gfn },
            .{ "\x00g:global", gfn },
            .{ "Infinity", num(std.math.inf(f64)) },
            .{ "NaN", num(std.math.nan(f64)) },
            .{ "undefined", V.undef },
        }) |e| put(col, str(e[0]), e[1]);
        inline for (.{
            .{ "isFinite", NumberBuiltin.globalIsFinite, 1, 20 },
            .{ "isNaN", NumberBuiltin.globalIsNaN, 1, 21 },
            .{ "parseInt", NumberBuiltin.parseInt, 2, 22 },
            .{ "parseFloat", NumberBuiltin.parseFloat, 1, 23 },
            .{ "escape", LegacyGlobals.escape, 1, 24 },
            .{ "unescape", LegacyGlobals.unescape, 1, 25 },
        }) |f| put(col, str(f[0]), wrapFn(f[1], f[2], f[3]));
        const obj_ctor = V.makeCall(.{
            .code = Es2025Extra.objCtor,
            .arity = 1,
            .named = GlobalStatics.OBJ_ID,
            .env = null,
        });

        GlobalStatics.attachObject(addCtor(col, "Object", obj_ctor, 0));
        inline for (.{
            .{ "Array", Objects.arrayNew, 1, 2, 1, .arr },
            .{ "String", NumberBuiltin.stringCall, 1, 3, 2, .str_t },
            .{ "Number", NumberBuiltin.numberCall, 1, 4, 3, .num_t },
        }) |c| GlobalStatics.attachCommon(addCtor(col, c[0], wrapFn(c[1], c[2], c[3]), c[4]), c[5]);
        _ = addCtor(col, "Boolean", wrapFn(NumberBuiltin.booleanCall, 1, 5), 0);

        const map_ctor = addCtor(col, "Map", wrapFn(Collections.mapNew, 0, 6), 8);
        put(map_ctor, str("groupBy"), wrapFn(SetExtra.mapGroupBy, 2, 185));
        _ = addCtor(col, "Set", wrapFn(Collections.setNew, 0, 7), 9);
        inline for (.{
            "Error",
            "TypeError",
            "RangeError",
            "SyntaxError",
            "ReferenceError",
            "URIError",
            "EvalError",
        }, 0..) |en, i| {
            const ep = addCtor(col, en, wrapNamed(false, en, 30 + i), 0);
            if (comptime std.mem.eql(u8, en, "Error")) {
                put(ep, str("isError"), wrapFn(Es2025Extra.isError, 1, 39));
            }
        }
        if (comptime feat.symbol) {
            GlobalStatics.attachCommon(addCtor(col, "Symbol", wrapFn(SymbolRuntime.call, 0, 8), 0), .sym);
        }
        if (comptime feat.date) {
            GlobalStatics.attachCommon(addCtor(col, "Date", wrapFn(DateBuiltin.dateNew, 7, 9), 7), .date);
        }

        if (comptime feat.regex) {
            const re_fn = V.makeCall(.{
                .code = regexCtor,
                .arity = 2,
                .named = BASE_ID + 10,
                .env = null,
            });
            put(addCtor(col, "RegExp", re_fn, 6), str("escape"), wrapFn(RegexEscape.escape, 1, 186));
        }

        if ((comptime feat.weak) and use_arc) {
            _ = addCtor(col, "WeakMap", wrapFn(WeakCollections.weakMapNew, 0, 11), 10);
            _ = addCtor(col, "WeakSet", wrapFn(WeakCollections.weakSetNew, 0, 12), 11);
        }

        if (comptime feat.binary) {
            GlobalStatics.attachCommon(addCtor(col, "Uint8Array", wrapFn(BufferBuiltin.uint8New, 1, 13), 0), .u8a);
            const ab_ctor = addCtor(col, "ArrayBuffer", wrapFn(BinaryViews.arrayBufferNew, 1, 14), 0);
            put(ab_ctor, str("isView"), wrapFn(BinaryViews.isView, 1, 187));
            _ = addCtor(col, "DataView", wrapFn(BinaryViews.dataViewNew, 1, 15), 0);
            GlobalStatics.attachCommon(addCtor(col, "Buffer", wrapFn(BufferBuiltin.bufferFrom, 1, 16), 0), .buf);
            populateSabAndAtomics(col);
        }

        if ((comptime feat.async_rt) and use_arc) {
            GlobalStatics.attachCommon(addCtor(col, "Promise", wrapFn(PromiseBuiltin.newPromise, 1, 17), 0), .prom);
        }

        if (comptime feat.json) {
            const j = Collection.make(false, &.{});
            inline for (.{
                .{ "parse", JsonBuiltin.parse, 2, 190 },
                .{ "stringify", JsonBuiltin.stringify, 3, 191 },
                .{ "rawJSON", JsonBuiltin.rawJSON, 1, 192 },
                .{ "isRawJSON", JsonBuiltin.isRawJSON, 1, 193 },
            }) |e| put(j.asCol(), str(e[0]), wrapFn(e[1], e[2], e[3]));
            put(col, str("JSON"), j);
        }

        const m = Collection.make(false, &.{});
        inline for (.{
            .{ "E", std.math.e },
            .{ "LN2", std.math.ln2 },
            .{ "LN10", std.math.ln10 },
            .{ "LOG2E", std.math.log2e },
            .{ "LOG10E", std.math.log10e },
            .{ "PI", std.math.pi },
            .{ "SQRT1_2", std.math.sqrt1_2 },
            .{ "SQRT2", std.math.sqrt2 },
        }) |c| put(m.asCol(), str(c[0]), num(c[1]));
        inline for (.{
            "abs",
            "ceil",
            "floor",
            "round",
            "trunc",
            "sign",
            "sqrt",
            "pow",
            "min",
            "max",
            "sin",
            "cos",
            "tan",
            "asin",
            "acos",
            "atan",
            "atan2",
            "exp",
            "log",
            "log2",
            "log10",
            "random",
            "hypot",
            "imul",
            "clz32",
            "fround",
            "cbrt",
            "expm1",
            "log1p",
            "sinh",
            "cosh",
            "tanh",
            "asinh",
            "acosh",
            "atanh",
        }, 0..) |fn_n, i| put(m.asCol(), str(fn_n), wrapNamed(true, fn_n, 200 + i));
        put(col, str("Math"), m);
    }
};
