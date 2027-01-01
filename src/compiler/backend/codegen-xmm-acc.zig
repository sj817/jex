// Loop boxed accumulator promotion to XMM f64 shadow registers.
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

fn isStrLit(n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "str") and at(n, 1) == .string;
}

fn int32ConstOf(n: Json) ?i32 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    const v = at(n, 1);
    return if (v == .integer and v.integer >= std.math.minInt(i32) and v.integer <= std.math.maxInt(i32)) @intCast(v.integer) else null;
}

var active_slot: ?usize = null;

pub fn saveActive() ?usize {
    return active_slot;
}

pub fn restoreActive(prev: ?usize) void {
    active_slot = prev;
}

pub fn setActive(slot: ?usize) void {
    active_slot = slot;
}

pub fn isActive(slot: usize) bool {
    return active_slot != null and active_slot.? == slot;
}

fn isDisqualifyingOp(op: S) bool {
    return is(op, "call") or is(op, "invoke") or is(op, "method") or is(op, "callPriv") or is(op, "setPriv") or is(op, "closure") or is(op, "named") or is(op, "selfClosure") or is(op, "bindClosure") or is(op, "globalSet") or is(op, "throw") or is(op, "try") or is(op, "tryDispose");
}

fn numLitOf(n: Json) ?f64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .float => |v| v,
        .integer => |v| @as(f64, @floatFromInt(v)),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn canEmitAccumAdd(e: anytype, acc: usize, add_rhs: Json, depth: u8) bool {
    if (depth > 4 or e.async_mode or e.has_proxy) return false;
    if (add_rhs != .array or add_rhs.array.items.len == 0) return false;
    const op = tag(add_rhs);
    if (is(op, "num") and numLitOf(add_rhs) != null) return true;
    if (is(op, "&") and add_rhs.array.items.len == 3 and at(add_rhs, 1) == .array and is(tag(at(add_rhs, 1)), "local") and int32ConstOf(at(add_rhs, 2)) != null) {
        const s: usize = @intCast(at(at(add_rhs, 1), 1).integer);
        if (s != acc and str_chain.isKnownNumLocal(s)) return true;
        if (s != acc and !e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isNumArrSlot(s) and !e.isBit32Slot(s)) return true;
    }
    if (native.isProvablyNum(e, add_rhs)) return true;
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2))) {
        const base = at(add_rhs, 1);
        const key_n = at(add_rhs, 2);
        if (ops.isBorrowableGetBase(e, base, key_n) and !isNumArrLocal(e, base) and !(is(tag(base), "local") and at(base, 1).integer == @as(i64, @intCast(acc)))) return true;
    }
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2)) and isNestedBorrowableBase(e, acc, at(add_rhs, 1))) return true;
    if (is(op, "get") and add_rhs.array.items.len == 3 and !isStrLit(at(add_rhs, 2)) and isNumIdxExpr(e, acc, at(add_rhs, 2))) {
        const base = at(add_rhs, 1);
        if ((ops.isBorrowableGetBase(e, base, at(add_rhs, 2)) and !isNumArrLocal(e, base) and !isAccLocal(base, acc)) or isNestedBorrowableBase(e, acc, base)) return true;
    }
    if (is(op, "+") and add_rhs.array.items.len == 3) return canEmitAccumAdd(e, acc, at(add_rhs, 1), depth + 1) and canEmitAccumAdd(e, acc, at(add_rhs, 2), depth + 1);
    return false;
}

