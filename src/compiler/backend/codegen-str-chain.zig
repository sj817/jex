// String concatenation chain merging and 1-arg JSON fast-path emission.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const slice_fold = @import("codegen-str-slice-fold.zig");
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

fn isStrLit(n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "str") and at(n, 1) == .string;
}

fn flattenAddLeft(n: Json, out: []Json, count: *usize) bool {
    if (n == .array and n.array.items.len == 3 and is(tag(n), "+")) {
        if (!flattenAddLeft(at(n, 1), out, count)) return false;
        if (count.* >= out.len) return false;
        out[count.*] = at(n, 2);
        count.* += 1;
        return true;
    }

    if (count.* >= out.len) return false;
    out[count.*] = n;
    count.* += 1;
    return true;
}

const StrRun = struct { start: usize, end: usize };

const ChainItem = union(enum) {
    str_run: StrRun,
    node: Json,
};

fn emitChainItem(e: anytype, leaves: []const Json, item: ChainItem) WriteError!void {
    switch (item) {
        .str_run => |r| {
            try e.put("strLit(\"");
            for (leaves[r.start..r.end]) |sn| {
                try e.escaped(at(sn, 1).string);
            }
            try e.put("\")");
        },
        .node => |n| {
            try e.emit(n);
        },
    }
}

fn emitPlusFold(e: anytype, leaves: []const Json, items: []const ChainItem) WriteError!void {
    if (items.len == 1) return emitChainItem(e, leaves, items[0]);
    for (0..items.len - 1) |_| try e.put("plus(");

    try emitChainItem(e, leaves, items[0]);
    for (items[1..]) |it| {
        try e.put(", ");
        try emitChainItem(e, leaves, it);
        try e.put(")");
    }
}

fn runIsAscii(leaves: []const Json, start: usize, end: usize) bool {
    for (leaves[start..end]) |sn| for (at(sn, 1).string) |ch| if (ch >= 0x80) return false;
    return true;
}

fn tryEmitLitIntLit(e: anytype, leaves: []const Json, items: []const ChainItem) WriteError!bool {
    const empty_run: StrRun = .{ .start = 0, .end = 0 };
    const pre_r: StrRun, const mid_n: Json, const post_r: StrRun = if (items.len == 3 and
        items[0] == .str_run and items[1] == .node and items[2] == .str_run)
        .{ items[0].str_run, items[1].node, items[2].str_run }
    else if (items.len == 2 and items[0] == .str_run and items[1] == .node)
        .{ items[0].str_run, items[1].node, empty_run }
    else if (items.len == 2 and items[0] == .node and items[1] == .str_run)
        .{ empty_run, items[0].node, items[1].str_run }
    else
        return false;
    if (!bitwise.isProvablyI32(e, mid_n, false)) return false;
    try e.put("(if (comptime @hasDecl(String, \"concatLitIntLit\")) String.concatLitIntLit(\"");
    for (leaves[pre_r.start..pre_r.end]) |sn| try e.escaped(at(sn, 1).string);
    const pre_asc: S = if (runIsAscii(leaves, pre_r.start, pre_r.end))
        "true"
    else
        "false";
    try e.out.print("\", {s}, ", .{pre_asc});
    try bitwise.emitI32Expr(e, mid_n, false);
    try e.put(", \"");
    for (leaves[post_r.start..post_r.end]) |sn| try e.escaped(at(sn, 1).string);
    const post_asc: S = if (runIsAscii(leaves, post_r.start, post_r.end))
        "true"
    else
        "false";
    try e.out.print("\", {s}) else ", .{post_asc});
    try emitPlusFold(e, leaves, items);
    try e.put(")");
    return true;
}

