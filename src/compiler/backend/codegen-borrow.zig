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
    return if (n == .array and n.array.items.len == 2 and is(tag(n), "local")) @intCast(at(n, 1).integer) else null;
}

pub fn tryEmitPropEqStrLit(e: anytype, op: S, args: []const Json, id: usize, wrap_bool: bool) WriteError!bool {
    if ((!is(op, "===") and !is(op, "!==")) or args.len != 2) return false;
    if (isStrLit(args[0]) == isStrLit(args[1])) return false;
    const is_neg, const get_node, const lit = .{ is(op, "!=="), if (isStrLit(args[1])) args[0] else args[1], (if (isStrLit(args[1])) at(args[1], 1) else at(args[0], 1)).string };
    if (get_node != .array or get_node.array.items.len != 3 or !is(tag(get_node), "get")) return false;
    const base, const key_node = .{ at(get_node, 1), at(get_node, 2) };
    if (!isStrLit(key_node)) return false;
    const key = at(key_node, 1).string;
    if (is(key, "length") or !ops.isBorrowableGetBase(e, base, key_node)) return false;

    const ic = e.nextIC("prop_ic_count");
    if (wrap_bool) try e.put("boolean(");
    if (is_neg) try e.put("(!");
    inline for (.{ "propEqStrLitFast", "propEqStrLitIC" }, .{ false, true }) |fn_name, wrap| {
        try e.out.print("(if (comptime @hasDecl(Collection, \"{s}\")) (Collection.{s}(", .{ fn_name, fn_name });
        try e.emitBorrowed(base);
        try e.put(if (wrap) ", strLit(\"" else ", \"");
        try e.escaped(lit);
        try e.out.print(if (wrap) "\"), &prop_ics[{d}]) orelse " else "\", &prop_ics[{d}]) orelse ", .{ic});
        try emitPropEqFallback(e, base, key, lit, ic, id);
        try e.put(") else ");
    }
    try emitPropEqFallback(e, base, key, lit, ic, id);
    try e.put("))");
    try e.put(if (is_neg and wrap_bool) "))" else if (is_neg or wrap_bool) ")" else "");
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

fn collectDeadTypeofCandidates(stmts: []const Json, init_cnt: *[64]u16, is_typeof: *[64]bool, src_slot: *[64]?usize) void {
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
        for (args) |ch| if (ch == .array and ch.array.items.len > 0) collectDeadTypeofCandidates(&.{ch}, init_cnt, is_typeof, src_slot);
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
    for (0..64) |s| mask |= if (init_cnt[s] == 1 and is_typeof[s] and src_slot[s] != null and (bad & (@as(u64, 1) << @intCast(s))) == 0) (@as(u64, 1) << @intCast(s)) else 0;
    return mask;
}

fn nodeMutatesSlotOrContainer(n: Json, slot: usize, c_is_global: bool, c_slot: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and (@as(usize, @intCast(args[0].integer)) == slot or (!c_is_global and @as(usize, @intCast(args[0].integer)) == c_slot))) return true;
    if ((is(op, "globalInit") or is(op, "globalSet") or is(op, "stepGlobal")) and args.len >= 1 and c_is_global and @as(usize, @intCast(args[0].integer)) == c_slot) return true;
    if (is(op, "write") and args.len >= 1) {
        if (!c_is_global) {
            if (isLocal(args[0]) == c_slot) return true;
        } else if (args[0] == .array and args[0].array.items.len == 2 and is(tag(args[0]), "global") and @as(usize, @intCast(at(args[0], 1).integer)) == c_slot) {
            return true;
        }
    }
    if (is(op, "call") or is(op, "invoke") or is(op, "method") or is(op, "builtin") or is(op, "callPriv") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn") or is(op, "throw") or is(op, "try") or is(op, "tryDispose") or is(op, "delete")) return true;
    for (args) |ch| if (ch == .array and nodeMutatesSlotOrContainer(ch, slot, c_is_global, c_slot)) return true;
    return false;
}

fn nodeEscapesSlot(n: Json, slot: usize, safe_ctx: bool) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "local")) return @as(usize, @intCast(args[0].integer)) == slot and !safe_ctx;
    if (is(op, "typeof") and args.len == 1) return nodeEscapesSlot(args[0], slot, true);
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and args.len == 2) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(args[1], slot, true);
    if (is(op, "get") and args.len == 2) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(args[1], slot, false);
    if (is(op, "write") and args.len == 3) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(args[1], slot, false) or nodeEscapesSlot(args[2], slot, false);
    if ((is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>") or is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/") or is(op, "%") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=")) and args.len == 2) return nodeEscapesSlot(args[0], slot, true) or nodeEscapesSlot(args[1], slot, true);
    if ((is(op, "neg") or is(op, "pos") or is(op, "~") or is(op, "!")) and args.len == 1) return nodeEscapesSlot(args[0], slot, true);
    for (args) |ch| if (ch == .array and nodeEscapesSlot(ch, slot, false)) return true;
    return false;
}

