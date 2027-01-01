// Native unboxed f64/bool expression predicates and lowering for calls, math,
// pure built-ins, constant modulo, and string/array .length fast paths.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native_fn = @import("codegen-native-fn.zig");
const native = @import("codegen-native.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn numBits(v: Json) u64 {
    const f: f64 = switch (v) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch unreachable,
        else => unreachable,
    };
    return @bitCast(f);
}

pub fn unaryMathPrefix(name: S) ?S {
    inline for (.{
        .{ "abs", "@abs" },               .{ "floor", "@floor" },         .{ "ceil", "@ceil" },
        .{ "trunc", "@trunc" },           .{ "sqrt", "@sqrt" },           .{ "sin", "@sin" },
        .{ "cos", "@cos" },               .{ "tan", "@tan" },             .{ "exp", "@exp" },
        .{ "log", "@log" },               .{ "log2", "@log2" },           .{ "log10", "@log10" },
        .{ "round", "NativeMath.round" }, .{ "sign", "NativeMath.sign" }, .{ "fround", "NativeMath.fround" },
        .{ "clz32", "NativeMath.clz32" }, .{ "cbrt", "std.math.cbrt" },   .{ "expm1", "std.math.expm1" },
        .{ "log1p", "std.math.log1p" },   .{ "asin", "std.math.asin" },   .{ "acos", "std.math.acos" },
        .{ "atan", "std.math.atan" },     .{ "sinh", "std.math.sinh" },   .{ "cosh", "std.math.cosh" },
        .{ "tanh", "std.math.tanh" },     .{ "asinh", "std.math.asinh" }, .{ "acosh", "std.math.acosh" },
        .{ "atanh", "std.math.atanh" },
    }) |p| if (is(name, p[0])) return p[1];
    return null;
}

pub fn binaryMathPrefix(name: S) ?S {
    if (is(name, "pow")) return "NativeMath.pow";
    if (is(name, "imul")) return "NativeMath.imul";
    if (is(name, "atan2")) return "std.math.atan2";
    return null;
}

pub fn binInfixOp(op: S) ?S {
    if (is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/")) return op;
    return null;
}

pub fn binFnPrefix(op: S) ?S {
    inline for (.{
        .{ "%", "NativeMath.rem" },  .{ "**", "NativeMath.pow" },   .{ "&", "NativeMath.band" },
        .{ "|", "NativeMath.bor" },  .{ "^", "NativeMath.bxor" },   .{ "<<", "NativeMath.shl" },
        .{ ">>", "NativeMath.shr" }, .{ ">>>", "NativeMath.ushr" },
    }) |p| if (is(op, p[0])) return p[1];
    return null;
}

pub fn cmpInfixOp(op: S) ?S {
    if (is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) return op;
    if (is(op, "===") or is(op, "==")) return "==";
    if (is(op, "!==") or is(op, "!=")) return "!=";
    return null;
}

pub fn remConstDivisor(n: Json) ?u64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    const v = bitwise.exactIntLiteral(at(n, 1), false) orelse return null;
    if (v >= 1 and v <= 2147483647) return @intCast(v);
    return null;
}

pub fn isDirectNumCall(e: anytype, args: []const Json) bool {
    if (args.len == 0 or args[0] != .integer) return false;
    const id: usize = @intCast(args[0].integer);
    if (!e.isNumFn(id) or args.len - 1 != e.fnArity(id)) return false;
    for (args[1..]) |arg| {
        if (!isProvablyNum(e, arg)) return false;
    }
    return true;
}

pub fn isDirectBoolCall(e: anytype, args: []const Json) bool {
    if (args.len == 0 or args[0] != .integer) return false;
    const id: usize = @intCast(args[0].integer);
    if (!e.isBoolFn(id) or args.len - 1 != e.fnArity(id)) return false;
    for (args[1..]) |arg| {
        if (!isProvablyNum(e, arg)) return false;
    }
    return true;
}