fn scanNode(e: anytype, n: Json, found: *[64]bool, bad: *[64]bool, promo: *[64]bool, allow_acc: bool) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (isDisqualifyingOp(op)) return false;
    if (allow_acc and is(op, "set") and args.len == 2 and args[0] == .integer) {
        const s: usize = @intCast(args[0].integer);
        const rhs = args[1];
        if (rhs == .array and rhs.array.items.len == 3 and is(tag(rhs), "+")) {
            const lhs = at(rhs, 1);
            const add_rhs = at(rhs, 2);
            if (lhs == .array and lhs.array.items.len == 2 and is(tag(lhs), "local") and at(lhs, 1) == .integer and at(lhs, 1).integer == @as(i64, @intCast(s))) {
                if (s < 64 and !e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isNumArrSlot(s) and !e.isStrSlot(s) and !e.isPrimSlot(s)) {
                    found[s] = true;
                    if (canEmitAccumAdd(e, s, add_rhs, 0)) promo[s] = true;
                    return scanNode(e, add_rhs, found, bad, promo, false);
                }
            }
        }
        if (s < 64) bad[s] = true;
        return scanNode(e, rhs, found, bad, promo, false);
    }

    if ((is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer) {
        if (@as(usize, @intCast(args[0].integer)) < 64) bad[@intCast(args[0].integer)] = true;
    }

    for (args) |ch| if (ch == .array and !scanNode(e, ch, found, bad, promo, allow_acc)) return false;
    return true;
}

pub fn findLoopBoxedAccum(e: anytype, cond: Json, body: Json, step: ?Json) ?usize {
    if (active_slot != null or e.async_mode or e.has_accessors or e.has_proxy or e.has_bigint or e.has_symbol) return null;
    var found: [64]bool = @splat(false);
    var bad: [64]bool = @splat(false);
    var promo: [64]bool = @splat(false);
    if (!scanNode(e, cond, &found, &bad, &promo, false)) return null;
    if (!scanNode(e, body, &found, &bad, &promo, true)) return null;
    if (step) |st| if (!scanNode(e, st, &found, &bad, &promo, false)) return null;
    for (0..64) |s| if (found[s] and !bad[s] and promo[s]) return s;
    return null;
}

pub fn emitPrologueMode(e: anytype, slot: usize, use_defer: bool) WriteError!void {
    try e.out.print("{{\nvar _fok: bool = vars[{d}].isNum();\n", .{slot});
    try e.out.print("var _facc: f64 = if (_fok) vars[{d}].asNum() else 0.0;\n", .{slot});
    if (use_defer) {
        try e.out.print("defer if (_fok) {{ vars[{d}] = num(_facc); _fok = false; }};\n", .{slot});
    }
}

pub fn emitEpilogueMode(e: anytype, slot: usize, use_defer: bool) WriteError!void {
    if (!use_defer) {
        try e.out.print("if (_fok) {{\nvars[{d}] = num(_facc);\n_fok = false;\n}}\n", .{slot});
    }
    try e.put("}\n");
}

pub fn emitPrologue(e: anytype, slot: usize) WriteError!void {
    return emitPrologueMode(e, slot, true);
}
pub fn emitEpilogue(e: anytype, slot: usize) WriteError!void {
    return emitEpilogueMode(e, slot, true);
}

fn emitFlush(e: anytype, acc: usize) WriteError!void {
    try e.out.print("if (_fok) {{\nvars[{d}] = num(_facc);\n_fok = false;\n}}\n", .{acc});
}

