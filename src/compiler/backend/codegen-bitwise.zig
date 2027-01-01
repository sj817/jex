// Unboxed i32/u32 bitwise expression lowering and integer comparison/truthiness fast paths.
const std = @import("std");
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

pub fn exactIntLiteral(v: Json, allow_neg_zero: bool) ?i64 {
    switch (v) {
        .integer => |x| {
            if (x >= -2147483648 and x <= 4294967295) return x;
            return null;
        },
        .float => |x| {
            if (!std.math.isFinite(x) or @trunc(x) != x) return null;
            if (!allow_neg_zero and x == 0.0 and std.math.signbit(x)) return null;
            if (x < -2147483648.0 or x > 4294967295.0) return null;
            return @intFromFloat(x);
        },
        .number_string => |s| {
            const x = std.fmt.parseFloat(f64, s) catch return null;
            if (!std.math.isFinite(x) or @trunc(x) != x) return null;
            if (!allow_neg_zero and x == 0.0 and std.math.signbit(x)) return null;
            if (x < -2147483648.0 or x > 4294967295.0) return null;
            return @intFromFloat(x);
        },
        else => return null,
    }
}

fn exactNegIntLiteral(args: []const Json) ?i64 {
    if (args.len != 1 or args[0] != .array or args[0].array.items.len != 2 or !is(tag(args[0]), "num")) {
        return null;
    }

    const k = exactIntLiteral(at(args[0], 1), false) orelse return null;
    if (k >= 1 and k <= 2147483648) {
        return -k;
    }

    return null;
}

fn isZeroLit(n: Json) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return false;
    return (exactIntLiteral(at(n, 1), true) orelse 1) == 0;
}

fn isI32BitOp(op: S) bool {
    return is(op, "~") or is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>");
}

pub fn isProvablyI32(e: anytype, n: Json, pure: bool) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    if (!pure and !native.isProvablyNum(e, n)) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) {
        const v = exactIntLiteral(args[0], false) orelse return false;
        return v >= -2147483648 and v <= 2147483647;
    }
    if (is(op, "neg")) return exactNegIntLiteral(args) != null;
    if (is(op, "local")) return e.isI32Slot(@intCast(args[0].integer));
    if (is(op, "pos")) return args.len == 1 and isProvablyI32(e, args[0], pure);
    if (isI32BitOp(op)) return true;
    if (is(op, "math") and args.len >= 1 and args[0] == .string)
        return (is(args[0].string, "imul") and args.len == 3) or (is(
            args[0].string,
            "clz32",
        ) and args.len == 2);
    return is(op, "?:") and
        args.len == 3 and
        isProvablyI32(e, args[1], pure) and
        isProvablyI32(e, args[2], pure);
}

pub fn isProvablyU32(e: anytype, n: Json, pure: bool) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    if (!pure and !native.isProvablyNum(e, n)) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) {
        const v = exactIntLiteral(args[0], false) orelse return false;
        return v >= 0 and v <= 4294967295;
    }
    if (is(op, "local")) return e.isU32Slot(@intCast(args[0].integer));
    if (is(op, "pos")) return args.len == 1 and isProvablyU32(e, args[0], pure);
    if (is(op, ">>>")) return true;
    if (is(op, "math") and args.len == 2 and args[0] == .string) {
        return is(args[0].string, "clz32");
    }
    return is(op, "?:") and
        args.len == 3 and
        isProvablyU32(e, args[1], pure) and
        isProvablyU32(e, args[2], pure);
}

fn isInt32Val(e: anytype, n: Json, pure: bool) bool {
    if (isProvablyI32(e, n, pure) or isProvablyU32(e, n, pure)) return true;
    if (e.async_mode or n != .array or n.array.items.len < 2) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) return e.isBit32Slot(@intCast(args[0].integer));
    if (is(op, "pos")) return args.len == 1 and isInt32Val(e, args[0], pure);
    return is(op, "?:") and
        args.len == 3 and
        (pure or native.isFastCond(e, args[0])) and
        isInt32Val(e, args[1], pure) and
        isInt32Val(e, args[2], pure);
}

fn isSmallExactInt(e: anytype, n: Json, pure: bool, depth: u8) bool {
    if (isInt32Val(e, n, pure)) return true;
    if (depth == 0 or n != .array or n.array.items.len != 3) return false;
    const op = tag(n);
    if (!is(op, "+") and !is(op, "-")) return false;
    return isSmallExactInt(e, at(n, 1), pure, depth - 1) and isSmallExactInt(e, at(n, 2), pure, depth - 1);
}

