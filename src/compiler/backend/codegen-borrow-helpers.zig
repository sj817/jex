const std = @import("std");
const native = @import("codegen-native.zig");
const ops = @import("codegen-ops.zig");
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
    return n == .array and n.array.items.len == 2 and is(tag(n), "str");
}

fn isLocal(n: Json) ?usize {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return null;
    if (n.array.items[1] != .integer or n.array.items[1].integer < 0) return null;
    return @intCast(n.array.items[1].integer);
}

const MonoKey = struct { name: S, ic: usize = 0, read_before_write: bool = false, written: bool = false };

fn findOrAddKey(keys: []MonoKey, count: *usize, name: S) ?usize {
    for (keys[0..count.*], 0..) |k, i| if (is(k.name, name)) return i;
    if (count.* >= keys.len) return null;
    const idx = count.*;
    keys[idx] = .{ .name = name };
    count.* += 1;
    return idx;
}

fn isMonoOp(op: S) bool {
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "|") or is(op, "&") or
        is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>");
}

fn collectMonoExpr(e: anytype, n: Json, obj_slot: usize, keys: []MonoKey, count: *usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return true;
    if (is(op, "local") and args.len == 1) return e.isNumSlot(@intCast(args[0].integer));
    if (is(op, "get") and args.len == 2 and isLocal(args[0]) == obj_slot and isStrLit(args[1])) {
        const kn = at(args[1], 1).string;
        if (kn.len == 0 or kn[0] == 0 or is(kn, "length")) return false;
        const ki = findOrAddKey(keys, count, kn) orelse return false;
        if (!keys[ki].written) keys[ki].read_before_write = true;
        return true;
    }

    if (args.len == 2 and isMonoOp(op)) return collectMonoExpr(
        e,
        args[0],
        obj_slot,
        keys,
        count,
    ) and collectMonoExpr(e, args[1], obj_slot, keys, count);
    return false;
}

fn emitMonoF64(e: anytype, n: Json, id: usize, keys: []const MonoKey) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num") or is(op, "local")) return native.emitNumExpr(e, n, false);
    if (is(op, "get")) return e.out.print("_hf{d}_{d}", .{ id, keyIdxOf(keys, at(args[1], 1).string) });
    if (is(op, "+") or is(op, "-") or is(op, "*")) {
        try e.put("(");
        try emitMonoF64(e, args[0], id, keys);
        try e.out.print(" {s} ", .{op});
        try emitMonoF64(e, args[1], id, keys);
        return e.put(")");
    }

    try e.put("@as(f64, @floatFromInt(");
    if (is(op, ">>>")) {
        try e.put("NativeMath.u32Of(");
        try emitMonoF64(e, args[0], id, keys);
        try e.put(") >> @intCast(NativeMath.u32Of(");
        try emitMonoF64(e, args[1], id, keys);
        return e.put(") & 31)))");
    }
    try e.put("NativeMath.i32Of(");
    try emitMonoF64(e, args[0], id, keys);
    if (is(op, "<<") or is(op, ">>")) {
        try e.out.print(") {s} @intCast(NativeMath.u32Of(", .{op});
        try emitMonoF64(e, args[1], id, keys);
        return e.put(") & 31)))");
    }
    try e.out.print(") {s} NativeMath.i32Of(", .{op});
    try emitMonoF64(e, args[1], id, keys);
    return e.put(")))");
}

fn emitMonoFallbackExpr(e: anytype, n: Json, obj_slot: usize, keys: []const MonoKey) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num") or is(op, "local")) return e.emit(n);
    if (is(op, "get")) {
        const k = keys[keyIdxOf(keys, at(args[1], 1).string)];
        try e.put("Collection.getStrBorrowedIC(");
        try @import("codegen-emitter.zig").emitSlotRef(e, obj_slot);
        try e.put(", \"");
        try e.escaped(k.name);
        return e.out.print("\", &prop_ics[{d}])", .{k.ic});
    }
    const helper: S = if (is(op, "+"))
        "plus"
    else if (is(op, "-"))
        "Ops.sub"
    else if (is(op, "*"))
        "Ops.mul"
    else if (is(op, "&"))
        "Ops.band"
    else if (is(op, "|"))
        "Ops.bor"
    else if (is(op, "^"))
        "Ops.bxor"
    else if (is(op, "<<"))
        "Ops.shl"
    else if (is(op, ">>"))
        "Ops.shr"
    else
        "Ops.ushr";
    try e.out.print("{s}(", .{helper});
    try emitMonoFallbackExpr(e, args[0], obj_slot, keys);
    try e.put(", ");
    try emitMonoFallbackExpr(e, args[1], obj_slot, keys);
    try e.put(")");
}

