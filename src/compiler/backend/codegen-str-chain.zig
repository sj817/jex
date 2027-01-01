// String concatenation chain merging and 1-arg JSON fast-path emission.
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
    const pre_r: StrRun, const mid_n: Json, const post_r: StrRun = if (items.len == 3 and items[0] == .str_run and items[1] == .node and items[2] == .str_run)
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
    try e.out.print("\", {s}, ", .{if (runIsAscii(leaves, pre_r.start, pre_r.end)) "true" else "false"});
    try bitwise.emitI32Expr(e, mid_n, false);
    try e.put(", \"");
    for (leaves[post_r.start..post_r.end]) |sn| try e.escaped(at(sn, 1).string);
    try e.out.print("\", {s}) else ", .{if (runIsAscii(leaves, post_r.start, post_r.end)) "true" else "false"});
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
    try e.out.print("; defer _ja{d}.drop(); break :j{d} (if (comptime @hasDecl(JsonBuiltin, \"{s}\")) JsonBuiltin.{s}(_ja{d}) else Builtins.call(\"{s}\", &.{{_ja{d}.read()}})); }}", .{ rid, rid, jfn, jfn, rid, bn, rid });
    return true;
}

fn isLocalSlot(n: Json, slot: usize) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "local") and n.array.items[1] == .integer and @as(usize, @intCast(n.array.items[1].integer)) == slot;
}

fn isPureConcatNode(e: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local") or is(op, "num") or is(op, "str") or is(op, "bool") or is(op, "null") or is(op, "undefined")) return true;
    if (is(op, "call") or is(op, "invoke") or is(op, "method") or is(op, "builtin") or is(op, "callPriv") or is(op, "setPriv") or is(op, "write") or is(op, "set") or is(op, "init") or is(op, "stepLocal") or is(op, "stepGlobal") or is(op, "stepField") or is(op, "delete") or is(op, "throw") or is(op, "try") or is(op, "seq") or is(op, "guard")) return false;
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
    if ((is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer) {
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
    if (s1 != .array or s1.array.items.len != 3 or (!is(tag(s1), "init") and !is(tag(s1), "set"))) return false;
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
        if (e.isStrSlot(dst)) try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ dst, dst });
        try e.out.print(";\ndefer vars[{d}].drop();\n", .{dst});
    } else {
        try e.put(");\n");
        if (e.isStrSlot(dst)) try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ dst, dst });
    }
    e.invalidateTypeofSlot(dst);
    return true;
}

var known_num_mask: u64 = 0;

pub fn isKnownNumLocal(s: usize) bool {
    return s < 64 and (known_num_mask & (@as(u64, 1) << @intCast(s))) != 0;
}

pub fn saveKnownNumMask() u64 {
    return known_num_mask;
}

pub fn restoreKnownNumMask(prev: u64) void {
    known_num_mask = prev;
}

fn nodeMutatesLocal(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer and @as(usize, @intCast(args[0].integer)) == s) return true;
    for (args) |ch| {
        if (ch == .array and nodeMutatesLocal(ch, s)) return true;
    }
    return false;
}

pub fn markCondNumLocal(e: anytype, cond: Json, body: Json) void {
    if (e.async_mode or cond != .array or cond.array.items.len != 3 or (!is(tag(cond), "===") and !is(tag(cond), "=="))) return;
    const a, const b = .{ at(cond, 1), at(cond, 2) };
    const a_n = a == .array and a.array.items.len == 2 and is(tag(a), "str") and is(at(a, 1).string, "number");
    const b_n = b == .array and b.array.items.len == 2 and is(tag(b), "str") and is(at(b, 1).string, "number");
    if (a_n == b_n) return;
    const lhs = if (b_n) a else b;
    if (lhs != .array or lhs.array.items.len != 2) return;
    const ns: usize = if (is(tag(lhs), "typeof") and at(lhs, 1) == .array and at(lhs, 1).array.items.len == 2 and is(tag(at(lhs, 1)), "local"))
        @intCast(at(at(lhs, 1), 1).integer)
    else if (is(tag(lhs), "local"))
        (e.typeofSrcSlot(@intCast(at(lhs, 1).integer)) orelse return)
    else
        return;
    if (ns < 64 and !nodeMutatesLocal(body, ns)) known_num_mask |= (@as(u64, 1) << @intCast(ns));
}

fn isNumLike(e: anytype, n: Json) bool {
    const native = @import("codegen-native.zig");
    return (n == .array and n.array.items.len == 2 and is(tag(n), "num")) or native.isProvablyNum(e, n);
}

fn isLenOfSlot(n: Json, s: usize) bool {
    return n == .array and n.array.items.len == 3 and is(tag(n), "get") and isLocalSlot(at(n, 1), s) and isStrLit(at(n, 2)) and is(at(at(n, 2), 1).string, "length");
}

