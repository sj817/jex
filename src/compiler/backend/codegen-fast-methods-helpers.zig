const std = @import("std");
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

const PropRef = struct { base: Json, key: S, ic: usize };

fn isNumPropOp(op: S) bool {
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "|") or is(op, "&") or
        is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>");
}

fn collectNumPropGets(e: anytype, n: Json, out: []PropRef, count: *usize) bool {
    if (n != .array or n.array.items.len == 0) return false;

    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return true;

    if (is(op, "local") and args.len == 1) return e.isNumSlot(@intCast(args[0].integer));

    if (is(op, "get") and args.len == 2 and args[1] == .array and is(tag(args[1]), "str") and
        !is(at(args[1], 1).string, "length") and
        @import("codegen-ops.zig").isBorrowableGetBase(e, args[0], args[1]))
    {
        if (count.* >= out.len) return false;
        out[count.*] = .{ .base = args[0], .key = at(args[1], 1).string, .ic = 0 };
        count.* += 1;

        return true;
    }

    if (args.len == 2 and isNumPropOp(op)) {
        return collectNumPropGets(e, args[0], out, count) and collectNumPropGets(e, args[1], out, count);
    }

    return false;
}

fn emitNumPropVal(e: anytype, n: Json, id: usize, idx: *usize) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return @import("codegen-native.zig").emitNumExpr(e, n, false);

    if (is(op, "local")) return @import("codegen-native.zig").emitNumExpr(e, n, false);
    if (is(op, "get")) {
        const k = idx.*;
        idx.* += 1;
        return e.out.print("pg{d}_{d}", .{ id, k });
    }
    if (is(op, "+") or is(op, "-") or is(op, "*")) {
        try e.put("(");
        try emitNumPropVal(e, args[0], id, idx);
        try e.out.print(" {s} ", .{op});
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(")");
    }
    try e.put("@as(f64, @floatFromInt(");
    if (is(op, ">>>")) {
        try e.put("NativeMath.u32Of(");
        try emitNumPropVal(e, args[0], id, idx);
        try e.put(") >> @intCast(NativeMath.u32Of(");
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(") & 31)))");
    }
    try e.put("NativeMath.i32Of(");
    try emitNumPropVal(e, args[0], id, idx);
    if (is(op, "<<") or is(op, ">>")) {
        try e.out.print(") {s} @intCast(NativeMath.u32Of(", .{op});
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(") & 31)))");
    }
    try e.out.print(") {s} NativeMath.i32Of(", .{op});
    try emitNumPropVal(e, args[1], id, idx);
    return e.put(")))");
}

fn sameWriteBase(a: Json, b: Json) bool {
    if (a != .array or b != .array or a.array.items.len != b.array.items.len or
        a.array.items.len == 0) return false;
    if (!is(tag(a), tag(b))) return false;
    if (is(tag(a), "receiver")) return true;
    return is(tag(a), "local") and a.array.items.len == 2 and
        at(a, 1) == .integer and at(b, 1) == .integer and at(a, 1).integer == at(b, 1).integer;
}

fn tryEmitAppendPropInPlace(e: anytype, base: Json, key: S, val: Json, id: usize) WriteError!bool {
    if (is(key, "length")) return false;
    if (val != .array or val.array.items.len != 3 or !is(tag(val), "+")) return false;
    const lhs = at(val, 1);
    const rhs = at(val, 2);
    if (lhs != .array or lhs.array.items.len != 3 or !is(tag(lhs), "get")) return false;
    if (!sameWriteBase(base, at(lhs, 1))) return false;
    if (at(lhs, 2) != .array or at(lhs, 2).array.items.len != 2 or !is(tag(at(lhs, 2)), "str")) return false;
    if (!is(at(at(lhs, 2), 1).string, key)) return false;
    if (!e.isSimpleNonMutating(rhs) and e.containsThrowing(&.{rhs})) return false;
    const ic = e.nextIC("prop_ic_count");
    try e.out.print("{{ const _ap{d}: V = ", .{id});
    try e.emit(rhs);
    try e.put(
        "; if (comptime @hasDecl(Collection, \"appendPropInPlace\")) { Collection.appendPropInPlace(",
    );
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", _ap{d}, &prop_ics[{d}]); }} else {{ Collection.setStrBorrowedIC(", .{ id, ic });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", plus(Collection.getStrBorrowedIC(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}]), _ap{d}), &prop_ics[{d}]); }} }}\n", .{ ic, id, ic });
    if (e.exceptions) try e.propagate();
    return true;
}