pub fn tryEmitConcatChain(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (e.has_symbol or !is(op, "+") or args.len != 2) return false;
    if (args[0] != .array or !is(tag(args[0]), "+")) return false;

    var leaves: [32]Json = undefined;
    var raw_count: usize = 0;
    if (!flattenAddLeft(args[0], &leaves, &raw_count)) return false;
    if (raw_count >= leaves.len) return false;
    leaves[raw_count] = args[1];
    raw_count += 1;

    if (raw_count < 3) return false;
    if (!isStrLit(leaves[0]) and !isStrLit(leaves[1])) return false;

    var items: [32]ChainItem = undefined;
    var icount: usize = 0;
    var i: usize = 0;
    while (i < raw_count) {
        if (isStrLit(leaves[i])) {
            const start = i;
            var has_bytes = false;
            while (i < raw_count and isStrLit(leaves[i])) : (i += 1) {
                if (at(leaves[i], 1).string.len > 0) has_bytes = true;
            }
            if (has_bytes) {
                items[icount] = .{ .str_run = .{ .start = start, .end = i } };
                icount += 1;
            }
        } else {
            items[icount] = .{ .node = leaves[i] };
            icount += 1;
            i += 1;
        }
    }

    if (icount == 0) {
        try e.put("strLit(\"\")");
        return true;
    }
    if (icount == 1) {
        if (items[0] == .str_run) {
            try emitChainItem(e, leaves[0..raw_count], items[0]);
        } else {
            try e.put("plus(strLit(\"\"), ");
            try emitChainItem(e, leaves[0..raw_count], items[0]);
            try e.put(")");
        }
        return true;
    }

    if (try tryEmitLitIntLit(e, leaves[0..raw_count], items[0..icount])) return true;
    try e.put("(if (comptime @hasDecl(String, \"concatChain\")) String.concatChain(&.{ ");
    for (items[0..icount], 0..) |it, idx| {
        if (idx != 0) try e.put(", ");
        try emitChainItem(e, leaves[0..raw_count], it);
    }
    try e.put(" }) else ");
    try emitPlusFold(e, leaves[0..raw_count], items[0..icount]);
    try e.put(")");
    return true;
}

pub fn tryEmitJson1(e: anytype, args: []const Json) WriteError!bool {
    if (args.len != 2 or args[0] != .string) return false;
    const bn = args[0].string;
    if (!is(bn, "json_stringify") and !is(bn, "json_parse")) return false;
    if (args[1] == .array and args[1].array.items.len > 0 and is(tag(args[1]), "spread")) return false;

    const jfn: S = if (is(bn, "json_stringify")) "stringify1" else "parse1";
    if (e.isBorrowable(args[1])) {
        try e.out.print("(if (comptime @hasDecl(JsonBuiltin, \"{s}\")) JsonBuiltin.{s}(", .{ jfn, jfn });
        try e.emitBorrowed(args[1]);
        try e.out.print(") else Builtins.call(\"{s}\", &.{{", .{bn});
        try e.emit(args[1]);
        try e.put("}))");
        return true;
    }

    e.serial += 1;
    const rid = e.serial;
    try e.out.print("j{d}: {{ const _ja{d}: V = ", .{ rid, rid });
    try e.emit(args[1]);
    try e.out.print(
        "; defer _ja{d}.drop(); break :j{d} " ++
            "(if (comptime @hasDecl(JsonBuiltin, \"{s}\")) JsonBuiltin.{s}(_ja{d}) " ++
            "else Builtins.call(\"{s}\", &.{{_ja{d}.read()}})); }}",
        .{ rid, rid, jfn, jfn, rid, bn, rid },
    );
    return true;
}

fn isLocalSlot(n: Json, slot: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    if (n.array.items[1] != .integer) return false;
    return @as(usize, @intCast(n.array.items[1].integer)) == slot;
}

