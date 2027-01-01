// Numeric local narrowing, slice-length folding, and prop-truth IC emission.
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

fn isStrLit(n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "str") and at(n, 1) == .string;
}

fn isLocalSlot(n: Json, slot: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    if (n.array.items[1] != .integer) return false;
    return @as(usize, @intCast(n.array.items[1].integer)) == slot;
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
    const is_mut = is(op, "init") or is(op, "set") or is(op, "stepLocal");
    if (is_mut and args.len >= 1 and args[0] == .integer) {
        if (@as(usize, @intCast(args[0].integer)) == s) return true;
    }
    for (args) |ch| {
        if (ch == .array and nodeMutatesLocal(ch, s)) return true;
    }
    return false;
}

pub fn markCondNumLocal(e: anytype, cond: Json, body: Json) void {
    if (e.async_mode or cond != .array or cond.array.items.len != 3) return;
    if (!is(tag(cond), "===") and !is(tag(cond), "==")) return;
    const a = at(cond, 1);
    const b = at(cond, 2);
    const a_n = a == .array and a.array.items.len == 2 and
        is(tag(a), "str") and is(at(a, 1).string, "number");
    const b_n = b == .array and b.array.items.len == 2 and
        is(tag(b), "str") and is(at(b, 1).string, "number");
    if (a_n == b_n) return;
    const lhs = if (b_n) a else b;
    if (lhs != .array or lhs.array.items.len != 2) return;
    const ns: usize = if (is(tag(lhs), "typeof") and at(lhs, 1) == .array and
        at(lhs, 1).array.items.len == 2 and is(tag(at(lhs, 1)), "local"))
        @intCast(at(at(lhs, 1), 1).integer)
    else if (is(tag(lhs), "local"))
        (e.typeofSrcSlot(@intCast(at(lhs, 1).integer)) orelse return)
    else
        return;
    if (ns < 64 and !nodeMutatesLocal(body, ns)) {
        known_num_mask |= (@as(u64, 1) << @intCast(ns));
    }
}

fn isNumLike(e: anytype, n: Json) bool {
    const native = @import("codegen-native.zig");
    return (n == .array and n.array.items.len == 2 and is(tag(n), "num")) or
        native.isProvablyNum(e, n);
}

fn isLenOfSlot(n: Json, s: usize) bool {
    return n == .array and n.array.items.len == 3 and is(tag(n), "get") and
        isLocalSlot(at(n, 1), s) and isStrLit(at(n, 2)) and
        is(at(at(n, 2), 1).string, "length");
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
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    if (!isLocalSlot(at(rhs, 1), dst)) return false;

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
        } else {
            return false;
        }
    } else {
        return false;
    }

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
    try e.out.print(
        ";\nconst _slf{d}: f64 = sl{d}: {{\n" ++
            "if (vars[{d}].isStr() and String.isAscii(vars[{d}].asStr()) " ++
            "and _sa{d} >= 0.0 and _se{d} >= 0.0) {{\n" ++
            "const _len{d}: f64 = @floatFromInt(vars[{d}].asStr().bytes.len);\n" ++
            "const _cs{d}: f64 = @min(@trunc(_sa{d}), _len{d});\n" ++
            "const _ce{d}: f64 = @min(@trunc(_se{d}), _len{d});\n" ++
            "break :sl{d} if (_ce{d} > _cs{d}) _ce{d} - _cs{d} else 0.0;\n}}\n",
        .{ id, id, b, b, id, id, id, b, id, id, id, id, id, id, id, id, id, id, id },
    );
    if (e.exceptions) {
        try e.out.print(
            "const _sv{d}: V = (Flow.checked(StringExtra.sliceFast(" ++
                "vars[{d}], num(_sa{d}), num(_se{d}), true, false, false)) orelse break :exit{d});\n",
            .{ id, b, id, id, e.zone },
        );
    } else {
        try e.out.print(
            "const _sv{d}: V = StringExtra.sliceFast(" ++
                "vars[{d}], num(_sa{d}), num(_se{d}), true, false, false);\n",
            .{ id, b, id, id },
        );
    }
    try e.out.print(
        "defer _sv{d}.drop();\nbreak :sl{d} V.number(Collection.getLengthBorrowed(_sv{d}));\n}};\n",
        .{ id, id, id },
    );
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