pub fn tryEmitNumPropWrite(e: anytype, base: Json, key: S, val: Json, id: usize) WriteError!bool {
    if (e.has_proxy or !e.isBorrowableWriteBase(base)) return false;
    if (try tryEmitAppendPropInPlace(e, base, key, val, id)) return true;
    var refs: [8]PropRef = undefined;
    var count: usize = 0;
    const is_tree = collectNumPropGets(e, val, &refs, &count);
    const is_plain_num = !is_tree and @import("codegen-native.zig").isProvablyNum(e, val);
    if (!is_tree and !is_plain_num) return false;
    if (is_tree and count == 0) return false;
    const write_ic = e.nextIC("prop_ic_count");
    try e.out.print("{{ if (comptime @hasDecl(Collection, \"setStrNumIC\")", .{});
    if (count > 0) try e.put(" and @hasDecl(Collection, \"getStrNumIC\")");
    try e.out.print(") {{ const ok{d} = pnum{d}: {{ ", .{ id, id });
    for (refs[0..count], 0..) |*r, k| {
        r.ic = e.nextIC("prop_ic_count");
        try e.out.print("const pg{d}_{d}: f64 = Collection.getStrNumIC(", .{ id, k });
        try e.emitBorrowed(r.base);
        try e.out.print(
            ", &prop_ics[{d}]) orelse gw{d}_{d}: {{ const _gv = Collection.getStrBorrowedIC(",
            .{ r.ic, id, k },
        );
        try e.emitBorrowed(r.base);
        try e.put(", \"");
        try e.escaped(r.key);
        try e.out.print(
            "\", &prop_ics[{d}]); defer _gv.drop(); " ++
                "if (_gv.isNum()) break :gw{d}_{d} _gv.asNum(); break :pnum{d} false; }}; ",
            .{ r.ic, id, k, id },
        );
    }
    try e.out.print("const nv{d}: f64 = ", .{id});
    if (count > 0) {
        var idx: usize = 0;
        try emitNumPropVal(e, val, id, &idx);
    } else {
        try @import("codegen-native.zig").emitNumExpr(e, val, false);
    }
    try e.out.print("; if (!Collection.setStrNumIC(", .{});
    try e.emitBorrowed(base);
    try e.out.print(", &prop_ics[{d}], nv{d})) Collection.setStrBorrowedIC(", .{ write_ic, id });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", num(nv{d}), &prop_ics[{d}]); ", .{ id, write_ic });
    try e.out.print("break :pnum{d} true; }}; if (!ok{d}) Collection.setStrBorrowedIC(", .{ id, id });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", ");
    try e.emit(val);
    try e.out.print(", &prop_ics[{d}]); }} else {{ Collection.setStrBorrowedIC(", .{write_ic});
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", ");
    try e.emit(val);
    try e.out.print(", &prop_ics[{d}]); }} }}\n", .{write_ic});
    if (e.exceptions) try e.propagate();
    return true;
}

pub const NumPropMode = enum { f64_val, i32_val, u32_val, boxed_val };

fn emitNumPropFallback(e: anytype, val: Json, mode: NumPropMode) WriteError!void {
    if (mode == .boxed_val) return e.emit(val);
    if (mode == .i32_val)
        try e.put("NativeMath.i32Of(")
    else if (mode == .u32_val)
        try e.put("NativeMath.u32Of(");
    try e.put("V.number(");
    try e.emit(val);
    try e.put(if (mode == .f64_val) ")" else "))");
}

