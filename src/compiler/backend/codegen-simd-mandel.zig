// Strict IEEE-754 SIMD Mandelbrot inner-loop vectorizer, exact dyadic
// accumulator unroller, ASCII charCodeAt scanner, and i32 array outer loop.
const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const native = @import("codegen-native.zig");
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
    return at(st, 1) == .integer and @as(usize, @intCast(at(st, 1).integer)) == s and at(st, 2) == .bool and at(st, 2).bool;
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
    return if (exp < -16 or exp > 16) null else exp;
}

const DyadicBound = struct { shift: u5, c1: f64, c0: f64, ok: bool };

fn analyzeDyadic(n: Json, idx: usize) DyadicBound {
    if (n != .array or n.array.items.len == 0) return .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (localSlot(n)) |s| {
        return if (s == idx) .{ .shift = 0, .c1 = 1.0, .c0 = 0.0, .ok = true } else .{ .shift = 0, .c1 = 0, .c0 = 0, .ok = false };
    }
    if (is(op, "num")) {
        if (intLit(n)) |v| return .{ .shift = 0, .c1 = 0.0, .c0 = @abs(@as(f64, @floatFromInt(v))), .ok = true };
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
            if (d >= 1 and d <= 65536) return .{ .shift = 0, .c1 = 0.0, .c0 = @floatFromInt(d - 1), .ok = true };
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
        return if (cur == null or cur.? == d) d else 0;
    }
    var out = cur;
    for (n.array.items[1..]) |ch| out = singleModDiv(ch, out);
    return out;
}

