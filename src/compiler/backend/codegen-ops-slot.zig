// Local slot initialization, assignment, add-in-place lowering, and literal dispatch.
const std = @import("std");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops = @import("codegen-ops.zig");
const ops_expr = @import("codegen-ops-expr.zig");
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

fn exprSafeForAddInPlace(n: Json, acc: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) {
        return args.len == 1 and args[0] == .integer and
            @as(usize, @intCast(args[0].integer)) != acc;
    }

    if (ops_expr.isLiteralNode(n)) return true;
    const blocked = .{
        "call",    "invoke", "method",      "builtin",   "callPriv",   "setPriv",
        "write",   "set",    "init",        "stepLocal", "stepGlobal", "stepField",
        "closure", "named",  "selfClosure", "delete",    "throw",      "try",
        "seq",     "guard",  "global",      "env",
    };
    inline for (blocked) |b| {
        if (is(op, b)) return false;
    }

    for (args) |ch| {
        if (ch == .array and !exprSafeForAddInPlace(ch, acc)) return false;
    }
    return true;
}

pub fn int32ConstOf(n: Json) ?i32 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    const v = at(n, 1);
    if (v == .integer and v.integer >= std.math.minInt(i32) and v.integer <= std.math.maxInt(i32)) {
        return @intCast(v.integer);
    }
    return null;
}

fn isNoThrowAddRhs(e: anytype, n: Json) bool {
    if (e.has_bigint or e.has_symbol or n != .array or n.array.items.len == 0) return false;
    if (ops_expr.isLiteralNode(n)) return true;
    if (!e.async_mode and (native.isProvablyNum(e, n) or native.isProvablyBool(e, n))) return true;
    if (!is(tag(n), "&") or n.array.items.len != 3) return false;
    return is(tag(at(n, 1)), "local") and int32ConstOf(at(n, 2)) != null;
}

fn tryEmitSetAddInPlace(e: anytype, acc: usize, rhs: Json) WriteError!bool {
    if (e.has_proxy) return false;

    if (!e.async_mode and (e.isNumSlot(acc) or e.isBoolSlot(acc) or e.isNumArrSlot(acc)))
        return false;
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    if (try @import("codegen-str-chain.zig").tryEmitSetLocalConcatInPlace(e, acc, rhs)) return true;
    const lhs = at(rhs, 1);
    const add_rhs = at(rhs, 2);
    if (lhs != .array or lhs.array.items.len != 2 or !is(tag(lhs), "local")) return false;
    if (at(lhs, 1).integer != @as(i64, @intCast(acc))) return false;
    if (try @import("codegen-xmm-acc.zig").tryEmitAccumAdd(e, acc, add_rhs)) return true;
    if (!e.async_mode and add_rhs == .array and add_rhs.array.items.len == 3 and
        is(tag(add_rhs), "get") and isStrLit(at(add_rhs, 2)))
    {
        const base = at(add_rhs, 1);
        const key_n = at(add_rhs, 2);
        const prop = at(key_n, 1).string;
        const self_base = is(tag(base), "local") and at(base, 1).integer == @as(i64, @intCast(acc));
        if (!is(prop, "length") and ops.isBorrowableGetBase(e, base, key_n) and !self_base) {
            const ic = e.nextIC("prop_ic_count");
            try e.out.print(
                \\if (comptime @hasDecl(Collection, "tryAddPropNumIC")) {{
                \\if (!Collection.tryAddPropNumIC(&vars[{d}], 
            ,
                .{acc},
            );
            try e.emitBorrowed(base);
            try e.out.print(", &prop_ics[{d}])) {{\nCollection.addPropNumICSlow(&vars[{d}], ", .{ ic, acc });
            try e.emitBorrowed(base);
            try e.put(", \"");
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
            if (e.exceptions) {
                try e.out.print(
                    "if (process_exiting or pending != null) break :exit{d};\n",
                    .{e.zone},
                );
            }
            try e.out.print("}}\n}} else {{\nCollection.addPropNumIC(&vars[{d}], ", .{acc});
            try e.emitBorrowed(base);
            try e.put(", \"");
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
            if (e.exceptions) {
                try e.out.print(
                    "if (process_exiting or pending != null) break :exit{d};\n",
                    .{e.zone},
                );
            }
            try e.put("}\n");
            if (e.isStrSlot(acc)) {
                try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ acc, acc });
            }
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }

    if (!exprSafeForAddInPlace(add_rhs, acc)) {
        if (e.async_mode) return false;
        if (add_rhs != .array or add_rhs.array.items.len == 0) return false;
        const rop = tag(add_rhs);
        if (!is(rop, "call") and !is(rop, "method") and !is(rop, "invoke")) return false;
        try e.put("{\nconst _air = ");
        try e.emit(add_rhs);
        try e.put(";\n");
        if (e.exceptions) {
            try e.out.print(
                "if (process_exiting or pending != null) {{ _air.drop(); break :exit{d}; }}\n",
                .{e.zone},
            );
        }
        try e.put("Ops.addInPlace(&");
        try @import("codegen-emitter.zig").emitSlotRef(e, acc);
        try e.put(", _air);\n}\n");
        if (e.isStrSlot(acc)) {
            try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ acc, acc });
        }
        e.invalidateTypeofSlot(acc);
        return true;
    }

    try e.put("Ops.addInPlace(&");
    try @import("codegen-emitter.zig").emitSlotRef(e, acc);
    try e.put(", ");
    try e.emit(add_rhs);
    try e.put(");\n");
    if (e.exceptions and !isNoThrowAddRhs(e, add_rhs)) {
        try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
    }

    if (!e.async_mode) {
        if (e.isStrSlot(acc)) {
            try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ acc, acc });
        }
        e.invalidateTypeofSlot(acc);
    }
    return true;
}

