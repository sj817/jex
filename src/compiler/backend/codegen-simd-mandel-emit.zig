// Mandelbrot body emission and ASCII charCodeAt scanner loop emission.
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
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return null;
    if (at(n, 1) != .integer) return null;
    return @intCast(at(n, 1).integer);
}

fn numLit(n: Json) ?f64 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string => |sv| std.fmt.parseFloat(f64, sv) catch null,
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
    if (e.isU32Slot(s) or e.isBit32Slot(s)) {
        return e.out.print("@as(f64, @floatFromInt(u_{d}))", .{s});
    }
    return e.out.print("n_{d}", .{s});
}

fn emitLinearWithOffset(e: anytype, n: Json, x_slot: usize, x_name: S, lane: usize) WriteError!void {
    if (localSlot(n)) |s| {
        if (s == x_slot) {
            return e.out.print("@as(f64, @floatFromInt({s} + {d}))", .{ x_name, lane });
        }
        return emitNumSlot(e, s);
    }
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) {
        const bits: u64 = @bitCast(numLit(n).?);
        return e.out.print("@as(f64, @bitCast(@as(u64, {d})))", .{bits});
    }
    try e.put("(");
    try emitLinearWithOffset(e, args[0], x_slot, x_name, lane);
    try e.out.print(" {s} ", .{op});
    try emitLinearWithOffset(e, args[1], x_slot, x_name, lane);
    try e.put(")");
}