pub fn tryEmitAccumAdd(e: anytype, acc: usize, add_rhs: Json) WriteError!bool {
    if (!isActive(acc) or e.async_mode or e.has_accessors or e.has_proxy) return false;
    if (add_rhs != .array or add_rhs.array.items.len == 0) return false;

    const op = tag(add_rhs);
    e.serial += 1;
    const id = e.serial;
    // Case 1a: Numeric literal.
    if (is(op, "num") and add_rhs.array.items.len == 2) {
        const f = switch (at(add_rhs, 1)) {
            .float => |v| v,
            .integer => |v| @as(f64, @floatFromInt(v)),
            .number_string => |s| std.fmt.parseFloat(f64, s) catch return false,
            else => return false,
        };
        const bits: u64 = @bitCast(f);
        try e.out.print("if (_fok) {{\n_facc += @as(f64, @bitCast(@as(u64, {d})));\n}} else {{\nOps.addInPlace(&vars[{d}], num(@bitCast(@as(u64, {d}))));\n}}\n", .{ bits, acc, bits });
        e.invalidateTypeofSlot(acc);
        return true;
    }

    // Case 1b: Bitwise mask of a local slot.
    if (is(op, "&") and add_rhs.array.items.len == 3 and at(add_rhs, 1) == .array and is(tag(at(add_rhs, 1)), "local") and int32ConstOf(at(add_rhs, 2)) != null) {
        const s: usize = @intCast(at(at(add_rhs, 1), 1).integer);
        const mask = int32ConstOf(at(add_rhs, 2)).?;
        if (s != acc and str_chain.isKnownNumLocal(s)) {
            try e.out.print("const _fb{d}: f64 = @floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d}));\n", .{ id, s, mask });
            try e.out.print("if (_fok) {{\n_facc += _fb{d};\n}} else {{\nOps.addInPlace(&vars[{d}], num(_fb{d}));\n}}\n", .{ id, acc, id });
            e.invalidateTypeofSlot(acc);
            return true;
        }
        if (s != acc and !e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isNumArrSlot(s) and !e.isBit32Slot(s)) {
            try e.out.print("if (_fok and vars[{d}].isNum()) {{\n_facc += @as(f64, @floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d})));\n}} else {{\n", .{ s, s, mask });
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], (if (vars[{d}].isNum()) num(@floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d}))) else Ops.band(vars[{d}].read(), num(@bitCast(@as(u64, {d}))))));\n", .{ acc, s, s, mask, s, @as(u64, @bitCast(@as(f64, @floatFromInt(mask)))) });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n");
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }

    // Case 1c: Provably numeric expression.
    if (native.isProvablyNum(e, add_rhs)) {
        try e.out.print("const _fn{d}: f64 = ", .{id});
        try native.emitNumExpr(e, add_rhs, false);
        try e.out.print(";\nif (_fok) {{\n_facc += _fn{d};\n}} else {{\nOps.addInPlace(&vars[{d}], num(_fn{d}));\n}}\n", .{ id, acc, id });
        e.invalidateTypeofSlot(acc);
        return true;
    }

    // Case 2: Property .length read on a borrowable base.
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2)) and is(at(at(add_rhs, 2), 1).string, "length")) {
        const base = at(add_rhs, 1);
        const key_n = at(add_rhs, 2);
        if (ops.isBorrowableGetBase(e, base, key_n) and !isNumArrLocal(e, base) and !(is(tag(base), "local") and at(base, 1).integer == @as(i64, @intCast(acc)))) {
            try e.out.print("const _lb{d}: V = ", .{id});
            try e.emitBorrowed(base);
            try e.out.print(";\nif (comptime @hasDecl(Collection, \"getLengthNumBorrowed\")) {{\nif (_fok) {{\nif (Collection.getLengthNumBorrowed(_lb{d})) |_fl{d}| {{\n_facc += _fl{d};\n}} else {{\n", .{ id, id, id });
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.out.print("}}\n}} else {{\nOps.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try e.out.print("if (_fok and _lb{d}.isStr() and String.isAscii(_lb{d}.asStr())) {{\n_facc += @as(f64, @floatFromInt(_lb{d}.asStr().bytes.len));\n}} else if (_fok and _lb{d}.isCol() and _lb{d}.asCol().kind == .array and _lb{d}.asCol().props == null) {{\n_facc += @as(f64, @floatFromInt(_lb{d}.asCol().items.len));\n}} else {{\n", .{ id, id, id, id, id, id, id });
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n}\n");
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }

    // Case 3: Static property read on a borrowable base (by-value getStrNumIC, no &_facc).
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2))) {
        const base = at(add_rhs, 1);
        const key_n = at(add_rhs, 2);
        const prop = at(key_n, 1).string;
        if (!is(prop, "length") and ops.isBorrowableGetBase(e, base, key_n) and !isNumArrLocal(e, base) and !(is(tag(base), "local") and at(base, 1).integer == @as(i64, @intCast(acc)))) {
            const ic = e.nextIC("prop_ic_count");
            try e.out.print("const _pb{d}: V = ", .{id});
            try e.emitBorrowed(base);
            if (active_hoist) |mh| {
                try e.out.print(";\nif (comptime @hasDecl(Collection, \"getStrNumICEpoch\")) {{\nif (_fok) {{\nif (Collection.getStrNumICEpoch(_pb{d}, &prop_ics[{d}], _hep{d})) |_fp{d}| {{\n_facc += _fp{d};\n}} else {{\n@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n", .{ id, ic, mh.id, id, id, acc });
            } else {
                try e.out.print(";\nif (comptime @hasDecl(Collection, \"getStrNumIC\")) {{\nif (_fok) {{\nif (Collection.getStrNumIC(_pb{d}, &prop_ics[{d}])) |_fp{d}| {{\n_facc += _fp{d};\n}} else {{\n@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n", .{ id, ic, id, id, acc });
            }
            try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try emitFlush(e, acc);
            try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n");
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }

    // Case 3b: Nested property read (obj.meta.retries / obj.name.length).
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2)) and isNestedBorrowableBase(e, acc, at(add_rhs, 1))) {
        const ib = at(add_rhs, 1);
        const prop = at(at(add_rhs, 2), 1).string;
        const ic_out = e.nextIC("prop_ic_count");
        try e.out.print("{{ const _no{d}: V = Collection.getStrBorrowedIC(", .{id});
        try e.emitBorrowed(at(ib, 1));
        try e.put(", \"");
        try e.escaped(at(at(ib, 2), 1).string);
        try e.out.print("\", &prop_ics[{d}]); defer _no{d}.drop();\n", .{ ic_out, id });
        if (is(prop, "length")) {
            try e.out.print("if (comptime @hasDecl(Collection, \"getLengthNumBorrowed\")) {{\nif (_fok) {{\nif (Collection.getLengthNumBorrowed(_no{d})) |_nl{d}| {{ _facc += _nl{d}; }} else {{\n", .{ id, id, id });
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.out.print("}}\n}} else {{\nOps.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n", .{ acc, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n}\n");
        } else {
            const ic_in = e.nextIC("prop_ic_count");
            try e.out.print("if (comptime @hasDecl(Collection, \"getStrNumIC\")) {{\nif (_fok) {{\nif (Collection.getStrNumIC(_no{d}, &prop_ics[{d}])) |_np{d}| {{ _facc += _np{d}; }} else {{\nvars[{d}] = num(_facc);\n_fok = false;\nCollection.addPropNumICSlow(&vars[{d}], _no{d}, \"", .{ id, ic_in, id, id, acc, acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.out.print("}}\n}} else {{\nCollection.addPropNumICSlow(&vars[{d}], _no{d}, \"", .{ acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try emitFlush(e, acc);
            try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _no{d}, \"", .{ acc, id });
            try e.escaped(prop);
            try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n}\n");
        }
        e.invalidateTypeofSlot(acc);
        return true;
    }

    // Case 3c: Dense array numeric element read (arr[i] or obj.ports[1]).
    if (is(op, "get") and add_rhs.array.items.len == 3 and !isStrLit(at(add_rhs, 2)) and isNumIdxExpr(e, acc, at(add_rhs, 2))) {
        const base = at(add_rhs, 1);
        const idx_n = at(add_rhs, 2);
        const nested = isNestedBorrowableBase(e, acc, base);
        if (nested or (ops.isBorrowableGetBase(e, base, idx_n) and !isNumArrLocal(e, base) and !isAccLocal(base, acc))) {
            if (nested) {
                const ic_a = e.nextIC("prop_ic_count");
                try e.out.print("{{ const _ab{d}: V = Collection.getStrBorrowedIC(", .{id});
                try e.emitBorrowed(at(base, 1));
                try e.put(", \"");
                try e.escaped(at(at(base, 2), 1).string);
                try e.out.print("\", &prop_ics[{d}]); defer _ab{d}.drop();\n", .{ ic_a, id });
            } else {
                try e.out.print("{{ const _ab{d}: V = ", .{id});
                try e.emitBorrowed(base);
                try e.put(";\n");
            }
            try e.out.print("const _ai{d}: f64 = ", .{id});
            try native.emitNumExpr(e, idx_n, false);
            try e.out.print(";\nif (_fok and _ab{d}.isCol() and _ab{d}.asCol().kind == .array and _ai{d} >= 0) {{\nconst _au{d}: usize = @intFromFloat(_ai{d});\nif (@as(f64, @floatFromInt(_au{d})) == _ai{d} and _au{d} < _ab{d}.asCol().items.len and _ab{d}.asCol().items[_au{d}].isNum()) {{ _facc += _ab{d}.asCol().items[_au{d}].asNum(); }} else {{\n", .{ id, id, id, id, id, id, id, id, id, id, id, id, id });
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getNumBorrowed(_ab{d}, _ai{d}));\n", .{ acc, id, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n} else {\n");
            try emitFlush(e, acc);
            try e.out.print("Ops.addInPlace(&vars[{d}], Collection.getNumBorrowed(_ab{d}, _ai{d}));\n", .{ acc, id, id });
            if (e.exceptions) try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
            try e.put("}\n}\n");
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }
    // Case 4: Recursive split of ["+", a, b] when both terms can be accumulated.
    if (is(op, "+") and add_rhs.array.items.len == 3) {
        if (canEmitAccumAdd(e, acc, at(add_rhs, 1), 1) and canEmitAccumAdd(e, acc, at(add_rhs, 2), 1)) {
            _ = try tryEmitAccumAdd(e, acc, at(add_rhs, 1));
            _ = try tryEmitAccumAdd(e, acc, at(add_rhs, 2));
            return true;
        }
    }

    try emitFlush(e, acc);
    return false;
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
    try e.out.print("\",base{d},pack{d}.values.items,&method_ics[{d}]) else ShapeTable.methodIC(\"", .{ id, id, ic });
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

fn isNumArrLocal(e: anytype, n: Json) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "local") and at(n, 1) == .integer and e.isNumArrSlot(@intCast(at(n, 1).integer));
}

