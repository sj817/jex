const std = @import("std");
const bitwise = @import("codegen-bitwise.zig");
const pred = @import("codegen-native-pred.zig");
const xmm_acc = @import("codegen-xmm-acc.zig");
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

pub const ArrBorrow = struct { borrowed: bool, slot: usize };

pub fn tryEmitArrBorrow(e: anytype, id: usize, input_arg: Json) WriteError!ArrBorrow {
    if (input_arg != .array or input_arg.array.items.len != 3 or !is(tag(input_arg), "get")) {
        return .{ .borrowed = false, .slot = 0 };
    }

    const slot = pred.knownArrSlot(e, at(input_arg, 1)) orelse return .{ .borrowed = false, .slot = 0 };
    const idx_arg = at(input_arg, 2);
    const is_u32 = bitwise.isProvablyU32(e, idx_arg, false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, idx_arg, false);
    const is_irem = !is_u32 and !is_i32 and idx_arg == .array and
        idx_arg.array.items.len == 3 and is(tag(idx_arg), "%") and bitwise.isProvablyI32(
        e,
        at(idx_arg, 1),
        false,
    ) and (pred.remConstDivisor(at(idx_arg, 2)) != null);
    if (!is_u32 and !is_i32 and !is_irem) return .{ .borrowed = false, .slot = 0 };

    if (is_irem) {
        const div = pred.remConstDivisor(at(idx_arg, 2)).?;
        if (div > std.math.maxInt(i32)) return .{ .borrowed = false, .slot = 0 };
        try e.out.print("const _col{d} = vars[{d}].asCol(); const _ir{d}: i32 = ", .{ id, slot, id });
        try bitwise.emitI32Expr(e, at(idx_arg, 1), false);
        try e.out.print(
            "; const _ii{d}: i32 = if (_ir{d} >= 0) " ++
                "@intCast(@rem(@as(u32, @intCast(_ir{d})), @as(u32, {d}),)) " ++
                "else @rem(_ir{d}, @as(i32, {d}),)",
            .{ id, id, id, div, id, div },
        );
    } else {
        try e.out.print("const _col{d} = vars[{d}].asCol(); const _ii{d}: i32 = ", .{ id, slot, id });
        if (is_u32) {
            try e.put("@bitCast(");
            try bitwise.emitU32Expr(e, idx_arg, false);
            try e.put(")");
        } else {
            try bitwise.emitI32Expr(e, idx_arg, false);
        }
    }

    try e.out.print(
        "; const _ui{d}: u32 = @bitCast(_ii{d}); const _rv{d}: V = " ++
            "if (_ui{d} < _col{d}.items.len) _col{d}.items[_ui{d}] else .undef",
        .{ id, id, id, id, id, id, id },
    );
    return .{ .borrowed = true, .slot = slot };
}

pub fn isNullNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    if (is(op, "null")) return true;
    return is(op, "special") and n.array.items.len >= 2 and n.array.items[1] == .string and is(
        n.array.items[1].string,
        "null",
    );
}

pub fn jsonNonNegInt(n: Json) ?i64 {
    if (n != .array or n.array.items.len < 2 or n.array.items[0] != .string or
        !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .integer => |iv| if (iv >= 0) iv else null,
        .float => |fv| blk: {
            if (fv >= 0 and std.math.isFinite(fv) and @floor(fv) == fv) break :blk @intFromFloat(fv);
            break :blk null;
        },
        else => null,
    };
}

fn isConstNonNegInt(n: Json) bool {
    return jsonNonNegInt(n) != null;
}

fn findAssignSlot(n: Json, args_ptr: [*]const Json) ?i64 {
    if (n != .array or n.array.items.len == 0) return null;
    if (n.array.items[0] == .string) {
        const op = tag(n);
        if ((is(op, "init") or is(op, "set")) and n.array.items.len >= 3 and n.array.items[1] == .integer) {
            const val = n.array.items[2];
            if (val == .array and val.array.items.len >= 2 and val.array.items[1..].ptr == args_ptr) {
                return n.array.items[1].integer;
            }
        }
    }
    for (n.array.items) |child| {
        if (findAssignSlot(child, args_ptr)) |s| return s;
    }
    return null;
}