pub fn isPureMath(e: anytype, args: []const Json) bool {
    if (args.len == 0 or args[0] != .string) return false;
    const name = args[0].string;
    const margs = args[1..];
    if (is(name, "random")) return margs.len == 0;
    if (is(name, "min") or is(name, "max") or is(name, "hypot")) {
        for (margs) |arg| {
            if (!isProvablyNum(e, arg)) return false;
        }
        return true;
    }
    if (unaryMathPrefix(name) != null) return margs.len == 1 and isProvablyNum(e, margs[0]);
    if (binaryMathPrefix(name) == null or margs.len != 2) return false;
    return isProvablyNum(e, margs[0]) and isProvablyNum(e, margs[1]);
}

fn isValidBuiltinArg(e: anytype, arg: Json, pure: bool) bool {
    if (arg == .array and arg.array.items.len > 0 and is(tag(arg), "spread")) return false;
    return pure or isProvablyNum(e, arg) or isProvablyBool(e, arg);
}

fn isBoolPredicateBuiltin(name: S) bool {
    return is(name, "number_isNaN") or is(name, "global_isNaN") or
        is(name, "number_isFinite") or is(name, "global_isFinite") or
        is(name, "number_isInteger") or is(name, "number_isSafeInteger");
}

pub fn isPureBoolBuiltin(e: anytype, args: []const Json, pure: bool) bool {
    if (args.len == 0 or args[0] != .string) return false;
    const name = args[0].string;
    const bargs = args[1..];
    if (is(name, "global_Boolean")) {
        return bargs.len == 0 or (bargs.len == 1 and isValidBuiltinArg(e, bargs[0], pure));
    }
    if (!isBoolPredicateBuiltin(name)) return false;
    return (pure and bargs.len == 0) or (bargs.len == 1 and isValidBuiltinArg(e, bargs[0], pure));
}

pub fn isPureNumBuiltin(e: anytype, args: []const Json, pure: bool) bool {
    if (args.len == 0 or args[0] != .string) return false;
    const name = args[0].string;
    const bargs = args[1..];
    if (is(name, "date_now") or is(name, "perf_now")) return bargs.len == 0;
    if (!is(name, "global_Number")) return false;
    return bargs.len == 0 or (bargs.len == 1 and isValidBuiltinArg(e, bargs[0], pure));
}

const LenInfo = union(enum) { str_slot: usize, arr_slot: usize, num_arr_slot: usize, str_lit: S };

pub fn unboxedLen(e: anytype, args: []const Json) ?LenInfo {
    if (e.async_mode or args.len != 2) return null;
    if (args[1] != .array or args[1].array.items.len != 2 or !is(tag(args[1]), "str")) {
        return null;
    }
    if (at(args[1], 1) != .string or !is(at(args[1], 1).string, "length")) return null;
    if (args[0] != .array or args[0].array.items.len != 2) return null;
    if (is(tag(args[0]), "str") and at(args[0], 1) == .string) {
        return .{ .str_lit = at(args[0], 1).string };
    }
    if (!is(tag(args[0]), "local") or at(args[0], 1) != .integer) return null;
    const s: usize = @intCast(at(args[0], 1).integer);
    if (e.isStrSlot(s)) return .{ .str_slot = s };
    if (!e.has_proxy and e.isNumArrSlot(s)) return .{ .num_arr_slot = s };
    if (!e.has_proxy and e.isArrSlot(s)) return .{ .arr_slot = s };
    return null;
}

pub fn emitLenInfo(e: anytype, li: LenInfo) WriteError!void {
    switch (li) {
        .str_slot => |s| try e.out.print("NativeMath.strLenCached(vars[{d}], &sm_{d})", .{ s, s }),
        .arr_slot => |s| try e.out.print("NativeMath.arrLen(vars[{d}])", .{s}),
        .num_arr_slot => |s| try e.out.print("@as(f64, @floatFromInt(na_{d}.len))", .{s}),
        .str_lit => |lit| {
            try e.put("NativeMath.strLen(str(\"");
            try e.escaped(lit);
            try e.put("\"))");
        },
    }
}

fn isNullishLit(n: Json) bool {
    return n == .array and n.array.items.len == 1 and (is(tag(n), "undefined") or is(tag(n), "null"));
}
const CharCodeInfo = struct { slot: ?usize, lit: S, idx: ?Json };