fn emitDyadicTerm(e: anytype, n: Json, idx: usize, id: usize, lane: ?u8) WriteError!void {
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (localSlot(n) == idx) return if (lane) |l| e.out.print("_vi{d}_{d}", .{ id, l }) else e.out.print("@as(f64, @floatFromInt(_dk{d}))", .{id});
    if (is(op, "num")) return if (lane != null) e.out.print("@as(@Vector(4, f64), @splat(@as(f64, @bitCast(@as(u64, {d})))))", .{@as(u64, @bitCast(numLit(n).?))}) else e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{@as(u64, @bitCast(numLit(n).?))});
    if (is(op, "%")) return if (lane) |l| e.out.print("_vr{d}_{d}", .{ id, l }) else e.out.print("@as(f64, @floatFromInt(@as(u32, @intCast(_dk{d})) % {d}))", .{ id, @as(u32, @intCast(intLit(args[1]).?)) });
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
    if (acc == idx or acc == lim or !e.isNumSlot(acc) or e.isI32Slot(acc) or e.isU32Slot(acc) or e.isBit32Slot(acc)) return false;
    const rhs = at(st, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+") or localSlot(at(rhs, 1)) != acc) return false;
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
    try e.out.print("if (_di{d} >= 0.0 and _dl{d} >= _di{d} and _dl{d} <= 2147483640.0 and @trunc(_di{d}) == _di{d} and @trunc(_dl{d}) == _dl{d} and @abs(n_{d}) * {d}.0 + (0.5 * {d}.0 * _dl{d} * _dl{d} + {d}.0 * _dn{d}) < 4503599627370496.0) {{\n", .{ id, id, id, id, id, id, id, id, acc, scale, db.c1, id, id, db.c0, id });
    try e.out.print("const _DV4 = @Vector(4, f64);\nvar _dk{d}: i32 = @intFromFloat(_di{d});\nconst _dlim{d}: i32 = @intFromFloat(_dl{d});\n", .{ id, id, id, id });
    try e.out.print("var _vi{d}_0: _DV4 = .{{ _di{d}, _di{d} + 1.0, _di{d} + 2.0, _di{d} + 3.0 }};\nvar _vi{d}_1: _DV4 = .{{ _di{d} + 4.0, _di{d} + 5.0, _di{d} + 6.0, _di{d} + 7.0 }};\nconst _vstep{d}: _DV4 = @splat(8.0);\nvar _vacc{d}_0: _DV4 = @splat(0.0);\nvar _vacc{d}_1: _DV4 = @splat(0.0);\n", .{ id, id, id, id, id, id, id, id, id, id, id, id, id });
    if (md) |d| try e.out.print("const _du{d}: u32 = @intCast(_dk{d});\nvar _vr{d}_0: _DV4 = .{{ @floatFromInt((_du{d} + 0) % {d}), @floatFromInt((_du{d} + 1) % {d}), @floatFromInt((_du{d} + 2) % {d}), @floatFromInt((_du{d} + 3) % {d}) }};\nvar _vr{d}_1: _DV4 = .{{ @floatFromInt((_du{d} + 4) % {d}), @floatFromInt((_du{d} + 5) % {d}), @floatFromInt((_du{d} + 6) % {d}), @floatFromInt((_du{d} + 7) % {d}) }};\nconst _vs{d}: _DV4 = @splat(@as(f64, @floatFromInt(8 % {d})));\nconst _vd{d}: _DV4 = @splat(@as(f64, @floatFromInt({d})));\n", .{ id, id, id, id, d, id, d, id, d, id, d, id, id, d, id, d, id, d, id, d, id, d, id, d });
    try e.out.print("while (_dk{d} + 8 <= _dlim{d}) : (_dk{d} += 8) {{\n_vacc{d}_0 += ", .{ id, id, id, id });
    try emitDyadicTerm(e, delta, idx, id, 0);
    try e.out.print(";\n_vacc{d}_1 += ", .{id});
    try emitDyadicTerm(e, delta, idx, id, 1);
    try e.out.print(";\n_vi{d}_0 += _vstep{d};\n_vi{d}_1 += _vstep{d};\n", .{ id, id, id, id });
    if (md != null) try e.out.print("const _vrn{d}_0 = _vr{d}_0 + _vs{d};\nconst _vrn{d}_1 = _vr{d}_1 + _vs{d};\n_vr{d}_0 = @select(f64, _vrn{d}_0 >= _vd{d}, _vrn{d}_0 - _vd{d}, _vrn{d}_0);\n_vr{d}_1 = @select(f64, _vrn{d}_1 >= _vd{d}, _vrn{d}_1 - _vd{d}, _vrn{d}_1);\n", .{ id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id, id });
    try e.out.print("}}\nconst _vacc{d} = _vacc{d}_0 + _vacc{d}_1;\nvar _dt{d}: f64 = (n_{d} + (_vacc{d}[0] + _vacc{d}[1])) + (_vacc{d}[2] + _vacc{d}[3]);\n", .{ id, id, id, id, acc, id, id, id, id });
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

fn emitLinearWithOffset(e: anytype, n: Json, x_slot: usize, x_name: S, lane: usize) WriteError!void {
    if (localSlot(n)) |s| {
        return if (s == x_slot) e.out.print("@as(f64, @floatFromInt({s} + {d}))", .{ x_name, lane }) else emitNumSlot(e, s);
    }
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{@as(u64, @bitCast(numLit(n).?))});
    try e.put("(");
    try emitLinearWithOffset(e, args[0], x_slot, x_name, lane);
    try e.out.print(" {s} ", .{op});
    try emitLinearWithOffset(e, args[1], x_slot, x_name, lane);
    try e.put(")");
}

fn isSlotMulSelf(n: Json, s: usize) bool {
    return n == .array and n.array.items.len == 3 and is(tag(n), "*") and localSlot(at(n, 1)) == s and localSlot(at(n, 2)) == s;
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
    return if (th == .array and is(tag(th), "stop")) lim else null;
}

fn isMandelZiUpdate(n: Json, zr: usize, zi: usize) ?usize {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "set") or at(n, 1).integer != @as(i64, @intCast(zi))) return null;
    const rhs = at(n, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+")) return null;
    const ci = localSlot(at(rhs, 2)) orelse return null;
    const mul = at(rhs, 1);
    if (mul != .array or mul.array.items.len != 3 or !is(tag(mul), "*") or localSlot(at(mul, 2)) != zi) return null;
    const two_zr = at(mul, 1);
    if (two_zr != .array or two_zr.array.items.len != 3 or !is(tag(two_zr), "*")) return null;
    return if (numLit(at(two_zr, 1)) == 2.0 and localSlot(at(two_zr, 2)) == zr) ci else null;
}

