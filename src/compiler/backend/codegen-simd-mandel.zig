// Strict IEEE-754 SIMD Mandelbrot inner-loop vectorizer, exact dyadic
// accumulator unroller, ASCII charCodeAt scanner, and i32 array outer loop.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native = @import("codegen-native.zig");
const mandel_emit = @import("codegen-simd-mandel-emit.zig");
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

fn localSlot(n: Json) ?usize {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local") or at(n, 1) != .integer) return null;
    return @intCast(at(n, 1).integer);
}

fn numLit(n: Json) ?f64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn intLit(n: Json) ?i64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return bitwise.exactIntLiteral(at(n, 1), false);
}

fn unwrapSingleBlock(n: Json) Json {
    var cur = n;
    while (cur == .array and cur.array.items.len == 2 and is(tag(cur), "block")) {
        cur = at(cur, 1);
    }
    return cur;
}

fn isStepIncSlot(n: Json, s: usize) bool {
    const u = unwrapSingleBlock(n);
    if (u != .array or u.array.items.len != 2 or !is(tag(u), "discard")) return false;
    const st = at(u, 1);
    if (st != .array or st.array.items.len < 3 or !is(tag(st), "stepLocal")) return false;
    if (at(st, 1) != .integer or at(st, 2) != .bool) return false;
    return @as(usize, @intCast(at(st, 1).integer)) == s and at(st, 2).bool;
}

fn emitNumSlot(e: anytype, s: usize) WriteError!void {
    if (e.isI32Slot(s)) return e.out.print("@as(f64, @floatFromInt(i_{d}))", .{s});
    if (e.isU32Slot(s) or e.isBit32Slot(s)) return e.out.print("@as(f64, @floatFromInt(u_{d}))", .{s});
    return e.out.print("n_{d}", .{s});
}

fn emitRawSlot(e: anytype, s: usize) WriteError!void {
    if (e.isI32Slot(s)) return e.out.print("i_{d}", .{s});
    if (e.isU32Slot(s) or e.isBit32Slot(s)) return e.out.print("u_{d}", .{s});
    return e.out.print("n_{d}", .{s});
}

fn isDyadicPow2(x: f64) ?i32 {
    if (!std.math.isFinite(x) or x <= 0.0) return null;
    const f = std.math.frexp(x);
    if (f.significand != 0.5) return null;
    const exp = f.exponent - 1;
    if (exp < -16 or exp > 16) return null;
    return exp;
}

const DyadicBound = struct { shift: u5, c1: f64, c0: f64, ok: bool };

fn analyzeDyadic(n: Json, idx: usize) DyadicBound {
    if (n != .array or n.array.items.len == 0) return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (localSlot(n)) |s| {
        if (s == idx) return .{ .shift = 0, .c1 = 1.0, .c0 = 0.0, .ok = true };
        return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    }
    if (is(op, "num")) {
        if (intLit(n)) |v| {
            return .{ .shift = 0, .c1 = 0.0, .c0 = @abs(@as(f64, @floatFromInt(v))), .ok = true };
        }
        if (numLit(n)) |x| {
            if (isDyadicPow2(@abs(x))) |exp| {
                const sh: u5 = if (exp < 0) @intCast(-exp) else 0;
                const sc: f64 = @floatFromInt(@as(u64, 1) << sh);
                return .{ .shift = sh, .c1 = 0.0, .c0 = @abs(x) * sc, .ok = true };
            }
        }
        return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    }
    if (is(op, "%") and args.len == 2 and localSlot(args[0]) == idx) {
        if (intLit(args[1])) |d| {
            if (d >= 1 and d <= 65536) {
                return .{ .shift = 0, .c1 = 0.0, .c0 = @floatFromInt(d - 1), .ok = true };
            }
        }
        return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    }
    if ((is(op, "+") or is(op, "-")) and args.len == 2) {
        const a = analyzeDyadic(args[0], idx);
        const b = analyzeDyadic(args[1], idx);
        if (!a.ok or !b.ok) return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
        const sh = @max(a.shift, b.shift);
        const sa: f64 = @floatFromInt(@as(u64, 1) << (sh - a.shift));
        const sb: f64 = @floatFromInt(@as(u64, 1) << (sh - b.shift));
        return .{ .shift = sh, .c1 = a.c1 * sa + b.c1 * sb, .c0 = a.c0 * sa + b.c0 * sb, .ok = true };
    }
    if (is(op, "*") and args.len == 2) {
        const l_exp = if (numLit(args[0])) |x| isDyadicPow2(@abs(x)) else null;
        const r_exp = if (numLit(args[1])) |x| isDyadicPow2(@abs(x)) else null;
        const exp = l_exp orelse r_exp orelse return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
        const sub = analyzeDyadic(if (l_exp != null) args[1] else args[0], idx);
        if (!sub.ok) return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
        if (exp < 0) {
            const need: i32 = @as(i32, sub.shift) - exp;
            if (need > 16) return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
            return .{ .shift = @intCast(need), .c1 = sub.c1, .c0 = sub.c0, .ok = true };
        }
        const mul: f64 = @floatFromInt(@as(u64, 1) << @intCast(exp));
        return .{ .shift = sub.shift, .c1 = sub.c1 * mul, .c0 = sub.c0 * mul, .ok = true };
    }
    return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
}