fn isAccLocal(n: Json, acc: usize) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "local") and at(n, 1) == .integer and at(n, 1).integer == @as(i64, @intCast(acc));
}

fn isNestedBorrowableBase(e: anytype, acc: usize, n: Json) bool {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "get") or !isStrLit(at(n, 2))) return false;
    const outer = at(n, 1);
    return !is(at(at(n, 2), 1).string, "length") and ops.isBorrowableGetBase(e, outer, at(n, 2)) and !isNumArrLocal(e, outer) and !isAccLocal(outer, acc);
}

fn isNumIdxExpr(e: anytype, acc: usize, n: Json) bool {
    if (is(tag(n), "num") and numLitOf(n) != null) return true;
    return native.isProvablyNum(e, n) and !isAccLocal(n, acc);
}

pub const ModHoist = struct { slot: usize, arr: usize, idx: usize, k: i64, id: usize, is_num: bool = false };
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
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer and @as(usize, @intCast(args[0].integer)) == arr) return true;
    if (is(op, "write") and args.len >= 1 and args[0] == .array and args[0].array.items.len == 2 and is(tag(args[0]), "local") and @as(usize, @intCast(at(args[0], 1).integer)) == arr) return true;
    if (isDisqualifyingOp(op) or is(op, "builtin") or is(op, "define") or is(op, "defineOwn") or is(op, "delete")) return true;
    for (args) |ch| if (ch == .array and nodeMutatesArr(ch, arr)) return true;
    return false;
}

