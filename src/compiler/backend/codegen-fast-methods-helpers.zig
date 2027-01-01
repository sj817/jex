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