fn isPureConcatNode(e: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    const pure_ops: []const S = &.{ "local", "num", "str", "bool", "null", "undefined" };
    for (pure_ops) |po| {
        if (is(op, po)) return true;
    }
    const imp_ops: []const S = &.{
        "call",  "invoke",    "method",     "builtin",   "callPriv", "setPriv", "write", "set",
        "init",  "stepLocal", "stepGlobal", "stepField", "delete",   "throw",   "try",   "seq",
        "guard",
    };
    for (imp_ops) |io| {
        if (is(op, io)) return false;
    }
    if (e.has_accessors and is(op, "get")) return false;
    for (args) |ch| {
        if (ch == .array and !isPureConcatNode(e, ch)) return false;
    }
    return true;
}

fn nodeMentionsLocal(n: Json, slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    const is_loc = is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal");
    if (is_loc and args.len >= 1 and args[0] == .integer) {
        if (@as(usize, @intCast(args[0].integer)) == slot) return true;
    }
    for (args) |ch| {
        if (ch == .array and nodeMentionsLocal(ch, slot)) return true;
    }
    return false;
}

fn emitChainFromLeaves(e: anytype, leaves: []const Json) WriteError!void {
    var items: [48]ChainItem = undefined;
    var icount: usize = 0;
    var i: usize = 0;
    while (i < leaves.len) {
        if (isStrLit(leaves[i])) {
            const start = i;
            var has_bytes = false;
            while (i < leaves.len and isStrLit(leaves[i])) : (i += 1) {
                if (at(leaves[i], 1).string.len > 0) has_bytes = true;
            }
            if (has_bytes) {
                items[icount] = .{ .str_run = .{ .start = start, .end = i } };
                icount += 1;
            }
        } else {
            items[icount] = .{ .node = leaves[i] };
            icount += 1;
            i += 1;
        }
    }
    if (icount == 0) return e.put("strLit(\"\")");
    if (icount == 1) {
        if (items[0] == .str_run) return emitChainItem(e, leaves, items[0]);
        try e.put("plus(strLit(\"\"), ");
        try emitChainItem(e, leaves, items[0]);
        return e.put(")");
    }
    if (try tryEmitLitIntLit(e, leaves, items[0..icount])) return;
    try e.put("(if (comptime @hasDecl(String, \"concatChain\")) String.concatChain(&.{ ");
    for (items[0..icount], 0..) |it, idx| {
        if (idx != 0) try e.put(", ");
        try emitChainItem(e, leaves, it);
    }
    try e.put(" }) else ");
    try emitPlusFold(e, leaves, items[0..icount]);
    try e.put(")");
}

