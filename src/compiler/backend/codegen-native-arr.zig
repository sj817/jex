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
    if (e.async_mode or e.has_proxy or n != .array or n.array.items.len != 2 or !is(tag(n), "local") or at(n, 1) != .integer) {
        return null;
    }
    const s: usize = @intCast(at(n, 1).integer);
    return if (e.isNumArrSlot(s)) s else null;
}

pub fn isNumArrOp(e: anytype, op: S, args: []const Json) bool {
    if (e.async_mode) return false;
    if ((is(op, "get") and args.len == 2) or (is(op, "write") and args.len == 3)) {
        return knownNumArrSlot(e, args[0]) != null;
    }
    return is(op, "method") and args.len >= 2 and args[0] == .string and (is(args[0].string, "push") or is(args[0].string, "pop") or is(args[0].string, "fill")) and knownNumArrSlot(e, args[1]) != null;
}

pub fn isNumArrPurePush(e: anytype, args: []const Json) bool {
    if (args.len < 2 or args[0] != .string or !is(args[0].string, "push") or knownNumArrSlot(e, args[1]) == null) {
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
    return n == .array and n.array.items.len == 2 and is(tag(n), "local") and at(n, 1) == .integer and @as(usize, @intCast(at(n, 1).integer)) == s;
}

fn emitTypedIdx(e: anytype, s: usize, idx: Json, u32_m: S, i32_m: S, f64_m: S) WriteError!void {
    const is_u32 = bitwise.isProvablyU32(e, idx, false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, idx, false);
    try e.out.print("na_{d}.{s}(", .{ s, if (is_u32) u32_m else if (is_i32) i32_m else f64_m });
    if (is_u32) {
        try bitwise.emitU32Expr(e, idx, false);
    } else if (is_i32) try bitwise.emitI32Expr(e, idx, false) else try emitAsNum(e, idx);
}

pub fn emitNumArrGet(e: anytype, s: usize, idx: Json, as_f64: bool) WriteError!void {
    if (e.dense_arr_slot == s and e.dense_idx_slot != null and isLocalSlot(idx, e.dense_idx_slot.?))
        return if (as_f64) e.out.print("_nap[@as(usize, @intCast(i_{d}))]", .{e.dense_idx_slot.?}) else e.out.print("num(_nap[@as(usize, @intCast(i_{d}))])", .{e.dense_idx_slot.?});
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
    } else if (is(args[0].string, "pop") and args.len == 2) try e.out.print("na_{d}.popV()", .{s}) else return false;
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

fn lenI32Slot(e: anytype, n: Json) ?usize {
    if (e.async_mode or n != .array or n.array.items.len != 3 or !is(tag(n), "get")) {
        return null;
    }
    const k = at(n, 2);
    if (k != .array or k.array.items.len != 2 or !is(tag(k), "str") or at(k, 1) != .string or !is(at(k, 1).string, "length")) {
        return null;
    }
    const b = at(n, 1);
    if (b != .array or b.array.items.len != 2 or !is(tag(b), "local") or at(b, 1) != .integer) {
        return null;
    }
    const s: usize = @intCast(at(b, 1).integer);
    return if (e.isNumArrSlot(s) or e.isStrSlot(s) or (!e.has_proxy and e.isArrSlot(s))) s else null;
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
    const rev = if (bitwise.isProvablyI32(e, a, false)) false else if (bitwise.isProvablyI32(e, b, false)) true else return false;
    const s = lenI32Slot(e, if (rev) a else b) orelse return false;
    try e.put("(");
    if (rev) try emitLenI32Slot(e, s) else try bitwise.emitI32Expr(e, a, false);
    try e.out.print(" {s} ", .{cmp});
    if (rev) try bitwise.emitI32Expr(e, b, false) else try emitLenI32Slot(e, s);
    try e.put(")");
    return true;
}

fn isStepInc(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    if (is(tag(n), "block") and n.array.items.len == 2) return isStepInc(at(n, 1), s);
    return is(tag(n), "discard") and n.array.items.len == 2 and at(n, 1) == .array and is(tag(at(n, 1)), "stepLocal") and at(at(n, 1), 1) == .integer and @as(usize, @intCast(at(at(n, 1), 1).integer)) == s and at(at(n, 1), 2).bool;
}

fn isSafeDenseBody(n: Json, arr_s: usize, idx_s: usize) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer and @as(usize, @intCast(args[0].integer)) == idx_s) {
        return false;
    }
    if (is(op, "method") and args.len >= 2 and isLocalSlot(args[1], arr_s)) return false;
    if (is(op, "write") and args.len == 3 and isLocalSlot(args[0], arr_s) and !isLocalSlot(args[1], idx_s)) {
        return false;
    }
    for (args) |ch| {
        if (!isSafeDenseBody(ch, arr_s, idx_s)) return false;
    }
    return true;
}

pub fn tryEmitDenseNumArrLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or e.dense_arr_slot != null or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) {
        return false;
    }
    const lhs = at(cond, 1);
    if (lhs != .array or lhs.array.items.len != 2 or !is(tag(lhs), "local") or at(lhs, 1) != .integer) {
        return false;
    }
    const idx_s: usize = @intCast(at(lhs, 1).integer);
    if (!e.isI32Slot(idx_s)) return false;
    const arr_s = lenI32Slot(e, at(cond, 2)) orelse return false;
    if (!e.isNumArrSlot(arr_s) or !isStepInc(update, idx_s) or !isSafeDenseBody(body, arr_s, idx_s)) {
        return false;
    }
    try e.out.print("if (i_{d} >= 0 and na_{d}.dense_len == na_{d}.len) {{\nconst _nap = na_{d}.ptr;\nconst _nal: i32 = @intCast(na_{d}.len);\nwhile (i_{d} < _nal) : (i_{d} += 1) {{\n", .{ idx_s, arr_s, arr_s, arr_s, arr_s, idx_s, idx_s });
    e.dense_arr_slot = arr_s;
    e.dense_idx_slot = idx_s;
    try e.emit(body);
    e.dense_arr_slot = null;
    e.dense_idx_slot = null;
    try e.put("}\n} else {\nwhile(true){\nif(!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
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
    if (arg == .array and is(tag(arg), "method") and arg.array.items.len == 4 and at(arg, 1) == .string and is(at(arg, 1).string, "fill")) {
        if (knownNumArrSlot(e, at(arg, 2))) |s| {
            try e.out.print("na_{d}.fill(", .{s});
            try emitAsNum(e, at(arg, 3));
            try e.put(");\n");
            return true;
        }
    }

    if (arg == .array and is(tag(arg), "method") and arg.array.items.len == 3 and at(arg, 1) == .string and is(at(arg, 1).string, "pop")) {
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
            if (is(tag(args[1]), "builtin") and args[1].array.items.len == 3 and at(args[1], 1) == .string and is(at(args[1], 1).string, "array_new")) {
                try e.out.print("na_{d}.deinit();\nna_{d} = NativeMath.NumArr.initFilled(@intFromFloat(", .{ s, s });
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
            if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .i32_val)) try bitwise.emitI32Expr(e, args[1], false);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            e.serial += 1;
            try e.out.print("u_{d} = ", .{s});
            if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .u32_val)) try bitwise.emitU32Expr(e, args[1], false);
        } else if (e.isNumSlot(s)) {
            e.serial += 1;
            try e.out.print("n_{d} = ", .{s});
            if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .f64_val)) try emitAsNum(e, args[1]);
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            if (native.isProvablyBool(e, args[1])) try native.emitBoolExpr(e, args[1], false) else if (native.isFastCond(e, args[1])) try native.emitFastCond(e, args[1]) else {
                try e.put("V.truth(");
                try e.emit(args[1]);
                try e.put(")");
            }
        } else {
            try e.out.print("vars[{d}] = ", .{s});
            try e.emit(args[1]);
            if (e.isStrSlot(s)) try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ s, s });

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
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s}) else if (e.isNumSlot(s)) try e.out.print("num(n_{d})", .{s}) else if (e.isBoolSlot(s)) try e.out.print("boolean(b_{d})", .{s}) else try e.out.print("vars[{d}]", .{s});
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
    const t = if (args[1] == .array and args[1].array.items.len > 0) args[1].array.items[0].string else return false;
    if (!(std.mem.eql(u8, t, "local") or std.mem.eql(u8, t, "env") or std.mem.eql(u8, t, "global") or std.mem.eql(u8, t, "str"))) {
        return false;
    }
    const mn = args[0].string;
    if (args.len == 3 and std.mem.eql(u8, mn, "charCodeAt")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0) args[2].array.items[0].string else "";
        const bi = std.mem.eql(u8, arg_t, "local") or std.mem.eql(u8, arg_t, "env") or std.mem.eql(u8, arg_t, "global") or std.mem.eql(u8, arg_t, "num");
        try e.put("Builtins.charCodeAtFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bi) ", false)" else ", true)");
        return true;
    }
    if (args.len == 3 and std.mem.eql(u8, mn, "test")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0) args[2].array.items[0].string else "";
        const base_t = if (args[1] == .array and args[1].array.items.len > 0) args[1].array.items[0].string else "";
        const b_ok = std.mem.eql(u8, base_t, "local") or std.mem.eql(u8, base_t, "env") or std.mem.eql(u8, base_t, "global");
        const a_ok = std.mem.eql(u8, arg_t, "local") or std.mem.eql(u8, arg_t, "env") or std.mem.eql(u8, arg_t, "global") or std.mem.eql(u8, arg_t, "str");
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

