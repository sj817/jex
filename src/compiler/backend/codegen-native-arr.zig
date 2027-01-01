// Numeric array slot helpers, dense loop lowering, unboxed discard/slot emission,
// and fast method call emission.
const std = @import("std");
const native = @import("codegen-native.zig");
const bitwise = @import("codegen-bitwise.zig");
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

pub fn knownNumArrSlot(e: anytype, n: Json) ?usize {
    if (e.async_mode or e.has_proxy or n != .array or n.array.items.len != 2) return null;
    if (!is(tag(n), "local") or at(n, 1) != .integer) {
        return null;
    }

    const s: usize = @intCast(at(n, 1).integer);
    if (e.isNumArrSlot(s)) return s;
    return null;
}

pub fn isNumArrOp(e: anytype, op: S, args: []const Json) bool {
    if (e.async_mode) return false;
    if ((is(op, "get") and args.len == 2) or (is(op, "write") and args.len == 3)) {
        return knownNumArrSlot(e, args[0]) != null;
    }

    if (!is(op, "method") or args.len < 2 or args[0] != .string) return false;
    const m = args[0].string;
    const ok = is(m, "push") or is(m, "pop") or is(m, "fill");
    return ok and knownNumArrSlot(e, args[1]) != null;
}

pub fn isNumArrPurePush(e: anytype, args: []const Json) bool {
    if (args.len < 2 or args[0] != .string or !is(args[0].string, "push")) return false;
    if (knownNumArrSlot(e, args[1]) == null) {
        return false;
    }
    for (args[2..]) |a| {
        if (!native.isProvablyNum(e, a)) return false;
    }
    return true;
}

pub fn emitAsNum(e: anytype, n: Json) WriteError!void {
    if (native.isProvablyNum(e, n)) return native.emitNumExpr(e, n, false);
    if (try native.tryEmitCoercedNum(e, n)) return;
    try e.put("V.number(");
    try e.emit(n);
    try e.put(")");
}

fn isLocalSlot(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    return at(n, 1) == .integer and @as(usize, @intCast(at(n, 1).integer)) == s;
}

fn emitTypedIdx(e: anytype, s: usize, idx: Json, u32_m: S, i32_m: S, f64_m: S) WriteError!void {
    const is_u32 = bitwise.isProvablyU32(e, idx, false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, idx, false);
    const method: S = blk: {
        if (is_u32) break :blk u32_m;
        if (is_i32) break :blk i32_m;
        break :blk f64_m;
    };
    try e.out.print("na_{d}.{s}(", .{ s, method });
    if (is_u32) {
        try bitwise.emitU32Expr(e, idx, false);
    } else if (is_i32) {
        try bitwise.emitI32Expr(e, idx, false);
    } else {
        try emitAsNum(e, idx);
    }
}

pub fn emitNumArrGet(e: anytype, s: usize, idx: Json, as_f64: bool) WriteError!void {
    if (e.dense_arr_slot == s and e.dense_idx_slot != null and isLocalSlot(idx, e.dense_idx_slot.?)) {
        const idx_s = e.dense_idx_slot.?;
        if (as_f64) return e.out.print("_nap[@as(usize, @intCast(i_{d}))]", .{idx_s});
        return e.out.print("num(_nap[@as(usize, @intCast(i_{d}))])", .{idx_s});
    }
    if (as_f64) {
        try emitTypedIdx(e, s, idx, "getF64U32", "getF64I32", "getF64");
    } else {
        try emitTypedIdx(e, s, idx, "getVU32", "getVI32", "getV");
    }
    try e.put(")");
}