pub fn tryEmitFusedConcatPair(e: anytype, stmts: []const Json, idx: usize) WriteError!bool {
    if (e.async_mode or e.entry_chunk_mode or e.has_symbol or idx + 1 >= stmts.len) return false;
    const s0 = stmts[idx];
    const s1 = stmts[idx + 1];
    if (s0 != .array or s0.array.items.len != 3 or !is(tag(s0), "init")) return false;
    if (s1 != .array or s1.array.items.len != 3) return false;
    if (!is(tag(s1), "init") and !is(tag(s1), "set")) return false;
    const tmp: usize = @intCast(at(s0, 1).integer);
    const dst: usize = @intCast(at(s1, 1).integer);
    if (tmp == dst or e.isNumSlot(tmp) or e.isBoolSlot(tmp) or e.isNumArrSlot(tmp)) return false;
    if (e.isNumSlot(dst) or e.isBoolSlot(dst) or e.isNumArrSlot(dst)) return false;
    const e0 = at(s0, 2);
    const e1 = at(s1, 2);
    if (e0 != .array or e0.array.items.len != 3 or !is(tag(e0), "+")) return false;
    if (e1 != .array or e1.array.items.len != 3 or !is(tag(e1), "+")) return false;

    var la: [24]Json = undefined;
    var na: usize = 0;
    if (!flattenAddLeft(e0, &la, &na) or na < 2) return false;
    if (!isStrLit(la[0]) and !isStrLit(la[1])) return false;

    var lb: [24]Json = undefined;
    var nb: usize = 0;
    if (!flattenAddLeft(e1, &lb, &nb) or nb < 2) return false;
    if (!isStrLit(lb[0]) and !isStrLit(lb[1])) return false;

    var hit: ?usize = null;
    for (lb[0..nb], 0..) |lf, li| {
        if (isLocalSlot(lf, tmp)) {
            if (hit != null) return false;
            hit = li;
        } else if (nodeMentionsLocal(lf, tmp)) {
            return false;
        }
    }
    const pos = hit orelse return false;
    if (na + nb - 1 > 48) return false;
    for (la[0..na]) |lf| {
        if (!isPureConcatNode(e, lf)) return false;
    }
    for (lb[0..nb]) |lf| {
        if (!isPureConcatNode(e, lf)) return false;
    }
    for (stmts[idx + 2 ..]) |rest| {
        if (nodeMentionsLocal(rest, tmp)) return false;
    }

    var merged: [48]Json = undefined;
    var nm: usize = 0;
    for (lb[0..pos]) |lf| {
        merged[nm] = lf;
        nm += 1;
    }
    for (la[0..na]) |lf| {
        merged[nm] = lf;
        nm += 1;
    }
    for (lb[pos + 1 .. nb]) |lf| {
        merged[nm] = lf;
        nm += 1;
    }

    const is_init = is(tag(s1), "init");
    if (is_init) {
        try e.out.print("vars[{d}] = ", .{dst});
    } else {
        try e.out.print("V.replace(&vars[{d}], ", .{dst});
    }
    try emitChainFromLeaves(e, merged[0..nm]);
    if (is_init) {
        if (e.isStrSlot(dst)) {
            try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ dst, dst });
        }
        try e.out.print(";\ndefer vars[{d}].drop();\n", .{dst});
    } else {
        try e.put(");\n");
        if (e.isStrSlot(dst)) {
            try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ dst, dst });
        }
    }
    e.invalidateTypeofSlot(dst);
    return true;
}

pub fn tryEmitSetLocalConcatInPlace(e: anytype, acc: usize, rhs: Json) WriteError!bool {
    if (e.async_mode or e.entry_chunk_mode or e.has_symbol or e.has_proxy) return false;
    if (e.isNumSlot(acc) or e.isBoolSlot(acc) or e.isNumArrSlot(acc)) return false;
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    if (at(rhs, 1) != .array or !is(tag(at(rhs, 1)), "+")) return false;

    var leaves: [32]Json = undefined;
    var raw_count: usize = 0;
    if (!flattenAddLeft(at(rhs, 1), &leaves, &raw_count)) return false;
    if (raw_count >= leaves.len) return false;
    leaves[raw_count] = at(rhs, 2);
    raw_count += 1;

    if (raw_count < 3 or !isLocalSlot(leaves[0], acc)) return false;
    if (!isStrLit(leaves[1])) return false;
    for (leaves[1..raw_count]) |lf| {
        if (!isPureConcatNode(e, lf) or nodeMentionsLocal(lf, acc)) return false;
    }

    try e.put("{\nconst _tail = ");
    try emitChainFromLeaves(e, leaves[1..raw_count]);
    try e.out.print(";\nOps.addInPlace(&vars[{d}], _tail);\n}}\n", .{acc});
    if (e.exceptions) {
        try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
    }
    if (e.isStrSlot(acc)) {
        try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ acc, acc });
    }
    e.invalidateTypeofSlot(acc);
    return true;
}
pub const isKnownNumLocal = slice_fold.isKnownNumLocal;
pub const saveKnownNumMask = slice_fold.saveKnownNumMask;
pub const restoreKnownNumMask = slice_fold.restoreKnownNumMask;
pub const markCondNumLocal = slice_fold.markCondNumLocal;
pub const tryEmitSliceLenFold = slice_fold.tryEmitSliceLenFold;
pub const tryEmitPropTruthIC = slice_fold.tryEmitPropTruthIC;
pub const emitCondFast = slice_fold.emitCondFast;
