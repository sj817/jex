// Borrowed method IC, negated condition, and modulo-array hoist helpers for xmm_acc.
const std = @import("std");
const native = @import("codegen-native.zig");
const ops = @import("codegen-ops.zig");
const str_chain = @import("codegen-str-chain.zig");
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

pub fn isStrLit(n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "str") and at(n, 1) == .string;
}

pub fn int32ConstOf(n: Json) ?i32 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    const v = at(n, 1);
    if (v != .integer) return null;
    if (v.integer < std.math.minInt(i32) or v.integer > std.math.maxInt(i32)) return null;
    return @intCast(v.integer);
}

pub fn numLitOf(n: Json) ?f64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .float => |v| v,
        .integer => |v| @as(f64, @floatFromInt(v)),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

pub fn isDisqualifyingOp(op: S) bool {
    const disq: []const S = &.{
        "call",       "invoke",      "method",      "callPriv",  "setPriv", "closure",
        "named",      "selfClosure", "bindClosure", "globalSet", "throw",   "try",
        "tryDispose",
    };
    for (disq) |d| {
        if (is(op, d)) return true;
    }
    return false;
}

pub fn isNumArrLocal(e: anytype, n: Json) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    if (at(n, 1) != .integer) return false;
    return e.isNumArrSlot(@intCast(at(n, 1).integer));
}

pub fn isAccLocal(n: Json, acc: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    if (at(n, 1) != .integer) return false;
    return at(n, 1).integer == @as(i64, @intCast(acc));
}

pub fn isNestedBorrowableBase(e: anytype, acc: usize, n: Json) bool {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "get")) return false;
    if (!isStrLit(at(n, 2))) return false;
    const outer = at(n, 1);
    return !is(at(at(n, 2), 1).string, "length") and
        ops.isBorrowableGetBase(e, outer, at(n, 2)) and
        !isNumArrLocal(e, outer) and
        !isAccLocal(outer, acc);
}

pub fn isNumIdxExpr(e: anytype, acc: usize, n: Json) bool {
    if (is(tag(n), "num") and numLitOf(n) != null) return true;
    return native.isProvablyNum(e, n) and !isAccLocal(n, acc);
}

pub fn emitMethodBorrowedIC(e: anytype, args: []const Json) WriteError!void {
    const ic = e.nextIC("method_ic_count");
    try e.put("(if (comptime @hasDecl(ShapeTable, \"methodBorrowedIC\")) ShapeTable.methodBorrowedIC(\"");
    try e.escaped(args[0].string);
    try e.put("\", ");
    try e.emitBorrowed(args[1]);
    try e.put(", &.{");
    try ops.emitArgList(e, args[2..]);
    try e.out.print("}}, &method_ics[{d}]) else ShapeTable.methodIC(\"", .{ic});
    try e.escaped(args[0].string);
    try e.put("\", ");
    try e.emit(args[1]);
    try e.put(", &.{");
    try ops.emitArgList(e, args[2..]);
    try e.out.print("}}, &method_ics[{d}]))", .{ic});
}

pub fn emitMethodBorrowedICRet(e: anytype, args: []const Json) WriteError!bool {
    try emitMethodBorrowedIC(e, args);
    return true;
}

pub fn emitExpandedMethodBorrowedIC(e: anytype, name: S, id: usize) WriteError!void {
    const ic = e.nextIC("method_ic_count");
    try e.put("(if (comptime @hasDecl(ShapeTable, \"methodBorrowedIC\")) ShapeTable.methodBorrowedIC(\"");
    try e.escaped(name);
    try e.out.print(
        "\",base{d},pack{d}.values.items,&method_ics[{d}]) else ShapeTable.methodIC(\"",
        .{ id, id, ic },
    );
    try e.escaped(name);
    try e.out.print("\",base{d}.read(),pack{d}.values.items,&method_ics[{d}]))", .{ id, id, ic });
}

pub fn emitNotExpr(e: anytype, arg: Json) WriteError!void {
    try e.put("boolean(!");
    if (!try str_chain.tryEmitPropTruthIC(e, arg)) {
        try e.put("V.truth(");
        try e.emit(arg);
        try e.put(")");
    }
    try e.put(")");
}

pub const ModHoist = struct {
    slot: usize,
    arr: usize,
    idx: usize,
    k: i64,
    id: usize,
    is_num: bool = false,
};

var active_hoist: ?ModHoist = null;

pub fn saveHoist() ?ModHoist {
    return active_hoist;
}

pub fn restoreHoist(prev: ?ModHoist) void {
    active_hoist = prev;
}

pub fn activeHoist() ?ModHoist {
    return active_hoist;
}

pub fn setHoist(h: ?ModHoist) void {
    active_hoist = h;
}

fn nodeMutatesArr(n: Json, arr: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    const is_mut = is(op, "init") or is(op, "set") or is(op, "stepLocal");
    if (is_mut and args.len >= 1 and args[0] == .integer) {
        if (@as(usize, @intCast(args[0].integer)) == arr) return true;
    }
    if (is(op, "write") and args.len >= 1 and args[0] == .array) {
        const w = args[0];
        if (w.array.items.len == 2 and is(tag(w), "local")) {
            if (@as(usize, @intCast(at(w, 1).integer)) == arr) return true;
        }
    }
    const is_side = isDisqualifyingOp(op) or is(op, "builtin") or
        is(op, "define") or is(op, "defineOwn") or is(op, "delete");
    if (is_side) return true;
    for (args) |ch| {
        if (ch == .array and nodeMutatesArr(ch, arr)) return true;
    }
    return false;
}