fn slotSafeForLeanMatch(n: Json, slot: i64, allowed_read: bool) bool {
    if (n != .array or n.array.items.len == 0) return true;
    if (n.array.items[0] != .string) {
        for (n.array.items) |child| {
            if (!slotSafeForLeanMatch(child, slot, false)) return false;
        }
        return true;
    }
    const op = tag(n);
    const items = n.array.items;
    if (is(op, "local") and items.len >= 2 and items[1] == .integer and
        items[1].integer == slot) return allowed_read;
    if ((is(op, "init") or is(op, "set")) and items.len >= 3 and
        items[1] == .integer and items[1].integer == slot)
    {
        return slotSafeForLeanMatch(items[2], slot, false);
    }
    if (is(op, "stepLocal") and items.len >= 2 and items[1] == .integer and
        items[1].integer == slot) return false;
    if (is(op, "get") and items.len == 3) {
        const key = items[2];
        const ok_key = isConstNonNegInt(key) or (key == .array and key.array.items.len >= 2 and
            key.array.items[0] == .string and is(tag(key), "str") and key.array.items[1] == .string and is(
            key.array.items[1].string,
            "length",
        ));
        return slotSafeForLeanMatch(items[1], slot, ok_key) and slotSafeForLeanMatch(items[2], slot, false);
    }
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and items.len == 3) {
        return slotSafeForLeanMatch(
            items[1],
            slot,
            isNullNode(items[2]),
        ) and slotSafeForLeanMatch(items[2], slot, isNullNode(items[1]));
    }
    if (is(op, "!") and items.len == 2) return slotSafeForLeanMatch(items[1], slot, true);
    if ((is(op, "if") or is(op, "while") or is(op, "cond") or is(op, "?:")) and items.len >= 2) {
        if (!slotSafeForLeanMatch(items[1], slot, true)) return false;
        for (items[2..]) |child| {
            if (!slotSafeForLeanMatch(child, slot, false)) return false;
        }
        return true;
    }
    if (is(op, "doWhile") and items.len >= 3) {
        return slotSafeForLeanMatch(items[1], slot, false) and slotSafeForLeanMatch(items[2], slot, true);
    }
    for (items[1..]) |child| {
        if (!slotSafeForLeanMatch(child, slot, false)) return false;
    }
    return true;
}

pub const LeanMatchInfo = struct { lean: bool, used_mask: u32 };

fn collectMatchElemMask(n: Json, slot: i64, mask: *u32) void {
    if (n != .array or n.array.items.len == 0) return;
    if (n.array.items[0] == .string and is(tag(n), "get") and n.array.items.len == 3) {
        const obj = n.array.items[1];
        if (obj == .array and obj.array.items.len >= 2 and obj.array.items[0] == .string and
            is(tag(obj), "local") and obj.array.items[1] == .integer and obj.array.items[1].integer == slot)
        {
            const key = n.array.items[2];
            if (jsonNonNegInt(key)) |k| {
                if (k < 16) {
                    mask.* |= (@as(u32, 1) << @intCast(k));
                } else {
                    mask.* = 0xFFFF;
                }
            } else if (!(key == .array and key.array.items.len >= 2 and
                key.array.items[0] == .string and is(tag(key), "str") and
                key.array.items[1] == .string and is(key.array.items[1].string, "length")))
            {
                mask.* = 0xFFFF;
            }
        }
    }
    for (n.array.items) |child| collectMatchElemMask(child, slot, mask);
}