fn emitShiftAmt(e: anytype, b: Json, pure: bool) WriteError!void {
    if (b == .array and b.array.items.len == 2 and is(tag(b), "num")) {
        if (exactIntLiteral(at(b, 1), true)) |k| {
            const sh: u5 = @intCast(@as(u64, @bitCast(k)) & 31);
            return e.out.print("@as(u5, {d})", .{sh});
        }
    }
    try e.put("@as(u5, @truncate(");
    try emitU32Expr(e, b, pure);
    try e.put("))");
}

pub fn emitI32Expr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitI32Op(e, tag(n), n.array.items[1..], pure);
}

pub fn emitI32Op(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (is(op, "num")) {
        if (exactIntLiteral(args[0], true)) |v| {
            if (v >= -2147483648 and v <= 2147483647) {
                return e.out.print("@as(i32, {d})", .{v});
            }
            return e.out.print("@as(i32, @bitCast(@as(u32, {d})))", .{v});
        }
    }
    if (is(op, "special")) return e.put("@as(i32, 0)");
    if (is(op, "neg")) {
        if (exactNegIntLiteral(args)) |v| return e.out.print("@as(i32, {d})", .{v});
    }
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) return e.out.print("i_{d}", .{s});
        if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            return e.out.print("@as(i32, @bitCast(u_{d}))", .{s});
        }
        if (e.isBoolSlot(s)) return e.out.print("@as(i32, @intFromBool(b_{d}))", .{s});
        if (e.async_mode) {
            try e.put("NativeMath.i32Of(V.number(");
            try e.emitAsyncSlotPtr(@intCast(s));
            return e.put(".read()))");
        }
        return e.out.print("NativeMath.i32Of(n_{d})", .{s});
    }
    if (is(op, "pos")) return emitI32Expr(e, args[0], pure);
    if (is(op, "~")) {
        try e.put("(~");
        try emitI32Expr(e, args[0], pure);
        return e.put(")");
    }
    if (is(op, "&") or is(op, "|") or is(op, "^")) {
        if ((is(op, "|") or is(op, "^")) and isZeroLit(args[1])) {
            return emitI32Expr(e, args[0], pure);
        }
        if ((is(op, "|") or is(op, "^")) and isZeroLit(args[0])) {
            return emitI32Expr(e, args[1], pure);
        }
        try e.put("(");
        try emitI32Expr(e, args[0], pure);
        try e.out.print(" {s} ", .{op});
        try emitI32Expr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "<<") or is(op, ">>")) {
        if (isZeroLit(args[1])) return emitI32Expr(e, args[0], pure);
        try e.put("(");
        try emitI32Expr(e, args[0], pure);
        try e.out.print(" {s} ", .{op});
        try emitShiftAmt(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, ">>>")) {
        try e.put("@as(i32, @bitCast(");
        try emitU32Op(e, op, args, pure);
        return e.put("))");
    }
    if (is(op, "math") and args.len >= 1 and args[0] == .string) {
        if (is(args[0].string, "imul") and args.len == 3) {
            try e.put("(");
            try emitI32Expr(e, args[1], pure);
            try e.put(" *% ");
            try emitI32Expr(e, args[2], pure);
            return e.put(")");
        }
        if (is(args[0].string, "clz32") and args.len == 2) {
            try e.put("@as(i32, @intCast(@clz(");
            try emitU32Expr(e, args[1], pure);
            return e.put(")))");
        }
    }
    if ((is(op, "+") or is(op, "-")) and
        args.len == 2 and
        isSmallExactInt(e, args[0], pure, 8) and
        isSmallExactInt(e, args[1], pure, 8))
    {
        try e.put("(");
        try emitI32Expr(e, args[0], pure);
        try e.put(if (is(op, "+")) " +% " else " -% ");
        try emitI32Expr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "?:") and args.len == 3 and (pure or native.isFastCond(e, args[0]))) {
        try e.put("(if (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], pure);
        try e.put(")) (");
        try emitI32Expr(e, args[1], pure);
        try e.put(") else (");
        try emitI32Expr(e, args[2], pure);
        return e.put("))");
    }
    try e.put("NativeMath.i32Of(");
    try native.emitNumOp(e, op, args, pure);
    try e.put(")");
}

pub fn emitU32Expr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitU32Op(e, tag(n), n.array.items[1..], pure);
}

