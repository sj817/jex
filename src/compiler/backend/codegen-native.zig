// Native unboxed f64/bool expression lowering for calls, math, pure built-ins,
// constant modulo, and string/array .length fast paths.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native_fn = @import("codegen-native-fn.zig");
const pred = @import("codegen-native-pred.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

pub const isDirectNumCall = pred.isDirectNumCall;
pub const isDirectBoolCall = pred.isDirectBoolCall;
pub const isProvablyNum = pred.isProvablyNum;
pub const isProvablyBool = pred.isProvablyBool;
pub const isFastCond = pred.isFastCond;
pub const isPureBoolExpr = pred.isPureBoolExpr;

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

fn emitNumPair(e: anytype, pre: S, a: Json, sep: S, b: Json, pure: bool) WriteError!void {
    try e.put(pre);
    try emitNumExpr(e, a, pure);
    try e.put(sep);
    try emitNumExpr(e, b, pure);
    try e.put(")");
}

pub fn emitNumStepLocal(e: anytype, slot: usize, inc: bool, prefix: bool) WriteError!void {
    e.serial += 1;
    const id = e.serial;
    const sign: S = if (inc) "+" else "-";
    if (e.isI32Slot(slot)) {
        if (prefix) {
            return e.out.print("istep{d}: {{ i_{d} {s}= 1; break :istep{d} @as(f64, @floatFromInt(i_{d})); }}", .{ id, slot, sign, id, slot });
        }
        return e.out.print("istep{d}: {{ const _o{d} = i_{d}; i_{d} = _o{d} {s} 1; break :istep{d} @as(f64, @floatFromInt(_o{d})); }}", .{ id, id, slot, slot, id, sign, id, id });
    }
    if (prefix) {
        return e.out.print("nstep{d}: {{ n_{d} {s}= 1.0; break :nstep{d} n_{d}; }}", .{ id, slot, sign, id, slot });
    }
    try e.out.print("nstep{d}: {{ const _o{d} = n_{d}; n_{d} = _o{d} {s} 1.0; break :nstep{d} _o{d}; }}", .{ id, id, slot, slot, id, sign, id, id });
}

fn emitNumMath(e: anytype, args: []const Json, pure: bool) WriteError!void {
    const name = args[0].string;
    const margs = args[1..];
    if (is(name, "random")) return e.put("NumberBuiltin.mathRandom().asNum()");
    if (is(name, "hypot")) {
        if (margs.len == 0) return e.put("@as(f64, 0.0)");
        if (margs.len == 1) {
            try e.put("@abs(");
            try emitNumExpr(e, margs[0], pure);
            return e.put(")");
        }
        if (margs.len == 2) {
            return emitNumPair(e, "NativeMath.hypot2(", margs[0], ", ", margs[1], pure);
        }
        try e.put("NativeMath.hypotN(&.{");
        for (margs, 0..) |arg, i| {
            if (i != 0) try e.put(", ");
            try emitNumExpr(e, arg, pure);
        }
        return e.put("})");
    }
    if (is(name, "min") or is(name, "max")) {
        if (margs.len == 0) {
            return e.put(if (is(name, "min")) "std.math.inf(f64)" else "(-std.math.inf(f64))");
        }
        if (margs.len == 1) return emitNumExpr(e, margs[0], pure);
        for (0..margs.len - 1) |_| {
            try e.put(if (is(name, "min")) "NativeMath.min2(" else "NativeMath.max2(");
        }
        try emitNumExpr(e, margs[0], pure);
        for (margs[1..]) |arg| {
            try e.put(", ");
            try emitNumExpr(e, arg, pure);
            try e.put(")");
        }
        return;
    }
    try e.out.print("{s}(", .{pred.unaryMathPrefix(name) orelse pred.binaryMathPrefix(name).?});
    if (margs.len > 0) try emitNumExpr(e, margs[0], pure) else try e.put("std.math.nan(f64)");
    if (pred.unaryMathPrefix(name) == null) {
        try e.put(", ");
        if (margs.len > 1) {
            try emitNumExpr(e, margs[1], pure);
        } else {
            try e.put("std.math.nan(f64)");
        }
    }
    try e.put(")");
}

fn tryEmitNumBuiltin(e: anytype, args: []const Json, pure: bool) WriteError!bool {
    if (!pred.isPureNumBuiltin(e, args, pure)) return false;
    const name = args[0].string;
    const bargs = args[1..];
    if (is(name, "date_now") or is(name, "perf_now")) {
        try e.out.print("Builtins.call(\"{s}\", &.{{}}).asNum()", .{name});
        return true;
    }
    if (bargs.len == 0) {
        try e.put("@as(f64, 0.0)");
        return true;
    }
    if (if (pure) isPureBoolExpr(e, bargs[0]) else isProvablyBool(e, bargs[0])) {
        try e.put("(if (");
        try emitBoolExpr(e, bargs[0], pure);
        try e.put(") @as(f64, 1.0) else @as(f64, 0.0))");
    } else try emitNumExpr(e, bargs[0], pure);
    return true;
}

pub fn emitNumExpr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitNumOp(e, tag(n), n.array.items[1..], pure);
}