pub fn canBorrowArrElemInit(e: anytype, stmts: []const Json, idx: usize) bool {
    if (e.async_mode or e.has_proxy or e.has_accessors) return false;
    const st = stmts[idx];
    if (st != .array or st.array.items.len != 3 or !is(tag(st), "init")) return false;
    const slot: usize = @intCast(at(st, 1).integer);
    if (slot >= 64 or e.isNumSlot(slot) or e.isBoolSlot(slot) or e.isPrimSlot(slot) or e.isNumArrSlot(slot)) return false;
    const rhs = at(st, 2);
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "get")) return false;
    const container, const key = .{ at(rhs, 1), at(rhs, 2) };
    if (container != .array or container.array.items.len != 2) return false;
    const ct = tag(container);
    const c_is_global = is(ct, "global");
    if (!c_is_global and !is(ct, "local")) return false;
    const c_slot: usize = @intCast(at(container, 1).integer);
    if (!c_is_global and (c_slot == slot or e.isNumSlot(c_slot) or e.isBoolSlot(c_slot) or e.isNumArrSlot(c_slot))) return false;
    if (!native.isProvablyNum(e, key) and !(key == .array and is(tag(key), "num"))) return false;

    for (stmts[idx + 1 ..]) |rest| if (nodeMutatesSlotOrContainer(rest, slot, c_is_global, c_slot) or nodeEscapesSlot(rest, slot, false)) return false;
    return true;
}

pub fn tryEmitHoistBorrowTail(e: anytype, tail: []const Json, pure_break: bool) WriteError!bool {
    const mh = @import("codegen-xmm-acc.zig").activeHoist() orelse return false;
    const rhs = at(tail[0], 2);
    const key = at(rhs, 2);
    if (mh.slot != @as(usize, @intCast(at(tail[0], 1).integer)) or isLocal(at(rhs, 1)) != mh.arr or key != .array or key.array.items.len != 3 or !is(tag(key), "%") or isLocal(at(key, 1)) != mh.idx or at(key, 2) != .array or !is(tag(at(key, 2)), "num") or at(at(key, 2), 1) != .integer or at(at(key, 2), 1).integer != mh.k) return false;
    const sv = e.typeof_slots;
    try e.out.print("if (_hcol{d}) |_hc{d}| {{\nconst _hv{d}: V = _hc{d}.items[_hidx{d}];\nvars[{d}] = _hv{d};\n", .{ mh.id, mh.id, mh.id, mh.id, mh.id, mh.slot, mh.id });
    e.invalidateTypeofSlot(mh.slot);
    const em = @import("codegen-emitter.zig");
    for (tail[1..]) |s| if (!try tryEmitPairedPropEqAdd(e, s)) (if (pure_break) try em.emitPureBreakBody(e, s) else try e.emit(s));
    if (mh.is_num) {
        try e.out.print("}} else {{\n@branchHint(.unlikely);\nvars[{d}] = Collection.getNumBorrowed(vars[{d}], @rem(n_{d}, {d}.0));\ndefer vars[{d}].drop();\n", .{ mh.slot, mh.arr, mh.idx, mh.k, mh.slot });
    } else {
        try e.out.print("}} else {{\n@branchHint(.unlikely);\nvars[{d}] = Collection.getNumBorrowed(vars[{d}], @floatFromInt(@rem(i_{d}, {d})));\ndefer vars[{d}].drop();\n", .{ mh.slot, mh.arr, mh.idx, mh.k, mh.slot });
    }
    e.typeof_slots = sv;
    e.invalidateTypeofSlot(mh.slot);
    for (tail[1..]) |s| if (pure_break) try em.emitPureBreakBody(e, s) else try e.emit(s);
    try e.put("}\n");
    return true;
}