fn singleModDiv(n: Json, cur: ?u32) ?u32 {
    if (n != .array or n.array.items.len == 0) return cur;
    if (is(tag(n), "%")) {
        const d: u32 = @intCast(intLit(at(n, 2)).?);
        if (cur == null or cur.? == d) return d;
        return 0;
    }
    var out = cur;
    for (n.array.items[1..]) |ch| out = singleModDiv(ch, out);
    return out;
}

fn emitDyadicTerm(e: anytype, n: Json, idx: usize, id: usize, lane: ?u8) WriteError!void {
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (localSlot(n) == idx) {
        if (lane) |l| return e.out.print("_vi{d}_{d}", .{ id, l });
        return e.out.print("@as(f64, @floatFromInt(_dk{d}))", .{id});
    }
    if (is(op, "num")) {
        const bits: u64 = @bitCast(numLit(n).?);
        if (lane != null) {
            return e.out.print(
                "@as(@Vector(4, f64), @splat(@as(f64, @bitCast(@as(u64, {d})))))",
                .{bits},
            );
        }
        return e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{bits});
    }
    if (is(op, "%")) {
        if (lane) |l| return e.out.print("_vr{d}_{d}", .{ id, l });
        const d: u32 = @intCast(intLit(args[1]).?);
        return e.out.print("@as(f64, @floatFromInt(@as(u32, @intCast(_dk{d})) % {d}))", .{ id, d });
    }
    try e.put("(");
    try emitDyadicTerm(e, args[0], idx, id, lane);
    try e.out.print(" {s} ", .{op});
    try emitDyadicTerm(e, args[1], idx, id, lane);
    try e.put(")");
}

pub fn tryEmitExactDyadicAccLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const idx = localSlot(at(cond, 1)) orelse return false;
    const lim = localSlot(at(cond, 2)) orelse return false;
    if (idx == lim or !isStepIncSlot(update, idx)) return false;
    const st = unwrapSingleBlock(body);
    if (st != .array or st.array.items.len != 3 or !is(tag(st), "set")) return false;
    const acc: usize = @intCast(at(st, 1).integer);
    if (acc == idx or acc == lim or !e.isNumSlot(acc)) return false;
    if (e.isI32Slot(acc) or e.isU32Slot(acc) or e.isBit32Slot(acc)) return false;
    const rhs = at(st, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    if (localSlot(at(rhs, 1)) != acc) return false;
    const delta = at(rhs, 2);
    const db, const md = .{ analyzeDyadic(delta, idx), singleModDiv(delta, null) };
    if (!db.ok or md == 0) return false;
    const scale: f64 = @floatFromInt(@as(u64, 1) << db.shift);
    e.serial += 1;
    const id = e.serial;
    try e.out.print("const _di{d}: f64 = ", .{id});
    try emitNumSlot(e, idx);
    try e.out.print(";\nconst _dl{d}: f64 = ", .{id});
    try emitNumSlot(e, lim);
    try e.out.print(";\nconst _dn{d}: f64 = _dl{d} - _di{d};\n", .{ id, id, id });
    try e.out.print(
        "if (_di{d} >= 0.0 and _dl{d} >= _di{d} and _dl{d} <= 2147483640.0 " ++
            "and @trunc(_di{d}) == _di{d} and @trunc(_dl{d}) == _dl{d} " ++
            "and @abs(n_{d}) * {d}.0 + (0.5 * {d}.0 * _dl{d} * _dl{d} + {d}.0 * _dn{d}) " ++
            "< 4503599627370496.0) {{\n",
        .{ id, id, id, id, id, id, id, id, acc, scale, db.c1, id, id, db.c0, id },
    );
    try e.out.print(
        "const _DV4 = @Vector(4, f64);\nvar _dk{d}: i32 = @intFromFloat(_di{d});\n" ++
            "const _dlim{d}: i32 = @intFromFloat(_dl{d});\n",
        .{ id, id, id, id },
    );
    try e.out.print(
        "var _vi{d}_0: _DV4 = .{{ _di{d}, _di{d} + 1.0, _di{d} + 2.0, _di{d} + 3.0 }};\n" ++
            "var _vi{d}_1: _DV4 = .{{ _di{d} + 4.0, _di{d} + 5.0, _di{d} + 6.0, _di{d} + 7.0 }};\n" ++
            "const _vstep{d}: _DV4 = @splat(8.0);\n" ++
            "var _vacc{d}_0: _DV4 = @splat(0.0);\nvar _vacc{d}_1: _DV4 = @splat(0.0);\n",
        .{ id, id, id, id, id, id, id, id, id, id, id, id, id },
    );
    if (md) |d| {
        try e.out.print(
            "const _du{d}: u32 = @intCast(_dk{d});\n" ++
                "var _vr{d}_0: _DV4 = .{{ @floatFromInt((_du{d} + 0) % {d}), " ++
                "@floatFromInt((_du{d} + 1) % {d}), @floatFromInt((_du{d} + 2) % {d}), " ++
                "@floatFromInt((_du{d} + 3) % {d}) }};\n" ++
                "var _vr{d}_1: _DV4 = .{{ @floatFromInt((_du{d} + 4) % {d}), " ++
                "@floatFromInt((_du{d} + 5) % {d}), @floatFromInt((_du{d} + 6) % {d}), " ++
                "@floatFromInt((_du{d} + 7) % {d}) }};\n" ++
                "const _vs{d}: _DV4 = @splat(@as(f64, @floatFromInt(8 % {d})));\n" ++
                "const _vd{d}: _DV4 = @splat(@as(f64, @floatFromInt({d})));\n",
            .{ id, id, id, id, d, id, d, id, d, id, d, id, id, d, id, d, id, d, id, d, id, d, id, d },
        );
    }
    try e.out.print("while (_dk{d} + 8 <= _dlim{d}) : (_dk{d} += 8) {{\n_vacc{d}_0 += ", .{ id, id, id, id });
    try emitDyadicTerm(e, delta, idx, id, 0);
    try e.out.print(";\n_vacc{d}_1 += ", .{id});
    try emitDyadicTerm(e, delta, idx, id, 1);
    try e.out.print(";\n_vi{d}_0 += _vstep{d};\n_vi{d}_1 += _vstep{d};\n", .{ id, id, id, id });
    if (md != null) {
        try e.out.print(
            "const _vrn{d}_0 = _vr{d}_0 + _vs{d};\nconst _vrn{d}_1 = _vr{d}_1 + _vs{d};\n" ++
                "_vr{d}_0 = @select(f64, _vrn{d}_0 >= _vd{d}, _vrn{d}_0 - _vd{d}, _vrn{d}_0);\n" ++
                "_vr{d}_1 = @select(f64, _vrn{d}_1 >= _vd{d}, _vrn{d}_1 - _vd{d}, _vrn{d}_1);\n",
            .{ id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id },
        );
    }
    try e.out.print(
        "}}\nconst _vacc{d} = _vacc{d}_0 + _vacc{d}_1;\n" ++
            "var _dt{d}: f64 = (n_{d} + (_vacc{d}[0] + _vacc{d}[1])) + (_vacc{d}[2] + _vacc{d}[3]);\n",
        .{ id, id, id, id, acc, id, id, id, id },
    );
    try e.out.print("while (_dk{d} < _dlim{d}) : (_dk{d} += 1) {{\n_dt{d} += ", .{ id, id, id, id });
    try emitDyadicTerm(e, delta, idx, id, null);
    try e.out.print(";\n}}\nn_{d} = _dt{d};\n", .{ acc, id });
    if (e.isI32Slot(idx)) {
        try e.out.print("i_{d} = _dlim{d};\n", .{ idx, id });
    } else {
        try e.out.print("n_{d} = _dl{d};\n", .{ idx, id });
    }
    try e.put("} else {\nwhile (");
    try emitRawSlot(e, idx);
    try e.put(" < ");
    try emitRawSlot(e, lim);
    try e.put(") : (");
    if (e.isI32Slot(idx)) {
        try e.out.print("i_{d} += 1) {{\n", .{idx});
    } else {
        try e.out.print("n_{d} += 1.0) {{\n", .{idx});
    }
    try e.out.print("n_{d} = n_{d} + ", .{ acc, acc });
    try native.emitNumExpr(e, delta, true);
    try e.put(";\n}\n}\n");
    return true;
}