pub fn emitNumOp(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (try bitwise.tryEmitBitwiseNum(e, op, args, pure)) return;
    if (is(op, "num")) {
        return e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{numBits(args[0])});
    }
    if (is(op, "special")) {
        return e.put(if (is(args[0].string, "NaN")) "std.math.nan(f64)" else "std.math.inf(f64)");
    }
    if (is(op, "parameter")) return e.out.print("p{d}", .{args[0].integer});
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) return e.out.print("@as(f64, @floatFromInt(i_{d}))", .{s});
        if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            return e.out.print("@as(f64, @floatFromInt(u_{d}))", .{s});
        }
        if (e.isBoolSlot(s)) {
            return e.out.print("(if (b_{d}) @as(f64, 1.0) else @as(f64, 0.0))", .{s});
        }
        return e.out.print("n_{d}", .{s});
    }
    if (is(op, "stepLocal")) {
        return emitNumStepLocal(e, @intCast(args[0].integer), args[1].bool, args[2].bool);
    }
    if (is(op, "pos")) {
        if (pred.numArrGetSlot(e, args[0])) |s| {
            return native_fn.emitNumArrGet(e, s, at(args[0], 2), true);
        }
    }
    if (is(op, "neg") or is(op, "pos") or is(op, "~")) {
        try e.put(if (is(op, "neg")) "(-(" else if (is(op, "~")) "NativeMath.bnot(" else "(");
        try emitNumExpr(e, args[0], pure);
        return e.put(if (is(op, "neg")) "))" else ")");
    }
    if (pred.binInfixOp(op)) |infix| {
        try e.put("(");
        try emitNumExpr(e, args[0], pure);
        try e.out.print(" {s} ", .{infix});
        try emitNumExpr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "%")) {
        if (pred.remConstDivisor(args[1])) |d| {
            if (bitwise.isProvablyI32(e, args[0], pure)) {
                e.serial += 1;
                const id = e.serial;
                try e.out.print("rem{d}: {{ const _rm{d}: i32 = ", .{ id, id });
                try bitwise.emitI32Expr(e, args[0], pure);
                return e.out.print("; break :rem{d} @as(f64, @floatFromInt(if (_rm{d} >= 0) @as(i32, @intCast(@rem(@as(u32, @intCast(_rm{d})), {d}))) else @rem(_rm{d}, {d}))); }}", .{ id, id, id, d, id, d });
            }
            try e.put("NativeMath.remConst(");
            try emitNumExpr(e, args[0], pure);
            return e.out.print(", {d})", .{d});
        }
    }
    if (pred.binFnPrefix(op)) |pfx| {
        try e.out.print("{s}", .{pfx});
        return emitNumPair(e, "(", args[0], ", ", args[1], pure);
    }
    if (is(op, "call") and args.len > 0 and args[0] == .integer and !e.isBoolFn(@intCast(args[0].integer))) {
        try e.out.print("jex_num_{d}(", .{args[0].integer});
        for (args[1..], 0..) |arg, i| {
            if (i != 0) try e.put(", ");
            try emitNumExpr(e, arg, pure);
        }
        return e.put(")");
    }
    if (is(op, "math")) return emitNumMath(e, args, pure);
    if (is(op, "builtin") and try tryEmitNumBuiltin(e, args, pure)) return;
    if (is(op, "get")) {
        if (pred.unboxedLen(e, args)) |li| return pred.emitLenInfo(e, li);
    }
    if (is(op, "method")) {
        if (pred.unboxedCharCodeAt(e, args)) |cc| {
            return pred.emitCharCodeAt(e, cc);
        } else if (native_fn.isNumArrPurePush(e, args)) {
            return native_fn.emitNumArrPush(e, @intCast(at(args[1], 1).integer), args[2..]);
        }
    }
    if (is(op, "?:")) {
        try e.put("(if (NativeMath.cond(");
        try emitBoolExpr(e, args[0], pure);
        try emitNumPair(e, ")) (", args[1], ") else (", args[2], pure);
        return e.put(")");
    }
    if (is(op, "lazy")) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) {
            return emitNumExpr(e, args[1], pure);
        }
        e.serial += 1;
        const id = e.serial;
        try e.out.print("nlazy{d}: {{ const _l{d}: f64 = ", .{ id, id });
        try emitNumExpr(e, args[1], pure);
        try e.out.print("; if ({s}NativeMath.truth(_l{d})) break :nlazy{d} _l{d}; break :nlazy{d} ", .{ if (is(args[0].string, "&&")) "!" else "", id, id, id, id });
        try emitNumExpr(e, args[2], pure);
        return e.put("; }");
    }
    if (is(op, "undefined")) return e.put("std.math.nan(f64)");
    try e.put("(if (");
    try emitBoolOp(e, op, args, pure);
    try e.put(") @as(f64, 1.0) else @as(f64, 0.0))");
}