pub fn emitMandelBody(
    e: anytype,
    x_slot: usize,
    w_slot: usize,
    max_slot: usize,
    ci_slot: usize,
    acc_slot: usize,
    cr_expr: Json,
    lim: f64,
    is_eq_count: bool,
) WriteError!bool {
    e.serial += 1;
    const id = e.serial;
    var xbuf: [32]u8 = undefined;
    const xname = std.fmt.bufPrint(&xbuf, "_mx{d}", .{id}) catch unreachable;
    const lim_bits: u64 = @bitCast(lim);
    try e.out.print("const _mxf{d}: f64 = ", .{id});
    try emitNumSlot(e, x_slot);
    try e.out.print(";\nconst _mwf{d}: f64 = ", .{id});
    try emitNumSlot(e, w_slot);
    try e.out.print(";\nconst _mmf{d}: f64 = ", .{id});
    try emitNumSlot(e, max_slot);
    try e.out.print(";\nconst _mci{d}: f64 = ", .{id});
    try emitNumSlot(e, ci_slot);
    try e.out.print(
        ";\nif (_mxf{d} >= 0.0 and _mwf{d} >= _mxf{d} and _mwf{d} <= 2147483640.0 " ++
            "and _mmf{d} >= 0.0 and _mmf{d} <= 2147483640.0 " ++
            "and @trunc(_mxf{d}) == _mxf{d} and @trunc(_mwf{d}) == _mwf{d} " ++
            "and @trunc(_mmf{d}) == _mmf{d}) {{\n",
        .{ id, id, id, id, id, id, id, id, id, id, id, id },
    );

    try e.put("const _MV4 = @Vector(4, f64);\n");
    try e.put("const _MVi = @Vector(4, i32);\nconst _MVb = @Vector(4, bool);\n");
    try e.out.print(
        "var _mx{d}: i32 = @intFromFloat(_mxf{d});\n" ++
            "const _mw{d}: i32 = @intFromFloat(_mwf{d});\n" ++
            "const _mm{d}: i32 = @intFromFloat(_mmf{d});\n",
        .{ id, id, id, id, id, id },
    );
    try e.out.print(
        "const _mlim{d}: _MV4 = @splat(@as(f64, @bitCast(@as(u64, {d}))));\n",
        .{ id, lim_bits },
    );
    try e.out.print(
        "const _mtwo{d}: _MV4 = @splat(2.0);\n" ++
            "const _mciv{d}: _MV4 = @splat(_mci{d});\nvar _macc{d}: i64 = 0;\n",
        .{ id, id, id, id },
    );

    try e.out.print(
        "while (_mx{d} + 4 <= _mw{d}) : (_mx{d} += 4) {{\nconst _mcr{d}: _MV4 = .{{ ",
        .{ id, id, id, id },
    );
    inline for (0..4) |lane| {
        if (lane != 0) try e.put(", ");
        try emitLinearWithOffset(e, cr_expr, x_slot, xname, lane);
    }
    try e.out.print(
        " }};\nvar _mzr{d}: _MV4 = @splat(0.0);\nvar _mzi{d}: _MV4 = @splat(0.0);\n" ++
            "var _mit{d}: _MVi = @splat(0);\nvar _mact{d}: _MVb = @splat(true);\n" ++
            "var _mk{d}: i32 = 0;\n",
        .{ id, id, id, id, id },
    );
    try e.out.print(
        "while (_mk{d} < _mm{d}) : (_mk{d} += 1) {{\n" ++
            "const _mzr2{d} = _mzr{d} * _mzr{d};\nconst _mzi2{d} = _mzi{d} * _mzi{d};\n",
        .{ id, id, id, id, id, id, id, id, id },
    );
    try e.out.print(
        "_mact{d} = @select(bool, _mact{d}, (_mzr2{d} + _mzi2{d}) <= _mlim{d}, " ++
            "@as(_MVb, @splat(false)));\nif (!@reduce(.Or, _mact{d})) break;\n",
        .{ id, id, id, id, id, id },
    );
    try e.out.print(
        "_mzi{d} = (_mtwo{d} * _mzr{d}) * _mzi{d} + _mciv{d};\n" ++
            "_mzr{d} = (_mzr2{d} - _mzi2{d}) + _mcr{d};\n" ++
            "_mit{d} += @select(i32, _mact{d}, @as(_MVi, @splat(1)), @as(_MVi, @splat(0)));\n}}\n",
        .{ id, id, id, id, id, id, id, id, id, id, id },
    );

    if (is_eq_count) {
        try e.out.print(
            "_macc{d} += @reduce(.Add, @select(i32, _mit{d} == @as(_MVi, @splat(_mm{d})), " ++
                "@as(_MVi, @splat(1)), @as(_MVi, @splat(0))));\n}}\n",
            .{ id, id, id },
        );
    } else {
        try e.out.print("_macc{d} += @reduce(.Add, _mit{d});\n}}\n", .{ id, id });
    }

    try e.out.print("while (_mx{d} < _mw{d}) : (_mx{d} += 1) {{\nconst _scr{d}: f64 = ", .{ id, id, id, id });
    try emitLinearWithOffset(e, cr_expr, x_slot, xname, 0);
    try e.out.print(
        ";\nvar _szr{d}: f64 = 0.0;\nvar _szi{d}: f64 = 0.0;\nvar _sit{d}: i32 = 0;\n" ++
            "while (_sit{d} < _mm{d}) : (_sit{d} += 1) {{\n" ++
            "const _sz2 = _szr{d} * _szr{d};\nconst _si2 = _szi{d} * _szi{d};\n" ++
            "if (_sz2 + _si2 > @as(f64, @bitCast(@as(u64, {d})))) break;\n" ++
            "_szi{d} = (2.0 * _szr{d}) * _szi{d} + _mci{d};\n" ++
            "_szr{d} = (_sz2 - _si2) + _scr{d};\n}}\n",
        .{ id, id, id, id, id, id, id, id, id, id, lim_bits, id, id, id, id, id, id },
    );
    if (is_eq_count) {
        try e.out.print("if (_sit{d} == _mm{d}) _macc{d} += 1;\n}}\n", .{ id, id, id });
    } else {
        try e.out.print("_macc{d} += _sit{d};\n}}\n", .{ id, id });
    }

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
    try e.out.print(
        ";\nvar _fzr{d}: f64 = 0.0;\nvar _fzi{d}: f64 = 0.0;\nvar _fit{d}: f64 = 0.0;\n" ++
            "while (_fit{d} < _mmf{d}) : (_fit{d} += 1.0) {{\n" ++
            "const _fz2 = _fzr{d} * _fzr{d};\nconst _fi2 = _fzi{d} * _fzi{d};\n" ++
            "if (_fz2 + _fi2 > @as(f64, @bitCast(@as(u64, {d})))) break;\n" ++
            "_fzi{d} = (2.0 * _fzr{d}) * _fzi{d} + _mci{d};\n" ++
            "_fzr{d} = (_fz2 - _fi2) + _fcr{d};\n}}\n",
        .{ id, id, id, id, id, id, id, id, id, id, lim_bits, id, id, id, id, id, id },
    );

    if (is_eq_count) {
        try e.out.print("if (_fit{d} == _mmf{d}) n_{d} += 1.0;\n", .{ id, id, acc_slot });
    } else {
        try e.out.print("n_{d} += _fit{d};\n", .{ acc_slot, id });
    }
    if (e.isI32Slot(x_slot)) {
        try e.out.print("i_{d} += 1;\n}}\n}}\n", .{x_slot});
    } else {
        try e.out.print("n_{d} += 1.0;\n}}\n}}\n", .{x_slot});
    }
    return true;
}

fn isCharCodeCond(n: Json, c_slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "lazy") and args.len == 3 and
        (is(args[0].string, "||") or is(args[0].string, "&&")))
    {
        return isCharCodeCond(args[1], c_slot) and isCharCodeCond(args[2], c_slot);
    }
    const cmp_ops: []const S = &.{ "===", "==", "!==", "!=", "<", "<=", ">", ">=" };
    if (args.len == 2) {
        for (cmp_ops) |co| {
            if (is(op, co)) return localSlot(args[0]) == c_slot and intLit(args[1]) != null;
        }
    }
    return false;
}

