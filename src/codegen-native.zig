// Native unboxed f64 function codegen, unboxed numeric/boolean expression lowering,
// and ARC-elided primitive slot emission driven by optional IR nativeMeta.
const std = @import("std");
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
fn numBits(v: Json) u64 {
    const f: f64 = switch (v) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch unreachable,
        else => unreachable,
    };
    return @bitCast(f);
}

pub const NativeMeta = struct {
    num_fns: []const Json = &.{},
    num_slots: []const Json = &.{},
    prim_slots: []const Json = &.{},
    i32_slots: []const Json = &.{},
    u32_slots: []const Json = &.{},
    bit32_slots: []const Json = &.{},

    fn getArr(o: std.json.ObjectMap, key: S) []const Json {
        return if (o.get(key)) |v| (if (v == .array) v.array.items else &.{}) else &.{};
    }
    pub fn fromJson(ir: Json) NativeMeta {
        const mv = ir.object.get("nativeMeta") orelse return .{};
        if (mv != .object) return .{};
        const o = mv.object;
        return .{
            .num_fns = getArr(o, "numFns"),
            .num_slots = getArr(o, "numSlots"),
            .prim_slots = getArr(o, "primSlots"),
            .i32_slots = getArr(o, "i32Slots"),
            .u32_slots = getArr(o, "u32Slots"),
            .bit32_slots = getArr(o, "bit32Slots"),
        };
    }
    fn hasInt(list: []const Json, val: usize) bool {
        const target: i64 = @intCast(val);
        for (list) |item| if (item == .integer and item.integer == target) return true;
        return false;
    }
    fn hasSlot(table: []const Json, fn_id: usize, slot: usize) bool {
        return fn_id < table.len and table[fn_id] == .array and hasInt(table[fn_id].array.items, slot);
    }
    pub fn hasNumFn(self: NativeMeta, id: usize) bool {
        return id != 0 and hasInt(self.num_fns, id);
    }
    pub fn hasNumSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.num_slots, fn_id, slot);
    }
    pub fn hasPrimSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.prim_slots, fn_id, slot);
    }
    pub fn hasI32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.i32_slots, fn_id, slot);
    }
    pub fn hasU32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.u32_slots, fn_id, slot);
    }
    pub fn hasBit32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.bit32_slots, fn_id, slot);
    }
};

pub fn emitHelpers(out: *std.Io.Writer) WriteError!void {
    try out.writeAll(
        \\const NativeMath = struct {
        \\    inline fn cond(b: bool) bool { return b; }
        \\    inline fn truth(x: f64) bool { return x != 0.0 and !std.math.isNan(x); }
        \\    fn pow(x: f64, y: f64) f64 { return if (std.math.isNan(y) or (@abs(x) == 1.0 and std.math.isInf(y))) std.math.nan(f64) else std.math.pow(f64, x, y); }
        \\    inline fn u32Of(x: f64) u32 { if (x >= 0.0 and x < 9007199254740992.0) return @truncate(@as(u64, @intFromFloat(x))); if (x > -9007199254740992.0 and x < 0.0) return @bitCast(@as(i32, @truncate(@as(i64, @intFromFloat(x))))); return NumberBuiltin.toUint32(x); }
        \\    inline fn i32Of(x: f64) i32 { return @bitCast(u32Of(x)); }
        \\    inline fn rem(a: f64, b: f64) f64 { if (b > 0.0 and a >= 0.0 and a < 9007199254740992.0 and b < 9007199254740992.0 and @trunc(a) == a and @trunc(b) == b) return @floatFromInt(@as(u64, @intFromFloat(a)) % @as(u64, @intFromFloat(b))); return @rem(a, b); }
        \\    inline fn bnot(x: f64) f64 { return @floatFromInt(~i32Of(x)); }
        \\    inline fn band(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) & i32Of(b)); }
        \\    inline fn bor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) | i32Of(b)); }
        \\    inline fn bxor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) ^ i32Of(b)); }
        \\    inline fn shl(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) << @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn shr(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) >> @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn ushr(a: f64, b: f64) f64 { return @floatFromInt(u32Of(a) >> @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn imul(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) *% i32Of(b)); }
        \\    inline fn clz32(x: f64) f64 { return @floatFromInt(@clz(u32Of(x))); }
        \\    fn sign(x: f64) f64 { return if (x > 0.0) 1.0 else if (x < 0.0) -1.0 else x; }
        \\    fn fround(x: f64) f64 { return if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) x else @floatCast(@as(f32, @floatCast(x))); }
        \\    fn round(x: f64) f64 { if (x >= -0.5 and x < 0.0) return -0.0; if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) return x; const low = @floor(x); return if (x - low >= 0.5) low + 1.0 else low; }
        \\    fn min2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) or std.math.signbit(b)) -0.0 else 0.0; return if (a < b) a else b; }
        \\    fn max2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) and std.math.signbit(b)) -0.0 else 0.0; return if (a > b) a else b; }
        \\};
        \\
    );
}