fn emitBoolPair(e: anytype, pre: S, a: Json, sep: S, b: Json, pure: bool) WriteError!void {
    try e.put(pre);
    try emitBoolExpr(e, a, pure);
    try e.put(sep);
    try emitBoolExpr(e, b, pure);
    try e.put(")");
}

fn tryEmitBoolBuiltin(e: anytype, args: []const Json, pure: bool) WriteError!bool {
    if (!pred.isPureBoolBuiltin(e, args, pure)) return false;
    const name = args[0].string;
    const bargs = args[1..];
    if (is(name, "global_Boolean")) {
        if (bargs.len == 0) try e.put("false") else try emitBoolExpr(e, bargs[0], pure);
        return true;
    }
    if (bargs.len == 0) {
        try e.put(if (is(name, "global_isNaN")) "true" else "false");
        return true;
    }
    const arg_bool = if (pure) isPureBoolExpr(e, bargs[0]) else isProvablyBool(e, bargs[0]);
    if (arg_bool) {
        try e.put("(if (");
        try emitBoolExpr(e, bargs[0], pure);
        try e.put(if (is(name, "global_isFinite")) ") true else true)" else ") false else false)");
        return true;
    }
    const pfx: S = if (is(name, "number_isNaN") or is(name, "global_isNaN")) "std.math.isNan(" else if (is(name, "number_isFinite") or is(name, "global_isFinite")) "std.math.isFinite(" else if (is(name, "number_isInteger")) "NativeMath.isInteger(" else "NativeMath.isSafeInteger(";
    try e.put(pfx);
    try emitNumExpr(e, bargs[0], pure);
    try e.put(")");
    return true;
}

pub fn emitBoolExpr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitBoolOp(e, tag(n), n.array.items[1..], pure);
}

pub fn emitBoolOp(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (is(op, "bool")) return e.put(if (args[0].bool) "true" else "false");
    if (is(op, "undefined") or is(op, "null")) return e.put("false");
    if (is(op, "local") and args.len == 1 and args[0] == .integer and e.isBoolSlot(@intCast(args[0].integer)))
        return e.out.print("b_{d}", .{args[0].integer});
    if (is(op, "call") and args.len > 0 and args[0] == .integer and (if (pure) e.isBoolFn(@intCast(args[0].integer)) else isDirectBoolCall(e, args))) {
        try e.out.print("jex_bool_{d}(", .{args[0].integer});
        for (args[1..], 0..) |arg, i| {
            if (i != 0) try e.put(", ");
            try emitNumExpr(e, arg, pure);
        }
        return e.put(")");
    }
    if (is(op, "builtin") and try tryEmitBoolBuiltin(e, args, pure)) return;
    if (is(op, "!")) {
        try e.put("(!(");
        try emitBoolExpr(e, args[0], pure);
        return e.put("))");
    }
    if (pred.cmpInfixOp(op)) |cmp| {
        const is_eq = is(cmp, "==") or is(cmp, "!=");
        const bool_eq = is_eq and (if (pure) (isPureBoolExpr(e, args[0]) and isPureBoolExpr(e, args[1])) else (isProvablyBool(e, args[0]) and isProvablyBool(e, args[1])));
        if (!bool_eq and (try bitwise.tryEmitIntCmp(e, cmp, args[0], args[1], pure) or try native_fn.tryEmitLenCmp(e, cmp, args[0], args[1], pure))) {
            return;
        }
        try e.put("(");
        if (bool_eq) try emitBoolExpr(e, args[0], pure) else try emitNumExpr(e, args[0], pure);
        try e.out.print(" {s} ", .{cmp});
        if (bool_eq) try emitBoolExpr(e, args[1], pure) else try emitNumExpr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "lazy")) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) {
            return emitBoolExpr(e, args[1], pure);
        }
        if (is(args[0].string, "&&") or is(args[0].string, "||"))
            return emitBoolPair(e, "(", args[1], if (is(args[0].string, "&&")) " and " else " or ", args[2], pure);
    }
    if (is(op, "?:")) {
        try e.put("(if (NativeMath.cond(");
        try emitBoolExpr(e, args[0], pure);
        try emitBoolPair(e, ")) (", args[1], ") else (", args[2], pure);
        return e.put(")");
    }

    if (try bitwise.tryEmitIntTruth(e, op, args, pure)) return;
    try e.put("NativeMath.truth(");
    try emitNumOp(e, op, args, pure);
    try e.put(")");
}