pub fn unboxedCharCodeAt(e: anytype, args: []const Json) ?CharCodeInfo {
    if (e.async_mode or args.len < 2 or args.len > 3) return null;
    if (args[0] != .string or !is(args[0].string, "charCodeAt")) return null;
    const recv = args[1];
    if (recv != .array or recv.array.items.len != 2) return null;
    var slot: ?usize = null;
    var lit: S = "";
    if (is(tag(recv), "local") and at(recv, 1) == .integer) {
        const s: usize = @intCast(at(recv, 1).integer);
        if (!e.isStrSlot(s)) return null;
        slot = s;
    } else if (is(tag(recv), "str") and at(recv, 1) == .string) {
        lit = at(recv, 1).string;
    } else return null;
    if (args.len == 2) return .{ .slot = slot, .lit = lit, .idx = null };
    const idx = args[2];
    if (idx == .array and idx.array.items.len > 0 and is(tag(idx), "spread")) return null;
    if (!isProvablyNum(e, idx) and !isNullishLit(idx)) return null;
    return .{ .slot = slot, .lit = lit, .idx = idx };
}

pub fn emitCharCodeAt(e: anytype, info: CharCodeInfo) WriteError!void {
    if (info.slot) |s| {
        const idx = info.idx orelse {
            return e.out.print("NativeMath.strCharCodeAtI32(vars[{d}], &sm_{d}, 0)", .{ s, s });
        };
        if (isNullishLit(idx)) {
            return e.out.print("NativeMath.strCharCodeAtI32(vars[{d}], &sm_{d}, 0)", .{ s, s });
        }
        if (bitwise.isProvablyI32(e, idx, false)) {
            try e.out.print("NativeMath.strCharCodeAtI32(vars[{d}], &sm_{d}, ", .{ s, s });
            try bitwise.emitI32Expr(e, idx, false);
            return e.put(")");
        }
        if (bitwise.isProvablyU32(e, idx, false)) {
            try e.out.print("NativeMath.strCharCodeAtU32(vars[{d}], &sm_{d}, ", .{ s, s });
            try bitwise.emitU32Expr(e, idx, false);
            return e.put(")");
        }
        try e.out.print("NativeMath.strCharCodeAtCached(vars[{d}], &sm_{d}, ", .{ s, s });
        try native.emitNumExpr(e, idx, false);
        return e.put(")");
    }
    try e.put("NativeMath.strCharCodeAt(str(\"");
    try e.escaped(info.lit);
    try e.put("\"), ");
    if (info.idx) |idx| {
        if (isNullishLit(idx)) {
            try e.put("0.0");
        } else {
            try native.emitNumExpr(e, idx, false);
        }
    } else try e.put("0.0");
    return e.put(")");
}

pub fn knownArrSlot(e: anytype, n: Json) ?usize {
    if (e.async_mode or e.has_proxy or n != .array or n.array.items.len != 2) return null;
    if (!is(tag(n), "local") or at(n, 1) != .integer) return null;
    const s: usize = @intCast(at(n, 1).integer);
    if (e.isArrSlot(s)) return s;
    return null;
}

pub fn canBorrowArrVal(e: anytype, val: Json) bool {
    if (val == .array and val.array.items.len > 0 and is(tag(val), "spread")) return false;
    if (e.isSimpleNonMutating(val) or isProvablyNum(e, val) or isProvablyBool(e, val)) {
        return true;
    }
    if (val != .array or val.array.items.len == 0) return false;
    const op = tag(val);
    const a = val.array.items[1..];
    if (is(op, "get") and !e.has_accessors and a.len == 2 and
        knownArrSlot(e, a[0]) != null and isProvablyNum(e, a[1]))
    {
        return true;
    }
    if (!is(op, "builtin") or a.len != 2 or a[0] != .string) return false;
    return is(a[0].string, "string_fromCharCode") and isProvablyNum(e, a[1]);
}

pub fn isProvablyNum(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num") or is(op, "special")) return true;
    if (is(op, "local") or is(op, "stepLocal")) {
        return args.len >= 1 and args[0] == .integer and e.isNumSlot(@intCast(args[0].integer));
    }
    return isProvablyNumOp(e, op, args);
}

pub fn numArrGetSlot(e: anytype, n: Json) ?usize {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "get")) return null;
    const s = native_fn.knownNumArrSlot(e, at(n, 1)) orelse return null;
    if (isProvablyNum(e, at(n, 2))) return s;
    return null;
}

