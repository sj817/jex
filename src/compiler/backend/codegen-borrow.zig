// Object literal shaping, propEqStrLitIC, dead typeof, array borrow, and shape hoisting.
const std = @import("std");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops = @import("codegen-ops.zig");
const aot_re = @import("codegen-aot-re.zig");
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

fn isLocal(n: Json) ?usize {
    if (n == .array and n.array.items.len == 2 and is(tag(n), "local")) {
        return @intCast(at(n, 1).integer);
    }

    return null;
}

pub fn tryEmitPropEqStrLit(
    e: anytype,
    op: S,
    args: []const Json,
    id: usize,
    wrap_bool: bool,
) WriteError!bool {
    if ((!is(op, "===") and !is(op, "!==")) or args.len != 2) return false;

    if (isStrLit(args[0]) == isStrLit(args[1])) return false;

    const is_neg, const get_node, const lit = .{
        is(op, "!=="),

        if (isStrLit(args[1])) args[0] else args[1],
        (if (isStrLit(args[1])) at(args[1], 1) else at(args[0], 1)).string,
    };

    if (get_node != .array or get_node.array.items.len != 3 or !is(tag(get_node), "get")) return false;

    const base, const key_node = .{ at(get_node, 1), at(get_node, 2) };
    if (!isStrLit(key_node)) return false;

    const key = at(key_node, 1).string;
    if (is(key, "length") or !ops.isBorrowableGetBase(e, base, key_node)) return false;

    const ic = e.nextIC("prop_ic_count");
    if (wrap_bool) try e.put("boolean(");

    if (is_neg) try e.put("(!");
    try e.put("(Collection.propEqStrLitFast(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(lit);
    try e.out.print("\", &prop_ics[{d}]) orelse ", .{ic});
    try emitPropEqFallback(e, base, key, lit, ic, id);
    try e.put(")");
    const close_s: S = if (is_neg and wrap_bool)
        "))"
    else if (is_neg or wrap_bool)
        ")"
    else
        "";
    try e.put(close_s);
    return true;
}

fn emitPropEqFallback(e: anytype, base: Json, key: S, lit: S, ic: usize, id: usize) WriteError!void {
    const em = @import("codegen-emitter.zig");
    try e.out.print("peq{d}: {{ @branchHint(.unlikely); const _pv{d} = ", .{ id, id });
    try em.emitCheckedPrefix(e);
    try e.put("Collection.getStrBorrowedIC(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}])", .{ic});
    try em.emitCheckedSuffix(e);
    try e.out.print("; defer _pv{d}.drop(); break :peq{d} V.same(_pv{d}, strLit(\"", .{ id, id, id });
    try e.escaped(lit);
    try e.put("\")); }");
}

fn collectDeadTypeofCandidates(
    stmts: []const Json,
    init_cnt: *[64]u16,
    is_typeof: *[64]bool,
    src_slot: *[64]?usize,
) void {
    for (stmts) |n| {
        if (n != .array or n.array.items.len == 0) continue;
        const op = tag(n);
        const args = n.array.items[1..];
        if (is(op, "init") and args.len == 2) {
            const s: usize = @intCast(args[0].integer);
            if (s < 64) {
                init_cnt[s] +|= 1;
                if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                    const src = isLocal(at(args[1], 1)) orelse continue;
                    if (src != s) {
                        is_typeof[s] = true;
                        src_slot[s] = src;
                    }
                }
            }
            continue;
        }
        if ((is(op, "set") or is(op, "stepLocal")) and args.len >= 1) {
            const s: usize = @intCast(args[0].integer);
            if (s < 64) init_cnt[s] = 2;
        }
        if (is(op, "block")) {
            collectDeadTypeofCandidates(args, init_cnt, is_typeof, src_slot);
            continue;
        }
        for (args) |ch| if (ch == .array and ch.array.items.len > 0) collectDeadTypeofCandidates(
            &.{ch},
            init_cnt,
            is_typeof,
            src_slot,
        );
    }
}

fn checkDeadTypeofUses(n: Json, bad: *u64, parent_is_eq_str: bool) void {
    if (n != .array or n.array.items.len == 0) return;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (s < 64 and !parent_is_eq_str) bad.* |= (@as(u64, 1) << @intCast(s));
        return;
    }
    if (is(op, "init") and args.len == 2) return checkDeadTypeofUses(args[1], bad, false);
    if ((is(op, "===") or is(op, "!==")) and args.len == 2) {
        checkDeadTypeofUses(args[0], bad, isStrLit(args[1]));
        checkDeadTypeofUses(args[1], bad, isStrLit(args[0]));
        return;
    }
    for (args) |ch| if (ch == .array) checkDeadTypeofUses(ch, bad, false);
}