fn unaryMathPrefix(name: S) ?S {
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
fn binaryMathPrefix(name: S) ?S {
    if (is(name, "pow")) return "NativeMath.pow";
    if (is(name, "imul")) return "NativeMath.imul";
    return if (is(name, "atan2")) "std.math.atan2" else null;
}
fn binInfixOp(op: S) ?S {
    return if (is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/")) op else null;
}
fn binFnPrefix(op: S) ?S {
    inline for (.{
        .{ "%", "NativeMath.rem" },  .{ "**", "NativeMath.pow" },   .{ "&", "NativeMath.band" },
        .{ "|", "NativeMath.bor" },  .{ "^", "NativeMath.bxor" },   .{ "<<", "NativeMath.shl" },
        .{ ">>", "NativeMath.shr" }, .{ ">>>", "NativeMath.ushr" },
    }) |p| if (is(op, p[0])) return p[1];
    return null;
}
fn cmpInfixOp(op: S) ?S {
    if (is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) return op;
    if (is(op, "===") or is(op, "==")) return "==";
    return if (is(op, "!==") or is(op, "!=")) "!=" else null;
}

fn isDirectNumCall(e: anytype, args: []const Json) bool {
    if (args.len == 0 or args[0] != .integer) return false;
    const id: usize = @intCast(args[0].integer);
    if (!e.isNumFn(id) or args.len - 1 != e.fnArity(id)) return false;
    for (args[1..]) |arg| if (!isProvablyNum(e, arg)) return false;
    return true;
}
fn isPureMath(e: anytype, args: []const Json) bool {
    if (args.len == 0 or args[0] != .string) return false;
    const name = args[0].string;
    const margs = args[1..];
    if (is(name, "random")) return margs.len == 0;
    if (is(name, "min") or is(name, "max")) {
        for (margs) |arg| if (!isProvablyNum(e, arg)) return false;
        return true;
    }
    if (unaryMathPrefix(name) != null) return margs.len == 1 and isProvablyNum(e, margs[0]);
    return binaryMathPrefix(name) != null and margs.len == 2 and isProvablyNum(e, margs[0]) and isProvablyNum(e, margs[1]);
}
pub fn isProvablyNum(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num") or is(op, "special")) return true;
    if (is(op, "local") or is(op, "stepLocal")) return e.isNumSlot(@intCast(args[0].integer));
    return isProvablyNumOp(e, op, args);
}
fn isProvablyNumOp(e: anytype, op: S, args: []const Json) bool {
    if (is(op, "neg") or is(op, "pos") or is(op, "~")) return args.len == 1 and isProvablyNum(e, args[0]);
    if (binInfixOp(op) != null or binFnPrefix(op) != null) return args.len == 2 and isProvablyNum(e, args[0]) and isProvablyNum(e, args[1]);
    if (is(op, "call")) return isDirectNumCall(e, args);
    if (is(op, "math")) return isPureMath(e, args);
    if (is(op, "?:")) return args.len == 3 and isFastCond(e, args[0]) and isProvablyNum(e, args[1]) and isProvablyNum(e, args[2]);
    return is(op, "lazy") and args.len == 3 and (is(args[0].string, "&&") or is(args[0].string, "||")) and isProvablyNum(e, args[1]) and isProvablyNum(e, args[2]);
}
pub fn isProvablyBool(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    return is(tag(n), "bool") or isProvablyBoolOp(e, tag(n), n.array.items[1..]);
}
fn isProvablyBoolOp(e: anytype, op: S, args: []const Json) bool {
    if (is(op, "!")) return args.len == 1 and isFastCond(e, args[0]);
    if (is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) return args.len == 2 and isProvablyNum(e, args[0]) and isProvablyNum(e, args[1]);
    if (is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!="))
        return args.len == 2 and ((isProvablyNum(e, args[0]) and isProvablyNum(e, args[1])) or (isProvablyBool(e, args[0]) and isProvablyBool(e, args[1])));
    if (is(op, "lazy")) return args.len == 3 and (is(args[0].string, "&&") or is(args[0].string, "||")) and isProvablyBool(e, args[1]) and isProvablyBool(e, args[2]);
    return is(op, "?:") and args.len == 3 and isFastCond(e, args[0]) and isProvablyBool(e, args[1]) and isProvablyBool(e, args[2]);
}
pub fn isFastCond(e: anytype, n: Json) bool {
    if (e.async_mode or n != .array or n.array.items.len == 0) return false;
    if (isProvablyBool(e, n) or isProvablyNum(e, n)) return true;
    const args = n.array.items[1..];
    return is(tag(n), "lazy") and args.len == 3 and (is(args[0].string, "&&") or is(args[0].string, "||")) and isFastCond(e, args[1]) and isFastCond(e, args[2]);
}
fn isPureBoolNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "bool") or is(op, "!") or cmpInfixOp(op) != null) return true;
    return (is(op, "lazy") or is(op, "?:")) and args.len == 3 and isPureBoolNode(args[1]) and isPureBoolNode(args[2]);
}