pub fn isProvablyNumOp(e: anytype, op: S, args: []const Json) bool {
    if (is(op, "pos") and args.len == 1 and numArrGetSlot(e, args[0]) != null) return true;
    if (is(op, "neg") or is(op, "pos") or is(op, "~")) {
        return args.len == 1 and isProvablyNum(e, args[0]);
    }
    if (binInfixOp(op) != null or binFnPrefix(op) != null) {
        return args.len == 2 and isProvablyNum(e, args[0]) and isProvablyNum(e, args[1]);
    }
    if (is(op, "call")) return isDirectNumCall(e, args);
    if (is(op, "math")) return isPureMath(e, args);
    if (is(op, "builtin")) return isPureNumBuiltin(e, args, false);
    if (is(op, "get")) return unboxedLen(e, args) != null;
    if (is(op, "method")) {
        return unboxedCharCodeAt(e, args) != null or native_fn.isNumArrPurePush(e, args);
    }
    if (is(op, "?:")) {
        if (args.len != 3 or !isFastCond(e, args[0])) return false;
        return isProvablyNum(e, args[1]) and isProvablyNum(e, args[2]);
    }
    if (is(op, "lazy") and args.len == 3) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) {
            return isProvablyNum(e, args[1]);
        }
        if (!is(args[0].string, "&&") and !is(args[0].string, "||")) return false;
        return isProvablyNum(e, args[1]) and isProvablyNum(e, args[2]);
    }
    return false;
}

pub fn isProvablyBool(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "bool")) return true;
    if (is(op, "local")) {
        return args.len == 1 and args[0] == .integer and e.isBoolSlot(@intCast(args[0].integer));
    }
    return isProvablyBoolOp(e, op, args);
}

pub fn isProvablyBoolOp(e: anytype, op: S, args: []const Json) bool {
    if (is(op, "!")) return args.len == 1 and isFastCond(e, args[0]);
    if (is(op, "call")) return isDirectBoolCall(e, args);
    if (is(op, "builtin")) return isPureBoolBuiltin(e, args, false);
    if (is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) {
        return args.len == 2 and isProvablyNum(e, args[0]) and isProvablyNum(e, args[1]);
    }
    if (is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) {
        if (args.len != 2) return false;
        const both_num = isProvablyNum(e, args[0]) and isProvablyNum(e, args[1]);
        const both_bool = isProvablyBool(e, args[0]) and isProvablyBool(e, args[1]);
        return both_num or both_bool;
    }
    if (is(op, "lazy") and args.len == 3) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) {
            return isProvablyBool(e, args[1]);
        }
        if (!is(args[0].string, "&&") and !is(args[0].string, "||")) return false;
        return isProvablyBool(e, args[1]) and isProvablyBool(e, args[2]);
    }
    if (!is(op, "?:") or args.len != 3 or !isFastCond(e, args[0])) return false;
    return isProvablyBool(e, args[1]) and isProvablyBool(e, args[2]);
}

pub fn isFastCond(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    if (isProvablyBool(e, n) or isProvablyNum(e, n)) return true;
    const args = n.array.items[1..];
    if (!is(tag(n), "lazy") or args.len != 3) return false;
    if (!is(args[0].string, "&&") and !is(args[0].string, "||")) return false;
    return isFastCond(e, args[1]) and isFastCond(e, args[2]);
}

pub fn isPureBoolExpr(e: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "bool") or is(op, "!") or cmpInfixOp(op) != null) return true;
    if (is(op, "local")) {
        return args.len == 1 and args[0] == .integer and e.isBoolSlot(@intCast(args[0].integer));
    }
    if (is(op, "call")) {
        return args.len > 0 and args[0] == .integer and e.isBoolFn(@intCast(args[0].integer));
    }
    if (is(op, "builtin")) return isPureBoolBuiltin(e, args, true);
    if (is(op, "lazy") and args.len == 3) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) {
            return isPureBoolExpr(e, args[1]);
        }
        return isPureBoolExpr(e, args[1]) and isPureBoolExpr(e, args[2]);
    }
    return is(op, "?:") and args.len == 3 and isPureBoolExpr(e, args[1]) and isPureBoolExpr(e, args[2]);
}
