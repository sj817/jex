// Native call, property get/write, coercion, and expression entry lowering.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
const pred = @import("codegen-native-pred.zig");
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

pub fn tryEmitCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "builtin") and args.len >= 1 and args[0] == .string and
        is(args[0].string, "string_fromCharCode"))
    {
        if (args.len == 1) {
            try e.put("str(\"\")");
            return true;
        }

        if (args.len == 2 and pred.isProvablyNum(e, args[1])) {
            try e.put("NativeMath.fromCharCode1(");
            try native.emitNumExpr(e, args[1], false);
            try e.put(")");
            return true;
        }
    }

    if (try native_fn.tryEmitNumArrCall(e, op, args)) return true;
    if (is(op, "method") and args.len >= 2 and args[0] == .string) {
        if (pred.knownArrSlot(e, args[1])) |s| {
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
        }
    }

    const is_num = (is(op, "call") and pred.isDirectNumCall(e, args)) or
        (is(op, "math") and pred.isPureMath(e, args)) or
        (is(op, "builtin") and pred.isPureNumBuiltin(e, args, false)) or
        (is(op, "method") and pred.unboxedCharCodeAt(e, args) != null);
    const is_bool = !is_num and
        ((is(op, "call") and pred.isDirectBoolCall(e, args)) or
            (is(op, "builtin") and pred.isPureBoolBuiltin(e, args, false)));
    if (!is_num and !is_bool) return false;
    try e.put(if (is_num) "num(" else "boolean(");
    if (is_num) {
        try native.emitNumOp(e, op, args, false);
    } else {
        try native.emitBoolOp(e, op, args, false);
    }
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
    if (!pred.isProvablyNum(e, args[1])) return false;
    if (write and !pred.canBorrowArrVal(e, args[2])) return false;
    const is_u32 = bitwise.isProvablyU32(e, args[1], false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, args[1], false);
    const pfx: S = if (write) blk: {
        if (is_u32) break :blk "arrSetU32";
        if (is_i32) break :blk "arrSetI32";
        break :blk "arrSetNum";
    } else blk: {
        if (is_u32) break :blk "arrGetU32";
        if (is_i32) break :blk "arrGetI32";
        break :blk "arrGetNum";
    };
    try e.out.print("NativeMath.{s}(vars[{d}], ", .{ pfx, s });
    if (is_u32) {
        try bitwise.emitU32Expr(e, args[1], false);
    } else if (is_i32) {
        try bitwise.emitI32Expr(e, args[1], false);
    } else {
        try native.emitNumExpr(e, args[1], false);
    }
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
    if (!e.has_bigint and !e.has_symbol and
        is(tag(cur), "pos") and cur.array.items.len == 2)
    {
        cur = at(cur, 1);
    }

    if (try native_fn.tryEmitNumArrCoerced(e, cur)) return true;
    if (cur != .array or cur.array.items.len != 3 or !is(tag(cur), "get")) return false;
    const s = pred.knownArrSlot(e, at(cur, 1)) orelse return false;
    if (!pred.isProvablyNum(e, at(cur, 2))) return false;
    try e.out.print("NativeMath.arrGetF64Num(vars[{d}], ", .{s});
    try native.emitNumExpr(e, at(cur, 2), false);
    try e.put(")");
    return true;
}

pub fn tryEmitExpr(e: anytype, op: S, args: []const Json) WriteError!bool {
    const is_num = pred.isProvablyNumOp(e, op, args);
    if (!is_num and !pred.isProvablyBoolOp(e, op, args)) return false;
    try e.put(if (is_num) "num(" else "boolean(");
    if (is_num) {
        try native.emitNumOp(e, op, args, false);
    } else {
        try native.emitBoolOp(e, op, args, false);
    }
    try e.put(")");
    return true;
}