fn emitCharCodeCond(e: anytype, n: Json, cname: S) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "lazy")) {
        try e.put("(");
        try emitCharCodeCond(e, args[1], cname);
        const join: S = if (is(args[0].string, "&&")) " and " else " or ";
        try e.put(join);
        try emitCharCodeCond(e, args[2], cname);
        return e.put(")");
    }
    const zop: S = if (is(op, "===") or is(op, "=="))
        "=="
    else if (is(op, "!==") or is(op, "!="))
        "!="
    else
        op;
    try e.out.print("({s} {s} @as(i32, {d}))", .{ cname, zop, intLit(args[1]).? });
}

fn isCharCodeStmt(e: anytype, n: Json, c_slot: usize) bool {
    const s = unwrapSingleBlock(n);
    if (s != .array or s.array.items.len == 0) return false;
    const op = tag(s);
    const args = s.array.items[1..];
    if (is(op, "if")) {
        const has_else = args.len == 2 or isCharCodeStmt(e, args[2], c_slot);
        return isCharCodeCond(args[0], c_slot) and isCharCodeStmt(e, args[1], c_slot) and has_else;
    }

    if (is(op, "discard") and args.len == 1 and args[0] == .array and is(tag(args[0]), "stepLocal")) {
        const ts: usize = @intCast(at(args[0], 1).integer);
        return ts != c_slot and (e.isNumSlot(ts) or e.isI32Slot(ts));
    }

    if (is(op, "set") and args.len == 2 and args[0] == .integer) {
        const ts: usize = @intCast(args[0].integer);
        const rhs = args[1];
        if (ts == c_slot or !e.isU32Slot(ts)) return false;
        if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), ">>>")) return false;
        if (intLit(at(rhs, 2)) != 0) return false;
        const im = at(rhs, 1);
        if (im != .array or im.array.items.len != 4 or !is(tag(im), "math")) return false;
        if (im.array.items[1] != .string or !is(im.array.items[1].string, "imul")) return false;
        if (intLit(at(im, 3)) == null) return false;
        const xr = at(im, 2);
        return xr == .array and xr.array.items.len == 3 and is(tag(xr), "^") and
            localSlot(at(xr, 1)) == ts and localSlot(at(xr, 2)) == c_slot;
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
        if (e.isI32Slot(ts)) {
            return e.out.print("i_{d} {s}= 1;\n", .{ ts, sign });
        }
        return e.out.print("n_{d} {s}= 1.0;\n", .{ ts, sign });
    }
    const ts: usize = @intCast(args[0].integer);
    const mul_k: i32 = @intCast(intLit(at(at(args[1], 1), 3)).?);
    try e.out.print(
        "u_{d} = @as(u32, @bitCast((@as(i32, @bitCast(u_{d})) ^ {s}) *% @as(i32, {d})));\n",
        .{ ts, ts, cname, mul_k },
    );
}

pub fn tryEmitFastAsciiCharScanLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) {
        return false;
    }
    const idx = localSlot(at(cond, 1)) orelse return false;
    if (!e.isI32Slot(idx) or !isStepIncSlot(update, idx)) return false;
    const len_n = at(cond, 2);
    if (len_n != .array or len_n.array.items.len != 3 or !is(tag(len_n), "get")) return false;
    if (!is(tag(at(len_n, 2)), "str") or !is(at(at(len_n, 2), 1).string, "length")) return false;
    const s_slot = localSlot(at(len_n, 1)) orelse return false;
    if (!e.isStrSlot(s_slot)) return false;
    const blk = unwrapSingleBlock(body);
    if (blk != .array or blk.array.items.len != 3 or !is(tag(blk), "block")) return false;
    const ci = at(blk, 1);
    if (ci != .array or ci.array.items.len != 3 or !is(tag(ci), "init")) return false;
    const call = at(ci, 2);
    if (call != .array or call.array.items.len != 4 or !is(tag(call), "method")) return false;
    if (at(call, 1) != .string or !is(at(call, 1).string, "charCodeAt")) return false;
    if (localSlot(at(call, 2)) != s_slot or localSlot(at(call, 3)) != idx) return false;
    if (!isCharCodeStmt(e, at(blk, 2), @intCast(at(ci, 1).integer))) return false;
    e.serial += 1;
    const id = e.serial;
    var cbuf: [32]u8 = undefined;
    const cname = std.fmt.bufPrint(&cbuf, "_cb{d}", .{id}) catch unreachable;
    try e.out.print(
        "if (!sm_{d}.valid) sm_{d}.fill(vars[{d}]);\n" ++
            "if (sm_{d}.fast_ascii and i_{d} >= 0) {{\n" ++
            "const _csb{d} = sm_{d}.bytes;\nconst _csl{d}: i32 = @intCast(_csb{d}.len);\n",
        .{ s_slot, s_slot, s_slot, s_slot, idx, id, s_slot, id, id },
    );
    try e.out.print(
        "while (i_{d} < _csl{d}) : (i_{d} += 1) {{\n" ++
            "const {s}: i32 = _csb{d}[@as(usize, @intCast(i_{d}))];\n",
        .{ idx, id, idx, cname, id, idx },
    );
    try emitCharCodeStmt(e, at(blk, 2), cname);
    try e.put("}\n} else {\nwhile (true) {\nif (!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}