fn isMandelZrUpdate(n: Json, zr: usize, zr2: usize, zi2: usize, cr: usize) bool {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "set") or at(n, 1).integer != @as(i64, @intCast(zr))) return false;
    const rhs = at(n, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+") or localSlot(at(rhs, 2)) != cr) return false;
    const sub = at(rhs, 1);
    return sub == .array and sub.array.items.len == 3 and is(tag(sub), "-") and localSlot(at(sub, 1)) == zr2 and localSlot(at(sub, 2)) == zi2;
}

fn isZeroInit(n: Json) ?usize {
    if (n != .array or n.array.items.len != 3 or !is(tag(n), "init")) return null;
    return if ((numLit(at(n, 2)) orelse 1.0) == 0.0) @intCast(at(n, 1).integer) else null;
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
    if (ic != .array or ic.array.items.len != 3 or !is(tag(ic), "<") or localSlot(at(ic, 1)) != it) return false;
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
    if (!isMandelZrUpdate(at(ib, 5), zr, zr2, zi2, cr_slot) or !isStepIncSlot(at(ib, 6), it)) return false;
    const post = at(cur, 6);
    var acc_slot: usize = 0;
    var is_eq_count = false;
    if (post == .array and post.array.items.len == 3 and is(tag(post), "if")) {
        const pc = at(post, 1);
        if (pc != .array or pc.array.items.len != 3 or !is(tag(pc), "===") or localSlot(at(pc, 1)) != it or localSlot(at(pc, 2)) != max_slot) return false;
        const pth = unwrapSingleBlock(at(post, 2));
        if (pth != .array or pth.array.items.len != 2 or !is(tag(pth), "discard")) return false;
        const stp = at(pth, 1);
        if (stp != .array or stp.array.items.len < 3 or !is(tag(stp), "stepLocal") or !at(stp, 2).bool) return false;
        acc_slot = @intCast(at(stp, 1).integer);
        is_eq_count = true;
    } else if (post == .array and post.array.items.len == 3 and is(tag(post), "set")) {
        acc_slot = @intCast(at(post, 1).integer);
        const prhs = at(post, 2);
        if (prhs != .array or prhs.array.items.len != 3 or !is(tag(prhs), "+") or localSlot(at(prhs, 1)) != acc_slot or localSlot(at(prhs, 2)) != it) return false;
    } else return false;
    if (!e.isNumSlot(acc_slot) or !e.isNumSlot(zr) or !e.isNumSlot(zi) or !e.isNumSlot(ci_slot)) return false;
    return emitMandelBody(e, x_slot, w_slot, max_slot, ci_slot, acc_slot, cr_expr, lim, is_eq_count);
}