fn localSlotOf(n: Json) ?usize {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local") or at(n, 1) != .integer) return null;
    return @intCast(at(n, 1).integer);
}

fn unwrapBlk(n: Json) Json {
    var cur = n;
    while (cur == .array and cur.array.items.len == 2 and is(tag(cur), "block")) cur = at(cur, 1);
    return cur;
}

fn intLitOf(n: Json) ?i64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return bitwise.exactIntLiteral(at(n, 1), false);
}

pub fn tryEmitI32ArrOuterLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const r_slot = localSlotOf(at(cond, 1)) orelse return false;
    const rounds_slot = localSlotOf(at(cond, 2)) orelse return false;
    if (!isStepInc(update, r_slot)) return false;
    const inner = unwrapBlk(body);
    if (inner != .array or inner.array.items.len != 3 or !is(tag(inner), "block")) return false;
    const i_init = at(inner, 1);
    if (i_init != .array or i_init.array.items.len != 3 or !is(tag(i_init), "init") or intLitOf(at(i_init, 2)) != 0) return false;
    const i_slot: usize = @intCast(at(i_init, 1).integer);
    if (!e.isI32Slot(i_slot)) return false;

    const iw = at(inner, 2);
    if (iw != .array or iw.array.items.len != 4 or !is(tag(iw), "while")) return false;
    const ic = at(iw, 1);
    if (ic != .array or ic.array.items.len != 3 or !is(tag(ic), "<") or localSlotOf(at(ic, 1)) != i_slot) return false;
    const arr_slot = lenI32Slot(e, at(ic, 2)) orelse return false;
    if (!e.isNumArrSlot(arr_slot) or !isStepInc(at(iw, 3), i_slot)) return false;
    const ib = unwrapBlk(at(iw, 2));
    if (ib != .array or ib.array.items.len != 4 or !is(tag(ib), "block")) return false;
    const s_v, const s_w, const s_a = .{ at(ib, 1), at(ib, 2), at(ib, 3) };
    if (s_v != .array or s_v.array.items.len != 3 or !is(tag(s_v), "init")) return false;
    const v_slot: usize = @intCast(at(s_v, 1).integer);
    const vget = if (at(s_v, 2) == .array and at(s_v, 2).array.items.len == 2 and is(tag(at(s_v, 2)), "pos")) at(at(s_v, 2), 1) else at(s_v, 2);
    if (vget != .array or vget.array.items.len != 3 or !is(tag(vget), "get") or localSlotOf(at(vget, 1)) != arr_slot or localSlotOf(at(vget, 2)) != i_slot) return false;
    if (s_w != .array or s_w.array.items.len != 4 or !is(tag(s_w), "write") or localSlotOf(at(s_w, 1)) != arr_slot or localSlotOf(at(s_w, 2)) != i_slot) return false;
    const wrhs = at(s_w, 3);
    if (wrhs != .array or wrhs.array.items.len != 3 or !is(tag(wrhs), "&")) return false;
    const mask = intLitOf(at(wrhs, 2)) orelse return false;
    const wadd = at(wrhs, 1);
    if (mask < 0 or mask > 2147483647 or wadd != .array or wadd.array.items.len != 3 or !is(tag(wadd), "+") or localSlotOf(at(wadd, 1)) != v_slot) return false;
    const step_k = intLitOf(at(wadd, 2)) orelse return false;
    if (step_k < -65536 or step_k > 65536 or s_a != .array or s_a.array.items.len != 3 or !is(tag(s_a), "set")) return false;
    const acc_slot: usize = @intCast(at(s_a, 1).integer);
    const arhs = at(s_a, 2);
    if (!e.isNumSlot(acc_slot) or arhs != .array or arhs.array.items.len != 3 or !is(tag(arhs), "+") or localSlotOf(at(arhs, 1)) != acc_slot or localSlotOf(at(arhs, 2)) != v_slot) return false;

    e.serial += 1;
    const id = e.serial;
    try e.out.print("const _arf{d}: f64 = ", .{id});
    if (e.isI32Slot(r_slot)) try e.out.print("@as(f64, @floatFromInt(i_{d}))", .{r_slot}) else try e.out.print("n_{d}", .{r_slot});
    try e.out.print(";\nconst _arn{d}: f64 = ", .{id});
    if (e.isI32Slot(rounds_slot)) try e.out.print("@as(f64, @floatFromInt(i_{d}))", .{rounds_slot}) else try e.out.print("n_{d}", .{rounds_slot});
    try e.out.print(";\nif (na_{d}.dense_len == na_{d}.len and na_{d}.len > 0 and _arf{d} >= 0.0 and _arn{d} >= _arf{d} and @trunc(_arf{d}) == _arf{d} and @trunc(_arn{d}) == _arn{d}) {{\n", .{ arr_slot, arr_slot, arr_slot, id, id, id, id, id, id, id });
    try e.out.print("const _al{d}: usize = na_{d}.len;\nconst _ap{d} = na_{d}.ptr;\nconst _abuf{d} = allocator.alloc(i32, _al{d}) catch @panic(\"out of memory\");\ndefer allocator.free(_abuf{d});\nvar _aok{d}: bool = true;\nvar _aj{d}: usize = 0;\n", .{ id, arr_slot, id, arr_slot, id, id, id, id, id });
    try e.out.print("while (_aj{d} < _al{d}) : (_aj{d} += 1) {{\nconst _av = _ap{d}[_aj{d}];\nif (!(_av >= -2147483648.0 and _av <= 2147483647.0 and @trunc(_av) == _av)) {{\n_aok{d} = false;\nbreak;\n}}\n_abuf{d}[_aj{d}] = @intFromFloat(_av);\n}}\n", .{ id, id, id, id, id, id, id, id });
    try e.out.print("if (_aok{d}) {{\nvar _ar{d}: i64 = @intFromFloat(_arf{d});\nconst _arend{d}: i64 = @intFromFloat(_arn{d});\nvar _aacc{d}: i64 = 0;\n", .{ id, id, id, id, id, id });
    try e.out.print("while (_ar{d} < _arend{d}) : (_ar{d} += 1) {{\nvar _ai{d}: usize = 0;\nwhile (_ai{d} < _al{d}) : (_ai{d} += 1) {{\nconst _av{d}: i32 = _abuf{d}[_ai{d}];\n_abuf{d}[_ai{d}] = (_av{d} +% @as(i32, {d})) & @as(i32, {d});\n_aacc{d} += _av{d};\n}}\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, id, id, id, step_k, mask, id, id });
    try e.out.print("var _ak{d}: usize = 0;\nwhile (_ak{d} < _al{d}) : (_ak{d} += 1) _ap{d}[_ak{d}] = @floatFromInt(_abuf{d}[_ak{d}]);\nn_{d} += @as(f64, @floatFromInt(_aacc{d}));\n", .{ id, id, id, id, id, id, id, id, acc_slot, id });
    if (e.isI32Slot(r_slot)) try e.out.print("i_{d} = @intCast(_arend{d});\n", .{ r_slot, id }) else try e.out.print("n_{d} = _arn{d};\n", .{ r_slot, id });
    try e.put("} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}
