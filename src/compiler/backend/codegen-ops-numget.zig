// Numeric borrowed-property binary operator fast path for codegen-ops.zig.
const std = @import("std");
const native = @import("codegen-native.zig");
const ops_access = @import("codegen-ops-access.zig");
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

fn isBorrowableNumGet(e: anytype, n: Json) bool {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "get")) return false;
    const kn = at(n, 2);
    if (kn != .array or kn.array.items.len != 2 or !is(tag(kn), "str")) return false;
    if (is(at(kn, 1).string, "length")) return false;
    return ops_access.isBorrowableGetBase(e, at(n, 1), kn);
}

fn emitOptF64Operand(e: anytype, n: Json, is_get: bool, ic: usize) WriteError!void {
    if (is_get) {
        try e.put("Collection.getStrNumIC(");
        try e.emitBorrowed(at(n, 1));
        try e.out.print(", &prop_ics[{d}])", .{ic});
        return;
    }
    try e.put("@as(?f64, ");
    try native.emitNumExpr(e, n, false);
    try e.put(")");
}

fn emitNumGetFallbackOp(e: anytype, n: Json, is_get: bool, ic: usize) WriteError!void {
    if (is_get) {
        try e.put("Collection.getStrBorrowedIC(");
        try e.emitBorrowed(at(n, 1));
        try e.put(", \"");
        try e.escaped(at(at(n, 2), 1).string);
        try e.out.print("\", &prop_ics[{d}])", .{ic});
        return;
    }
    try e.put("V.makeNum(");
    try native.emitNumExpr(e, n, false);
    try e.put(")");
}

fn emitScalarFastExpr(e: anytype, op: S, id: usize) WriteError!void {
    if (is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) {
        try e.out.print("boolean(_bl{d}.? {s} _br{d}.?)", .{ id, op, id });
    } else if (is(op, "+") or is(op, "-") or is(op, "*")) {
        try e.out.print("V.makeNum(_bl{d}.? {s} _br{d}.?)", .{ id, op, id });
    } else if (is(op, "&") or is(op, "|") or is(op, "^")) {
        try e.out.print(
            "V.makeNum(@floatFromInt(NativeMath.i32Of(_bl{d}.?) {s} NativeMath.i32Of(_br{d}.?)))",
            .{ id, op, id },
        );
    } else if (is(op, "<<")) {
        try e.out.print(
            "V.makeNum(@floatFromInt(NativeMath.i32Of(_bl{d}.?) <<" ++
                " @intCast(NativeMath.u32Of(_br{d}.?) & 31)))",
            .{ id, id },
        );
    } else if (is(op, ">>")) {
        try e.out.print(
            "V.makeNum(@floatFromInt(NativeMath.i32Of(_bl{d}.?) >>" ++
                " @intCast(NativeMath.u32Of(_br{d}.?) & 31)))",
            .{ id, id },
        );
    } else if (is(op, ">>>")) {
        try e.out.print(
            "V.makeNum(@floatFromInt(NativeMath.u32Of(_bl{d}.?) >>" ++
                " @intCast(NativeMath.u32Of(_br{d}.?) & 31)))",
            .{ id, id },
        );
    }
}

pub fn tryEmitNumGetBinary(e: anytype, op: S, args: []const Json, id: usize) WriteError!bool {
    if (e.has_proxy or e.has_accessors or e.async_mode or args.len != 2) return false;
    const is_cmp = is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=");
    const is_arith = is(op, "+") or is(op, "-") or is(op, "*");
    const is_bit = is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>");
    if (!is_cmp and !is_arith and !is_bit) return false;

    const l_get = isBorrowableNumGet(e, args[0]);
    const r_get = isBorrowableNumGet(e, args[1]);
    if (!l_get and !r_get) return false;
    if (!(l_get or native.isProvablyNum(e, args[0]))) return false;
    if (!(r_get or native.isProvablyNum(e, args[1]))) return false;

    const l_ic = if (l_get) e.nextIC("prop_ic_count") else 0;
    const r_ic = if (r_get) e.nextIC("prop_ic_count") else 0;
    try e.out.print("binf{d}: {{\nconst _bl{d}: ?f64 = ", .{ id, id });
    try emitOptF64Operand(e, args[0], l_get, l_ic);
    try e.out.print(";\nconst _br{d}: ?f64 = ", .{id});
    try emitOptF64Operand(e, args[1], r_get, r_ic);
    try e.out.print(";\nif (_bl{d} != null and _br{d} != null) {{\nbreak :binf{d} ", .{ id, id, id });
    try emitScalarFastExpr(e, op, id);
    try e.put(";\n}\n");
    try e.out.print("const _fl{d}: V = ", .{id});
    try emitNumGetFallbackOp(e, args[0], l_get, l_ic);
    if (l_get) try e.out.print(";\ndefer _fl{d}.drop()", .{id});
    try e.out.print(";\nconst _fr{d}: V = ", .{id});
    try emitNumGetFallbackOp(e, args[1], r_get, r_ic);
    if (r_get) try e.out.print(";\ndefer _fr{d}.drop()", .{id});
    const helper = ops_access.binaryOpHelper(op, false);
    try e.out.print(";\nbreak :binf{d} {s}_fl{d}, _fr{d});\n}}", .{ id, helper, id, id });
    return true;
}
