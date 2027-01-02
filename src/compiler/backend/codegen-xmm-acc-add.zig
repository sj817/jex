// Loop accumulator addition codegen helpers for XMM f64 shadow registers.
const std = @import("std");
const native = @import("codegen-native.zig");
const ops = @import("codegen-ops.zig");
const str_chain = @import("codegen-str-chain.zig");
const helpers = @import("codegen-xmm-acc-helpers.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

const isStrLit = helpers.isStrLit;
const int32ConstOf = helpers.int32ConstOf;
const numLitOf = helpers.numLitOf;
const isNumArrLocal = helpers.isNumArrLocal;
const isAccLocal = helpers.isAccLocal;
const isNestedBorrowableBase = helpers.isNestedBorrowableBase;
const isNumIdxExpr = helpers.isNumIdxExpr;
const activeHoist = helpers.activeHoist;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn emitFlush(e: anytype, acc: usize) WriteError!void {
    try e.out.print("if (_fok) {{\nvars[{d}] = num(_facc);\n_fok = false;\n}}\n", .{acc});
}

fn emitExCheck(e: anytype) WriteError!void {
    if (e.exceptions) {
        try e.out.print("if (process_exiting or pending != null) break :exit{d};\n", .{e.zone});
    }
}

pub fn canEmitAccumAdd(e: anytype, acc: usize, add_rhs: Json, depth: u8) bool {
    if (depth > 4 or e.async_mode or e.has_proxy) return false;
    if (add_rhs != .array or add_rhs.array.items.len == 0) return false;
    const op = tag(add_rhs);
    if (is(op, "num") and numLitOf(add_rhs) != null) return true;

    if (is(op, "&") and add_rhs.array.items.len == 3 and at(add_rhs, 1) == .array and
        is(tag(at(add_rhs, 1)), "local") and int32ConstOf(at(add_rhs, 2)) != null)
    {
        const s: usize = @intCast(at(at(add_rhs, 1), 1).integer);
        if (s != acc and str_chain.isKnownNumLocal(s)) return true;
        if (s != acc and !e.isNumSlot(s) and !e.isBoolSlot(s) and
            !e.isNumArrSlot(s) and !e.isBit32Slot(s)) return true;
    }

    if (native.isProvablyNum(e, add_rhs)) return true;

    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2))) {
        const base = at(add_rhs, 1);
        const key_n = at(add_rhs, 2);
        if (ops.isBorrowableGetBase(e, base, key_n) and !isNumArrLocal(e, base) and
            !isAccLocal(base, acc)) return true;
        if (isNestedBorrowableBase(e, acc, base)) return true;
    }

    if (is(op, "get") and add_rhs.array.items.len == 3 and !isStrLit(at(add_rhs, 2)) and
        isNumIdxExpr(e, acc, at(add_rhs, 2)))
    {
        const base = at(add_rhs, 1);
        const borrow_ok = ops.isBorrowableGetBase(e, base, at(add_rhs, 2)) and
            !isNumArrLocal(e, base) and !isAccLocal(base, acc);
        if (borrow_ok or isNestedBorrowableBase(e, acc, base)) return true;
    }

    if (is(op, "+") and add_rhs.array.items.len == 3) {
        return canEmitAccumAdd(e, acc, at(add_rhs, 1), depth + 1) and
            canEmitAccumAdd(e, acc, at(add_rhs, 2), depth + 1);
    }
    return false;
}