fn emitNumPair(e: anytype, pre: S, a: Json, sep: S, b: Json, pure: bool) WriteError!void {
    try e.put(pre);
    try emitNumExpr(e, a, pure);
    try e.put(sep);
    try emitNumExpr(e, b, pure);
    try e.put(")");
}
fn emitNumStepLocal(e: anytype, slot: usize, inc: bool, prefix: bool) WriteError!void {
    e.serial += 1;
    const id = e.serial;
    const sign: S = if (inc) "+" else "-";
    if (prefix) return e.out.print("nstep{d}: {{ n_{d} {s}= 1.0; break :nstep{d} n_{d}; }}", .{ id, slot, sign, id, slot });
    try e.out.print("nstep{d}: {{ const _o{d} = n_{d}; n_{d} = _o{d} {s} 1.0; break :nstep{d} _o{d}; }}", .{ id, id, slot, slot, id, sign, id, id });
}
fn emitNumMath(e: anytype, args: []const Json, pure: bool) WriteError!void {
    const name = args[0].string;
    const margs = args[1..];
    if (is(name, "random")) return e.put("NumberBuiltin.mathRandom().num");
    if (is(name, "min") or is(name, "max")) {
        const is_min = is(name, "min");
        if (margs.len == 0) return e.put(if (is_min) "std.math.inf(f64)" else "(-std.math.inf(f64))");
        if (margs.len == 1) return emitNumExpr(e, margs[0], pure);
        for (0..margs.len - 1) |_| try e.put(if (is_min) "NativeMath.min2(" else "NativeMath.max2(");
        try emitNumExpr(e, margs[0], pure);
        for (margs[1..]) |arg| {
            try e.put(", ");
            try emitNumExpr(e, arg, pure);
            try e.put(")");
        }
        return;
    }
    const pfx = unaryMathPrefix(name) orelse binaryMathPrefix(name).?;
    try e.out.print("{s}(", .{pfx});
    if (margs.len > 0) try emitNumExpr(e, margs[0], pure) else try e.put("std.math.nan(f64)");
    if (unaryMathPrefix(name) == null) {
        try e.put(", ");
        if (margs.len > 1) try emitNumExpr(e, margs[1], pure) else try e.put("std.math.nan(f64)");
    }
    try e.put(")");
}
pub fn emitNumExpr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitNumOp(e, tag(n), n.array.items[1..], pure);
}
pub fn emitNumOp(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (try bitwise.tryEmitBitwiseNum(e, op, args, pure)) return;
    if (is(op, "num")) return e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{numBits(args[0])});
    if (is(op, "special")) return e.put(if (is(args[0].string, "NaN")) "std.math.nan(f64)" else "std.math.inf(f64)");
    if (is(op, "parameter")) return e.out.print("p{d}", .{args[0].integer});
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) return e.out.print("@as(f64, @floatFromInt(i_{d}))", .{s});
        if (e.isU32Slot(s) or e.isBit32Slot(s)) return e.out.print("@as(f64, @floatFromInt(u_{d}))", .{s});
        return e.out.print("n_{d}", .{s});
    }
    if (is(op, "stepLocal")) return emitNumStepLocal(e, @intCast(args[0].integer), args[1].bool, args[2].bool);
    if (is(op, "neg") or is(op, "pos") or is(op, "~")) {
        try e.put(if (is(op, "neg")) "(-(" else if (is(op, "~")) "NativeMath.bnot(" else "(");
        try emitNumExpr(e, args[0], pure);
        return e.put(if (is(op, "neg")) "))" else ")");
    }
    if (binInfixOp(op)) |infix| {
        try e.put("(");
        try emitNumExpr(e, args[0], pure);
        try e.out.print(" {s} ", .{infix});
        try emitNumExpr(e, args[1], pure);
        return e.put(")");
    }
    if (binFnPrefix(op)) |pfx| {
        try e.out.print("{s}", .{pfx});
        return emitNumPair(e, "(", args[0], ", ", args[1], pure);
    }
    if (is(op, "call")) {
        try e.out.print("jex_num_{d}(", .{args[0].integer});
        for (args[1..], 0..) |arg, i| {
            if (i != 0) try e.put(", ");
            try emitNumExpr(e, arg, pure);
        }
        return e.put(")");
    }
    if (is(op, "math")) return emitNumMath(e, args, pure);
    if (is(op, "?:")) {
        try e.put("(if (NativeMath.cond(");
        try emitBoolExpr(e, args[0], pure);
        try emitNumPair(e, ")) (", args[1], ") else (", args[2], pure);
        return e.put(")");
    }
    if (is(op, "lazy")) {
        if (is(args[0].string, "??") or is(args[0].string, "default")) return emitNumExpr(e, args[1], pure);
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
pub fn emitBoolExpr(e: anytype, n: Json, pure: bool) WriteError!void {
    try emitBoolOp(e, tag(n), n.array.items[1..], pure);
}
fn emitBoolOp(e: anytype, op: S, args: []const Json, pure: bool) WriteError!void {
    if (is(op, "bool")) return e.put(if (args[0].bool) "true" else "false");
    if (is(op, "!")) {
        try e.put("(!(");
        try emitBoolExpr(e, args[0], pure);
        return e.put("))");
    }
    if (cmpInfixOp(op)) |cmp| {
        const is_eq = is(cmp, "==") or is(cmp, "!=");
        const bool_eq = is_eq and (if (pure) (isPureBoolNode(args[0]) and isPureBoolNode(args[1])) else (isProvablyBool(e, args[0]) and isProvablyBool(e, args[1])));
        if (!bool_eq and try bitwise.tryEmitIntCmp(e, cmp, args[0], args[1], pure)) return;
        try e.put("(");
        if (bool_eq) try emitBoolExpr(e, args[0], pure) else try emitNumExpr(e, args[0], pure);
        try e.out.print(" {s} ", .{cmp});
        if (bool_eq) try emitBoolExpr(e, args[1], pure) else try emitNumExpr(e, args[1], pure);
        return e.put(")");
    }
    if (is(op, "lazy") and (is(args[0].string, "&&") or is(args[0].string, "||")))
        return emitBoolPair(e, "(", args[1], if (is(args[0].string, "&&")) " and " else " or ", args[2], pure);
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

fn definitelyReturns(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "return")) return true;
    if (is(op, "block")) return args.len > 0 and definitelyReturns(args[args.len - 1]);
    return is(op, "if") and args.len == 3 and definitelyReturns(args[1]) and definitelyReturns(args[2]);
}
fn emitPureBranch(e: anytype, n: Json) WriteError!void {
    if (is(tag(n), "block")) return emitPureStmt(e, n);
    try e.put("{\n");
    try emitPureStmt(e, n);
    try e.put("}\n");
}
fn emitPureStmt(e: anytype, n: Json) WriteError!void {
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
        } else {
            try e.out.print("n_{d} = ", .{s});
            try emitNumExpr(e, args[1], true);
        }
        return e.put(";\n");
    }
    if (is(op, "block")) {
        try e.put("{\n");
        for (args) |s| {
            try emitPureStmt(e, s);
            if (definitelyReturns(s)) break;
        }
        return e.put("}\n");
    }
    if (is(op, "if")) {
        try e.put("if (NativeMath.cond(");
        try emitBoolExpr(e, args[0], true);
        try e.put(")) ");
        try emitPureBranch(e, args[1]);
        if (args.len == 3) {
            try e.put("else ");
            try emitPureBranch(e, args[2]);
        }
        return;
    }
    if (is(op, "while") or is(op, "do")) {
        const has_lbl = args.len >= 3 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
        const core_len = if (has_lbl) args.len - 1 else args.len;
        if (is(op, "do")) {
            e.serial += 1;
            const id = e.serial;
            try e.out.print("{{ var _do{d}: bool = true; while (_do{d}) : (_do{d} = ", .{ id, id, id });
            try emitBoolExpr(e, args[0], true);
            try e.put(") ");
            try emitPureBranch(e, args[1]);
            return e.put("}\n");
        }
        try e.put("while (NativeMath.cond(");
        try emitBoolExpr(e, args[0], true);
        try e.put("))");
        if (core_len == 3) {
            try e.put(" : (");
            try emitPureBranch(e, args[2]);
            try e.put(")");
        }
        return emitPureBranch(e, args[1]);
    }
    if (is(op, "stop") or is(op, "next")) return e.put(if (is(op, "stop")) "break;\n" else "continue;\n");
    if (is(op, "return")) {
        try e.put("return ");
        try emitNumExpr(e, args[0], true);
        return e.put(";\n");
    }
    if (is(op, "discard")) {
        if (args[0] == .array and is(tag(args[0]), "stepLocal"))
            return e.out.print("n_{d} {s}= 1.0;\n", .{ at(args[0], 1).integer, if (at(args[0], 2).bool) "+" else "-" });
        try e.put("_ = ");
        if (isPureBoolNode(args[0])) try emitBoolExpr(e, args[0], true) else try emitNumExpr(e, args[0], true);
        return e.put(";\n");
    }
    unreachable;
}