pub fn tryEmitSliceLenFold(e: anytype, stmts: []const Json, idx: usize) WriteError!bool {
    if (e.async_mode or e.has_proxy or e.has_accessors or idx + 1 >= stmts.len) return false;
    const s0 = stmts[idx];
    const s1 = stmts[idx + 1];
    if (s0 != .array or s0.array.items.len != 3 or !is(tag(s0), "init")) return false;
    if (s1 != .array or s1.array.items.len != 3 or !is(tag(s1), "set")) return false;
    const tmp: usize = @intCast(at(s0, 1).integer);
    if (e.isNumSlot(tmp) or e.isBoolSlot(tmp) or e.isNumArrSlot(tmp)) return false;

    const call = at(s0, 2);
    if (call != .array or call.array.items.len != 5 or !is(tag(call), "method")) return false;
    if (at(call, 1) != .string or !is(at(call, 1).string, "slice")) return false;
    const base_n = at(call, 2);
    if (base_n != .array or base_n.array.items.len != 2 or !is(tag(base_n), "local")) return false;
    const b: usize = @intCast(at(base_n, 1).integer);
    if (b == tmp or e.isNumSlot(b) or e.isBoolSlot(b) or e.isNumArrSlot(b)) return false;
    const start_e = at(call, 3);
    const end_e = at(call, 4);
    if (!isNumLike(e, start_e) or !isNumLike(e, end_e)) return false;
    if (nodeMentionsLocal(start_e, tmp) or nodeMentionsLocal(end_e, tmp)) return false;

    const dst: usize = @intCast(at(s1, 1).integer);
    if (dst == tmp or !e.isNumSlot(dst)) return false;
    const rhs = at(s1, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+") or !isLocalSlot(at(rhs, 1), dst)) return false;

    var other: ?Json = null;
    var len_first = true;
    const term = at(rhs, 2);
    if (isLenOfSlot(term, tmp)) {
        other = null;
    } else if (term == .array and term.array.items.len == 3 and is(tag(term), "+")) {
        if (isLenOfSlot(at(term, 1), tmp) and isNumLike(e, at(term, 2))) {
            other = at(term, 2);
            len_first = true;
        } else if (isLenOfSlot(at(term, 2), tmp) and isNumLike(e, at(term, 1))) {
            other = at(term, 1);
            len_first = false;
        } else return false;
    } else return false;

    if (other) |o| {
        if (nodeMentionsLocal(o, tmp)) return false;
    }
    for (stmts[idx + 2 ..]) |rest| {
        if (nodeMentionsLocal(rest, tmp)) return false;
    }

    const native = @import("codegen-native.zig");
    e.serial += 1;
    const id = e.serial;
    try e.out.print("const _sa{d}: f64 = ", .{id});
    try native.emitNumExpr(e, start_e, false);
    try e.out.print(";\nconst _se{d}: f64 = ", .{id});
    try native.emitNumExpr(e, end_e, false);
    try e.out.print(";\nconst _slf{d}: f64 = sl{d}: {{\nif (vars[{d}].isStr() and String.isAscii(vars[{d}].asStr()) and _sa{d} >= 0.0 and _se{d} >= 0.0) {{\nconst _len{d}: f64 = @floatFromInt(vars[{d}].asStr().bytes.len);\nconst _cs{d}: f64 = @min(@trunc(_sa{d}), _len{d});\nconst _ce{d}: f64 = @min(@trunc(_se{d}), _len{d});\nbreak :sl{d} if (_ce{d} > _cs{d}) _ce{d} - _cs{d} else 0.0;\n}}\n", .{ id, id, b, b, id, id, id, b, id, id, id, id, id, id, id, id, id, id, id });
    if (e.exceptions) {
        try e.out.print("const _sv{d}: V = (Flow.checked(StringExtra.sliceFast(vars[{d}], num(_sa{d}), num(_se{d}), true, false, false)) orelse break :exit{d});\n", .{ id, b, id, id, e.zone });
    } else {
        try e.out.print("const _sv{d}: V = StringExtra.sliceFast(vars[{d}], num(_sa{d}), num(_se{d}), true, false, false);\n", .{ id, b, id, id });
    }
    try e.out.print("defer _sv{d}.drop();\nbreak :sl{d} V.number(Collection.getLengthBorrowed(_sv{d}));\n}};\n", .{ id, id, id });
    try e.out.print("n_{d} = n_{d} + ", .{ dst, dst });
    if (other) |o| {
        try e.put("(");
        if (len_first) {
            try e.out.print("_slf{d} + ", .{id});
            try native.emitNumExpr(e, o, false);
        } else {
            try native.emitNumExpr(e, o, false);
            try e.out.print(" + _slf{d}", .{id});
        }
        try e.put(");\n");
    } else {
        try e.out.print("_slf{d};\n", .{id});
    }
    return true;
}

pub fn tryEmitPropTruthIC(e: anytype, cond: Json) WriteError!bool {
    const ops = @import("codegen-ops.zig");
    if (e.has_proxy) return false;
    if (cond != .array or cond.array.items.len != 3 or !is(tag(cond), "get")) return false;
    const base = at(cond, 1);
    const key_n = at(cond, 2);
    if (!isStrLit(key_n)) return false;
    const key = at(key_n, 1).string;
    if (is(key, "length") or !ops.isBorrowableGetBase(e, base, key_n)) return false;
    const ic = e.nextIC("prop_ic_count");
    try e.put("(if (comptime @hasDecl(Collection, \"propTruthIC\")) Collection.propTruthIC(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}]) else V.truth(Collection.getStrBorrowedIC(", .{ic});
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}])))", .{ic});
    return true;
}

pub fn emitCondFast(e: anytype, cond: Json) WriteError!void {
    if (cond == .array and cond.array.items.len == 2 and is(tag(cond), "!")) {
        try e.put("(!");
        if (try tryEmitPropTruthIC(e, at(cond, 1))) return e.put(")");
        try e.emitCond(at(cond, 1));
        return e.put(")");
    }
    if (try tryEmitPropTruthIC(e, cond)) return;
    return e.emitCond(cond);
}