fn isStepIncLocal(n: Json, idx: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    if (is(tag(n), "block") and n.array.items.len >= 2) return isStepIncLocal(n.array.items[n.array.items.len - 1], idx);
    if (!is(tag(n), "discard") or n.array.items.len != 2) return false;
    const st = at(n, 1);
    return st == .array and st.array.items.len >= 3 and is(tag(st), "stepLocal") and at(st, 1) == .integer and @as(usize, @intCast(at(st, 1).integer)) == idx and at(st, 2) == .bool and at(st, 2).bool;
}

pub fn findModHoist(e: anytype, cond: Json, body: Json, step: ?Json) ?ModHoist {
    if (active_hoist != null or step == null or e.async_mode or e.has_proxy or e.has_accessors) return null;
    var blk = body;
    while (blk == .array and blk.array.items.len == 2 and is(tag(blk), "block") and at(blk, 1) == .array and is(tag(at(blk, 1)), "block")) blk = at(blk, 1);
    if (blk != .array or blk.array.items.len < 2 or !is(tag(blk), "block")) return null;
    const brw = @import("codegen-borrow.zig");
    const stmts = blk.array.items[1..];
    for (stmts, 0..) |st, si| {
        if (!brw.canBorrowArrElemInit(e, stmts, si)) continue;
        const container = at(at(st, 2), 1);
        const key = at(at(st, 2), 2);
        if (container != .array or !is(tag(container), "local") or key != .array or key.array.items.len != 3 or !is(tag(key), "%")) continue;
        const kl = at(key, 1);
        const kr = at(key, 2);
        if (kl != .array or kl.array.items.len != 2 or !is(tag(kl), "local") or kr != .array or kr.array.items.len != 2 or !is(tag(kr), "num") or at(kr, 1) != .integer) continue;
        const arr: usize = @intCast(at(container, 1).integer);
        const idx: usize = @intCast(at(kl, 1).integer);
        const k = at(kr, 1).integer;
        const is_num = !e.isI32Slot(idx);
        if ((is_num and !e.isNumSlot(idx)) or k < 1 or k > 64 or !isStepIncLocal(step.?, idx)) continue;
        if (nodeMutatesArr(cond, arr) or nodeMutatesArr(body, arr) or nodeMutatesArr(step.?, arr)) continue;
        e.serial += 1;
        return .{ .slot = @intCast(at(st, 1).integer), .arr = arr, .idx = idx, .k = k, .id = e.serial, .is_num = is_num };
    }
    return null;
}