fn tryEmitNumOrMaskAdd(e: anytype, acc: usize, op: S, add_rhs: Json, id: usize) WriteError!bool {
    if (is(op, "num") and add_rhs.array.items.len == 2) {
        const f = numLitOf(add_rhs) orelse return false;
        const bits: u64 = @bitCast(f);
        try e.out.print(
            "if (_fok) {{\n_facc += @as(f64, @bitCast(@as(u64, {d})));\n" ++
                "}} else {{\nOps.addInPlace(&vars[{d}], num(@bitCast(@as(u64, {d}))));\n}}\n",
            .{ bits, acc, bits },
        );
        e.invalidateTypeofSlot(acc);
        return true;
    }
    if (is(op, "&") and add_rhs.array.items.len == 3 and at(add_rhs, 1) == .array and
        is(tag(at(add_rhs, 1)), "local") and int32ConstOf(at(add_rhs, 2)) != null)
    {
        const s: usize = @intCast(at(at(add_rhs, 1), 1).integer);
        const mask = int32ConstOf(at(add_rhs, 2)).?;
        const mbits: u64 = @bitCast(@as(f64, @floatFromInt(mask)));
        if (s != acc and str_chain.isKnownNumLocal(s)) {
            try e.out.print(
                "const _fb{d}: f64 = @floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d}));\n",
                .{ id, s, mask },
            );
            try e.out.print(
                "if (_fok) {{\n_facc += _fb{d};\n" ++
                    "}} else {{\nOps.addInPlace(&vars[{d}], num(_fb{d}));\n}}\n",
                .{ id, acc, id },
            );
            e.invalidateTypeofSlot(acc);
            return true;
        }
        if (s != acc and !e.isNumSlot(s) and !e.isBoolSlot(s) and
            !e.isNumArrSlot(s) and !e.isBit32Slot(s))
        {
            try e.out.print(
                "if (_fok and vars[{d}].isNum()) {{\n" ++
                    "_facc += @as(f64, @floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) " ++
                    "& @as(i32, {d})));\n}} else {{\n",
                .{ s, s, mask },
            );
            try emitFlush(e, acc);
            try e.out.print(
                "Ops.addInPlace(&vars[{d}], (if (vars[{d}].isNum()) " ++
                    "num(@floatFromInt(NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d}))) " ++
                    "else Ops.band(vars[{d}].read(), num(@bitCast(@as(u64, {d}))))));\n",
                .{ acc, s, s, mask, s, mbits },
            );
            try emitExCheck(e);
            try e.put("}\n");
            e.invalidateTypeofSlot(acc);
            return true;
        }
    }

    if (native.isProvablyNum(e, add_rhs)) {
        try e.out.print("const _fn{d}: f64 = ", .{id});
        try native.emitNumExpr(e, add_rhs, false);
        try e.out.print(
            ";\nif (_fok) {{\n_facc += _fn{d};\n" ++
                "}} else {{\nOps.addInPlace(&vars[{d}], num(_fn{d}));\n}}\n",
            .{ id, acc, id },
        );
        e.invalidateTypeofSlot(acc);
        return true;
    }
    return false;
}

fn tryEmitLenReadAdd(e: anytype, acc: usize, add_rhs: Json, id: usize) WriteError!bool {
    const base = at(add_rhs, 1);
    const key_n = at(add_rhs, 2);
    if (ops.isBorrowableGetBase(e, base, key_n) and !isNumArrLocal(e, base) and
        !isAccLocal(base, acc))
    {
        try e.out.print("const _lb{d}: V = ", .{id});
        try e.emitBorrowed(base);
        try e.out.print(
            ";\nif (comptime @hasDecl(Collection, \"getLengthNumBorrowed\")) {{\n" ++
                "if (_fok) {{\nif (Collection.getLengthNumBorrowed(_lb{d})) |_fl{d}| {{\n" ++
                "_facc += _fl{d};\n}} else {{\n",
            .{ id, id, id },
        );
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.out.print(
            "}}\n}} else {{\nOps.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try e.out.print(
            "if (_fok and _lb{d}.isStr() and String.isAscii(_lb{d}.asStr())) {{\n" ++
                "_facc += @as(f64, @floatFromInt(_lb{d}.asStr().bytes.len));\n" ++
                "}} else if (_fok and _lb{d}.isCol() and _lb{d}.asCol().kind == .array " ++
                "and _lb{d}.asCol().props == null) {{\n" ++
                "_facc += @as(f64, @floatFromInt(_lb{d}.asCol().items.len));\n}} else {{\n",
            .{ id, id, id, id, id, id, id },
        );
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_lb{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.put("}\n}\n");
        e.invalidateTypeofSlot(acc);
        return true;
    }
    return false;
}

fn tryEmitPropReadAdd(e: anytype, acc: usize, add_rhs: Json, id: usize) WriteError!bool {
    const base = at(add_rhs, 1);
    const key_n = at(add_rhs, 2);
    const prop = at(key_n, 1).string;
    if (!is(prop, "length") and ops.isBorrowableGetBase(e, base, key_n) and
        !isNumArrLocal(e, base) and !isAccLocal(base, acc))
    {
        const ic = e.nextIC("prop_ic_count");
        try e.out.print("const _pb{d}: V = ", .{id});
        try e.emitBorrowed(base);
        if (activeHoist()) |mh| {
            try e.out.print(
                ";\nif (comptime @hasDecl(Collection, \"getStrNumICEpoch\")) {{\n" ++
                    "if (_fok) {{\nif (Collection.getStrNumICEpoch(_pb{d}, " ++
                    "&prop_ics[{d}], _hep{d})) |_fp{d}| {{\n_facc += _fp{d};\n}} else {{\n" ++
                    "@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n",
                .{ id, ic, mh.id, id, id, acc },
            );
        } else {
            try e.out.print(
                ";\nif (comptime @hasDecl(Collection, \"getStrNumIC\")) {{\n" ++
                    "if (_fok) {{\nif (Collection.getStrNumIC(_pb{d}, " ++
                    "&prop_ics[{d}])) |_fp{d}| {{\n_facc += _fp{d};\n}} else {{\n" ++
                    "@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n",
                .{ id, ic, id, id, acc },
            );
        }

        try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try emitFlush(e, acc);
        try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _pb{d}, \"", .{ acc, id });
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic});
        try emitExCheck(e);
        try e.put("}\n");
        e.invalidateTypeofSlot(acc);
        return true;
    }
    return false;
}