pub fn emitNumArrPush(e: anytype, s: usize, margs: []const Json) WriteError!void {
    if (margs.len == 0) return e.out.print("@as(f64, @floatFromInt(na_{d}.len))", .{s});
    if (margs.len == 1) {
        try e.out.print("na_{d}.push1(", .{s});
        try emitAsNum(e, margs[0]);
        return e.put(")");
    }
    e.serial += 1;
    const id = e.serial;
    try e.out.print("napush{d}: {{ ", .{id});
    for (margs, 0..) |arg, i| {
        try e.out.print("const _p{d}_{d}: f64 = ", .{ id, i });
        try emitAsNum(e, arg);
        try e.put("; ");
    }
    try e.out.print("break :napush{d} na_{d}.pushSlice(&.{{", .{ id, s });
    for (0..margs.len) |i| {
        try e.out.print("{s}_p{d}_{d}", .{ if (i != 0) ", " else "", id, i });
    }
    try e.put("}); }");
}

pub fn tryEmitNumArrCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!is(op, "method") or args.len < 2 or args[0] != .string) return false;
    const s = knownNumArrSlot(e, args[1]) orelse return false;
    if (is(args[0].string, "push")) {
        try e.put("num(");
        try emitNumArrPush(e, s, args[2..]);
        try e.put(")");
    } else if (is(args[0].string, "pop") and args.len == 2) {
        try e.out.print("na_{d}.popV()", .{s});
    } else {
        return false;
    }
    return true;
}

pub fn tryEmitNumArrGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!bool {
    const s = knownNumArrSlot(e, args[0]) orelse return false;
    if (!write) {
        try emitNumArrGet(e, s, args[1], false);
        return true;
    }
    if (e.dense_arr_slot == s and e.dense_idx_slot != null and isLocalSlot(args[1], e.dense_idx_slot.?)) {
        try e.out.print("_nap[@as(usize, @intCast(i_{d}))] = ", .{e.dense_idx_slot.?});
        try emitAsNum(e, args[2]);
        try e.put(";\n");
        return true;
    }
    if (native.isProvablyNum(e, args[1]) and native.isProvablyNum(e, args[2])) {
        try emitTypedIdx(e, s, args[1], "setU32", "setI32", "setNum");
        try e.put(", ");
        try native.emitNumExpr(e, args[2], false);
        try e.put(");\n");
        return true;
    }
    e.serial += 1;
    const id = e.serial;
    try e.out.print("{{ const _nk{d}: f64 = ", .{id});
    try emitAsNum(e, args[1]);
    try e.out.print("; const _nv{d}: f64 = ", .{id});
    try emitAsNum(e, args[2]);
    try e.out.print("; na_{d}.setNum(_nk{d}, _nv{d}); }}\n", .{ s, id, id });
    return true;
}

pub fn tryEmitNumArrCoerced(e: anytype, cur: Json) WriteError!bool {
    if (cur != .array or cur.array.items.len != 3) return false;
    const op = tag(cur);
    if (is(op, "get")) {
        if (knownNumArrSlot(e, at(cur, 1))) |s| {
            try emitNumArrGet(e, s, at(cur, 2), true);
            return true;
        }
    }
    if (is(op, "method") and at(cur, 1) == .string and is(at(cur, 1).string, "pop")) {
        if (knownNumArrSlot(e, at(cur, 2))) |s| {
            try e.out.print("na_{d}.popF64()", .{s});
            return true;
        }
    }
    return false;
}

pub fn lenI32Slot(e: anytype, n: Json) ?usize {
    if (e.async_mode or n != .array or n.array.items.len != 3 or !is(tag(n), "get")) {
        return null;
    }
    const k = at(n, 2);
    if (k != .array or k.array.items.len != 2 or !is(tag(k), "str")) return null;
    if (at(k, 1) != .string or !is(at(k, 1).string, "length")) {
        return null;
    }
    const b = at(n, 1);
    if (b != .array or b.array.items.len != 2 or !is(tag(b), "local") or at(b, 1) != .integer) {
        return null;
    }
    const s: usize = @intCast(at(b, 1).integer);
    if (e.isNumArrSlot(s) or e.isStrSlot(s) or (!e.has_proxy and e.isArrSlot(s))) return s;
    return null;
}