fn keyIdxOf(keys: []const MonoKey, name: S) usize {
    for (keys, 0..) |k, i| if (is(k.name, name)) return i;
    unreachable;
}

pub fn tryEmitMonoObjBlock(e: anytype, stmts: []const Json, start: usize) WriteError!usize {
    if (e.has_proxy or start + 3 > stmts.len) return 0;
    const first = stmts[start];
    if (first != .array or first.array.items.len != 4 or !is(tag(first), "write")) return 0;
    const obj_slot = isLocal(at(first, 1)) orelse return 0;
    if (e.isNumSlot(obj_slot) or e.isBoolSlot(obj_slot) or e.isNumArrSlot(obj_slot)) return 0;

    var keys: [12]MonoKey = undefined;
    var kcount: usize, var run: usize = .{ 0, 0 };
    while (start + run < stmts.len) : (run += 1) {
        const st = stmts[start + run];
        if (st != .array or st.array.items.len != 4 or !is(tag(st), "write") or
            isLocal(at(st, 1)) != obj_slot or !isStrLit(at(st, 2))) break;
        const dst = at(st, 2).array.items[1].string;
        if (dst.len == 0 or dst[0] == 0 or is(dst, "length")) break;
        var tmp_keys, var tmp_cnt = .{ keys, kcount };
        if (!collectMonoExpr(e, at(st, 3), obj_slot, &tmp_keys, &tmp_cnt)) break;
        const di = findOrAddKey(&tmp_keys, &tmp_cnt, dst) orelse break;
        tmp_keys[di].written = true;
        keys, kcount = .{ tmp_keys, tmp_cnt };
    }
    if (run < 3 or kcount == 0) return 0;

    e.serial += 1;
    const id = e.serial;
    for (keys[0..kcount]) |*k| k.ic = e.nextIC("prop_ic_count");

    try e.out.print("{{ const _hb{d}: V = ", .{id});
    try @import("codegen-emitter.zig").emitSlotRef(e, obj_slot);
    try e.out.print(
        ";\nconst _ho{d}: bool = mh{d}: {{\nif (!_hb{d}.isCol()) break :mh{d} false;\n" ++
            "const _hc{d} = _hb{d}.asCol();\nif (_hc{d}.is_frozen) break :mh{d} false;\n" ++
            "const _hs{d} = _hc{d}.shape_id;\n" ++
            "const _ep{d}: u32 = if (comptime @hasDecl(Class, \"proto_epoch\")) " ++
            "Class.proto_epoch else 1;\n",
        .{ id, id, id, id, id, id, id, id, id, id, id },
    );
    for (keys[0..kcount]) |k| {
        if (k.written) {
            try e.out.print(
                "if (_hs{d} != prop_ics[{d}].shapes[0] or prop_ics[{d}].pos_epoch != _ep{d} or " ++
                    "(prop_ics[{d}].can_set_mask & 1) == 0) break :mh{d} false;\n",
                .{ id, k.ic, k.ic, id, k.ic, id },
            );
        } else {
            try e.out.print(
                "if (_hs{d} != prop_ics[{d}].shapes[0] or prop_ics[{d}].pos_epoch != _ep{d} or " ++
                    "prop_ics[{d}].slots[0] >= PropIC.absent_slot) break :mh{d} false;\n",
                .{ id, k.ic, k.ic, id, k.ic, id },
            );
        }
    }
    for (keys[0..kcount], 0..) |k, ki| {
        if (k.read_before_write) {
            try e.out.print(
                "var _hf{d}_{d}: f64 = ld{d}_{d}: {{ const _lv = _hc{d}.items[prop_ics[{d}].slots[0]]; " ++
                    "if (!_lv.isNum()) break :mh{d} false; break :ld{d}_{d} _lv.asNum(); }};\n",
                .{ id, ki, id, ki, id, k.ic, id, id, ki },
            );
        } else {
            try e.out.print("var _hf{d}_{d}: f64 = 0.0;\n", .{ id, ki });
        }
    }
    for (stmts[start .. start + run]) |st| {
        const di = keyIdxOf(keys[0..kcount], at(at(st, 2), 1).string);
        try e.out.print("_hf{d}_{d} = ", .{ id, di });
        try emitMonoF64(e, at(st, 3), id, keys[0..kcount]);
        try e.put(";\n");
    }
    for (keys[0..kcount], 0..) |k, ki| {
        if (!k.written) continue;
        try e.out.print(
            "{{ const _sl = prop_ics[{d}].slots[0]; const _nv = V.makeNum(_hf{d}_{d}); " ++
                "if (!use_arc or _hc{d}.items[_sl].isNum()) _hc{d}.items[_sl] = _nv " ++
                "else _hc{d}.items[_sl].replace(_nv); }}\n",
            .{ k.ic, id, ki, id, id, id },
        );
    }
    try e.out.print("break :mh{d} true;\n}};\nif (!_ho{d}) {{\n", .{ id, id });
    for (stmts[start .. start + run]) |st| {
        const dst = at(at(st, 2), 1).string;
        const di = keyIdxOf(keys[0..kcount], dst);
        try e.put("Collection.setStrBorrowedIC(");
        try @import("codegen-emitter.zig").emitSlotRef(e, obj_slot);
        try e.put(", \"");
        try e.escaped(dst);
        try e.put("\", ");
        try emitMonoFallbackExpr(e, at(st, 3), obj_slot, keys[0..kcount]);
        try e.out.print(", &prop_ics[{d}]);\n", .{keys[di].ic});
        if (e.exceptions) try e.propagate();
    }
    try e.put("}\n}\n");
    return run;
}