fn isStepIncLocal(n: Json, idx: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    if (is(tag(n), "block") and n.array.items.len >= 2) {
        return isStepIncLocal(n.array.items[n.array.items.len - 1], idx);
    }
    if (!is(tag(n), "discard") or n.array.items.len != 2) return false;
    const st = at(n, 1);
    if (st != .array or st.array.items.len < 3 or !is(tag(st), "stepLocal")) return false;
    if (at(st, 1) != .integer or at(st, 2) != .bool) return false;
    return @as(usize, @intCast(at(st, 1).integer)) == idx and at(st, 2).bool;
}

pub fn findModHoist(e: anytype, cond: Json, body: Json, step: ?Json) ?ModHoist {
    if (active_hoist != null or step == null) return null;
    if (e.async_mode or e.has_proxy or e.has_accessors) return null;
    var blk = body;
    while (blk == .array and blk.array.items.len == 2 and is(tag(blk), "block") and
        at(blk, 1) == .array and is(tag(at(blk, 1)), "block"))
    {
        blk = at(blk, 1);
    }
    if (blk != .array or blk.array.items.len < 2 or !is(tag(blk), "block")) return null;
    const brw = @import("codegen-borrow.zig");
    const stmts = blk.array.items[1..];
    for (stmts, 0..) |st, si| {
        if (!brw.canBorrowArrElemInit(e, stmts, si)) continue;
        const container = at(at(st, 2), 1);
        const key = at(at(st, 2), 2);
        if (container != .array or !is(tag(container), "local")) continue;
        if (key != .array or key.array.items.len != 3 or !is(tag(key), "%")) continue;
        const kl = at(key, 1);
        const kr = at(key, 2);
        if (kl != .array or kl.array.items.len != 2 or !is(tag(kl), "local")) continue;
        if (kr != .array or kr.array.items.len != 2 or !is(tag(kr), "num")) continue;
        if (at(kr, 1) != .integer) continue;
        const arr: usize = @intCast(at(container, 1).integer);
        const idx: usize = @intCast(at(kl, 1).integer);
        const k = at(kr, 1).integer;
        const is_num = !e.isI32Slot(idx);
        if ((is_num and !e.isNumSlot(idx)) or k < 1 or k > 64) continue;
        if (!isStepIncLocal(step.?, idx)) continue;
        if (nodeMutatesArr(cond, arr) or nodeMutatesArr(body, arr)) continue;
        if (nodeMutatesArr(step.?, arr)) continue;
        e.serial += 1;
        return .{
            .slot = @intCast(at(st, 1).integer),
            .arr = arr,
            .idx = idx,
            .k = k,
            .id = e.serial,
            .is_num = is_num,
        };
    }
    return null;
}

pub fn emitModHoistPrologue(e: anytype, h: ModHoist) WriteError!void {
    if (h.is_num) {
        try e.out.print(
            "const _hcol{d}: ?*Collection = if (n_{d} >= 0 and n_{d} < 4294967296.0 " ++
                "and @trunc(n_{d}) == n_{d} and vars[{d}].isCol() " ++
                "and vars[{d}].asCol().kind == .array " ++
                "and vars[{d}].asCol().items.len >= {d}) vars[{d}].asCol() else null;\n",
            .{ h.id, h.idx, h.idx, h.idx, h.idx, h.arr, h.arr, h.arr, h.k, h.arr },
        );
        try e.out.print(
            "var _hidx{d}: usize = if (n_{d} >= 0 and n_{d} < 4294967296.0) " ++
                "@intCast(@rem(@as(u32, @intFromFloat(n_{d})), {d})) else 0;\n",
            .{ h.id, h.idx, h.idx, h.idx, h.k },
        );
    } else {
        try e.out.print(
            "const _hcol{d}: ?*Collection = if (i_{d} >= 0 and vars[{d}].isCol() " ++
                "and vars[{d}].asCol().kind == .array " ++
                "and vars[{d}].asCol().items.len >= {d}) vars[{d}].asCol() else null;\n",
            .{ h.id, h.idx, h.arr, h.arr, h.arr, h.k, h.arr },
        );
        try e.out.print(
            "var _hidx{d}: usize = if (i_{d} >= 0) " ++
                "@intCast(@rem(@as(u32, @intCast(i_{d})), {d})) else 0;\n",
            .{ h.id, h.idx, h.idx, h.k },
        );
    }
    try e.out.print("const _hep{d}: u32 = StubCache.curEpoch();\n", .{h.id});
}

pub fn emitModHoistAdvance(e: anytype, h: ModHoist) WriteError!void {
    try e.out.print(
        "_hidx{d} = if (_hidx{d} + 1 == {d}) 0 else _hidx{d} + 1;\n",
        .{ h.id, h.id, h.k, h.id },
    );
}