fn emitMandelBody(e: anytype, x_slot: usize, w_slot: usize, max_slot: usize, ci_slot: usize, acc_slot: usize, cr_expr: Json, lim: f64, is_eq_count: bool) WriteError!bool {
    e.serial += 1;
    const id = e.serial;
    var xbuf: [32]u8 = undefined;
    const xname = std.fmt.bufPrint(&xbuf, "_mx{d}", .{id}) catch unreachable;
    try e.out.print("const _mxf{d}: f64 = ", .{id});
    try emitNumSlot(e, x_slot);
    try e.out.print(";\nconst _mwf{d}: f64 = ", .{id});
    try emitNumSlot(e, w_slot);
    try e.out.print(";\nconst _mmf{d}: f64 = ", .{id});
    try emitNumSlot(e, max_slot);
    try e.out.print(";\nconst _mci{d}: f64 = ", .{id});
    try emitNumSlot(e, ci_slot);
    try e.out.print(";\nif (_mxf{d} >= 0.0 and _mwf{d} >= _mxf{d} and _mwf{d} <= 2147483640.0 and _mmf{d} >= 0.0 and _mmf{d} <= 2147483640.0 and @trunc(_mxf{d}) == _mxf{d} and @trunc(_mwf{d}) == _mwf{d} and @trunc(_mmf{d}) == _mmf{d}) {{\n", .{ id, id, id, id, id, id, id, id, id, id, id, id });
    try e.out.print("const _MV4 = @Vector(4, f64);\nconst _MVi = @Vector(4, i32);\nconst _MVb = @Vector(4, bool);\n", .{});
    try e.out.print("var _mx{d}: i32 = @intFromFloat(_mxf{d});\nconst _mw{d}: i32 = @intFromFloat(_mwf{d});\nconst _mm{d}: i32 = @intFromFloat(_mmf{d});\n", .{ id, id, id, id, id, id });
    try e.out.print("const _mlim{d}: _MV4 = @splat(@as(f64, @bitCast(@as(u64, {d}))));\n", .{ id, @as(u64, @bitCast(lim)) });
    try e.out.print("const _mtwo{d}: _MV4 = @splat(2.0);\nconst _mciv{d}: _MV4 = @splat(_mci{d});\nvar _macc{d}: i64 = 0;\n", .{ id, id, id, id });
    try e.out.print("while (_mx{d} + 4 <= _mw{d}) : (_mx{d} += 4) {{\nconst _mcr{d}: _MV4 = .{{ ", .{ id, id, id, id });
    inline for (0..4) |lane| {
        if (lane != 0) try e.put(", ");
        try emitLinearWithOffset(e, cr_expr, x_slot, xname, lane);
    }
    try e.out.print(" }};\nvar _mzr{d}: _MV4 = @splat(0.0);\nvar _mzi{d}: _MV4 = @splat(0.0);\nvar _mit{d}: _MVi = @splat(0);\nvar _mact{d}: _MVb = @splat(true);\nvar _mk{d}: i32 = 0;\n", .{ id, id, id, id, id });
    try e.out.print("while (_mk{d} < _mm{d}) : (_mk{d} += 1) {{\nconst _mzr2{d} = _mzr{d} * _mzr{d};\nconst _mzi2{d} = _mzi{d} * _mzi{d};\n", .{ id, id, id, id, id, id, id, id, id });
    try e.out.print("_mact{d} = @select(bool, _mact{d}, (_mzr2{d} + _mzi2{d}) <= _mlim{d}, @as(_MVb, @splat(false)));\nif (!@reduce(.Or, _mact{d})) break;\n", .{ id, id, id, id, id, id });
    try e.out.print("_mzi{d} = (_mtwo{d} * _mzr{d}) * _mzi{d} + _mciv{d};\n_mzr{d} = (_mzr2{d} - _mzi2{d}) + _mcr{d};\n_mit{d} += @select(i32, _mact{d}, @as(_MVi, @splat(1)), @as(_MVi, @splat(0)));\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, id });
    if (is_eq_count) try e.out.print("_macc{d} += @reduce(.Add, @select(i32, _mit{d} == @as(_MVi, @splat(_mm{d})), @as(_MVi, @splat(1)), @as(_MVi, @splat(0))));\n}}\n", .{ id, id, id }) else try e.out.print("_macc{d} += @reduce(.Add, _mit{d});\n}}\n", .{ id, id });
    try e.out.print("while (_mx{d} < _mw{d}) : (_mx{d} += 1) {{\nconst _scr{d}: f64 = ", .{ id, id, id, id });
    try emitLinearWithOffset(e, cr_expr, x_slot, xname, 0);
    try e.out.print(";\nvar _szr{d}: f64 = 0.0;\nvar _szi{d}: f64 = 0.0;\nvar _sit{d}: i32 = 0;\nwhile (_sit{d} < _mm{d}) : (_sit{d} += 1) {{\nconst _sz2 = _szr{d} * _szr{d};\nconst _si2 = _szi{d} * _szi{d};\nif (_sz2 + _si2 > @as(f64, @bitCast(@as(u64, {d})))) break;\n_szi{d} = (2.0 * _szr{d}) * _szi{d} + _mci{d};\n_szr{d} = (_sz2 - _si2) + _scr{d};\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, @as(u64, @bitCast(lim)), id, id, id, id, id, id });
    if (is_eq_count) try e.out.print("if (_sit{d} == _mm{d}) _macc{d} += 1;\n}}\n", .{ id, id, id }) else try e.out.print("_macc{d} += _sit{d};\n}}\n", .{ id, id });
    try e.out.print("n_{d} += @as(f64, @floatFromInt(_macc{d}));\n", .{ acc_slot, id });
    if (e.isI32Slot(x_slot)) {
        try e.out.print("i_{d} = _mw{d};\n", .{ x_slot, id });
    } else {
        try e.out.print("n_{d} = _mwf{d};\n", .{ x_slot, id });
    }
    try e.put("} else {\nwhile (true) {\nif (!(");
    try emitNumSlot(e, x_slot);
    try e.put(" < ");
    try emitNumSlot(e, w_slot);
    try e.out.print(")) break;\nconst _fcr{d}: f64 = ", .{id});
    try native.emitNumExpr(e, cr_expr, true);
    try e.out.print(";\nvar _fzr{d}: f64 = 0.0;\nvar _fzi{d}: f64 = 0.0;\nvar _fit{d}: f64 = 0.0;\nwhile (_fit{d} < _mmf{d}) : (_fit{d} += 1.0) {{\nconst _fz2 = _fzr{d} * _fzr{d};\nconst _fi2 = _fzi{d} * _fzi{d};\nif (_fz2 + _fi2 > @as(f64, @bitCast(@as(u64, {d})))) break;\n_fzi{d} = (2.0 * _fzr{d}) * _fzi{d} + _mci{d};\n_fzr{d} = (_fz2 - _fi2) + _fcr{d};\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, @as(u64, @bitCast(lim)), id, id, id, id, id, id });
    if (is_eq_count) try e.out.print("if (_fit{d} == _mmf{d}) n_{d} += 1.0;\n", .{ id, id, acc_slot }) else try e.out.print("n_{d} += _fit{d};\n", .{ acc_slot, id });
    if (e.isI32Slot(x_slot)) {
        try e.out.print("i_{d} += 1;\n}}\n}}\n", .{x_slot});
    } else {
        try e.out.print("n_{d} += 1.0;\n}}\n}}\n", .{x_slot});
    }
    return true;
}

fn isCharCodeCond(n: Json, c_slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op, const args = .{ tag(n), n.array.items[1..] };
    if (is(op, "lazy") and args.len == 3 and (is(args[0].string, "||") or is(args[0].string, "&&"))) {
        return isCharCodeCond(args[1], c_slot) and isCharCodeCond(args[2], c_slot);
    }
    if (args.len == 2 and (is(op, "===") or is(op, "==") or is(op, "!==") or is(op, "!=") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">="))) {
        return localSlot(args[0]) == c_slot and intLit(args[1]) != null;
    }
    return false;
}

fn emitCharCodeCond(e: anytype, n: Json, cname: S) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "lazy")) {
        try e.put("(");
        try emitCharCodeCond(e, args[1], cname);
        try e.put(if (is(args[0].string, "&&")) " and " else " or ");
        try emitCharCodeCond(e, args[2], cname);
        return e.put(")");
    }
    const zop: S = if (is(op, "===") or is(op, "==")) "==" else if (is(op, "!==") or is(op, "!=")) "!=" else op;
    try e.out.print("({s} {s} @as(i32, {d}))", .{ cname, zop, intLit(args[1]).? });
}

