// NativeMeta parsing, NativeMath runtime helpers, pure f64/bool function codegen,
// and unboxed local slot / discard emission.
const std = @import("std");
const native = @import("codegen-native.zig");
const bitwise = @import("codegen-bitwise.zig");
const native_helpers = @import("codegen-native-helpers.zig");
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

pub const NativeMeta = struct {
    num_fns: []const Json = &.{},
    bool_fns: []const Json = &.{},
    no_throw_fns: []const Json = &.{},
    direct_fns: []const Json = &.{},
    num_slots: []const Json = &.{},
    bool_slots: []const Json = &.{},
    prim_slots: []const Json = &.{},
    i32_slots: []const Json = &.{},
    u32_slots: []const Json = &.{},
    bit32_slots: []const Json = &.{},
    str_slots: []const Json = &.{},
    arr_slots: []const Json = &.{},
    num_arr_slots: []const Json = &.{},

    fn getArr(o: std.json.ObjectMap, key: S) []const Json {
        const v = o.get(key) orelse return &.{};
        if (v == .array) return v.array.items;
        return &.{};
    }

    pub fn fromJson(ir: Json) NativeMeta {
        const mv = ir.object.get("nativeMeta") orelse return .{};
        if (mv != .object) return .{};
        const o = mv.object;
        return .{
            .num_fns = getArr(o, "numFns"),
            .bool_fns = getArr(o, "boolFns"),
            .no_throw_fns = getArr(o, "noThrowFns"),
            .direct_fns = getArr(o, "directFns"),
            .num_slots = getArr(o, "numSlots"),
            .bool_slots = getArr(o, "boolSlots"),
            .prim_slots = getArr(o, "primSlots"),
            .i32_slots = getArr(o, "i32Slots"),
            .u32_slots = getArr(o, "u32Slots"),
            .bit32_slots = getArr(o, "bit32Slots"),
            .str_slots = getArr(o, "strSlots"),
            .arr_slots = getArr(o, "arrSlots"),
            .num_arr_slots = getArr(o, "numArrSlots"),
        };
    }

    fn hasInt(list: []const Json, val: usize) bool {
        const target: i64 = @intCast(val);
        for (list) |item| {
            if (item == .integer and item.integer == target) return true;
        }
        return false;
    }

    pub fn hasSlot(self: NativeMeta, comptime field: []const u8, fn_id: usize, slot: usize) bool {
        const table = @field(self, field);
        return fn_id < table.len and table[fn_id] == .array and hasInt(table[fn_id].array.items, slot);
    }

    pub fn hasFn(self: NativeMeta, comptime field: []const u8, id: usize) bool {
        return id != 0 and hasInt(@field(self, field), id);
    }
};

pub const emitHelpers = native_helpers.emitHelpers;

pub fn definitelyReturns(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "return")) return true;
    if (is(op, "block")) {
        for (args) |s| {
            if (s == .array and s.array.items.len > 0 and (is(tag(s), "stop") or is(tag(s), "next"))) {
                return false;
            }
            if (definitelyReturns(s)) return true;
        }
        return false;
    }
    return is(op, "if") and args.len == 3 and definitelyReturns(args[1]) and definitelyReturns(args[2]);
}

fn emitPureBranch(e: anytype, n: Json, is_bool_ret: bool) WriteError!void {
    if (is(tag(n), "block")) return emitPureStmt(e, n, is_bool_ret);
    try e.put("{\n");
    try emitPureStmt(e, n, is_bool_ret);
    try e.put("}\n");
}