pub fn emitModHoistPrologue(e: anytype, h: ModHoist) WriteError!void {
    if (h.is_num) {
        try e.out.print("const _hcol{d}: ?*Collection = if (n_{d} >= 0 and n_{d} < 4294967296.0 and @trunc(n_{d}) == n_{d} and vars[{d}].isCol() and vars[{d}].asCol().kind == .array and vars[{d}].asCol().items.len >= {d}) vars[{d}].asCol() else null;\n", .{ h.id, h.idx, h.idx, h.idx, h.idx, h.arr, h.arr, h.arr, h.k, h.arr });
        try e.out.print("var _hidx{d}: usize = if (n_{d} >= 0 and n_{d} < 4294967296.0) @intCast(@rem(@as(u32, @intFromFloat(n_{d})), {d})) else 0;\n", .{ h.id, h.idx, h.idx, h.idx, h.k });
    } else {
        try e.out.print("const _hcol{d}: ?*Collection = if (i_{d} >= 0 and vars[{d}].isCol() and vars[{d}].asCol().kind == .array and vars[{d}].asCol().items.len >= {d}) vars[{d}].asCol() else null;\n", .{ h.id, h.idx, h.arr, h.arr, h.arr, h.k, h.arr });
        try e.out.print("var _hidx{d}: usize = if (i_{d} >= 0) @intCast(@rem(@as(u32, @intCast(i_{d})), {d})) else 0;\n", .{ h.id, h.idx, h.idx, h.k });
    }
    try e.out.print("const _hep{d}: u32 = StubCache.curEpoch();\n", .{h.id});
}

pub fn emitModHoistAdvance(e: anytype, h: ModHoist) WriteError!void {
    try e.out.print("_hidx{d} = if (_hidx{d} + 1 == {d}) 0 else _hidx{d} + 1;\n", .{ h.id, h.id, h.k, h.id });
}
