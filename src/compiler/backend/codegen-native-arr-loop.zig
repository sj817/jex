// Dense numeric array loop lowering and i32 outer-loop specialization.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native_arr = @import("codegen-native-arr.zig");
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

fn isLocalSlot(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return false;
    return at(n, 1) == .integer and @as(usize, @intCast(at(n, 1).integer)) == s;
}

fn isStepInc(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    if (is(tag(n), "block") and n.array.items.len == 2) return isStepInc(at(n, 1), s);
    if (!is(tag(n), "discard") or n.array.items.len != 2 or at(n, 1) != .array) return false;
    const step = at(n, 1);
    if (!is(tag(step), "stepLocal") or at(step, 1) != .integer) return false;
    return @as(usize, @intCast(at(step, 1).integer)) == s and at(step, 2).bool;
}

fn isSafeDenseBody(n: Json, arr_s: usize, idx_s: usize) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and
        args[0] == .integer and @as(usize, @intCast(args[0].integer)) == idx_s)
    {
        return false;
    }
    if (is(op, "method") and args.len >= 2 and isLocalSlot(args[1], arr_s)) return false;
    if (is(op, "write") and args.len == 3 and isLocalSlot(args[0], arr_s) and !isLocalSlot(args[1], idx_s)) {
        return false;
    }
    for (args) |ch| {
        if (!isSafeDenseBody(ch, arr_s, idx_s)) return false;
    }
    return true;
}

pub fn tryEmitDenseNumArrLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or e.dense_arr_slot != null) return false;
    if (cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) {
        return false;
    }
    const lhs = at(cond, 1);
    if (lhs != .array or lhs.array.items.len != 2 or !is(tag(lhs), "local") or at(lhs, 1) != .integer) {
        return false;
    }
    const idx_s: usize = @intCast(at(lhs, 1).integer);
    if (!e.isI32Slot(idx_s)) return false;
    const arr_s = native_arr.lenI32Slot(e, at(cond, 2)) orelse return false;
    if (!e.isNumArrSlot(arr_s) or !isStepInc(update, idx_s) or !isSafeDenseBody(body, arr_s, idx_s)) {
        return false;
    }
    try e.out.print(
        \\if (i_{d} >= 0 and na_{d}.dense_len == na_{d}.len) {{
        \\const _nap = na_{d}.ptr;
        \\const _nal: i32 = @intCast(na_{d}.len);
        \\while (i_{d} < _nal) : (i_{d} += 1) {{
        \\
    ,
        .{ idx_s, arr_s, arr_s, arr_s, arr_s, idx_s, idx_s },
    );
    e.dense_arr_slot = arr_s;
    e.dense_idx_slot = idx_s;
    try e.emit(body);
    e.dense_arr_slot = null;
    e.dense_idx_slot = null;
    try e.put("}\n} else {\nwhile(true){\nif(!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}

fn localSlotOf(n: Json) ?usize {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local") or at(n, 1) != .integer) return null;
    return @intCast(at(n, 1).integer);
}

fn unwrapBlk(n: Json) Json {
    var cur = n;
    while (cur == .array and cur.array.items.len == 2 and is(tag(cur), "block")) cur = at(cur, 1);
    return cur;
}

fn intLitOf(n: Json) ?i64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return bitwise.exactIntLiteral(at(n, 1), false);
}

pub fn tryEmitI32ArrOuterLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const r_slot = localSlotOf(at(cond, 1)) orelse return false;
    const rounds_slot = localSlotOf(at(cond, 2)) orelse return false;
    if (!isStepInc(update, r_slot)) return false;
    const inner = unwrapBlk(body);
    if (inner != .array or inner.array.items.len != 3 or !is(tag(inner), "block")) return false;
    const i_init = at(inner, 1);
    if (i_init != .array or i_init.array.items.len != 3 or !is(tag(i_init), "init")) return false;
    if (intLitOf(at(i_init, 2)) != 0) return false;
    const i_slot: usize = @intCast(at(i_init, 1).integer);
    if (!e.isI32Slot(i_slot)) return false;

    const iw = at(inner, 2);
    if (iw != .array or iw.array.items.len != 4 or !is(tag(iw), "while")) return false;
    const ic = at(iw, 1);
    if (ic != .array or ic.array.items.len != 3 or !is(tag(ic), "<")) return false;
    if (localSlotOf(at(ic, 1)) != i_slot) return false;
    const arr_slot = native_arr.lenI32Slot(e, at(ic, 2)) orelse return false;
    if (!e.isNumArrSlot(arr_slot) or !isStepInc(at(iw, 3), i_slot)) return false;
    const ib = unwrapBlk(at(iw, 2));
    if (ib != .array or ib.array.items.len != 4 or !is(tag(ib), "block")) return false;
    const s_v, const s_w, const s_a = .{ at(ib, 1), at(ib, 2), at(ib, 3) };
    if (s_v != .array or s_v.array.items.len != 3 or !is(tag(s_v), "init")) return false;
    const v_slot: usize = @intCast(at(s_v, 1).integer);
    const sv_rhs = at(s_v, 2);
    const is_pos = sv_rhs == .array and sv_rhs.array.items.len == 2 and is(tag(sv_rhs), "pos");
    const vget = if (is_pos) at(sv_rhs, 1) else sv_rhs;
    if (vget != .array or vget.array.items.len != 3 or !is(tag(vget), "get")) return false;
    if (localSlotOf(at(vget, 1)) != arr_slot or localSlotOf(at(vget, 2)) != i_slot) return false;
    if (s_w != .array or s_w.array.items.len != 4 or !is(tag(s_w), "write")) return false;
    if (localSlotOf(at(s_w, 1)) != arr_slot or localSlotOf(at(s_w, 2)) != i_slot) return false;
    const wrhs = at(s_w, 3);
    if (wrhs != .array or wrhs.array.items.len != 3 or !is(tag(wrhs), "&")) return false;
    const mask = intLitOf(at(wrhs, 2)) orelse return false;
    const wadd = at(wrhs, 1);
    if (mask < 0 or mask > 2147483647 or wadd != .array or wadd.array.items.len != 3) return false;
    if (!is(tag(wadd), "+") or localSlotOf(at(wadd, 1)) != v_slot) return false;
    const step_k = intLitOf(at(wadd, 2)) orelse return false;
    if (step_k < -65536 or step_k > 65536) return false;
    if (s_a != .array or s_a.array.items.len != 3 or !is(tag(s_a), "set")) return false;
    const acc_slot: usize = @intCast(at(s_a, 1).integer);
    const arhs = at(s_a, 2);
    if (!e.isNumSlot(acc_slot) or arhs != .array or arhs.array.items.len != 3) return false;
    if (!is(tag(arhs), "+")) return false;
    if (localSlotOf(at(arhs, 1)) != acc_slot or localSlotOf(at(arhs, 2)) != v_slot) return false;

    e.serial += 1;
    const id = e.serial;
    try e.out.print("const _arf{d}: f64 = ", .{id});
    if (e.isI32Slot(r_slot)) {
        try e.out.print("@as(f64, @floatFromInt(i_{d}))", .{r_slot});
    } else {
        try e.out.print("n_{d}", .{r_slot});
    }
    try e.out.print(";\nconst _arn{d}: f64 = ", .{id});
    if (e.isI32Slot(rounds_slot)) {
        try e.out.print("@as(f64, @floatFromInt(i_{d}))", .{rounds_slot});
    } else {
        try e.out.print("n_{d}", .{rounds_slot});
    }
    try e.out.print(
        \\;
        \\if (na_{d}.dense_len == na_{d}.len and na_{d}.len > 0
        \\    and _arf{d} >= 0.0 and _arn{d} >= _arf{d}
        \\    and @trunc(_arf{d}) == _arf{d} and @trunc(_arn{d}) == _arn{d}) {{
        \\
    ,
        .{ arr_slot, arr_slot, arr_slot, id, id, id, id, id, id, id },
    );

    try e.out.print(
        \\const _al{d}: usize = na_{d}.len;
        \\const _ap{d} = na_{d}.ptr;
        \\const _abuf{d} = allocator.alloc(i32, _al{d})
        \\    catch @panic("out of memory");
        \\defer allocator.free(_abuf{d});
        \\var _aok{d}: bool = true;
        \\var _aj{d}: usize = 0;
        \\
    ,
        .{ id, arr_slot, id, arr_slot, id, id, id, id, id },
    );

    try e.out.print(
        \\while (_aj{d} < _al{d}) : (_aj{d} += 1) {{
        \\const _av = _ap{d}[_aj{d}];
        \\if (!(_av >= -2147483648.0 and _av <= 2147483647.0
        \\    and @trunc(_av) == _av)) {{
        \\_aok{d} = false;
        \\break;
        \\}}
        \\_abuf{d}[_aj{d}] = @intFromFloat(_av);
        \\}}
        \\
    ,
        .{ id, id, id, id, id, id, id, id },
    );

    try e.out.print(
        \\if (_aok{d}) {{
        \\var _ar{d}: i64 = @intFromFloat(_arf{d});
        \\const _arend{d}: i64 = @intFromFloat(_arn{d});
        \\var _aacc{d}: i64 = 0;
        \\
    ,
        .{ id, id, id, id, id, id },
    );

    try e.out.print(
        \\while (_ar{d} < _arend{d}) : (_ar{d} += 1) {{
        \\var _ai{d}: usize = 0;
        \\while (_ai{d} < _al{d}) : (_ai{d} += 1) {{
        \\const _av{d}: i32 = _abuf{d}[_ai{d}];
        \\_abuf{d}[_ai{d}] = (_av{d} +% @as(i32, {d})) & @as(i32, {d});
        \\_aacc{d} += _av{d};
        \\}}
        \\}}
        \\
    ,
        .{ id, id, id, id, id, id, id, id, id, id, id, id, id, step_k, mask, id, id },
    );
    try e.out.print(
        \\var _ak{d}: usize = 0;
        \\while (_ak{d} < _al{d}) : (_ak{d} += 1)
        \\    _ap{d}[_ak{d}] = @floatFromInt(_abuf{d}[_ak{d}]);
        \\n_{d} += @as(f64, @floatFromInt(_aacc{d}));
        \\
    ,
        .{ id, id, id, id, id, id, id, id, acc_slot, id },
    );
    if (e.isI32Slot(r_slot)) {
        try e.out.print("i_{d} = @intCast(_arend{d});\n", .{ r_slot, id });
    } else {
        try e.out.print("n_{d} = _arn{d};\n", .{ r_slot, id });
    }
    try e.put("} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}