pub fn tryEmitNumPropLocal(e: anytype, val: Json, id: usize, mode: NumPropMode) WriteError!bool {
    if (e.has_proxy) return false;
    if (mode == .boxed_val and
        (val != .array or val.array.items.len == 0 or is(tag(val), "get"))) return false;
    var refs: [8]PropRef = undefined;
    var count: usize = 0;
    if (!collectNumPropGets(e, val, &refs, &count) or count == 0) return false;
    try e.put("(if (comptime @hasDecl(Collection, \"getStrNumIC\")) ((pnum");
    try e.out.print("{d}: {{ ", .{id});
    for (refs[0..count], 0..) |*r, k| {
        r.ic = e.nextIC("prop_ic_count");
        try e.out.print("const pg{d}_{d}: f64 = Collection.getStrNumIC(", .{ id, k });
        try e.emitBorrowed(r.base);
        try e.out.print(
            ", &prop_ics[{d}]) orelse gw{d}_{d}: {{ const _gv = Collection.getStrBorrowedIC(",
            .{ r.ic, id, k },
        );
        try e.emitBorrowed(r.base);
        try e.put(", \"");
        try e.escaped(r.key);
        try e.out.print(
            "\", &prop_ics[{d}]); defer _gv.drop(); " ++
                "if (_gv.isNum()) break :gw{d}_{d} _gv.asNum(); break :pnum{d} null; }}; ",
            .{ r.ic, id, k, id },
        );
    }
    var idx: usize = 0;
    try e.out.print("break :pnum{d} ", .{id});
    if (mode == .i32_val)
        try e.put("NativeMath.i32Of(")
    else if (mode == .u32_val)
        try e.put("NativeMath.u32Of(")
    else if (mode == .boxed_val)
        try e.put("num(");
    try emitNumPropVal(e, val, id, &idx);
    if (mode != .f64_val) try e.put(")");
    try e.put("; }) orelse ");
    try emitNumPropFallback(e, val, mode);
    try e.put(") else ");
    try emitNumPropFallback(e, val, mode);
    try e.put(")");
    return true;
}

fn isSpreadNode(n: Json) bool {
    return n == .array and n.array.items.len > 0 and is(tag(n), "spread");
}

fn isBorrowArg(n: Json, allow_str: bool) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const t = tag(n);
    if (is(t, "local") or is(t, "env") or is(t, "global") or is(t, "num")) return true;
    return allow_str and is(t, "str");
}

fn isBorrowStaticGet(e: anytype, n: Json) bool {
    if (e.has_proxy or e.has_accessors or n != .array or n.array.items.len != 3) return false;
    if (!is(tag(n), "get")) return false;
    const kn = at(n, 2);
    if (kn != .array or kn.array.items.len != 2 or !is(tag(kn), "str")) return false;
    if (is(at(kn, 1).string, "length")) return false;
    return @import("codegen-ops-access.zig").isBorrowableGetBase(e, at(n, 1), kn);
}

fn emitPushBranch(e: anytype, id: usize, var_name: S, mic: usize) WriteError!void {
    try e.out.print(
        "if ({s}{d}.isCol() and {s}{d}.asCol().kind == .array and !{s}{d}.asCol().has_proto) {{\n" ++
            "break :pp{d} Builtins.pushFast({s}{d}, _pv{d});\n}}\n" ++
            "break :pp{d} ShapeTable.methodIC(\"push\", {s}{d}.read(), &.{{_pv{d}}}, " ++
            "&method_ics[{d}]);\n",
        .{ var_name, id, var_name, id, var_name, id, id, var_name, id, id, id, var_name, id, id, mic },
    );
}