fn tryEmitNestedPropAdd(e: anytype, acc: usize, add_rhs: Json, id: usize) WriteError!bool {
    const ib = at(add_rhs, 1);
    const prop = at(at(add_rhs, 2), 1).string;
    const ic_out = e.nextIC("prop_ic_count");
    try e.put("{\n");
    try e.out.print("var _no_own{d} = false;\nconst _nob{d}: V = ", .{ id, id });
    try e.emitBorrowed(at(ib, 1));
    try e.out.print(";\nconst _no{d}: V = blk__no{d}: {{\n", .{ id, id });
    try e.out.print("if (comptime @hasDecl(Collection, \"getStrSlotRawIC\")) {{\n", .{});
    try e.out.print("if (Collection.getStrSlotRawIC(_nob{d}, \"", .{id});
    try e.escaped(at(at(ib, 2), 1).string);
    try e.out.print("\", &prop_ics[{d}])) |_rv| break :blk__no{d} _rv;\n}}\n", .{ ic_out, id });
    try e.out.print("_no_own{d} = true;\n", .{id});
    try e.out.print("break :blk__no{d} Collection.getStrBorrowedIC(_nob{d}, \"", .{ id, id });
    try e.escaped(at(at(ib, 2), 1).string);
    try e.out.print("\", &prop_ics[{d}]);\n}};\ndefer if (_no_own{d}) _no{d}.drop();\n", .{ ic_out, id, id });

    if (is(prop, "length")) {
        try e.out.print(
            "if (comptime @hasDecl(Collection, \"getLengthNumBorrowed\")) {{\n" ++
                "if (_fok) {{\nif (Collection.getLengthNumBorrowed(_no{d})) |_nl{d}| " ++
                "{{ _facc += _nl{d}; }} else {{\n",
            .{ id, id, id },
        );
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.out.print(
            "}}\n}} else {{\nOps.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getLengthBorrowed(_no{d}));\n",
            .{ acc, id },
        );
        try emitExCheck(e);
        try e.put("}\n}\n");
    } else {
        const ic_in = e.nextIC("prop_ic_count");
        try e.out.print(
            "if (comptime @hasDecl(Collection, \"getStrNumIC\")) {{\n" ++
                "if (_fok) {{\nif (Collection.getStrNumIC(_no{d}, &prop_ics[{d}])) |_np{d}| " ++
                "{{ _facc += _np{d}; }} else {{\nvars[{d}] = num(_facc);\n_fok = false;\n" ++
                "Collection.addPropNumICSlow(&vars[{d}], _no{d}, \"",
            .{ id, ic_in, id, id, acc, acc, id },
        );
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
        try emitExCheck(e);
        try e.out.print(
            "}}\n}} else {{\nCollection.addPropNumICSlow(&vars[{d}], _no{d}, \"",
            .{ acc, id },
        );
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try emitFlush(e, acc);
        try e.out.print("Collection.addPropNumICSlow(&vars[{d}], _no{d}, \"", .{ acc, id });
        try e.escaped(prop);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic_in});
        try emitExCheck(e);
        try e.put("}\n}\n");
    }

    e.invalidateTypeofSlot(acc);
    return true;
}

