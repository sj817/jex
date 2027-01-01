// Loop boxed accumulator promotion to XMM f64 shadow registers.
const std = @import("std");
const helpers = @import("codegen-xmm-acc-helpers.zig");
const add = @import("codegen-xmm-acc-add.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

const isDisqualifyingOp = helpers.isDisqualifyingOp;
const isAccLocal = helpers.isAccLocal;
const canEmitAccumAdd = add.canEmitAccumAdd;

pub const emitMethodBorrowedIC = helpers.emitMethodBorrowedIC;
pub const emitMethodBorrowedICRet = helpers.emitMethodBorrowedICRet;
pub const emitExpandedMethodBorrowedIC = helpers.emitExpandedMethodBorrowedIC;
pub const emitNotExpr = helpers.emitNotExpr;
pub const ModHoist = helpers.ModHoist;
pub const saveHoist = helpers.saveHoist;
pub const restoreHoist = helpers.restoreHoist;
pub const activeHoist = helpers.activeHoist;
pub const setHoist = helpers.setHoist;
pub const findModHoist = helpers.findModHoist;
pub const emitModHoistPrologue = helpers.emitModHoistPrologue;
pub const emitModHoistAdvance = helpers.emitModHoistAdvance;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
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

fn scanNode(
    e: anytype,
    n: Json,
    found: *[64]bool,
    bad: *[64]bool,
    promo: *[64]bool,
    allow_acc: bool,
) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const op = tag(n);
    const args = n.array.items[1..];
    if (isDisqualifyingOp(op)) return false;
    if (allow_acc and is(op, "set") and args.len == 2 and args[0] == .integer) {
        const s: usize = @intCast(args[0].integer);
        const rhs = args[1];
        if (rhs == .array and rhs.array.items.len == 3 and is(tag(rhs), "+")) {
            const lhs = at(rhs, 1);
            const add_rhs = at(rhs, 2);
            if (isAccLocal(lhs, s) and s < 64 and !e.isNumSlot(s) and !e.isBoolSlot(s) and
                !e.isNumArrSlot(s) and !e.isStrSlot(s) and !e.isPrimSlot(s))
            {
                found[s] = true;
                if (canEmitAccumAdd(e, s, add_rhs, 0)) promo[s] = true;
                return scanNode(e, add_rhs, found, bad, promo, false);
            }
        }
        if (s < 64) bad[s] = true;
        return scanNode(e, rhs, found, bad, promo, false);
    }
    const is_loc = is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal");
    if (is_loc and args.len >= 1 and args[0] == .integer) {
        if (@as(usize, @intCast(args[0].integer)) < 64) bad[@intCast(args[0].integer)] = true;
    }
    for (args) |ch| {
        if (ch == .array and !scanNode(e, ch, found, bad, promo, allow_acc)) return false;
    }
    return true;
}

pub fn findLoopBoxedAccum(e: anytype, cond: Json, body: Json, step: ?Json) ?usize {
    if (active_slot != null or e.async_mode or e.has_accessors) return null;
    if (e.has_proxy or e.has_bigint or e.has_symbol) return null;
    var found: [64]bool = @splat(false);
    var bad: [64]bool = @splat(false);
    var promo: [64]bool = @splat(false);
    if (!scanNode(e, cond, &found, &bad, &promo, false)) return null;
    if (!scanNode(e, body, &found, &bad, &promo, true)) return null;
    if (step) |st| {
        if (!scanNode(e, st, &found, &bad, &promo, false)) return null;
    }
    for (0..64) |s| {
        if (found[s] and !bad[s] and promo[s]) return s;
    }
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

pub fn tryEmitAccumAdd(e: anytype, acc: usize, add_rhs: Json) WriteError!bool {
    return add.tryEmitAccumAdd(e, acc, add_rhs, isActive(acc));
}