fn emitPureStmt(e: anytype, n: Json, is_bool_ret: bool) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "init") or is(op, "set")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) {
            try e.out.print("i_{d} = ", .{s});
            try bitwise.emitI32Expr(e, args[1], true);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("u_{d} = ", .{s});
            try bitwise.emitU32Expr(e, args[1], true);
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            try native.emitBoolExpr(e, args[1], true);
        } else {
            try e.out.print("n_{d} = ", .{s});
            try native.emitNumExpr(e, args[1], true);
        }
        return e.put(";\n");
    }
    if (is(op, "block")) {
        try e.put("{\n");
        for (args) |s| {
            try emitPureStmt(e, s, is_bool_ret);
            if (definitelyReturns(s)) break;
        }
        return e.put("}\n");
    }
    if (is(op, "if")) {
        try e.put("if (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], true);
        try e.put(")) ");
        try emitPureBranch(e, args[1], is_bool_ret);
        if (args.len == 3) {
            try e.put("else ");
            try emitPureBranch(e, args[2], is_bool_ret);
        }
        return;
    }
    if (is(op, "while") or is(op, "do")) {
        const has_lbl = args.len >= 3 and args[args.len - 1] == .array and
            is(tag(args[args.len - 1]), "loopLabels");
        const core_len = if (has_lbl) args.len - 1 else args.len;
        if (is(op, "do")) {
            e.serial += 1;
            const id = e.serial;
            try e.out.print("{{ var _do{d}: bool = true; while (_do{d}) : (_do{d} = ", .{ id, id, id });
            try native.emitBoolExpr(e, args[0], true);
            try e.put(") ");
            try emitPureBranch(e, args[1], is_bool_ret);
            return e.put("}\n");
        }
        const mandel = @import("codegen-simd-mandel.zig");
        if (core_len == 3 and try mandel.tryEmitPureWhile(e, args[0], args[1], args[2])) return;
        try e.put("while (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], true);
        try e.put("))");
        if (core_len == 3) {
            try e.put(" : (");
            try emitPureBranch(e, args[2], is_bool_ret);
            try e.put(")");
        }
        return emitPureBranch(e, args[1], is_bool_ret);
    }
    if (is(op, "stop") or is(op, "next")) {
        return e.put(if (is(op, "stop")) "break;\n" else "continue;\n");
    }
    if (is(op, "return")) {
        try e.put("return ");
        if (is_bool_ret) {
            try native.emitBoolExpr(e, args[0], true);
        } else {
            try native.emitNumExpr(e, args[0], true);
        }
        return e.put(";\n");
    }
    if (is(op, "discard")) {
        if (args[0] == .array and is(tag(args[0]), "stepLocal")) {
            const s: usize = @intCast(at(args[0], 1).integer);
            const sign: S = if (at(args[0], 2).bool) "+" else "-";
            if (e.isI32Slot(s)) {
                return e.out.print("i_{d} {s}= 1;\n", .{ s, sign });
            }
            return e.out.print("n_{d} {s}= 1.0;\n", .{ s, sign });
        }
        try e.put("_ = ");
        if (native.isPureBoolExpr(e, args[0])) {
            try native.emitBoolExpr(e, args[0], true);
        } else {
            try native.emitNumExpr(e, args[0], true);
        }
        return e.put(";\n");
    }
    unreachable;
}

fn usesParam(items: []const Json, idx: i64) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len < 2) continue;
        if (is(tag(item), "parameter") and
            item.array.items[1] == .integer and
            item.array.items[1].integer == idx)
        {
            return true;
        }
        if (usesParam(item.array.items[1..], idx)) return true;
    }
    return false;
}

pub fn emitSlotDecls(e: anytype, slots: usize) WriteError!void {
    var has_v_slot = false;
    for (0..slots) |s| {
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s });
        } else if (e.isNumSlot(s)) {
            try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
        } else if (e.isBoolSlot(s)) {
            try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s });
        } else if (e.isNumArrSlot(s)) {
            try e.out.print("var na_{d}: NativeMath.NumArr = .{{}}; _ = &na_{d};\n", .{ s, s });
        } else {
            has_v_slot = true;
            if (e.isStrSlot(s)) {
                try e.out.print("var sm_{d}: NativeMath.StrMeta = .{{}}; _ = &sm_{d};\n", .{ s, s });
            }
        }
    }
    if (has_v_slot) try e.out.print("var vars: [{d}]V = @splat(.undef); _ = &vars;\n", .{slots});
}

fn isParamRef(n: Json, alias: ?usize) bool {
    if (n != .array or n.array.items.len != 2) return false;
    if (is(tag(n), "parameter")) return at(n, 1) == .integer and at(n, 1).integer == 0;
    const a = alias orelse return false;
    return is(tag(n), "local") and at(n, 1) == .integer and
        at(n, 1).integer == @as(i64, @intCast(a));
}

fn smallInt(n: Json) ?i64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    if (at(n, 1) != .integer or @abs(at(n, 1).integer) > 16) return null;
    return at(n, 1).integer;
}

fn paramSubK(n: Json, alias: ?usize) ?i64 {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "-")) return null;
    if (!isParamRef(at(n, 1), alias)) return null;
    const k = smallInt(at(n, 2)) orelse return null;
    return if (k >= 1) k else null;
}

fn isSimplePureExpr(n: Json, alias: ?usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (isParamRef(n, alias)) return true;
    if (is(op, "num")) return args.len == 1 and (args[0] == .integer or args[0] == .float);
    if (args.len != 2) return false;
    const ok = is(op, "+") or is(op, "-") or is(op, "*") or is(op, "<") or
        is(op, "<=") or is(op, ">") or is(op, ">=") or is(op, "===") or
        is(op, "==") or is(op, "!==") or is(op, "!=");
    return ok and isSimplePureExpr(args[0], alias) and isSimplePureExpr(args[1], alias);
}

