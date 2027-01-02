// Zero-ARC raw borrowed property comparison and truthiness helpers.
const std = @import("std");
const ops = @import("codegen-ops.zig");
const slice_fold = @import("codegen-str-slice-fold.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

pub const tryEmitPropTruthIC = slice_fold.tryEmitPropTruthIC;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn isStrLit(n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "str") and at(n, 1) == .string;
}

const CmpKind = enum { num_eq, num_ne, nil_eq, nil_ne, undef_eq, undef_ne, nullish_eq, nullish_ne };

fn classifyLit(op: S, n: Json) ?CmpKind {
    if (n != .array or n.array.items.len == 0) return null;
    const nt = tag(n);
    const is_strict_eq = is(op, "===");
    const is_strict_ne = is(op, "!==");
    const is_loose_eq = is(op, "==");
    const is_loose_ne = is(op, "!=");
    if (is(nt, "null")) {
        if (is_strict_eq) return .nil_eq;
        if (is_strict_ne) return .nil_ne;
        if (is_loose_eq) return .nullish_eq;
        if (is_loose_ne) return .nullish_ne;
    } else if (is(nt, "undefined")) {
        if (is_strict_eq) return .undef_eq;
        if (is_strict_ne) return .undef_ne;
        if (is_loose_eq) return .nullish_eq;
        if (is_loose_ne) return .nullish_ne;
    } else if (is(nt, "num") and n.array.items.len == 2) {
        if (is_strict_eq) return .num_eq;
        if (is_strict_ne) return .num_ne;
    }
    return null;
}

fn emitRawNumLit(e: anytype, val: Json) WriteError!void {
    switch (val) {
        .float => |v| try e.out.print("{d}", .{v}),
        .integer => |v| try e.out.print("{d}", .{@as(f64, @floatFromInt(v))}),
        .number_string => |v| try e.put(v),
        else => try e.put("0"),
    }
}

fn emitRawCmpExpr(e: anytype, vname: S, id: usize, kind: CmpKind, lit_n: Json) WriteError!void {
    switch (kind) {
        .num_eq => {
            try e.out.print("({s}{d}.isNum() and {s}{d}.asNum() == ", .{ vname, id, vname, id });
            try emitRawNumLit(e, at(lit_n, 1));
            try e.put(")");
        },
        .num_ne => {
            try e.out.print("(!{s}{d}.isNum() or {s}{d}.asNum() != ", .{ vname, id, vname, id });
            try emitRawNumLit(e, at(lit_n, 1));
            try e.put(")");
        },
        .nil_eq => try e.out.print("{s}{d}.isNil()", .{ vname, id }),
        .nil_ne => try e.out.print("!{s}{d}.isNil()", .{ vname, id }),
        .undef_eq => try e.out.print("{s}{d}.isUndef()", .{ vname, id }),
        .undef_ne => try e.out.print("!{s}{d}.isUndef()", .{ vname, id }),
        .nullish_eq => try e.out.print("({s}{d}.isNil() or {s}{d}.isUndef())", .{ vname, id, vname, id }),
        .nullish_ne => try e.out.print("(!{s}{d}.isNil() and !{s}{d}.isUndef())", .{ vname, id, vname, id }),
    }
}

pub fn tryEmitPropCmpRaw(e: anytype, op: S, args: []const Json, _: usize) WriteError!bool {
    if (e.has_proxy or e.has_accessors or e.async_mode or args.len != 2) return false;
    var get_n: Json = undefined;
    var lit_n: Json = undefined;
    var kind: CmpKind = undefined;
    if (classifyLit(op, args[1])) |k| {
        kind = k;
        get_n = args[0];
        lit_n = args[1];
    } else if (classifyLit(op, args[0])) |k| {
        kind = k;
        get_n = args[1];
        lit_n = args[0];
    } else return false;

    if (get_n != .array or get_n.array.items.len != 3 or !is(tag(get_n), "get")) return false;
    const base = at(get_n, 1);
    const key_n = at(get_n, 2);
    if (!isStrLit(key_n)) return false;
    const key = at(key_n, 1).string;
    if (is(key, "length") or !ops.isBorrowableGetBase(e, base, key_n)) return false;

    e.serial += 1;
    const id = e.serial;
    const ic = e.nextIC("prop_ic_count");
    try e.out.print("pcmp{d}: {{\nconst _rgb{d} = ", .{ id, id });
    try e.emitBorrowed(base);
    try e.out.print(";\nif (comptime @hasDecl(Collection, \"getStrSlotRawIC\")) {{\n", .{});
    try e.out.print("if (Collection.getStrSlotRawIC(_rgb{d}, \"", .{id});
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}])) |_rgv{d}| {{\nbreak :pcmp{d} ", .{ ic, id, id });
    try emitRawCmpExpr(e, "_rgv", id, kind, lit_n);
    try e.put(";\n}\n}\n");
    try e.out.print(
        "const _rgf{d} = " ++
            "Collection.getStrBorrowedIC(_rgb{d}, \"",
        .{ id, id },
    );
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}]);\ndefer _rgf{d}.drop();\nbreak :pcmp{d} ", .{ ic, id, id });
    try emitRawCmpExpr(e, "_rgf", id, kind, lit_n);
    try e.put(";\n}");
    return true;
}