fn isLinearInSlot(n: Json, x_slot: usize, size_slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (localSlot(n)) |s| return s == x_slot or s == size_slot;
    if (is(op, "num")) return numLit(n) != null;
    if (args.len != 2) return false;
    if (!is(op, "+") and !is(op, "-") and !is(op, "*") and !is(op, "/")) return false;
    return isLinearInSlot(args[0], x_slot, size_slot) and isLinearInSlot(args[1], x_slot, size_slot);
}

fn isSlotMulSelf(n: Json, s: usize) bool {
    return n == .array and n.array.items.len == 3 and is(tag(n), "*") and
        localSlot(at(n, 1)) == s and localSlot(at(n, 2)) == s;
}

fn isMandelEscapeIf(n: Json, zr2: usize, zi2: usize) ?f64 {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "if")) return null;
    const c = at(n, 1);
    if (c != .array or c.array.items.len != 3 or !is(tag(c), ">")) return null;
    const sum = at(c, 1);
    if (sum != .array or sum.array.items.len != 3 or !is(tag(sum), "+")) return null;
    const a = localSlot(at(sum, 1)) orelse return null;
    const b = localSlot(at(sum, 2)) orelse return null;
    if (!((a == zr2 and b == zi2) or (a == zi2 and b == zr2))) return null;
    const lim = numLit(at(c, 2)) orelse return null;
    const th = unwrapSingleBlock(at(n, 2));
    if (th == .array and is(tag(th), "stop")) return lim;
    return null;
}

fn isMandelZiUpdate(n: Json, zr: usize, zi: usize) ?usize {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "set")) return null;
    if (at(n, 1).integer != @as(i64, @intCast(zi))) return null;
    const rhs = at(n, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return null;
    const ci = localSlot(at(rhs, 2)) orelse return null;
    const mul = at(rhs, 1);
    if (mul != .array or mul.array.items.len != 3 or !is(tag(mul), "*")) return null;
    if (localSlot(at(mul, 2)) != zi) return null;
    const two_zr = at(mul, 1);
    if (two_zr != .array or two_zr.array.items.len != 3 or !is(tag(two_zr), "*")) return null;
    if (numLit(at(two_zr, 1)) == 2.0 and localSlot(at(two_zr, 2)) == zr) return ci;
    return null;
}

fn isMandelZrUpdate(n: Json, zr: usize, zr2: usize, zi2: usize, cr: usize) bool {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "set")) return false;
    if (at(n, 1).integer != @as(i64, @intCast(zr))) return false;
    const rhs = at(n, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return false;
    if (localSlot(at(rhs, 2)) != cr) return false;
    const sub = at(rhs, 1);
    return sub == .array and sub.array.items.len == 3 and is(tag(sub), "-") and
        localSlot(at(sub, 1)) == zr2 and localSlot(at(sub, 2)) == zi2;
}

fn isZeroInit(n: Json) ?usize {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "init")) return null;
    if ((numLit(at(n, 2)) orelse 1.0) == 0.0) return @intCast(at(n, 1).integer);
    return null;
}