pub fn isLeanMatchExec(e: anytype, args: []const Json) LeanMatchInfo {
    if (e.cur_fn_id >= e.funcs.len) return .{ .lean = false, .used_mask = 0xFFFF };
    const fn_node = e.funcs[e.cur_fn_id];
    const slot = findAssignSlot(fn_node, args.ptr) orelse return .{ .lean = false, .used_mask = 0xFFFF };
    if (!slotSafeForLeanMatch(fn_node, slot, false)) return .{ .lean = false, .used_mask = 0xFFFF };
    var mask: u32 = 0;
    collectMatchElemMask(fn_node, slot, &mask);
    return .{ .lean = true, .used_mask = if (mask == 0) 0 else mask };
}

pub fn isSlotRefFree(n: Json, slot: i64, skip_a: [*]const Json, skip_b: [*]const Json) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const items = n.array.items;
    if (items.ptr == skip_a or items.ptr == skip_b) return true;
    if (items[0] == .string) {
        const op = tag(n);
        if ((is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal")) and
            items.len >= 2 and items[1] == .integer and items[1].integer == slot) return false;
    }
    const start: usize = if (items[0] == .string) 1 else 0;
    for (items[start..]) |ch| if (!isSlotRefFree(ch, slot, skip_a, skip_b)) return false;
    return true;
}

pub fn isLocalSlot(n: Json, slot: i64) bool {
    return n == .array and n.array.items.len >= 2 and n.array.items[0] == .string and
        is(tag(n), "local") and n.array.items[1] == .integer and n.array.items[1].integer == slot;
}

pub fn isNotNullCheckOn(cond: Json, slot: i64) bool {
    if (cond != .array or cond.array.items.len < 2 or cond.array.items[0] != .string) return false;
    if (isLocalSlot(cond, slot)) return true;
    const op = tag(cond);
    if ((is(op, "!==") or is(op, "!=")) and cond.array.items.len == 3) {
        return (isNullNode(at(cond, 2)) and isLocalSlot(at(cond, 1), slot)) or
            (isNullNode(at(cond, 1)) and isLocalSlot(at(cond, 2), slot));
    }
    if (is(op, "!") and cond.array.items.len == 2 and at(cond, 1) == .array and
        at(cond, 1).array.items.len == 3 and at(cond, 1).array.items[0] == .string)
    {
        const inner = at(cond, 1);
        const iop = tag(inner);
        if (is(iop, "===") or is(iop, "==")) {
            return (isNullNode(at(inner, 2)) and isLocalSlot(at(inner, 1), slot)) or
                (isNullNode(at(inner, 1)) and isLocalSlot(at(inner, 2), slot));
        }
    }
    return false;
}

pub fn parseCapLenTerms(n: Json, slot: i64, caps: *[16]u8, n_caps: *usize) bool {
    if (n != .array or n.array.items.len != 3 or n.array.items[0] != .string) return false;
    const op = tag(n);
    if (is(op, "+")) return parseCapLenTerms(
        at(n, 1),
        slot,
        caps,
        n_caps,
    ) and parseCapLenTerms(at(n, 2), slot, caps, n_caps);
    if (!is(op, "get")) return false;
    const key_len = at(n, 2);
    if (key_len != .array or key_len.array.items.len < 2 or key_len.array.items[0] != .string or
        !is(tag(key_len), "str") or key_len.array.items[1] != .string or
        !is(key_len.array.items[1].string, "length")) return false;
    const inner = at(n, 1);
    if (inner != .array or inner.array.items.len != 3 or inner.array.items[0] != .string or
        !is(tag(inner), "get")) return false;
    if (!isLocalSlot(at(inner, 1), slot) or !isConstNonNegInt(at(inner, 2))) return false;
    const k = jsonNonNegInt(at(inner, 2)) orelse return false;
    if (k >= 16 or n_caps.* >= 16) return false;
    caps.*[n_caps.*] = @intCast(k);
    n_caps.* += 1;
    return true;
}