fn emitSimplePureExpr(out: *std.Io.Writer, n: Json, alias: ?usize) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (isParamRef(n, alias)) return out.writeAll("_p0");
    if (is(op, "num")) {
        if (args[0] == .integer) return out.print("@as(f64, {d}.0)", .{args[0].integer});
        return out.print("@as(f64, {d})", .{args[0].float});
    }
    const zop: S = if (is(op, "===") or is(op, "=="))
        "=="
    else if (is(op, "!==") or is(op, "!="))
        "!="
    else
        op;
    try out.writeAll("(");
    try emitSimplePureExpr(out, args[0], alias);
    try out.print(" {s} ", .{zop});
    try emitSimplePureExpr(out, args[1], alias);
    try out.writeAll(")");
}

fn unwrapRet(n: Json) ?Json {
    if (n != .array or n.array.items.len == 0) return null;
    if (is(tag(n), "return") and n.array.items.len == 2) return at(n, 1);
    if (is(tag(n), "block") and n.array.items.len == 2) return unwrapRet(at(n, 1));
    return null;
}

fn isSelfCall1(n: Json, id: usize) ?Json {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "call")) return null;
    if (at(n, 1) != .integer or at(n, 1).integer != @as(i64, @intCast(id))) return null;
    return at(n, 2);
}

fn tryEmitSelfRecSumLoop(e: anytype, body_in: []const Json, slots: usize, id: usize) WriteError!bool {
    var alias: ?usize = null;
    var body = body_in;
    if (slots == 1 and body_in.len >= 2 and body_in[0] == .array and
        body_in[0].array.items.len == 3 and is(tag(body_in[0]), "init") and
        at(body_in[0], 1) == .integer and at(body_in[0], 1).integer == 0 and
        isParamRef(at(body_in[0], 2), null))
    {
        alias = 0;
        body = body_in[1..];
    } else if (slots != 0) return false;
    if (body.len < 1 or body[0] != .array or !is(tag(body[0]), "if")) return false;
    const cond: Json = at(body[0], 1);
    const has_two = body.len == 2 and body[0].array.items.len == 3;
    const has_one = body.len == 1 and body[0].array.items.len == 4;
    if (!has_two and !has_one) return false;
    const base = unwrapRet(at(body[0], 2)) orelse return false;
    const rec_node = if (body.len == 2) body[1] else at(body[0], 3);
    const rec = unwrapRet(rec_node) orelse return false;
    if (rec != .array or rec.array.items.len != 3 or !is(tag(rec), "+")) return false;
    const e1 = isSelfCall1(at(rec, 1), id) orelse return false;
    const e2 = isSelfCall1(at(rec, 2), id) orelse return false;
    if (!isSimplePureExpr(cond, alias) or !isSimplePureExpr(base, alias)) return false;
    if (!isSimplePureExpr(e1, alias) or !isSimplePureExpr(e2, alias)) return false;
    if ((is(tag(cond), "<") or is(tag(cond), "<=")) and
        cond.array.items.len == 3 and isParamRef(at(cond, 1), alias))
    {
        if (smallInt(at(cond, 2))) |lim| {
            const c1 = paramSubK(e1, alias) orelse 0;
            const c2 = paramSubK(e2, alias) orelse 0;
            const bp = isParamRef(base, alias);
            const bk = smallInt(base);
            if (lim >= 0 and lim <= 10 and c1 >= 1 and c2 >= 1 and (bp or bk != null)) {
                try e.out.print(
                    \\if (p0 >= 0.0 and p0 <= 45.0 and @trunc(p0) == p0) {{
                    \\const _I = struct {{ fn f(x0: i64) i64 {{
                    \\var _x = x0; var _a: i64 = 0;
                    \\while (true) {{ if (_x {s} {d}) return _a + 
                ,
                    .{ tag(cond), lim },
                );
                if (bp) try e.put("_x") else try e.out.print("{d}", .{bk.?});
                try e.out.print(
                    \\;
                    \\const _nx = _x - {d};
                    \\_a += f(_x - {d});
                    \\_x = _nx;
                    \\}} }} }};
                    \\return @floatFromInt(_I.f(@intFromFloat(p0)));
                    \\}}
                    \\
                ,
                    .{ c1, c2 },
                );
            }
        }
    }
    try e.put("var _p0: f64 = p0;\nvar _acc: f64 = 0.0;\nwhile (true) {\nif (NativeMath.cond(");
    try emitSimplePureExpr(e.out, cond, alias);
    try e.put(")) return _acc + ");
    try emitSimplePureExpr(e.out, base, alias);
    try e.put(";\nconst _next: f64 = ");
    try emitSimplePureExpr(e.out, e1, alias);
    try e.out.print(";\n_acc += jex_num_{d}(", .{id});
    try emitSimplePureExpr(e.out, e2, alias);
    try e.put(");\n_p0 = _next;\n}\n");
    return true;
}