fn unwrapBlock(n: Json) Json {
    var b = n;
    while (b == .array and b.array.items.len == 2 and is(tag(b), "block")) b = at(b, 1);
    return b;
}

fn elseAddConst(n: Json, acc: usize) ?f64 {
    const b = unwrapBlock(n);
    if (b != .array or b.array.items.len != 3 or !is(tag(b), "set") or
        at(b, 1) != .integer or @as(usize, @intCast(at(b, 1).integer)) != acc) return null;
    const r = at(b, 2);
    if (r != .array or r.array.items.len != 3 or !is(tag(r), "+") or
        isLocal(at(r, 1)) != acc or at(r, 2) != .array or
        at(r, 2).array.items.len != 2 or !is(tag(at(r, 2)), "num")) return null;
    return switch (at(at(r, 2), 1)) {
        .float => |v| v,
        .integer => |v| @as(f64, @floatFromInt(v)),
        .number_string => |ns| std.fmt.parseFloat(f64, ns) catch null,
        else => null,
    };
}

fn matchPaired(
    e: anytype,
    st: Json,
) ?struct { s: usize, eq_key: S, lit: S, val_key: S, acc: usize, else_d: ?f64 } {
    if (e.async_mode or e.has_proxy or e.has_accessors or st != .array or
        !is(tag(st), "if") or (st.array.items.len != 3 and st.array.items.len != 4) or
        at(st, 1) != .array or at(st, 1).array.items.len != 3 or
        !is(tag(at(st, 1)), "===") or
        isStrLit(at(at(st, 1), 1)) == isStrLit(at(at(st, 1), 2))) return null;
    const lit_node = if (isStrLit(at(at(st, 1), 2)))
        at(at(st, 1), 2)
    else
        at(at(st, 1), 1);
    const gn, const lit = .{
        if (isStrLit(at(at(st, 1), 2))) at(at(st, 1), 1) else at(at(st, 1), 2),
        lit_node.array.items[1].string,
    };
    if (gn != .array or gn.array.items.len != 3 or !is(tag(gn), "get") or
        !isStrLit(at(gn, 2)) or is(at(gn, 2).array.items[1].string, "length") or
        !ops.isBorrowableGetBase(e, at(gn, 1), at(gn, 2))) return null;
    const s, const body = .{ isLocal(at(gn, 1)) orelse return null, unwrapBlock(at(st, 2)) };
    if (body != .array or body.array.items.len != 3 or !is(tag(body), "set") or
        at(body, 1) != .integer or @as(usize, @intCast(at(body, 1).integer)) == s or
        !@import("codegen-xmm-acc.zig").isActive(@intCast(at(body, 1).integer))) return null;
    const acc: usize, const rhs = .{ @intCast(at(body, 1).integer), at(body, 2) };
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+") or
        isLocal(at(rhs, 1)) != acc or at(rhs, 2) != .array or
        at(rhs, 2).array.items.len != 3 or !is(tag(at(rhs, 2)), "get") or
        isLocal(at(at(rhs, 2), 1)) != s or !isStrLit(at(at(rhs, 2), 2)) or
        is(at(at(rhs, 2), 2).array.items[1].string, "length")) return null;
    const else_d: ?f64 = if (st.array.items.len == 4 and at(st, 3) != .null)
        elseAddConst(at(st, 3), acc) orelse return null
    else
        null;
    const eq_k, const val_k = .{ at(gn, 2).array.items[1].string, at(at(rhs, 2), 2).array.items[1].string };
    if (std.mem.indexOfAny(u8, eq_k, "\"\\\n\r") != null or
        std.mem.indexOfAny(u8, lit, "\"\\\n\r") != null or
        std.mem.indexOfAny(u8, val_k, "\"\\\n\r") != null) return null;
    return .{ .s = s, .eq_key = eq_k, .lit = lit, .val_key = val_k, .acc = acc, .else_d = else_d };
}