pub fn emitBorrowArrElemInit(e: anytype, st: Json, id: usize) WriteError!void {
    const slot: usize, const rhs = .{ @intCast(at(st, 1).integer), at(st, 2) };
    const container, const key = .{ at(rhs, 1), at(rhs, 2) };

    try e.out.print("var _bo{d}: bool = false;\nvars[{d}] = brw{d}: {{\nconst _bc{d} = ", .{ slot, slot, id, id });
    try e.emitBorrowed(container);
    const mod_k = if (key == .array and key.array.items.len == 3 and is(tag(key), "%")) (if (isLocal(at(key, 1))) |il| (if (e.isI32Slot(il) and at(key, 2) == .array and at(key, 2).array.items.len == 2 and is(tag(at(key, 2)), "num") and at(at(key, 2), 1) == .integer and at(at(key, 2), 1).integer >= 1 and at(at(key, 2), 1).integer <= 2147483647) @as(?struct { s: usize, d: i64 }, .{ .s = il, .d = at(at(key, 2), 1).integer }) else null) else null) else null;
    if (mod_k) |mk| {
        try e.out.print(";\nif (i_{d} >= 0 and _bc{d}.isCol()) {{ const _col{d} = _bc{d}.asCol(); if (_col{d}.kind == .array) {{ const _ui{d}: usize = @intCast(@rem(@as(u32, @intCast(i_{d})), {d})); if (_ui{d} < _col{d}.items.len) break :brw{d} _col{d}.items[_ui{d}]; }} }}\nconst _bi{d}: f64 = @floatFromInt(@rem(i_{d}, {d}));\n", .{ mk.s, id, id, id, id, id, mk.s, mk.d, id, id, id, id, id, id, mk.s, mk.d });
    } else {
        try e.out.print("; const _bi{d}: f64 = ", .{id});
        try native.emitNumExpr(e, key, false);
        try e.out.print(";\nif (comptime @hasDecl(Collection, \"borrowArrayElem\")) {{ if (Collection.borrowArrayElem(_bc{d}, _bi{d})) |_bv{d}| break :brw{d} _bv{d}; }}\n", .{ id, id, id, id, id });
        try e.out.print("if (_bc{d}.isCol()) {{ const _col{d} = _bc{d}.asCol(); if (_col{d}.kind == .array and _bi{d} >= 0) {{ const _ui{d}: usize = @intFromFloat(_bi{d}); if (@as(f64, @floatFromInt(_ui{d})) == _bi{d} and _ui{d} < _col{d}.items.len) break :brw{d} _col{d}.items[_ui{d}]; }} }}\n", .{ id, id, id, id, id, id, id, id, id, id, id, id, id, id });
    }
    try e.out.print("_bo{d} = true;\nbreak :brw{d} Collection.getNumBorrowed(_bc{d}, _bi{d});\n}};\ndefer if (_bo{d}) vars[{d}].drop();\n", .{ slot, id, id, id, slot, slot });
    e.invalidateTypeofSlot(slot);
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
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "|") or is(op, "&") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>");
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
    if (args.len == 2 and isMonoOp(op)) return collectMonoExpr(e, args[0], obj_slot, keys, count) and collectMonoExpr(e, args[1], obj_slot, keys, count);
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
    const helper: S = if (is(op, "+")) "plus" else if (is(op, "-")) "Ops.sub" else if (is(op, "*")) "Ops.mul" else if (is(op, "&")) "Ops.band" else if (is(op, "|")) "Ops.bor" else if (is(op, "^")) "Ops.bxor" else if (is(op, "<<")) "Ops.shl" else if (is(op, ">>")) "Ops.shr" else "Ops.ushr";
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
        if (st != .array or st.array.items.len != 4 or !is(tag(st), "write") or isLocal(at(st, 1)) != obj_slot or !isStrLit(at(st, 2))) break;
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
    try e.out.print(";\nconst _ho{d}: bool = mh{d}: {{\nif (!_hb{d}.isCol()) break :mh{d} false;\nconst _hc{d} = _hb{d}.asCol();\nif (_hc{d}.is_frozen) break :mh{d} false;\nconst _hs{d} = _hc{d}.shape_id;\nconst _ep{d}: u32 = if (comptime @hasDecl(Class, \"proto_epoch\")) Class.proto_epoch else 1;\n", .{ id, id, id, id, id, id, id, id, id, id, id });
    for (keys[0..kcount]) |k| {
        if (k.written) try e.out.print("if (_hs{d} != prop_ics[{d}].shapes[0] or prop_ics[{d}].pos_epoch != _ep{d} or (prop_ics[{d}].can_set_mask & 1) == 0) break :mh{d} false;\n", .{ id, k.ic, k.ic, id, k.ic, id }) else try e.out.print("if (_hs{d} != prop_ics[{d}].shapes[0] or prop_ics[{d}].pos_epoch != _ep{d} or prop_ics[{d}].slots[0] >= PropIC.absent_slot) break :mh{d} false;\n", .{ id, k.ic, k.ic, id, k.ic, id });
    }
    for (keys[0..kcount], 0..) |k, ki| {
        if (k.read_before_write) try e.out.print("var _hf{d}_{d}: f64 = ld{d}_{d}: {{ const _lv = _hc{d}.items[prop_ics[{d}].slots[0]]; if (!_lv.isNum()) break :mh{d} false; break :ld{d}_{d} _lv.asNum(); }};\n", .{ id, ki, id, ki, id, k.ic, id, id, ki }) else try e.out.print("var _hf{d}_{d}: f64 = 0.0;\n", .{ id, ki });
    }
    for (stmts[start .. start + run]) |st| {
        const di = keyIdxOf(keys[0..kcount], at(at(st, 2), 1).string);
        try e.out.print("_hf{d}_{d} = ", .{ id, di });
        try emitMonoF64(e, at(st, 3), id, keys[0..kcount]);
        try e.put(";\n");
    }
    for (keys[0..kcount], 0..) |k, ki| {
        if (!k.written) continue;
        try e.out.print("{{ const _sl = prop_ics[{d}].slots[0]; const _nv = V.makeNum(_hf{d}_{d}); if (!use_arc or _hc{d}.items[_sl].isNum()) _hc{d}.items[_sl] = _nv else _hc{d}.items[_sl].replace(_nv); }}\n", .{ k.ic, id, ki, id, id, id });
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

pub fn tryEmitFastSetArrElem(e: anytype, st: Json) WriteError!bool {
    if (e.async_mode or e.has_proxy or e.has_accessors or st != .array or st.array.items.len != 3 or !is(tag(st), "set")) return false;
    const du: usize, const rhs = .{ @intCast(at(st, 1).integer), at(st, 2) };
    if (e.isNumSlot(du) or e.isBoolSlot(du) or e.isPrimSlot(du) or e.isNumArrSlot(du) or rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "get")) return false;
    const arr, const idx = .{ isLocal(at(rhs, 1)) orelse return false, isLocal(at(rhs, 2)) orelse return false };
    if (arr == du or e.isNumSlot(arr) or e.isBoolSlot(arr) or e.isNumArrSlot(arr) or !e.isI32Slot(idx)) return false;
    try e.out.print("if (i_{d} >= 0 and vars[{d}].isCol() and vars[{d}].asCol().kind == .array and @as(usize, @intCast(i_{d})) < vars[{d}].asCol().items.len) V.replace(&vars[{d}], vars[{d}].asCol().items[@intCast(i_{d})].read()) else V.replace(&vars[{d}], Collection.getNumBorrowed(vars[{d}], @as(f64, @floatFromInt(i_{d}))));\n", .{ idx, arr, arr, idx, arr, du, arr, idx, du, arr, idx });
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
        if ((comptime @hasDecl(aot_re, "tryEmitSraRegexPair")) and try aot_re.tryEmitSraRegexPair(e, stmts, i)) {
            i += 2;
            continue;
        }
        if (try @import("codegen-str-chain.zig").tryEmitFusedConcatPair(e, stmts, i) or try @import("codegen-str-chain.zig").tryEmitSliceLenFold(e, stmts, i)) {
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

fn unwrapBlock(n: Json) Json {
    var b = n;
    while (b == .array and b.array.items.len == 2 and is(tag(b), "block")) b = at(b, 1);
    return b;
}
fn elseAddConst(n: Json, acc: usize) ?f64 {
    const b = unwrapBlock(n);
    if (b != .array or b.array.items.len != 3 or !is(tag(b), "set") or at(b, 1) != .integer or @as(usize, @intCast(at(b, 1).integer)) != acc) return null;
    const r = at(b, 2);
    if (r != .array or r.array.items.len != 3 or !is(tag(r), "+") or isLocal(at(r, 1)) != acc or at(r, 2) != .array or at(r, 2).array.items.len != 2 or !is(tag(at(r, 2)), "num")) return null;
    return switch (at(at(r, 2), 1)) {
        .float => |v| v,
        .integer => |v| @as(f64, @floatFromInt(v)),
        .number_string => |ns| std.fmt.parseFloat(f64, ns) catch null,
        else => null,
    };
}
fn matchPaired(e: anytype, st: Json) ?struct { s: usize, eq_key: S, lit: S, val_key: S, acc: usize, else_d: ?f64 } {
    if (e.async_mode or e.has_proxy or e.has_accessors or st != .array or !is(tag(st), "if") or (st.array.items.len != 3 and st.array.items.len != 4) or at(st, 1) != .array or at(st, 1).array.items.len != 3 or !is(tag(at(st, 1)), "===") or isStrLit(at(at(st, 1), 1)) == isStrLit(at(at(st, 1), 2))) return null;
    const gn, const lit = .{ if (isStrLit(at(at(st, 1), 2))) at(at(st, 1), 1) else at(at(st, 1), 2), (if (isStrLit(at(at(st, 1), 2))) at(at(st, 1), 2) else at(at(st, 1), 1)).array.items[1].string };
    if (gn != .array or gn.array.items.len != 3 or !is(tag(gn), "get") or !isStrLit(at(gn, 2)) or is(at(gn, 2).array.items[1].string, "length") or !ops.isBorrowableGetBase(e, at(gn, 1), at(gn, 2))) return null;
    const s, const body = .{ isLocal(at(gn, 1)) orelse return null, unwrapBlock(at(st, 2)) };
    if (body != .array or body.array.items.len != 3 or !is(tag(body), "set") or at(body, 1) != .integer or @as(usize, @intCast(at(body, 1).integer)) == s or !@import("codegen-xmm-acc.zig").isActive(@intCast(at(body, 1).integer))) return null;
    const acc: usize, const rhs = .{ @intCast(at(body, 1).integer), at(body, 2) };
    if (rhs != .array or rhs.array.items.len != 3 or !is(tag(rhs), "+") or isLocal(at(rhs, 1)) != acc or at(rhs, 2) != .array or at(rhs, 2).array.items.len != 3 or !is(tag(at(rhs, 2)), "get") or isLocal(at(at(rhs, 2), 1)) != s or !isStrLit(at(at(rhs, 2), 2)) or is(at(at(rhs, 2), 2).array.items[1].string, "length")) return null;
    const else_d: ?f64 = if (st.array.items.len == 4 and at(st, 3) != .null) (elseAddConst(at(st, 3), acc) orelse return null) else null;
    const eq_k, const val_k = .{ at(gn, 2).array.items[1].string, at(at(rhs, 2), 2).array.items[1].string };
    if (std.mem.indexOfAny(u8, eq_k, "\"\\\n\r") != null or std.mem.indexOfAny(u8, lit, "\"\\\n\r") != null or std.mem.indexOfAny(u8, val_k, "\"\\\n\r") != null) return null;
    return .{ .s = s, .eq_key = eq_k, .lit = lit, .val_key = val_k, .acc = acc, .else_d = else_d };
}
fn hasPaired(e: anytype, st: Json, d: u8) bool {
    return d <= 4 and (matchPaired(e, st) != null or (st == .array and st.array.items.len == 4 and is(tag(st), "if") and at(st, 3) != .null and hasPaired(e, unwrapBlock(at(st, 3)), d + 1)));
}
pub fn tryEmitPairedPropEqAdd(e: anytype, st: Json) WriteError!bool {
    if (matchPaired(e, st)) |m| {
        const eq_ic, const val_ic = .{ e.nextIC("prop_ic_count"), e.nextIC("prop_ic_count") };
        try e.out.print("if (_fok and comptime @hasDecl(Collection, \"tryAddIfPropEqLitElse\")) {{\nif (!Collection.tryAddIfPropEqLitElse(vars[{d}], \"{s}\", strLit(\"{s}\"), &prop_ics[{d}], &prop_ics[{d}], @bitCast(@as(u64, {d})), &_facc)) {{\n@branchHint(.unlikely);\nvars[{d}] = num(_facc);\n_fok = false;\n", .{ m.s, m.lit, m.lit, eq_ic, val_ic, @as(u64, @bitCast(m.else_d orelse 0.0)), m.acc });
        for (0..2) |pass| {
            try e.out.print("{{ const _pv = Collection.getStrBorrowedIC(vars[{d}], \"{s}\", &prop_ics[{d}]); defer _pv.drop(); if (V.same(_pv, strLit(\"{s}\"))) Collection.addPropNumICSlow(&vars[{d}], vars[{d}], \"{s}\", &prop_ics[{d}])", .{ m.s, m.eq_key, eq_ic, m.lit, m.acc, m.s, m.val_key, val_ic });
            if (m.else_d) |d| try e.out.print(" else Ops.addInPlace(&vars[{d}], num(@bitCast(@as(u64, {d})))); }}" ++ "\n", .{ m.acc, @as(u64, @bitCast(d)) }) else try e.put("; }" ++ "\n");
            try e.put(if (pass == 0) "}\n} else {\n" else "}\n");
        }
        e.invalidateTypeofSlot(m.acc);
        return true;
    }
    if (st == .array and st.array.items.len == 4 and is(tag(st), "if") and at(st, 3) != .null and hasPaired(e, unwrapBlock(at(st, 3)), 1)) {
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