fn emitLenI32Slot(e: anytype, s: usize) WriteError!void {
    if (e.isNumArrSlot(s)) return e.out.print("@as(i32, @intCast(na_{d}.len))", .{s});
    if (e.isStrSlot(s)) {
        return e.out.print("NativeMath.strLenI32(vars[{d}], &sm_{d})", .{ s, s });
    }
    return e.out.print("@as(i32, @intCast(vars[{d}].asCol().items.len))", .{s});
}

pub fn tryEmitLenCmp(e: anytype, cmp: S, a: Json, b: Json, pure: bool) WriteError!bool {
    if (pure) return false;
    var rev = false;
    if (!bitwise.isProvablyI32(e, a, false)) {
        if (!bitwise.isProvablyI32(e, b, false)) return false;
        rev = true;
    }
    const s = lenI32Slot(e, if (rev) a else b) orelse return false;
    try e.put("(");
    if (rev) try emitLenI32Slot(e, s) else try bitwise.emitI32Expr(e, a, false);
    try e.out.print(" {s} ", .{cmp});
    if (rev) try bitwise.emitI32Expr(e, b, false) else try emitLenI32Slot(e, s);
    try e.put(")");
    return true;
}

pub fn tryEmitDiscard(e: anytype, arg: Json) WriteError!bool {
    if (arg == .array and is(tag(arg), "stepLocal")) {
        const s: usize = @intCast(at(arg, 1).integer);
        const sign: S = if (at(arg, 2).bool) "+" else "-";
        if (e.isI32Slot(s) or e.isNumSlot(s)) {
            if (e.isI32Slot(s)) {
                try e.out.print("i_{d} {s}= 1;\n", .{ s, sign });
            } else {
                try e.out.print("n_{d} {s}= 1.0;\n", .{ s, sign });
            }
            return true;
        }
    }
    if (arg == .array and is(tag(arg), "method") and arg.array.items.len == 4 and
        at(arg, 1) == .string and is(at(arg, 1).string, "fill"))
    {
        if (knownNumArrSlot(e, at(arg, 2))) |s| {
            try e.out.print("na_{d}.fill(", .{s});
            try emitAsNum(e, at(arg, 3));
            try e.put(");\n");
            return true;
        }
    }

    if (arg == .array and is(tag(arg), "method") and arg.array.items.len == 3 and
        at(arg, 1) == .string and is(at(arg, 1).string, "pop"))
    {
        if (knownNumArrSlot(e, at(arg, 2))) |s| {
            try e.out.print("_ = na_{d}.popF64();\n", .{s});
            return true;
        }
    }
    const is_num = native.isProvablyNum(e, arg);
    if (!is_num and !native.isProvablyBool(e, arg)) return false;
    try e.put("_ = ");
    if (is_num) {
        try native.emitNumExpr(e, arg, false);
    } else {
        try native.emitBoolExpr(e, arg, false);
    }
    try e.put(";\n");
    return true;
}