fn tryEmitDenseArrAdd(e: anytype, acc: usize, add_rhs: Json, id: usize) WriteError!bool {
    const base = at(add_rhs, 1);
    const idx_n = at(add_rhs, 2);
    const nested = isNestedBorrowableBase(e, acc, base);
    const direct = ops.isBorrowableGetBase(e, base, idx_n) and
        !isNumArrLocal(e, base) and !isAccLocal(base, acc);

    if (nested or direct) {
        if (nested) {
            const ic_a = e.nextIC("prop_ic_count");
            try e.put("{\n");
            try e.out.print("var _ab_own{d} = false;\nconst _abb{d}: V = ", .{ id, id });
            try e.emitBorrowed(at(base, 1));
            try e.out.print(";\nconst _ab{d}: V = blk__ab{d}: {{\n", .{ id, id });
            try e.out.print("if (comptime @hasDecl(Collection, \"getStrSlotRawIC\")) {{\n", .{});
            try e.out.print("if (Collection.getStrSlotRawIC(_abb{d}, \"", .{id});
            try e.escaped(at(at(base, 2), 1).string);
            try e.out.print("\", &prop_ics[{d}])) |_rv| break :blk__ab{d} _rv;\n}}\n", .{ ic_a, id });
            try e.out.print("_ab_own{d} = true;\n", .{id});
            try e.out.print("break :blk__ab{d} Collection.getStrBorrowedIC(_abb{d}, \"", .{ id, id });
            try e.escaped(at(at(base, 2), 1).string);
            try e.out.print(
                "\", &prop_ics[{d}]);\n}};\n" ++
                    "defer if (_ab_own{d}) _ab{d}.drop();\n",
                .{ ic_a, id, id },
            );
        } else {
            try e.out.print("{{ const _ab{d}: V = ", .{id});
            try e.emitBorrowed(base);
            try e.put(";\n");
        }

        try e.out.print("const _ai{d}: f64 = ", .{id});
        try native.emitNumExpr(e, idx_n, false);
        try e.out.print(
            ";\nif (_fok and _ab{d}.isCol() and _ab{d}.asCol().kind == .array " ++
                "and _ai{d} >= 0) {{\nconst _au{d}: usize = @intFromFloat(_ai{d});\n" ++
                "if (@as(f64, @floatFromInt(_au{d})) == _ai{d} " ++
                "and _au{d} < _ab{d}.asCol().items.len " ++
                "and _ab{d}.asCol().items[_au{d}].isNum()) " ++
                "{{ _facc += _ab{d}.asCol().items[_au{d}].asNum(); }} else {{\n",
            .{ id, id, id, id, id, id, id, id, id, id, id, id, id },
        );
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getNumBorrowed(_ab{d}, _ai{d}));\n",
            .{ acc, id, id },
        );
        try emitExCheck(e);
        try e.put("}\n} else {\n");
        try emitFlush(e, acc);
        try e.out.print(
            "Ops.addInPlace(&vars[{d}], Collection.getNumBorrowed(_ab{d}, _ai{d}));\n",
            .{ acc, id, id },
        );
        try emitExCheck(e);
        try e.put("}\n}\n");
        e.invalidateTypeofSlot(acc);
        return true;
    }
    return false;
}

pub fn tryEmitAccumAdd(e: anytype, acc: usize, add_rhs: Json, is_active: bool) WriteError!bool {
    if (!is_active or e.async_mode or e.has_accessors or e.has_proxy) return false;
    if (add_rhs != .array or add_rhs.array.items.len == 0) return false;
    const op = tag(add_rhs);
    e.serial += 1;
    const id = e.serial;

    if (try tryEmitNumOrMaskAdd(e, acc, op, add_rhs, id)) return true;
    if (is(op, "get") and add_rhs.array.items.len == 3 and isStrLit(at(add_rhs, 2))) {
        const is_len = is(at(at(add_rhs, 2), 1).string, "length");
        if (is_len and try tryEmitLenReadAdd(e, acc, add_rhs, id)) return true;
        if (!is_len and try tryEmitPropReadAdd(e, acc, add_rhs, id)) return true;
        if (isNestedBorrowableBase(e, acc, at(add_rhs, 1))) {
            return tryEmitNestedPropAdd(e, acc, add_rhs, id);
        }
    }
    if (is(op, "get") and add_rhs.array.items.len == 3 and !isStrLit(at(add_rhs, 2)) and
        isNumIdxExpr(e, acc, at(add_rhs, 2)))
    {
        if (try tryEmitDenseArrAdd(e, acc, add_rhs, id)) return true;
    }
    if (is(op, "+") and add_rhs.array.items.len == 3) {
        if (canEmitAccumAdd(e, acc, at(add_rhs, 1), 1) and
            canEmitAccumAdd(e, acc, at(add_rhs, 2), 1))
        {
            _ = try tryEmitAccumAdd(e, acc, at(add_rhs, 1), true);
            _ = try tryEmitAccumAdd(e, acc, at(add_rhs, 2), true);
            return true;
        }
    }

    try emitFlush(e, acc);
    return false;
}