fn isCharCodeStmt(e: anytype, n: Json, c_slot: usize) bool {
    const s = unwrapSingleBlock(n);
    if (s != .array or s.array.items.len == 0) return false;
    const op, const args = .{ tag(s), s.array.items[1..] };
    if (is(op, "if")) return isCharCodeCond(args[0], c_slot) and isCharCodeStmt(e, args[1], c_slot) and (args.len == 2 or isCharCodeStmt(e, args[2], c_slot));
    if (is(op, "discard") and args.len == 1 and args[0] == .array and is(tag(args[0]), "stepLocal")) {
        const ts: usize = @intCast(at(args[0], 1).integer);
        return ts != c_slot and (e.isNumSlot(ts) or e.isI32Slot(ts));
    }
    if (is(op, "set") and args.len == 2 and args[0] == .integer) {
        const ts: usize = @intCast(args[0].integer);
        const rhs = args[1];
        if (ts == c_slot or !e.isU32Slot(ts) or rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), ">>>") or intLit(at(rhs, 2)) != 0) return false;
        const im = at(rhs, 1);
        if (im != .array or im.array.items.len != 4 or !is(tag(im), "math") or im.array.items[1] != .string or !is(im.array.items[1].string, "imul") or intLit(at(im, 3)) == null) return false;
        const xr = at(im, 2);
        return xr == .array and xr.array.items.len == 3 and is(tag(xr), "^") and localSlot(at(xr, 1)) == ts and localSlot(at(xr, 2)) == c_slot;
    }
    return false;
}