fn hasPaired(e: anytype, st: Json, d: u8) bool {
    return d <= 4 and (matchPaired(e, st) != null or
        (st == .array and st.array.items.len == 4 and is(tag(st), "if") and
            at(st, 3) != .null and hasPaired(
            e,
            unwrapBlock(at(st, 3)),
            d + 1,
        )));
}

pub fn tryEmitPairedPropEqAdd(e: anytype, st: Json) WriteError!bool {
    if (matchPaired(e, st)) |m| {
        const eq_ic, const val_ic = .{ e.nextIC("prop_ic_count"), e.nextIC("prop_ic_count") };
        try e.out.print(
            "if (_fok and comptime @hasDecl(Collection, \"tryAddIfPropEqLitElse\")) {{\n" ++
                "if (!Collection.tryAddIfPropEqLitElse(vars[{d}], \"{s}\", strLit(\"{s}\"), " ++
                "&prop_ics[{d}], &prop_ics[{d}], @bitCast(@as(u64, {d})), &_facc)) {{\n" ++
                "@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n",
            .{ m.s, m.lit, m.lit, eq_ic, val_ic, @as(u64, @bitCast(m.else_d orelse 0.0)), m.acc },
        );
        for (0..2) |pass| {
            try e.out.print(
                "{{ const _pv = Collection.getStrBorrowedIC(vars[{d}], \"{s}\", &prop_ics[{d}]); " ++
                    "defer _pv.drop(); if (V.same(_pv, strLit(\"{s}\"))) " ++
                    "Collection.addPropNumICSlow(&vars[{d}], vars[{d}], \"{s}\", &prop_ics[{d}])",
                .{ m.s, m.eq_key, eq_ic, m.lit, m.acc, m.s, m.val_key, val_ic },
            );
            if (m.else_d) |d| {
                try e.out.print(
                    " else Ops.addInPlace(&vars[{d}], num(@bitCast(@as(u64, {d})))); }}" ++ "\n",
                    .{ m.acc, @as(u64, @bitCast(d)) },
                );
            } else {
                try e.put("; }" ++ "\n");
            }
            try e.put(if (pass == 0) "}\n} else {\n" else "}\n");
        }
        e.invalidateTypeofSlot(m.acc);
        return true;
    }
    if (st == .array and st.array.items.len == 4 and is(tag(st), "if") and
        at(st, 3) != .null and hasPaired(e, unwrapBlock(at(st, 3)), 1))
    {
        try e.put("if (");
        try e.emitCond(at(st, 1));
        try e.put(") {\n");
        const sv = e.typeof_slots;
        try e.emit(at(st, 2));
        const ts = e.typeof_slots;
        e.typeof_slots = sv;
        try e.put("} else {\n");
        _ = try tryEmitPairedPropEqAdd(e, unwrapBlock(at(st, 3)));
        for (&e.typeof_slots, ts) |*entry, t| if (entry.* != t) {
            entry.* = null;
        };
        try e.put("}\n");
        return true;
    }
    return false;
}