pub fn emitFastCond(e: anytype, cond: Json) WriteError!void {
    try e.put("NativeMath.cond(");
    try emitBoolExpr(e, cond, false);
    try e.put(")");
}

pub fn tryEmitCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "builtin") and args.len >= 1 and args[0] == .string and is(args[0].string, "string_fromCharCode")) {
        if (args.len == 1) {
            try e.put("str(\"\")");
            return true;
        }

        if (args.len == 2 and isProvablyNum(e, args[1])) {
            try e.put("NativeMath.fromCharCode1(");
            try emitNumExpr(e, args[1], false);
            try e.put(")");
            return true;
        }
    }

    if (try native_fn.tryEmitNumArrCall(e, op, args)) return true;
    if (is(op, "method") and args.len >= 2 and args[0] == .string) if (pred.knownArrSlot(e, args[1])) |s| {
        if (is(args[0].string, "push") and args.len == 3 and pred.canBorrowArrVal(e, args[2])) {
            try e.out.print("NativeMath.arrPush1(vars[{d}], ", .{s});
            try e.emit(args[2]);
            try e.put(")");
            return true;
        }

        if (is(args[0].string, "pop") and args.len == 2) {
            try e.out.print("NativeMath.arrPop(vars[{d}])", .{s});
            return true;
        }
    };

    const is_num = (is(op, "call") and isDirectNumCall(e, args)) or (is(op, "math") and pred.isPureMath(e, args)) or (is(op, "builtin") and pred.isPureNumBuiltin(e, args, false)) or (is(op, "method") and pred.unboxedCharCodeAt(e, args) != null);
    const is_bool = !is_num and ((is(op, "call") and isDirectBoolCall(e, args)) or (is(op, "builtin") and pred.isPureBoolBuiltin(e, args, false)));
    if (!is_num and !is_bool) return false;
    try e.put(if (is_num) "num(" else "boolean(");
    if (is_num) try emitNumOp(e, op, args, false) else try emitBoolOp(e, op, args, false);
    try e.put(")");
    return true;
}

pub fn tryEmitGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!bool {
    if (!write)
        if (pred.unboxedLen(e, args)) |li| {
            try e.put("num(");
            try pred.emitLenInfo(e, li);
            try e.put(")");
            return true;
        };

    if (try native_fn.tryEmitNumArrGetOrWrite(e, write, args)) return true;
    const s = pred.knownArrSlot(e, args[0]) orelse return false;
    if (!isProvablyNum(e, args[1])) return false;
    if (write and !pred.canBorrowArrVal(e, args[2])) return false;
    const is_u32 = bitwise.isProvablyU32(e, args[1], false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, args[1], false);
    const pfx: S = if (write) (if (is_u32) "arrSetU32" else if (is_i32) "arrSetI32" else "arrSetNum") else (if (is_u32) "arrGetU32" else if (is_i32) "arrGetI32" else "arrGetNum");
    try e.out.print("NativeMath.{s}(vars[{d}], ", .{ pfx, s });
    if (is_u32) {
        try bitwise.emitU32Expr(e, args[1], false);
    } else if (is_i32) try bitwise.emitI32Expr(e, args[1], false) else try emitNumExpr(e, args[1], false);
    if (write) {
        try e.put(", ");
        try e.emit(args[2]);
        try e.put(");\n");
        if (e.exceptions) try e.propagate();
    } else try e.put(")");
    return true;
}

pub fn tryEmitCoercedNum(e: anytype, n: Json) WriteError!bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    var cur = n;
    if (!e.has_bigint and !e.has_symbol and is(tag(cur), "pos") and cur.array.items.len == 2) {
        cur = at(cur, 1);
    }

    if (try native_fn.tryEmitNumArrCoerced(e, cur)) return true;
    if (cur != .array or cur.array.items.len != 3 or !is(tag(cur), "get")) return false;
    const s = pred.knownArrSlot(e, at(cur, 1)) orelse return false;
    if (!isProvablyNum(e, at(cur, 2))) return false;
    try e.out.print("NativeMath.arrGetF64Num(vars[{d}], ", .{s});
    try emitNumExpr(e, at(cur, 2), false);
    try e.put(")");
    return true;
}

pub fn tryEmitExpr(e: anytype, op: S, args: []const Json) WriteError!bool {
    const is_num = pred.isProvablyNumOp(e, op, args);
    if (!is_num and !pred.isProvablyBoolOp(e, op, args)) return false;
    try e.put(if (is_num) "num(" else "boolean(");
    if (is_num) try emitNumOp(e, op, args, false) else try emitBoolOp(e, op, args, false);
    try e.put(")");
    return true;
}