fn emitCharCodeStmt(e: anytype, n: Json, cname: S) WriteError!void {
    const s = unwrapSingleBlock(n);
    const op = tag(s);
    const args = s.array.items[1..];
    if (is(op, "if")) {
        try e.put("if (");
        try emitCharCodeCond(e, args[0], cname);
        try e.put(") {\n");
        try emitCharCodeStmt(e, args[1], cname);
        try e.put("}");
        if (args.len == 3) {
            try e.put(" else {\n");
            try emitCharCodeStmt(e, args[2], cname);
            try e.put("}");
        }
        return e.put("\n");
    }
    if (is(op, "discard")) {
        const st = args[0];
        const ts: usize = @intCast(at(st, 1).integer);
        const sign: S = if (at(st, 2).bool) "+" else "-";
        return if (e.isI32Slot(ts)) e.out.print("i_{d} {s}= 1;\n", .{ ts, sign }) else e.out.print("n_{d} {s}= 1.0;\n", .{ ts, sign });
    }
    const ts: usize = @intCast(args[0].integer);
    try e.out.print("u_{d} = @as(u32, @bitCast((@as(i32, @bitCast(u_{d})) ^ {s}) *% @as(i32, {d})));\n", .{ ts, ts, cname, @as(i32, @intCast(intLit(at(at(args[1], 1), 3)).?)) });
}

pub fn tryEmitFastAsciiCharScanLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const idx = localSlot(at(cond, 1)) orelse return false;
    if (!e.isI32Slot(idx) or !isStepIncSlot(update, idx)) return false;
    const len_n = at(cond, 2);
    if (len_n != .array or len_n.array.items.len != 3 or !is(tag(len_n), "get") or !is(tag(at(len_n, 2)), "str") or !is(at(at(len_n, 2), 1).string, "length")) return false;
    const s_slot = localSlot(at(len_n, 1)) orelse return false;
    if (!e.isStrSlot(s_slot)) return false;
    const blk = unwrapSingleBlock(body);
    if (blk != .array or blk.array.items.len != 3 or !is(tag(blk), "block")) return false;
    const ci = at(blk, 1);
    if (ci != .array or ci.array.items.len != 3 or !is(tag(ci), "init")) return false;
    const call = at(ci, 2);
    if (call != .array or call.array.items.len != 4 or !is(tag(call), "method") or at(call, 1) != .string or !is(at(call, 1).string, "charCodeAt") or localSlot(at(call, 2)) != s_slot or localSlot(at(call, 3)) != idx) return false;
    if (!isCharCodeStmt(e, at(blk, 2), @intCast(at(ci, 1).integer))) return false;
    e.serial += 1;
    const id = e.serial;
    var cbuf: [32]u8 = undefined;
    const cname = std.fmt.bufPrint(&cbuf, "_cb{d}", .{id}) catch unreachable;
    try e.out.print("if (!sm_{d}.valid) sm_{d}.fill(vars[{d}]);\nif (sm_{d}.fast_ascii and i_{d} >= 0) {{\nconst _csb{d} = sm_{d}.bytes;\nconst _csl{d}: i32 = @intCast(_csb{d}.len);\n", .{ s_slot, s_slot, s_slot, s_slot, idx, id, s_slot, id, id });
    try e.out.print("while (i_{d} < _csl{d}) : (i_{d} += 1) {{\nconst {s}: i32 = _csb{d}[@as(usize, @intCast(i_{d}))];\n", .{ idx, id, idx, cname, id, idx });
    try emitCharCodeStmt(e, at(blk, 2), cname);
    try e.put("}\n} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}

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