pub fn analyzeDeadTypeofSlots(body: []const Json) u64 {
    var init_cnt: [64]u16 = @splat(0);
    var is_typeof: [64]bool = @splat(false);
    var src_slot: [64]?usize = @splat(null);
    collectDeadTypeofCandidates(body, &init_cnt, &is_typeof, &src_slot);
    var bad: u64 = 0;
    for (body) |s| checkDeadTypeofUses(s, &bad, false);
    var mask: u64 = 0;
    for (0..64) |s| {
        const bit = @as(u64, 1) << @intCast(s);
        if (init_cnt[s] == 1 and is_typeof[s] and src_slot[s] != null and (bad & bit) == 0) {
            mask |= bit;
        }
    }
    return mask;
}

fn nodeMutatesSlotOrContainer(n: Json, slot: usize, c_is_global: bool, c_slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1) {
        const target = @as(usize, @intCast(args[0].integer));
        if (target == slot or (!c_is_global and target == c_slot)) return true;
    }
    if ((is(op, "globalInit") or is(op, "globalSet") or is(op, "stepGlobal")) and
        args.len >= 1 and c_is_global and @as(usize, @intCast(args[0].integer)) == c_slot) return true;
    if (is(op, "write") and args.len >= 1) {
        if (!c_is_global) {
            if (isLocal(args[0]) == c_slot) return true;
        } else if (args[0] == .array and args[0].array.items.len == 2 and
            is(tag(args[0]), "global") and @as(usize, @intCast(at(args[0], 1).integer)) == c_slot)
        {
            return true;
        }
    }
    if (is(op, "call") or is(op, "invoke") or is(op, "method") or is(op, "builtin") or
        is(op, "callPriv") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn") or
        is(op, "throw") or is(op, "try") or is(op, "tryDispose") or is(op, "delete")) return true;
    for (args) |ch| {
        if (ch == .array and nodeMutatesSlotOrContainer(ch, slot, c_is_global, c_slot)) return true;
    }
    return false;
}

fn nodeEscapesSlot(n: Json, slot: usize, safe_ctx: bool) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) return @as(usize, @intCast(args[0].integer)) == slot and !safe_ctx;
    if (is(op, "typeof") and args.len == 1) return nodeEscapesSlot(args[0], slot, true);
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and
        args.len == 2) return nodeEscapesSlot(
        args[0],
        slot,
        true,
    ) or nodeEscapesSlot(args[1], slot, true);
    if (is(op, "get") and args.len == 2) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(
        args[1],
        slot,
        false,
    );
    if (is(op, "write") and args.len == 3) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(
        args[1],
        slot,
        false,
    ) or nodeEscapesSlot(args[2], slot, false);
    if ((is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>") or
        is(op, ">>>") or is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/") or
        is(op, "%") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) and
        args.len == 2) return nodeEscapesSlot(
        args[0],
        slot,
        true,
    ) or nodeEscapesSlot(args[1], slot, true);
    if ((is(op, "neg") or is(op, "pos") or is(op, "~") or is(op, "!")) and
        args.len == 1) return nodeEscapesSlot(
        args[0],
        slot,
        true,
    );
    for (args) |ch| if (ch == .array and nodeEscapesSlot(ch, slot, false)) return true;
    return false;
}

pub fn canBorrowArrElemInit(e: anytype, stmts: []const Json, idx: usize) bool {
    if (e.async_mode or e.entry_chunk_mode or e.has_proxy or e.has_accessors) return false;
    const st = stmts[idx];
    if (st != .array or st.array.items.len != 3 or !is(tag(st), "init")) return false;
    const slot: usize = @intCast(at(st, 1).integer);
    if (slot >= 64 or e.isNumSlot(slot) or e.isBoolSlot(slot) or
        e.isPrimSlot(slot) or e.isNumArrSlot(slot)) return false;
    const rhs = at(st, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "get")) return false;
    const container, const key = .{ at(rhs, 1), at(rhs, 2) };
    if (container != .array or container.array.items.len != 2) return false;
    const ct = tag(container);
    const c_is_global = is(ct, "global");
    if (!c_is_global and !is(ct, "local")) return false;
    const c_slot: usize = @intCast(at(container, 1).integer);
    if (!c_is_global and (c_slot == slot or e.isNumSlot(c_slot) or
        e.isBoolSlot(c_slot) or e.isNumArrSlot(c_slot))) return false;
    if (!native.isProvablyNum(e, key) and !(key == .array and is(tag(key), "num"))) return false;

    for (stmts[idx + 1 ..]) |rest| {
        if (nodeMutatesSlotOrContainer(rest, slot, c_is_global, c_slot) or
            nodeEscapesSlot(rest, slot, false)) return false;
    }
    return true;
}

