// Key-less object literal emission via ShapeTable.makeObjValsCached with @hasDecl guard.
const std = @import("std");
const ops_slot = @import("codegen-ops-slot.zig");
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

pub fn canEmitObjVals(e: anytype, args: []const Json) bool {
    if (e.has_proxy or args.len < 2 or args.len > 64 or (args.len & 1) != 0) return false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        if (!ops_slot.isStrLit(args[i])) return false;
        const k = at(args[i], 1).string;
        if (k.len == 0 or k[0] == 0 or is(k, "__proto__")) return false;
        var j: usize = 0;
        while (j < i) : (j += 2) {
            if (is(at(args[j], 1).string, k)) return false;
        }
        const v = args[i + 1];
        if (v == .array and v.array.items.len > 0 and is(tag(v), "spread")) return false;
    }
    return true;
}

fn isLocalSlot(n: Json, slot: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    return at(n, 1) == .integer and @as(usize, @intCast(at(n, 1).integer)) == slot;
}

fn exprEscapesLocal(n: Json, slot: usize, allow_get_base: bool) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) return !allow_get_base and isLocalSlot(n, slot);
    if (is(op, "get") and args.len == 2 and ops_slot.isStrLit(args[1])) {
        if (isLocalSlot(args[0], slot)) return false;
        return exprEscapesLocal(args[0], slot, false);
    }
    for (args) |ch| {
        if (ch == .array and exprEscapesLocal(ch, slot, false)) return true;
    }
    return false;
}

pub fn isNonEscapingLocalObj(stmts: []const Json, slot: usize) bool {
    for (stmts) |st| {
        if (exprEscapesLocal(st, slot, false)) return false;
    }
    return true;
}

pub fn tryEmitObjValsCached(e: anytype, args: []const Json, id: usize) WriteError!bool {
    if (!canEmitObjVals(e, args)) return false;
    const count = args.len >> 1;
    var need_temps = false;
    if (e.exceptions) {
        var i: usize = 1;
        while (i < args.len) : (i += 2) {
            if (e.containsThrowing(args[i .. i + 1])) {
                need_temps = true;
                break;
            }
        }
    }

    try e.out.print("objv{d}: {{\n", .{id});
    if (need_temps) {
        try e.out.print("var _osent{d} = false;\n", .{id});
        for (0..count) |i| {
            try e.out.print("const _ov{d}_{d}: V = ", .{ id, i });
            try e.emit(args[i * 2 + 1]);
            try e.out.print(";\ndefer if (!_osent{d}) _ov{d}_{d}.drop();\n", .{ id, id, i });
        }
        try e.out.print("_osent{d} = true;\n", .{id});
    }

    const sic = e.nextIC("lit_shape_count");
    try e.out.print("if (comptime @hasDecl(@This(), \"ScopedArena\")) {{\n", .{});
    try e.out.print("break :objv{d} V.makeCol(ScopedArena.makeObjValsCached(&.{{ ", .{id});
    for (0..count) |i| {
        if (i != 0) try e.put(", ");
        try e.put("\"");
        try e.escaped(at(args[i * 2], 1).string);
        try e.put("\"");
    }
    try e.put(" }, &.{ ");
    for (0..count) |i| {
        if (i != 0) try e.put(", ");
        if (need_temps) {
            try e.out.print("_ov{d}_{d}", .{ id, i });
        } else {
            try e.emit(args[i * 2 + 1]);
        }
    }
    try e.out.print(" }}, &lit_shapes[{d}]));\n}} else {{\n", .{sic});
    try e.out.print("break :objv{d} ShapeTable.makeObjCached(&.{{ ", .{id});
    for (0..count) |i| {
        if (i != 0) try e.put(", ");
        try e.put("strLit(\"");
        try e.escaped(at(args[i * 2], 1).string);
        try e.put("\"), ");
        if (need_temps) {
            try e.out.print("_ov{d}_{d}", .{ id, i });
        } else {
            try e.emit(args[i * 2 + 1]);
        }
    }
    try e.out.print(" }}, &lit_shapes[{d}]);\n}}\n}}", .{sic});
    return true;
}