pub fn tryEmitMandelLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const x_slot = localSlot(at(cond, 1)) orelse return false;
    const w_slot = localSlot(at(cond, 2)) orelse return false;
    if (x_slot == w_slot or !isStepIncSlot(update, x_slot)) return false;
    const cur = unwrapSingleBlock(body);
    if (cur != .array or cur.array.items.len != 7 or !is(tag(cur), "block")) return false;
    const s_cr = at(cur, 1);
    if (s_cr != .array or s_cr.array.items.len != 3 or !is(tag(s_cr), "init")) return false;
    const cr_slot: usize = @intCast(at(s_cr, 1).integer);
    const cr_expr = at(s_cr, 2);
    if (!isLinearInSlot(cr_expr, x_slot, w_slot)) return false;
    const zr = isZeroInit(at(cur, 2)) orelse return false;
    const zi = isZeroInit(at(cur, 3)) orelse return false;
    const it = isZeroInit(at(cur, 4)) orelse return false;
    const inner = at(cur, 5);
    if (inner != .array or inner.array.items.len != 3 or !is(tag(inner), "while")) return false;
    const ic = at(inner, 1);
    if (ic != .array or ic.array.items.len != 3 or !is(tag(ic), "<")) return false;
    if (localSlot(at(ic, 1)) != it) return false;
    const max_slot = localSlot(at(ic, 2)) orelse return false;
    const ib = unwrapSingleBlock(at(inner, 2));
    if (ib != .array or ib.array.items.len != 7 or !is(tag(ib), "block")) return false;
    const i_zr2 = at(ib, 1);
    const i_zi2 = at(ib, 2);
    if (!is(tag(i_zr2), "init") or !is(tag(i_zi2), "init")) return false;
    const zr2: usize = @intCast(at(i_zr2, 1).integer);
    const zi2: usize = @intCast(at(i_zi2, 1).integer);
    if (!isSlotMulSelf(at(i_zr2, 2), zr) or !isSlotMulSelf(at(i_zi2, 2), zi)) return false;
    const lim = isMandelEscapeIf(at(ib, 3), zr2, zi2) orelse return false;
    const ci_slot = isMandelZiUpdate(at(ib, 4), zr, zi) orelse return false;
    if (!isMandelZrUpdate(at(ib, 5), zr, zr2, zi2, cr_slot)) return false;
    if (!isStepIncSlot(at(ib, 6), it)) return false;
    const post = at(cur, 6);
    var acc_slot: usize = 0;
    var is_eq_count = false;
    if (post == .array and post.array.items.len == 3 and is(tag(post), "if")) {
        const pc = at(post, 1);
        if (pc != .array or pc.array.items.len != 3 or !is(tag(pc), "===")) return false;
        if (localSlot(at(pc, 1)) != it or localSlot(at(pc, 2)) != max_slot) return false;
        const pth = unwrapSingleBlock(at(post, 2));
        if (pth != .array or pth.array.items.len != 2 or !is(tag(pth), "discard")) return false;
        const stp = at(pth, 1);
        if (stp != .array or stp.array.items.len < 3 or !is(tag(stp), "stepLocal")) return false;
        if (!at(stp, 2).bool) return false;
        acc_slot = @intCast(at(stp, 1).integer);
        is_eq_count = true;
    } else if (post == .array and post.array.items.len == 3 and is(tag(post), "set")) {
        acc_slot = @intCast(at(post, 1).integer);
        const prhs = at(post, 2);
        if (prhs != .array or prhs.array.items.len != 3 or !is(tag(prhs), "+")) return false;
        if (localSlot(at(prhs, 1)) != acc_slot or localSlot(at(prhs, 2)) != it) return false;
    } else return false;
    if (!e.isNumSlot(acc_slot) or !e.isNumSlot(zr) or !e.isNumSlot(zi) or !e.isNumSlot(ci_slot)) return false;
    return mandel_emit.emitMandelBody(
        e,
        x_slot,
        w_slot,
        max_slot,
        ci_slot,
        acc_slot,
        cr_expr,
        lim,
        is_eq_count,
    );
}

pub const tryEmitFastAsciiCharScanLoop = mandel_emit.tryEmitFastAsciiCharScanLoop;

pub fn tryEmitPureWhile(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (try tryEmitExactDyadicAccLoop(e, cond, body, update)) return true;
    return tryEmitMandelLoop(e, cond, body, update);
}

pub fn tryEmitEmitterWhile(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (try tryEmitExactDyadicAccLoop(e, cond, body, update)) return true;
    if (try tryEmitMandelLoop(e, cond, body, update)) return true;
    if (try tryEmitFastAsciiCharScanLoop(e, cond, body, update)) return true;
    return @import("codegen-native-arr.zig").tryEmitI32ArrOuterLoop(e, cond, body, update);
}