pub fn tryEmitPushPropFast(e: anytype, args: []const Json) WriteError!bool {
    if (e.has_proxy or e.has_accessors or e.async_mode) return false;
    if (args.len != 3 or !is(args[0].string, "push") or isSpreadNode(args[2])) return false;
    if (!isBorrowStaticGet(e, args[1])) return false;

    e.serial += 1;
    const id = e.serial;
    const ic = e.nextIC("prop_ic_count");
    const mic = e.nextIC("method_ic_count");
    const obj_node = at(args[1], 1);
    const key = at(at(args[1], 2), 1).string;

    try e.out.print("pp{d}: {{\n", .{id});
    if (e.isSimpleNonMutating(args[2])) {
        try e.out.print("const _pb{d}: ?V = CollectionIcFast.getStrSlotRawIC(", .{id});
        try e.emitBorrowed(obj_node);
        try e.put(", \"");
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
        try e.out.print("const _pv{d}: V = ", .{id});
        try e.emit(args[2]);
        try e.put(";\n");
        try e.out.print("if (_pb{d}) |_pr{d}| {{\n", .{ id, id });
        try emitPushBranch(e, id, "_pr", mic);
        try e.put("}\n");
        try e.out.print("const _fb{d}: V = Collection.getStrBorrowedIC(", .{id});
        try e.emitBorrowed(obj_node);
        try e.put(", \"");
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}]);\ndefer _fb{d}.drop();\n", .{ ic, id });
        try emitPushBranch(e, id, "_fb", mic);
        try e.put("}\n");
        return true;
    }

    try e.out.print("const _pb{d}: V = Collection.getStrBorrowedIC(", .{id});
    try e.emitBorrowed(obj_node);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}]);\ndefer _pb{d}.drop();\n", .{ ic, id });
    try e.out.print("const _pv{d}: V = ", .{id});
    try e.emit(args[2]);
    try e.put(";\n");
    try emitPushBranch(e, id, "_pb", mic);
    try e.put("}\n");
    return true;
}

fn emitCharCodeBranch(e: anytype, id: usize, var_name: S, own_idx: bool, mic: usize) WriteError!void {
    const idx_arg: S = if (own_idx) "" else ".read()";
    try e.out.print(
        "if ({s}{d}.isStr()) {{\n" ++
            "break :cc{d} Builtins.charCodeAtFast({s}{d}, _ci{d}, {});\n}}\n" ++
            "break :cc{d} ShapeTable.methodIC(\"charCodeAt\", {s}{d}.read(), &.{{_ci{d}{s}}}, " ++
            "&method_ics[{d}]);\n",
        .{ var_name, id, id, var_name, id, id, own_idx, id, var_name, id, id, idx_arg, mic },
    );
}

pub fn tryEmitCharCodeAtAny(e: anytype, args: []const Json) WriteError!bool {
    if (e.has_proxy or e.has_accessors or e.async_mode) return false;
    if (args.len != 3 or !is(args[0].string, "charCodeAt") or isSpreadNode(args[2])) return false;

    e.serial += 1;
    const id = e.serial;
    const mic = e.nextIC("method_ic_count");
    const bi = isBorrowArg(args[2], false);
    const own_idx = !bi;

    try e.out.print("cc{d}: {{\n", .{id});
    if (isBorrowStaticGet(e, args[1]) and e.isSimpleNonMutating(args[2])) {
        const ic = e.nextIC("prop_ic_count");
        const obj_node = at(args[1], 1);
        const key = at(at(args[1], 2), 1).string;
        try e.out.print("const _cb{d}: ?V = CollectionIcFast.getStrSlotRawIC(", .{id});
        try e.emitBorrowed(obj_node);
        try e.put(", \"");
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
        try e.out.print("const _ci{d}: V = ", .{id});
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(";\n");
        try e.out.print("if (_cb{d}) |_cs{d}| {{\n", .{ id, id });
        try emitCharCodeBranch(e, id, "_cs", own_idx, mic);
        try e.put("}\n");
        try e.out.print("const _fb{d}: V = Collection.getStrBorrowedIC(", .{id});
        try e.emitBorrowed(obj_node);
        try e.put(", \"");
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}]);\ndefer _fb{d}.drop();\n", .{ ic, id });
        try emitCharCodeBranch(e, id, "_fb", own_idx, mic);
        try e.put("}\n");
        return true;
    }

    try e.out.print("const _cb{d}: V = ", .{id});
    try e.emit(args[1]);
    try e.out.print(";\ndefer _cb{d}.drop();\n", .{id});
    try e.out.print("const _ci{d}: V = ", .{id});
    if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
    try e.put(";\n");
    try emitCharCodeBranch(e, id, "_cb", own_idx, mic);
    try e.put("}\n");
    return true;
}