fn tryEmitGlobalAddInPlace(e: anytype, gid: i64, rhs: Json) WriteError!bool {
    if (e.has_proxy or e.has_symbol or e.has_bigint) return false;
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    const lhs = at(rhs, 1);
    const add_rhs = at(rhs, 2);
    if (lhs != .array or lhs.array.items.len != 2 or !is(tag(lhs), "global")) return false;
    if (at(lhs, 1) != .integer or at(lhs, 1).integer != gid) return false;
    if (!exprSafeForAddInPlace(add_rhs, std.math.maxInt(usize))) return false;
    try e.out.print("Ops.addInPlace(globalSlot({d}), ", .{gid});
    try e.emit(add_rhs);
    try e.put(");\n");
    if (e.exceptions and !isNoThrowAddRhs(e, add_rhs)) {
        try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
    }
    return true;
}

pub fn emitSlotAndLiteral(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!e.async_mode and try native_fn.tryEmitSlotOp(e, op, args)) return true;

    if (try ops_expr.emitLiteral(e, op, args)) return true;

    if (is(op, "parameter")) {
        if (e.direct_fn) {
            try e.out.print("p_{d}", .{args[0].integer});
        } else if (e.exceptions) {
            try e.out.print("frame.take(&consumed,{d})", .{args[0].integer});
        } else {
            try e.out.print("Builtins.arg(frame.args,{d})", .{args[0].integer});
        }
    } else if (is(op, "rest")) {
        try e.out.print("Pack.rest(frame.args,{d})", .{args[0].integer});
    } else if (is(op, "global")) {
        try e.out.print("globalSlot({d}).read()", .{args[0].integer});
    } else if (is(op, "globalInit")) {
        try e.put("{ const _nv = ");
        try e.emit(args[1]);
        try e.out.print(
            "; if (globals[{d}]) |_old| _old.drop(); globals[{d}] = _nv; }}\n",
            .{ args[0].integer, args[0].integer },
        );
    } else if (is(op, "globalSet")) {
        if (try tryEmitGlobalAddInPlace(e, args[0].integer, args[1])) return true;
        try e.out.print("V.replace(globalSlot({d}), ", .{args[0].integer});
        try e.emit(args[1]);
        try e.put(");\n");
    } else if (is(op, "stepCell") or is(op, "stepLocal") or is(op, "stepGlobal")) {
        if (is(op, "stepCell")) {
            try e.put("V.stepCell(");
            try e.emit(args[0]);
        } else if (is(op, "stepLocal")) {
            try e.put("V.step(&");
            if (e.async_mode) {
                try e.emitAsyncSlotPtr(args[0].integer);
            } else {
                try e.out.print("vars[{d}]", .{args[0].integer});
            }
        } else try e.out.print("V.step(globalSlot({d})", .{args[0].integer});
        try e.out.print(", {}, {})", .{ args[1].bool, args[2].bool });
    } else if (is(op, "init")) {
        const s = args[0].integer;
        if (e.async_mode) {
            e.serial += 1;
            try e.put("V.replace(&");
            try e.emitAsyncSlotPtr(s);
            try e.put(", ");
            const fm = @import("codegen-fast-methods.zig");
            if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) {
                try e.emit(args[1]);
            }
            try e.put(");\n");
        } else {
            const su: usize = @intCast(s);
            const is_dead_to = su < 64 and (e.dead_typeof_mask & (@as(u64, 1) << @intCast(su))) != 0;
            if (is_dead_to and args[1] == .array and
                args[1].array.items.len == 2 and is(tag(args[1]), "typeof"))
            {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(su, @intCast(at(tsrc, 1).integer));
                    return true;
                }
            }
            e.serial += 1;
            if (e.entry_chunk_mode) {
                try e.out.print("V.replace(&vars[{d}], ", .{s});
                const fm = @import("codegen-fast-methods.zig");
                if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) {
                    try e.emit(args[1]);
                }
                try e.put(");\n");
            } else {
                try e.out.print("vars[{d}] = ", .{s});
                const fm = @import("codegen-fast-methods.zig");
                if (!try fm.tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) {
                    try e.emit(args[1]);
                }
                if (e.isStrSlot(su)) {
                    try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ s, s });
                }
                try e.out.print(";\ndefer vars[{d}].drop();\n", .{s});
            }
            e.invalidateTypeofSlot(su);
            if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(su, @intCast(at(tsrc, 1).integer));
                }
            }
        }
    } else if (is(op, "set")) {
        if (try tryEmitSetAddInPlace(e, @intCast(args[0].integer), args[1])) return true;
        try e.put("V.replace(&");
        if (e.async_mode) {
            try e.emitAsyncSlotPtr(args[0].integer);
        } else {
            try e.out.print("vars[{d}]", .{args[0].integer});
        }

        try e.put(", ");
        e.serial += 1;
        if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) {
            try e.emit(args[1]);
        }
        try e.put(");\n");

        if (!e.async_mode) {
            const ds: usize = @intCast(args[0].integer);
            if (e.isStrSlot(ds)) {
                try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ ds, ds });
            }
            e.invalidateTypeofSlot(ds);
            if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(ds, @intCast(at(tsrc, 1).integer));
                }
            }
        }
    } else if (is(op, "argv")) {
        try e.out.print("argument({d})", .{args[0].integer});
    } else if (is(op, "env") or is(op, "local")) {
        if (is(op, "local") and e.async_mode) {
            try e.emitAsyncSlotPtr(args[0].integer);
            try e.put(".read()");
        } else {
            const arr_name: S = blk: {
                if (is(op, "env")) {
                    break :blk if (e.async_mode) "af.env" else "frame.env";
                }
                break :blk "vars";
            };
            try e.out.print("{s}[{d}].read()", .{ arr_name, args[0].integer });
        }
    } else return false;
    return true;
}