pub fn emitPureFunction(e: anytype, n: Json, id: usize, is_bool: bool) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const body = at(n, 2).array.items;
    try e.out.print("\nfn jex_{s}_{d}(", .{ if (is_bool) "bool" else "num", id });
    for (0..arity) |i| {
        const sep: S = if (i != 0) ", " else "";
        try e.out.print("{s}p{d}: f64", .{ sep, i });
    }
    try e.put(if (is_bool) ") align(32) bool {\n" else ") align(32) f64 {\n");
    for (0..arity) |i| {
        if (!usesParam(body, @intCast(i))) try e.out.print("_ = p{d};\n", .{i});
    }
    for (0..slots) |s| {
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s });
        } else if (e.isBoolSlot(s)) {
            try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s });
        } else {
            try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
        }
    }
    if (!is_bool and arity == 1 and slots <= 1 and try tryEmitSelfRecSumLoop(e, body, slots, id)) {
        try e.put("}\n");
        return;
    }
    var returned = false;
    for (body) |s| {
        try emitPureStmt(e, s, is_bool);
        if (definitelyReturns(s)) {
            returned = true;
            break;
        }
    }
    if (!returned) {
        try e.put(if (is_bool) "return false;\n" else "return std.math.nan(f64);\n");
    }
    try e.put("}\n");
}

pub fn emitFastGuard(e: anytype, arity: usize, id: usize, is_bool: bool) WriteError!void {
    const wrap: S = if (is_bool) "boolean(jex_bool_" else "num(jex_num_";
    if (arity == 0) {
        return e.out.print("defer frame.releaseExtra(0);\nreturn {s}{d}());\n", .{ wrap, id });
    }
    try e.out.print("if (frame.args.len >= {d}", .{arity});
    for (0..arity) |i| try e.out.print(" and frame.args[{d}].isNum()", .{i});
    try e.out.print(") {{\ndefer frame.releaseExtra({d});\nreturn {s}{d}(", .{ arity, wrap, id });
    for (0..arity) |i| {
        const sep: S = if (i != 0) ", " else "";
        try e.out.print("{s}frame.args[{d}].asNum()", .{ sep, i });
    }

    try e.put("));\n}\n");
}

pub fn emitFnHeader(e: anytype, id: usize, arity: usize, is_direct: bool) WriteError!void {
    if (!is_direct) {
        if (id == 0) {
            try e.put("\nfn entry(");
        } else {
            try e.out.print("\nfn jex_fn_{d}(frame: Frame", .{id});
        }

        return e.put(") V {\n");
    }

    try e.out.print("\nfn jex_direct_{d}(", .{id});
    for (0..arity) |i| {
        const sep: S = if (i != 0) ", " else "";
        try e.out.print("{s}p_{d}: V", .{ sep, i });
    }
    try e.put(") V {\n");
}

pub fn emitDirectTrampoline(e: anytype, id: usize, arity: usize) WriteError!void {
    try e.out.print(
        "fn jex_fn_{d}(frame: Frame) V {{ defer frame.releaseExtra({d}); return jex_direct_{d}(",
        .{ id, arity, id },
    );
    for (0..arity) |i| {
        const sep: S = if (i != 0) ", " else "";
        try e.out.print("{s}Builtins.arg(frame.args, {d})", .{ sep, i });
    }

    try e.put("); }\n");
}

const native_arr = @import("codegen-native-arr.zig");
pub const knownNumArrSlot = native_arr.knownNumArrSlot;
pub const isNumArrOp = native_arr.isNumArrOp;
pub const isNumArrPurePush = native_arr.isNumArrPurePush;
pub const emitAsNum = native_arr.emitAsNum;
pub const emitNumArrGet = native_arr.emitNumArrGet;
pub const emitNumArrPush = native_arr.emitNumArrPush;
pub const tryEmitNumArrCall = native_arr.tryEmitNumArrCall;
pub const tryEmitNumArrGetOrWrite = native_arr.tryEmitNumArrGetOrWrite;
pub const tryEmitNumArrCoerced = native_arr.tryEmitNumArrCoerced;
pub const tryEmitLenCmp = native_arr.tryEmitLenCmp;
pub const tryEmitDenseNumArrLoop = native_arr.tryEmitDenseNumArrLoop;
pub const tryEmitDiscard = native_arr.tryEmitDiscard;
pub const tryEmitSlotOp = native_arr.tryEmitSlotOp;
pub const tryEmitFastMethod = native_arr.tryEmitFastMethod;