pub fn tryEmitSlotOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "init") or is(op, "set")) {
        const s: usize = @intCast(args[0].integer);
        if (is(op, "init") and e.isNumArrSlot(s)) {
            if (is(tag(args[1]), "builtin") and args[1].array.items.len == 3 and
                at(args[1], 1) == .string and is(at(args[1], 1).string, "array_new"))
            {
                try e.out.print(
                    "na_{d}.deinit();\nna_{d} = NativeMath.NumArr.initFilled(@intFromFloat(",
                    .{ s, s },
                );
                try emitAsNum(e, at(args[1], 2));
                try e.out.print("), 0.0);\ndefer na_{d}.deinit();\n", .{s});
                return true;
            }
            try e.out.print("na_{d}.deinit();\ndefer na_{d}.deinit();\n", .{ s, s });
            for (args[1].array.items[1..]) |el| {
                try e.out.print("_ = na_{d}.push1(", .{s});
                try emitAsNum(e, el);
                try e.put(");\n");
            }
            return true;
        }
        if (!e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) {
            e.serial += 1;
            try e.out.print("i_{d} = ", .{s});
            const fm = @import("codegen-fast-methods.zig");
            if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .i32_val)) {
                try bitwise.emitI32Expr(e, args[1], false);
            }
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            e.serial += 1;
            try e.out.print("u_{d} = ", .{s});
            const fm = @import("codegen-fast-methods.zig");
            if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .u32_val)) {
                try bitwise.emitU32Expr(e, args[1], false);
            }
        } else if (e.isNumSlot(s)) {
            e.serial += 1;
            try e.out.print("n_{d} = ", .{s});
            const fm = @import("codegen-fast-methods.zig");
            if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .f64_val)) {
                try emitAsNum(e, args[1]);
            }
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            if (native.isProvablyBool(e, args[1])) {
                try native.emitBoolExpr(e, args[1], false);
            } else if (native.isFastCond(e, args[1])) {
                try native.emitFastCond(e, args[1]);
            } else {
                try e.put("V.truth(");
                try e.emit(args[1]);
                try e.put(")");
            }
        } else {
            try e.out.print("vars[{d}] = ", .{s});
            try e.emit(args[1]);
            if (e.isStrSlot(s)) {
                try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ s, s });
            }

            e.invalidateTypeofSlot(s);
            if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(s, @intCast(at(tsrc, 1).integer));
                }
            }
        }
        try e.put(";\n");
        return true;
    }
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (!e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) {
            try e.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s});
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s});
        } else if (e.isNumSlot(s)) {
            try e.out.print("num(n_{d})", .{s});
        } else if (e.isBoolSlot(s)) {
            try e.out.print("boolean(b_{d})", .{s});
        } else {
            try e.out.print("vars[{d}]", .{s});
        }
        return true;
    }
    if (is(op, "stepLocal") and e.isNumSlot(@intCast(args[0].integer))) {
        try e.put("num(");
        try native.emitNumStepLocal(e, @intCast(args[0].integer), args[1].bool, args[2].bool);
        try e.put(")");
        return true;
    }
    return false;
}

pub fn tryEmitFastMethod(e: anytype, args: []const std.json.Value) !bool {
    if (args[1] != .array or args[1].array.items.len == 0) return false;
    const t = args[1].array.items[0].string;
    if (!is(t, "local") and !is(t, "env") and !is(t, "global") and !is(t, "str")) {
        return false;
    }

    const mn = args[0].string;
    if (args.len == 3 and is(mn, "charCodeAt")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0)
            args[2].array.items[0].string
        else
            "";
        const bi = is(arg_t, "local") or is(arg_t, "env") or is(arg_t, "global") or is(arg_t, "num");
        try e.put("Builtins.charCodeAtFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bi) ", false)" else ", true)");
        return true;
    }

    if (args.len == 3 and is(mn, "test")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0)
            args[2].array.items[0].string
        else
            "";
        const base_t = args[1].array.items[0].string;
        const b_ok = is(base_t, "local") or is(base_t, "env") or is(base_t, "global");
        const a_ok = is(arg_t, "local") or is(arg_t, "env") or is(arg_t, "global") or is(arg_t, "str");
        if (b_ok and a_ok) {
            try e.put("if (comptime feat.regex) RegexBuiltin.testFast(");
            try e.emitBorrowed(args[1]);
            try e.put(", ");
            try e.emitBorrowed(args[2]);
            try e.put(") else Builtins.method(\"test\", ");
            try e.emit(args[1]);
            try e.put(", &.{");
            try e.emit(args[2]);
            try e.put("})");
            return true;
        }
    }
    if (args.len == 3 and std.mem.eql(u8, mn, "push")) {
        try e.put("Builtins.pushFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        try e.emit(args[2]);
        try e.put(")");
        return true;
    }
    return false;
}

const arr_loop = @import("codegen-native-arr-loop.zig");
pub const tryEmitDenseNumArrLoop = arr_loop.tryEmitDenseNumArrLoop;
pub const tryEmitI32ArrOuterLoop = arr_loop.tryEmitI32ArrOuterLoop;