pub fn tryEmitHoistBorrowTail(e: anytype, tail: []const Json, pure_break: bool) WriteError!bool {
    const mh = @import("codegen-xmm-acc.zig").activeHoist() orelse return false;
    const rhs = at(tail[0], 2);
    const key = at(rhs, 2);
    if (mh.slot != @as(usize, @intCast(at(tail[0], 1).integer)) or
        isLocal(at(rhs, 1)) != mh.arr or key != .array or key.array.items.len != 3 or
        !is(tag(key), "%") or isLocal(at(key, 1)) != mh.idx or at(key, 2) != .array or
        !is(tag(at(key, 2)), "num") or at(at(key, 2), 1) != .integer or
        at(at(key, 2), 1).integer != mh.k) return false;
    const sv = e.typeof_slots;
    try e.out.print(
        "if (_hcol{d}) |_hc{d}| {{\nconst _hv{d}: V = _hc{d}.items[_hidx{d}];\nvars[{d}] = _hv{d};\n",
        .{ mh.id, mh.id, mh.id, mh.id, mh.id, mh.slot, mh.id },
    );
    e.invalidateTypeofSlot(mh.slot);
    const em = @import("codegen-emitter.zig");
    for (tail[1..]) |s| {
        if (!try tryEmitPairedPropEqAdd(e, s)) {
            if (pure_break) try em.emitPureBreakBody(e, s) else try e.emit(s);
        }
    }
    if (mh.is_num) {
        try e.out.print(
            "}} else {{\n@branchHint(.unlikely);\n" ++
                "vars[{d}] = Collection.getNumBorrowed(vars[{d}], @rem(n_{d}, {d}.0),);\n" ++
                "defer vars[{d}].drop();\n",
            .{ mh.slot, mh.arr, mh.idx, mh.k, mh.slot },
        );
    } else {
        try e.out.print(
            "}} else {{\n@branchHint(.unlikely);\n" ++
                "vars[{d}] = Collection.getNumBorrowed(vars[{d}], @floatFromInt(@rem(i_{d}, {d})),);\n" ++
                "defer vars[{d}].drop();\n",
            .{ mh.slot, mh.arr, mh.idx, mh.k, mh.slot },
        );
    }
    e.typeof_slots = sv;
    e.invalidateTypeofSlot(mh.slot);
    for (tail[1..]) |s| {
        if (pure_break) try em.emitPureBreakBody(e, s) else try e.emit(s);
    }
    try e.put("}\n");
    return true;
}

pub fn emitBorrowArrElemInit(e: anytype, st: Json, id: usize) WriteError!void {
    const slot: usize, const rhs = .{ @intCast(at(st, 1).integer), at(st, 2) };
    const container, const key = .{ at(rhs, 1), at(rhs, 2) };

    try e.out.print(
        "var _bo{d}: bool = false;\nvars[{d}] = brw{d}: {{\nconst _bc{d} = ",
        .{ slot, slot, id, id },
    );
    try e.emitBorrowed(container);
    const mod_k: ?struct { s: usize, d: i64 } = blk: {
        if (key != .array or key.array.items.len != 3 or !is(tag(key), "%")) break :blk null;
        const il = isLocal(at(key, 1)) orelse break :blk null;
        if (!e.isI32Slot(il) or at(key, 2) != .array or at(key, 2).array.items.len != 2 or
            !is(tag(at(key, 2)), "num") or at(at(key, 2), 1) != .integer) break :blk null;
        const dv = at(at(key, 2), 1).integer;
        if (dv < 1 or dv > 2147483647) break :blk null;
        break :blk .{
            .s = il,
            .d = at(at(key, 2), 1).integer,
        };
    };
    if (mod_k) |mk| {
        try e.out.print(
            ";\nif (i_{d} >= 0 and _bc{d}.isCol()) {{ const _col{d} = _bc{d}.asCol(); " ++
                "if (_col{d}.kind == .array) {{ " ++
                "const _ui{d}: usize = @intCast(@rem(@as(u32, @intCast(i_{d})), {d},)); " ++
                "if (_ui{d} < _col{d}.items.len) break :brw{d} _col{d}.items[_ui{d}]; }} }}\n" ++
                "const _bi{d}: f64 = @floatFromInt(@rem(i_{d}, {d}));\n",
            .{ mk.s, id, id, id, id, id, mk.s, mk.d, id, id, id, id, id, id, mk.s, mk.d },
        );
    } else {
        try e.out.print("; const _bi{d}: f64 = ", .{id});
        try native.emitNumExpr(e, key, false);
        try e.out.print(
            ";\nif (comptime @hasDecl(Collection, \"borrowArrayElem\")) {{ " ++
                "if (Collection.borrowArrayElem(_bc{d}, _bi{d})) |_bv{d}| break :brw{d} _bv{d}; }}\n",
            .{ id, id, id, id, id },
        );
        try e.out.print(
            "if (_bc{d}.isCol()) {{ const _col{d} = _bc{d}.asCol(); " ++
                "if (_col{d}.kind == .array and _bi{d} >= 0) {{ " ++
                "const _ui{d}: usize = @intFromFloat(_bi{d}); " ++
                "if (@as(f64, @floatFromInt(_ui{d})) == _bi{d} and _ui{d} < _col{d}.items.len) " ++
                "break :brw{d} _col{d}.items[_ui{d}]; }} }}\n",
            .{ id, id, id, id, id, id, id, id, id, id, id, id, id, id },
        );
    }
    try e.out.print(
        "_bo{d} = true;\nbreak :brw{d} Collection.getNumBorrowed(_bc{d}, _bi{d});\n}};\n" ++
            "defer if (_bo{d}) vars[{d}].drop();\n",
        .{ slot, id, id, id, slot, slot },
    );
    e.invalidateTypeofSlot(slot);
}