fn usesParam(items: []const Json, idx: i64) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len < 2) continue;
        if (is(tag(item), "parameter") and item.array.items[1] == .integer and item.array.items[1].integer == idx) return true;
        if (usesParam(item.array.items[1..], idx)) return true;
    }
    return false;
}
pub fn emitNumFunction(e: anytype, n: Json, id: usize) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const body = at(n, 2).array.items;
    try e.out.print("\nfn jex_num_{d}(", .{id});
    for (0..arity) |i| {
        if (i != 0) try e.put(", ");
        try e.out.print("p{d}: f64", .{i});
    }
    try e.put(") f64 {\n");
    for (0..arity) |i| if (!usesParam(body, @intCast(i))) try e.out.print("_ = p{d};\n", .{i});
    for (0..slots) |s| {
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s });
        } else {
            try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
        }
    }
    var returned = false;
    for (body) |s| {
        try emitPureStmt(e, s);
        if (definitelyReturns(s)) {
            returned = true;
            break;
        }
    }
    if (!returned) try e.put("return std.math.nan(f64);\n");
    try e.put("}\n");
}
pub fn emitFastGuard(e: anytype, arity: usize, id: usize) WriteError!void {
    if (arity == 0) return e.out.print("defer frame.releaseExtra(0);\nreturn num(jex_num_{d}());\n", .{id});
    try e.out.print("if (frame.args.len >= {d}", .{arity});
    for (0..arity) |i| try e.out.print(" and frame.args[{d}] == .num", .{i});
    try e.out.print(") {{\ndefer frame.releaseExtra({d});\nreturn num(jex_num_{d}(", .{ arity, id });
    for (0..arity) |i| {
        if (i != 0) try e.put(", ");
        try e.out.print("frame.args[{d}].num", .{i});
    }
    try e.put("));\n}\n");
}
pub fn tryEmitDiscard(e: anytype, arg: Json) WriteError!bool {
    if (arg == .array and is(tag(arg), "stepLocal") and e.isNumSlot(@intCast(at(arg, 1).integer))) {
        try e.out.print("n_{d} {s}= 1.0;\n", .{ at(arg, 1).integer, if (at(arg, 2).bool) "+" else "-" });
        return true;
    }
    if (!isProvablyNum(e, arg) and !isProvablyBool(e, arg)) return false;
    try e.put("_ = ");
    if (isProvablyNum(e, arg)) try emitNumExpr(e, arg, false) else try emitBoolExpr(e, arg, false);
    try e.put(";\n");
    return true;
}
pub fn tryEmitCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!((is(op, "call") and isDirectNumCall(e, args)) or (is(op, "math") and isPureMath(e, args)))) return false;
    try e.put("num(");
    try emitNumOp(e, op, args, false);
    try e.put(")");
    return true;
}
pub fn tryEmitSlotOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "init") or is(op, "set")) {
        const s: usize = @intCast(args[0].integer);
        if (!e.isNumSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) {
            try e.out.print("i_{d} = ", .{s});
            try bitwise.emitI32Expr(e, args[1], false);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("u_{d} = ", .{s});
            try bitwise.emitU32Expr(e, args[1], false);
        } else if (e.isNumSlot(s)) {
            try e.out.print("n_{d} = ", .{s});
            if (isProvablyNum(e, args[1])) try emitNumExpr(e, args[1], false) else {
                try e.put("V.number(");
                try e.emit(args[1]);
                try e.put(")");
            }
        } else {
            try e.out.print("vars[{d}] = ", .{s});
            try e.emit(args[1]);
        }
        try e.put(";\n");
        return true;
    } else if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (!e.isNumSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) try e.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s}) else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s}) else if (e.isNumSlot(s)) try e.out.print("num(n_{d})", .{s}) else try e.out.print("vars[{d}]", .{s});
        return true;
    } else if (is(op, "stepLocal") and e.isNumSlot(@intCast(args[0].integer))) {
        try e.put("num(");
        try emitNumStepLocal(e, @intCast(args[0].integer), args[1].bool, args[2].bool);
        try e.put(")");
        return true;
    }
    return false;
}
pub fn tryEmitExpr(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!isProvablyNumOp(e, op, args) and !isProvablyBoolOp(e, op, args)) return false;
    const is_num = isProvablyNumOp(e, op, args);
    try e.put(if (is_num) "num(" else "boolean(");
    if (is_num) try emitNumOp(e, op, args, false) else try emitBoolOp(e, op, args, false);
    try e.put(")");
    return true;
}