pub fn emitU32Op(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (is(op, "num")) {
        if (exactIntLiteral(args[0], true)) |v| {
            if (v >= 0 and v <= 4294967295) return e.out.print("@as(u32, {d})", .{v});
            return e.out.print("@as(u32, @bitCast(@as(i32, {d})))", .{v});
        }
    }
    if (is(op, "special")) return e.put("@as(u32, 0)");
    if (is(op, "neg")) {
        if (exactNegIntLiteral(args)) |v| {
            return e.out.print("@as(u32, @bitCast(@as(i32, {d})))", .{v});
        }
    }
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isU32Slot(s) or e.isBit32Slot(s)) return e.out.print("u_{d}", .{s});
        if (e.isI32Slot(s)) return e.out.print("@as(u32, @bitCast(i_{d}))", .{s});
        if (e.isBoolSlot(s)) return e.out.print("@as(u32, @intFromBool(b_{d}))", .{s});
        if (e.async_mode) {
            try e.put("NativeMath.u32Of(V.number(");
            try e.emitAsyncSlotPtr(@intCast(s));
            return e.put(".read()))");
        }
        return e.out.print("NativeMath.u32Of(n_{d})", .{s});
    }
    if (is(op, "pos")) return emitU32Expr(e, args[0], pure);
    if (is(op, ">>>")) {
        if (isZeroLit(args[1])) return emitU32Expr(e, args[0], pure);
        try e.put("(");
        try emitU32Expr(e, args[0], pure);
        try e.put(" >> ");
        try emitShiftAmt(e, args[1], pure);
        return e.put(")");
    }
    if (isI32BitOp(op) or
        (is(op, "math") and args.len == 3 and args[0] == .string and is(args[0].string, "imul")))
    {
        try e.put("@as(u32, @bitCast(");
        try emitI32Op(e, op, args, pure);
        return e.put("))");
    }
    if (is(op, "math") and args.len == 2 and args[0] == .string and is(args[0].string, "clz32")) {
        try e.put("@as(u32, @intCast(@clz(");
        try emitU32Expr(e, args[1], pure);
        return e.put(")))");
    }
    if ((is(op, "+") or is(op, "-")) and
        args.len == 2 and
        isSmallExactInt(e, args[0], pure, 8) and
        isSmallExactInt(e, args[1], pure, 8))
    {
        try e.put("(");
        try emitU32Expr(e, args[0], pure);
        try e.put(if (is(op, "+")) " +% " else " -% ");
        try emitU32Expr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "?:") and args.len == 3 and (pure or native.isFastCond(e, args[0]))) {
        try e.put("(if (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], pure);
        try e.put(")) (");
        try emitU32Expr(e, args[1], pure);
        try e.put(") else (");
        try emitU32Expr(e, args[2], pure);
        return e.put("))");
    }
    try e.put("NativeMath.u32Of(");
    try native.emitNumOp(e, op, args, pure);
    try e.put(")");
}

pub fn tryEmitBitwiseNum(e: anytype, op: S, args: []const Json, pure: bool) WriteError!bool {
    if (isI32BitOp(op) or
        (is(op, "math") and args.len == 3 and args[0] == .string and is(args[0].string, "imul")))
    {
        try e.put("@as(f64, @floatFromInt(");
        try emitI32Op(e, op, args, pure);
        try e.put("))");
        return true;
    }
    if (is(op, ">>>") or
        (is(op, "math") and args.len == 2 and args[0] == .string and is(args[0].string, "clz32")))
    {
        try e.put("@as(f64, @floatFromInt(");
        try emitU32Op(e, op, args, pure);
        try e.put("))");
        return true;
    }
    return false;
}

pub fn tryEmitIntCmp(e: anytype, cmp: S, a: Json, b: Json, pure: bool) WriteError!bool {
    if (isProvablyI32(e, a, pure) and isProvablyI32(e, b, pure)) {
        try e.put("(");
        try emitI32Expr(e, a, pure);
        try e.out.print(" {s} ", .{cmp});
        try emitI32Expr(e, b, pure);
        try e.put(")");
        return true;
    }
    if (isProvablyU32(e, a, pure) and isProvablyU32(e, b, pure)) {
        try e.put("(");
        try emitU32Expr(e, a, pure);
        try e.out.print(" {s} ", .{cmp});
        try emitU32Expr(e, b, pure);
        try e.put(")");
        return true;
    }
    return false;
}

pub fn tryEmitIntTruth(e: anytype, op: S, args: []const Json, pure: bool) WriteError!bool {
    if (isI32BitOp(op) or
        (is(op, "math") and args.len == 3 and args[0] == .string and is(args[0].string, "imul")))
    {
        try e.put("(");
        try emitI32Op(e, op, args, pure);
        try e.put(" != 0)");
        return true;
    }
    if (is(op, ">>>") or
        (is(op, "math") and args.len == 2 and args[0] == .string and is(args[0].string, "clz32")))
    {
        try e.put("(");
        try emitU32Op(e, op, args, pure);
        try e.put(" != 0)");
        return true;
    }

    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) {
            try e.out.print("(i_{d} != 0)", .{s});
            return true;
        }

        if (e.isU32Slot(s)) {
            try e.out.print("(u_{d} != 0)", .{s});
            return true;
        }

        if (e.isBoolSlot(s)) {
            try e.out.print("b_{d}", .{s});
            return true;
        }
    }

    return false;
}