const borrow_helpers = @import("codegen-borrow-helpers.zig");
pub const tryEmitMonoObjBlock = borrow_helpers.tryEmitMonoObjBlock;
pub const tryEmitPairedPropEqAdd = borrow_helpers.tryEmitPairedPropEqAdd;

pub fn tryEmitFastSetArrElem(e: anytype, st: Json) WriteError!bool {
    if (e.async_mode or e.has_proxy or e.has_accessors or st != .array or
        st.array.items.len != 3 or !is(tag(st), "set")) return false;
    const du: usize, const rhs = .{ @intCast(at(st, 1).integer), at(st, 2) };
    if (e.isNumSlot(du) or e.isBoolSlot(du) or e.isPrimSlot(du) or e.isNumArrSlot(du) or
        rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "get")) return false;
    const arr, const idx = .{
        isLocal(at(rhs, 1)) orelse return false,
        isLocal(at(rhs, 2)) orelse return false,
    };
    if (arr == du or e.isNumSlot(arr) or e.isBoolSlot(arr) or
        e.isNumArrSlot(arr) or !e.isI32Slot(idx)) return false;
    try e.out.print(
        "if (i_{d} >= 0 and vars[{d}].isCol() and vars[{d}].asCol().kind == .array and " ++
            "@as(usize, @intCast(i_{d})) < vars[{d}].asCol().items.len) " ++
            "V.replace(&vars[{d}], vars[{d}].asCol().items[@intCast(i_{d})].read(),) " ++
            "else V.replace(&vars[{d}], Collection.getNumBorrowed(vars[{d}], " ++
            "@as(f64, @floatFromInt(i_{d}))),);\n",
        .{ idx, arr, arr, idx, arr, du, arr, idx, du, arr, idx },
    );
    if (e.isStrSlot(du)) try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ du, du });
    e.invalidateTypeofSlot(du);
    return true;
}

pub fn emitStmtList(e: anytype, stmts: []const Json, stop_on_return: bool) WriteError!bool {
    var returned = false;
    var i: usize = 0;
    while (i < stmts.len) {
        const consumed = try tryEmitMonoObjBlock(e, stmts, i);
        if (consumed > 0) {
            i += consumed;
            continue;
        }
        if ((comptime @hasDecl(aot_re, "tryEmitSraRegexPair")) and
            try aot_re.tryEmitSraRegexPair(e, stmts, i))
        {
            i += 2;
            continue;
        }
        const sc = @import("codegen-str-chain.zig");
        if (!e.entry_chunk_mode and
            (try sc.tryEmitFusedConcatPair(e, stmts, i) or try sc.tryEmitSliceLenFold(e, stmts, i)))
        {
            i += 2;
        } else if (canBorrowArrElemInit(e, stmts, i)) {
            if (try tryEmitHoistBorrowTail(e, stmts[i..], false)) break;
            e.serial += 1;
            try emitBorrowArrElemInit(e, stmts[i], e.serial);
            i += 1;
        } else if (try tryEmitFastSetArrElem(e, stmts[i]) or try tryEmitPairedPropEqAdd(e, stmts[i])) {
            i += 1;
        } else {
            const s = stmts[i];
            try e.emit(s);
            i += 1;
            if (stop_on_return and !e.control and native_fn.definitelyReturns(s)) {
                returned = true;
                break;
            }
        }
    }
    return returned;
}
