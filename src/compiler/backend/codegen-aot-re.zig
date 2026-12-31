const std = @import("std");
const native_fn = @import("codegen-native-fn.zig");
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

pub fn emitRegexAot(out: *std.Io.Writer, ir: Json) WriteError!void {
    if (ir.object.get("regexAotZig")) |v| {
        if (v == .string and v.string.len > 0) {
            try out.writeByte('\n');
            try out.writeAll(v.string);
            return;
        }
    }
    try out.writeAll("\npub const RegexAotResult = enum { matched, missed, fallback_utf8 };\n");
    try out.writeAll("pub fn jex_re_aot_dispatch(_: usize, _: []const u8, _: usize, _: bool, _: []isize) RegexAotResult { return .fallback_utf8; }\n");
    try out.writeAll("pub const JexReAotFastFn = *const fn ([]const u8, *[32]isize) i32;\n");
    try out.writeAll("pub fn jex_re_aot_lookup(_: []const u8, _: []const u8) ?JexReAotFastFn { return null; }\n");
}

pub fn emitLazyGlobals(emitter: anytype, ir: Json) WriteError!void {
    const items: []const Json = if (ir.object.get("lazyJson")) |v| v.array.items else &.{};
    if (items.len == 0) {
        return emitter.put("fn initLazyGlobal(_: usize) ?*V { return null; }\n");
    }
    try emitter.put("fn initLazyGlobal(i: usize) ?*V {\n    @branchHint(.cold);\n    const raw: []const u8 = switch (i) {\n");
    for (items) |entry| {
        try emitter.out.print("        {d} => \"", .{at(entry, 0).integer});
        try emitter.escaped(at(entry, 1).string);
        try emitter.put("\",\n");
    }
    try emitter.put("        else => return null,\n    };\n    globals[i] = JsonBuiltin.parseStatic(raw);\n    return &globals[i].?;\n}\n");
}

pub fn needsFlowObj(items: []const Json) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            if (is(op, "stop") or is(op, "next") or is(op, "labeled") or is(op, "switch") or is(op, "try") or is(op, "tryDispose") or is(op, "throw")) {
                return true;
            }
            if (is(op, "do") and item.array.items.len >= 3 and native_fn.definitelyReturns(at(item, 2))) {
                return true;
            }
        }
        if (needsFlowObj(item.array.items[1..])) return true;
    }
    return false;
}

pub fn hasAnyOp(items: []const Json, ops_list: []const S) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            for (ops_list) |want| {
                if (is(op, want)) return true;
            }
        }
        if (hasAnyOp(item.array.items, ops_list)) return true;
    }
    return false;
}

pub fn tryEmitFlowOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    inline for (.{
        .{ "typeof", "Flow.typeName(" },                   .{ "void", "Flow.ignore(" },
        .{ "errorObject", "Flow.makeError(" },             .{ "isError", "Flow.isError(" },
        .{ "isDomException", "Flow.isDomException(" },     .{ "isEventTarget", "Flow.isEventTarget(" },
        .{ "isObjectInstance", "Flow.isObjectInstance(" }, .{ "isBuffer", "Flow.isBufferInstance(" },
        .{ "isTextEncoder", "Flow.isTextCodec(true," },    .{ "isTextDecoder", "Flow.isTextCodec(false," },
        .{ "isEvent", "Flow.isEvent(false," },             .{ "isCustomEvent", "Flow.isEvent(true," },
        .{ "isBlob", "Flow.isBlob(false," },               .{ "isFile", "Flow.isBlob(true," },
        .{ "isCryptoKey", "Flow.isCryptoKey(" },
    }) |p| if (is(op, p[0])) {
        try e.put(p[1]);
        try e.emit(args[0]);
        try e.put(")");
        return true;
    };
    inline for (.{
        .{ "isKind", "Flow.isKind" },     .{ "isTypedArray", "Flow.isTypedArray" },
        .{ "isStream", "Flow.isStream" }, .{ "isWebStream", "Flow.isWebStream" },
    }) |p| if (is(op, p[0])) {
        try e.out.print("{s}(.{s},", .{ p[1], args[0].string });
        try e.emit(args[1]);
        try e.put(")");
        return true;
    };
    if (is(op, "isErrorNamed") or is(op, "isTagged")) {
        try e.out.print("{s}(\"{s}\",", .{ if (is(op, "isTagged")) "Flow.isTagged" else "ErrorExtra.isErrorNamed", args[0].string });
        try e.emit(args[1]);
        try e.put(")");
        return true;
    }
    return false;
}

pub fn emitFnMeta(emitter: anytype, ir: Json) WriteError!void {
    if (!emitter.exceptions) return;
    try emitter.put("\nconst fn_meta = [_]CallStack.Meta{\n");
    if (ir.object.get("fnMeta")) |meta_v| for (meta_v.array.items) |m| {
        try emitter.put("    .{ .name = \"");
        try emitter.escaped(at(m, 0).string);
        try emitter.put("\", .file = \"");
        try emitter.escaped(at(m, 1).string);
        try emitter.out.print("\", .line = {d} }},\n", .{at(m, 2).integer});
    };
    try emitter.put("};\n");
}

fn isLiteralNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    return is(op, "str") or is(op, "num") or is(op, "special") or is(op, "bool") or is(op, "null") or is(op, "undefined");
}

pub fn tryEmitBorrowedExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!bool {
    if (is(op, "typeof") and args.len == 1 and e.isBorrowable(args[0])) {
        try e.put("Flow.typeNameBorrowed(");
        try e.emitBorrowed(args[0]);
        try e.put(")");
        return true;
    }
    if (is(op, "!") and args.len == 1 and e.isBorrowable(args[0])) {
        try e.put("boolean(!V.truthy(");
        try e.emitBorrowed(args[0]);
        try e.put("))");
        return true;
    }
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and args.len == 2) {
        if (e.isBorrowable(args[0]) and e.isBorrowable(args[1])) {
            try e.put("boolean(");
            try e.emitEqPrefix(op);
            try e.emitBorrowed(args[0]);
            try e.put(", ");
            try e.emitBorrowed(args[1]);
            try e.put("))");
            return true;
        }
        if (e.isHeapBorrowable(args[1]) or isLiteralNode(args[1])) {
            try e.out.print("eq{d}: {{ const _e{d}: V = ", .{ id, id });
            try e.emit(args[0]);
            try e.out.print("; defer _e{d}.drop(); break :eq{d} boolean(", .{ id, id });
            try e.emitEqPrefix(op);
            try e.out.print("_e{d}, ", .{id});
            try e.emitBorrowed(args[1]);
            try e.put(")); }");
            return true;
        }
    }
    return false;
}

pub fn lookupClassCapHint(hints: []const Json, slot: i64) ?i64 {
    for (hints) |entry| {
        if (entry == .array and entry.array.items.len >= 2 and entry.array.items[0].integer == slot) {
            const cap = entry.array.items[1].integer;
            if (cap > 0 and cap <= 16) return cap;
        }
    }
    return null;
}

const ArrBorrow = struct { borrowed: bool, slot: usize };

fn tryEmitArrBorrow(e: anytype, id: usize, input_arg: Json) WriteError!ArrBorrow {
    if (input_arg != .array or input_arg.array.items.len != 3 or !is(tag(input_arg), "get")) {
        return .{ .borrowed = false, .slot = 0 };
    }

    const slot = pred.knownArrSlot(e, at(input_arg, 1)) orelse return .{ .borrowed = false, .slot = 0 };
    const idx_arg = at(input_arg, 2);
    const is_u32 = bitwise.isProvablyU32(e, idx_arg, false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, idx_arg, false);
    const is_irem = !is_u32 and !is_i32 and idx_arg == .array and idx_arg.array.items.len == 3 and is(tag(idx_arg), "%") and bitwise.isProvablyI32(e, at(idx_arg, 1), false) and (pred.remConstDivisor(at(idx_arg, 2)) != null);
    if (!is_u32 and !is_i32 and !is_irem) return .{ .borrowed = false, .slot = 0 };

    if (is_irem) {
        const div = pred.remConstDivisor(at(idx_arg, 2)).?;
        if (div > std.math.maxInt(i32)) return .{ .borrowed = false, .slot = 0 };
        try e.out.print("const _col{d} = vars[{d}].asCol(); const _ir{d}: i32 = ", .{ id, slot, id });
        try bitwise.emitI32Expr(e, at(idx_arg, 1), false);
        try e.out.print("; const _ii{d}: i32 = if (_ir{d} >= 0) @intCast(@rem(@as(u32, @intCast(_ir{d})), @as(u32, {d}))) else @rem(_ir{d}, @as(i32, {d}))", .{ id, id, id, div, id, div });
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

    try e.out.print("; const _ui{d}: u32 = @bitCast(_ii{d}); const _rv{d}: V = if (_ui{d} < _col{d}.items.len) _col{d}.items[_ui{d}] else .undef", .{ id, id, id, id, id, id, id });
    return .{ .borrowed = true, .slot = slot };
}

fn isNullNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    if (is(op, "null")) return true;
    return is(op, "special") and n.array.items.len >= 2 and n.array.items[1] == .string and is(n.array.items[1].string, "null");
}

fn jsonNonNegInt(n: Json) ?i64 {
    if (n != .array or n.array.items.len < 2 or n.array.items[0] != .string or !is(tag(n), "num")) return null;
    return switch (at(n, 1)) {
        .integer => |iv| if (iv >= 0) iv else null,
        .float => |fv| if (fv >= 0 and std.math.isFinite(fv) and @floor(fv) == fv) @intFromFloat(fv) else null,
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
    if (is(op, "local") and items.len >= 2 and items[1] == .integer and items[1].integer == slot) return allowed_read;
    if ((is(op, "init") or is(op, "set")) and items.len >= 3 and items[1] == .integer and items[1].integer == slot) {
        return slotSafeForLeanMatch(items[2], slot, false);
    }
    if (is(op, "stepLocal") and items.len >= 2 and items[1] == .integer and items[1].integer == slot) return false;
    if (is(op, "get") and items.len == 3) {
        const key = items[2];
        const ok_key = isConstNonNegInt(key) or (key == .array and key.array.items.len >= 2 and key.array.items[0] == .string and is(tag(key), "str") and key.array.items[1] == .string and is(key.array.items[1].string, "length"));
        return slotSafeForLeanMatch(items[1], slot, ok_key) and slotSafeForLeanMatch(items[2], slot, false);
    }
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and items.len == 3) {
        return slotSafeForLeanMatch(items[1], slot, isNullNode(items[2])) and slotSafeForLeanMatch(items[2], slot, isNullNode(items[1]));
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

const LeanMatchInfo = struct { lean: bool, used_mask: u32 };

fn collectMatchElemMask(n: Json, slot: i64, mask: *u32) void {
    if (n != .array or n.array.items.len == 0) return;
    if (n.array.items[0] == .string and is(tag(n), "get") and n.array.items.len == 3) {
        const obj = n.array.items[1];
        if (obj == .array and obj.array.items.len >= 2 and obj.array.items[0] == .string and is(tag(obj), "local") and obj.array.items[1] == .integer and obj.array.items[1].integer == slot) {
            const key = n.array.items[2];
            if (jsonNonNegInt(key)) |k| {
                if (k < 16) mask.* |= (@as(u32, 1) << @intCast(k)) else mask.* = 0xFFFF;
            } else if (!(key == .array and key.array.items.len >= 2 and key.array.items[0] == .string and is(tag(key), "str") and key.array.items[1] == .string and is(key.array.items[1].string, "length"))) {
                mask.* = 0xFFFF;
            }
        }
    }
    for (n.array.items) |child| collectMatchElemMask(child, slot, mask);
}

fn isLeanMatchExec(e: anytype, args: []const Json) LeanMatchInfo {
    if (e.cur_fn_id >= e.funcs.len) return .{ .lean = false, .used_mask = 0xFFFF };
    const fn_node = e.funcs[e.cur_fn_id];
    const slot = findAssignSlot(fn_node, args.ptr) orelse return .{ .lean = false, .used_mask = 0xFFFF };
    if (!slotSafeForLeanMatch(fn_node, slot, false)) return .{ .lean = false, .used_mask = 0xFFFF };
    var mask: u32 = 0;
    collectMatchElemMask(fn_node, slot, &mask);
    return .{ .lean = true, .used_mask = if (mask == 0) 0 else mask };
}

pub fn tryEmitRegexAotCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!is(op, "builtin") or args.len < 5 or args[0] != .string) return false;
    const bname = args[0].string;
    const is_test = is(bname, "regex_aot_test");
    const is_exec = is(bname, "regex_aot_exec");
    if (!is_test and !is_exec) return false;
    if (args[1] != .array or !is(tag(args[1]), "num") or args[1].array.items.len < 2) return false;
    const raw_id = at(args[1], 1);
    const rid: i64 = switch (raw_id) {
        .integer => |iv| iv,
        .float => |fv| @intFromFloat(fv),
        else => return false,
    };
    if (rid < 0) return false;

    const input_arg = args[4];
    const borrow = e.isBorrowable(input_arg);

    e.serial += 1;
    const id = e.serial;
    try e.out.print("reaot{d}: {{ ", .{id});
    const arr_b: ArrBorrow = if (!borrow) try tryEmitArrBorrow(e, id, input_arg) else .{ .borrowed = false, .slot = 0 };
    if (!arr_b.borrowed) {
        try e.out.print("const _rv{d}: V = ", .{id});
        if (borrow) try e.emitBorrowed(input_arg) else try e.emit(input_arg);
        if (!borrow) try e.out.print("; defer _rv{d}.drop()", .{id});
    }

    if (is_test) {
        try e.out.print("; if (_rv{d}.isStr()) {{ const _rs{d} = _rv{d}.asStr().bytes; const _ka{d} = if (comptime @hasDecl(V, \"fastAsciiLen\")) (_rv{d}.fastAsciiLen() != null) else String.isAsciiValue(_rv{d}); const _rr{d} = if (@hasDecl(@This(), \"jex_re_aot_{d}_test_ascii\")) jex_re_aot_{d}_test_ascii(_rs{d}, 0, false, _ka{d}) else if (@hasDecl(@This(), \"jex_re_aot_{d}_test\")) jex_re_aot_{d}_test(_rs{d}, 0, false) else blk{d}: {{ const _nc{d}: usize = if (@hasDecl(@This(), \"jex_re_aot_{d}_ncaps\")) jex_re_aot_{d}_ncaps else 16; var _rc{d}: [_nc{d} * 2]isize = undefined; break :blk{d} jex_re_aot_{d}_exec(_rs{d}, 0, false, &_rc{d}); }}; if (_rr{d} != .fallback_utf8) break :reaot{d} boolean(_rr{d} == .matched); }} break :reaot{d} RegexCache.litTest(&.{{", .{ id, id, id, id, id, id, id, rid, rid, id, id, rid, rid, id, id, id, rid, rid, id, id, id, rid, id, id, id, id, id, id });
    } else {
        const info = isLeanMatchExec(e, args);
        try e.out.print("; if (_rv{d}.isStr()) {{ const _nc{d}: usize = if (@hasDecl(@This(), \"jex_re_aot_{d}_ncaps\")) jex_re_aot_{d}_ncaps else 16; var _rc{d}: [_nc{d} * 2]isize = @splat(-1); const _rs{d} = _rv{d}.asStr().bytes; const _ka{d} = if (comptime @hasDecl(V, \"fastAsciiLen\")) (_rv{d}.fastAsciiLen() != null) else String.isAsciiValue(_rv{d}); const _rr{d} = if (@hasDecl(@This(), \"jex_re_aot_{d}_exec_ascii\")) jex_re_aot_{d}_exec_ascii(_rs{d}, 0, false, &_rc{d}, _ka{d}) else jex_re_aot_{d}_exec(_rs{d}, 0, false, &_rc{d}); if (_rr{d} == .missed) break :reaot{d} V.nil; if (_rr{d} == .matched and _rc{d}[0] >= 0 and _rc{d}[1] >= _rc{d}[0]) break :reaot{d} ", .{ id, id, rid, rid, id, id, id, id, id, id, id, id, rid, rid, id, id, id, rid, id, id, id, id, id, id, id, id, id });
        if (info.lean) {
            try e.out.print("RegexCache.buildAotMatchMasked(_rv{d}, _rs{d}, &_rc{d}, @as(usize, _nc{d} - 1), {d}); }} break :reaot{d} RegexCache.litExec(&.{{", .{ id, id, id, id, info.used_mask, id });
        } else {
            try e.out.print("RegexCache.buildAotMatchN(_rv{d}, _rs{d}, &_rc{d}, @as(usize, _nc{d} - 1)); }} break :reaot{d} RegexCache.litExec(&.{{", .{ id, id, id, id, id });
        }
    }

    try e.emit(args[2]);
    try e.put(", ");
    try e.emit(args[3]);
    if (arr_b.borrowed) {
        try e.out.print(", if (_ui{d} < _col{d}.items.len) _rv{d}.read() else NativeMath.arrGetI32(vars[{d}], _ii{d})}}); }}", .{ id, id, id, arr_b.slot, id });
    } else {
        try e.out.print(", _rv{d}.read()}}); }}", .{id});
    }

    return true;
}

fn isSlotRefFree(n: Json, slot: i64, skip_a: [*]const Json, skip_b: [*]const Json) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const items = n.array.items;
    if (items.ptr == skip_a or items.ptr == skip_b) return true;
    if (items[0] == .string) {
        const op = tag(n);
        if ((is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal")) and items.len >= 2 and items[1] == .integer and items[1].integer == slot) return false;
    }
    const start: usize = if (items[0] == .string) 1 else 0;
    for (items[start..]) |ch| if (!isSlotRefFree(ch, slot, skip_a, skip_b)) return false;
    return true;
}

fn isLocalSlot(n: Json, slot: i64) bool {
    return n == .array and n.array.items.len >= 2 and n.array.items[0] == .string and is(tag(n), "local") and n.array.items[1] == .integer and n.array.items[1].integer == slot;
}

fn isNotNullCheckOn(cond: Json, slot: i64) bool {
    if (cond != .array or cond.array.items.len < 2 or cond.array.items[0] != .string) return false;
    if (isLocalSlot(cond, slot)) return true;
    const op = tag(cond);
    if ((is(op, "!==") or is(op, "!=")) and cond.array.items.len == 3) {
        return (isNullNode(at(cond, 2)) and isLocalSlot(at(cond, 1), slot)) or (isNullNode(at(cond, 1)) and isLocalSlot(at(cond, 2), slot));
    }
    if (is(op, "!") and cond.array.items.len == 2 and at(cond, 1) == .array and at(cond, 1).array.items.len == 3 and at(cond, 1).array.items[0] == .string) {
        const inner = at(cond, 1);
        const iop = tag(inner);
        if (is(iop, "===") or is(iop, "==")) return (isNullNode(at(inner, 2)) and isLocalSlot(at(inner, 1), slot)) or (isNullNode(at(inner, 1)) and isLocalSlot(at(inner, 2), slot));
    }
    return false;
}

fn parseCapLenTerms(n: Json, slot: i64, caps: *[16]u8, n_caps: *usize) bool {
    if (n != .array or n.array.items.len != 3 or n.array.items[0] != .string) return false;
    const op = tag(n);
    if (is(op, "+")) return parseCapLenTerms(at(n, 1), slot, caps, n_caps) and parseCapLenTerms(at(n, 2), slot, caps, n_caps);
    if (!is(op, "get")) return false;
    const key_len = at(n, 2);
    if (key_len != .array or key_len.array.items.len < 2 or key_len.array.items[0] != .string or !is(tag(key_len), "str") or key_len.array.items[1] != .string or !is(key_len.array.items[1].string, "length")) return false;
    const inner = at(n, 1);
    if (inner != .array or inner.array.items.len != 3 or inner.array.items[0] != .string or !is(tag(inner), "get")) return false;
    if (!isLocalSlot(at(inner, 1), slot) or !isConstNonNegInt(at(inner, 2))) return false;
    const k = jsonNonNegInt(at(inner, 2)) orelse return false;
    if (k >= 16 or n_caps.* >= 16) return false;
    caps.*[n_caps.*] = @intCast(k);
    n_caps.* += 1;
    return true;
}

pub fn tryEmitSraRegexPair(e: anytype, stmts: []const Json, idx: usize) WriteError!bool {
    if (idx + 1 >= stmts.len or e.cur_fn_id >= e.funcs.len) return false;
    const s0 = stmts[idx];
    const s1 = stmts[idx + 1];
    if (s0 != .array or s0.array.items.len != 3 or s0.array.items[0] != .string or (!is(tag(s0), "init") and !is(tag(s0), "set")) or at(s0, 1) != .integer or at(s0, 1).integer < 0) return false;
    const m_slot = at(s0, 1).integer;
    const call_n = at(s0, 2);
    if (call_n != .array or call_n.array.items.len < 6 or call_n.array.items[0] != .string or !is(tag(call_n), "builtin") or at(call_n, 1) != .string or !is(at(call_n, 1).string, "regex_aot_exec")) return false;
    const rid = jsonNonNegInt(at(call_n, 2)) orelse return false;
    if (s1 != .array or s1.array.items.len != 3 or s1.array.items[0] != .string or !is(tag(s1), "if") or !isNotNullCheckOn(at(s1, 1), m_slot)) return false;
    var body_stmt = at(s1, 2);
    while (body_stmt == .array and body_stmt.array.items.len == 2 and body_stmt.array.items[0] == .string and is(tag(body_stmt), "block") and at(body_stmt, 1) == .array) body_stmt = at(body_stmt, 1);
    if (body_stmt != .array or body_stmt.array.items.len != 3 or body_stmt.array.items[0] != .string or !is(tag(body_stmt), "set") or at(body_stmt, 1) != .integer or at(body_stmt, 1).integer < 0 or at(body_stmt, 1).integer == m_slot) return false;
    const acc: usize = @intCast(at(body_stmt, 1).integer);
    const rhs = at(body_stmt, 2);
    if (rhs != .array or rhs.array.items.len != 3 or rhs.array.items[0] != .string or !is(tag(rhs), "+") or !isLocalSlot(at(rhs, 1), @intCast(acc))) return false;
    var caps: [16]u8 = @splat(0);
    var n_caps: usize = 0;
    if (!parseCapLenTerms(at(rhs, 2), m_slot, &caps, &n_caps) or n_caps == 0) return false;
    if (!isSlotRefFree(e.funcs[e.cur_fn_id], m_slot, s0.array.items.ptr, s1.array.items.ptr)) return false;

    const c_args = call_n.array.items[1..];
    const input_arg = c_args[4];
    const borrow = e.isBorrowable(input_arg);
    e.serial += 1;
    const id = e.serial;

    try e.out.print("sra{d}: {{\n", .{id});
    const arr_b: ArrBorrow = if (!borrow) try tryEmitArrBorrow(e, id, input_arg) else .{ .borrowed = false, .slot = 0 };
    if (!arr_b.borrowed) {
        try e.out.print("const _rv{d}: V = ", .{id});
        if (borrow) try e.emitBorrowed(input_arg) else try e.emit(input_arg);
        try e.put(";\n");
        if (!borrow) try e.out.print("defer _rv{d}.drop();\n", .{id});
    } else try e.put(";\n");

    try e.out.print("if (_rv{d}.isStr() and (if (comptime @hasDecl(V, \"fastAsciiLen\")) (_rv{d}.fastAsciiLen() != null) else String.isAsciiValue(_rv{d}))) {{\n", .{ id, id, id });
    try e.out.print("const _nc{d}: usize = if (@hasDecl(@This(), \"jex_re_aot_{d}_ncaps\")) jex_re_aot_{d}_ncaps else 16;\nvar _rc{d}: [_nc{d} * 2]isize = @splat(-1);\nconst _rs{d} = _rv{d}.asStr().bytes;\nconst _rr{d} = if (@hasDecl(@This(), \"jex_re_aot_{d}_exec_ascii\")) jex_re_aot_{d}_exec_ascii(_rs{d}, 0, false, &_rc{d}, true) else jex_re_aot_{d}_exec(_rs{d}, 0, false, &_rc{d});\n", .{ id, rid, rid, id, id, id, id, id, rid, rid, id, id, rid, id, id });
    try e.out.print("if (_rr{d} != .fallback_utf8) {{\nif (_rr{d} == .matched and _rc{d}[0] >= 0 and _rc{d}[1] >= _rc{d}[0]", .{ id, id, id, id, id });
    for (0..n_caps) |ci| try e.out.print(" and _rc{d}[{d}] >= 0 and _rc{d}[{d}] >= _rc{d}[{d}]", .{ id, caps[ci] * 2, id, caps[ci] * 2 + 1, id, caps[ci] * 2 });
    try e.put(") {\nconst _sl: usize = ");
    for (0..n_caps) |ci| {
        if (ci > 0) try e.put(" + ");
        try e.out.print("@as(usize, @intCast(_rc{d}[{d}] - _rc{d}[{d}]))", .{ id, caps[ci] * 2 + 1, id, caps[ci] * 2 });
    }
    try e.put(";\n");
    if (xmm_acc.isActive(acc)) {
        try e.out.print("if (_fok) {{\n_facc += @as(f64, @floatFromInt(_sl));\n}} else {{\nOps.addInPlace(&vars[{d}], num(@floatFromInt(_sl)));\n}}\n", .{acc});
    } else if (e.isNumSlot(acc)) {
        try e.out.print("n_{d} += @as(f64, @floatFromInt(_sl));\n", .{acc});
    } else try e.out.print("Ops.addInPlace(&vars[{d}], num(@floatFromInt(_sl)));\n", .{acc});
    try e.out.print("}}\nbreak :sra{d};\n}}\n}}\nconst _mv{d}: V = RegexCache.litExec(&.{{", .{ id, id });
    try e.emit(c_args[2]);
    try e.put(", ");
    try e.emit(c_args[3]);
    if (arr_b.borrowed) try e.out.print(", if (_ui{d} < _col{d}.items.len) _rv{d}.read() else NativeMath.arrGetI32(vars[{d}], _ii{d})}});\n", .{ id, id, id, arr_b.slot, id }) else try e.out.print(", _rv{d}.read()}});\n", .{id});
    try e.out.print("defer _mv{d}.drop();\nif (!V.same(_mv{d}, V.nil)) {{\n", .{ id, id });
    if (xmm_acc.isActive(acc)) try e.out.print("if (_fok) {{\nvars[{d}] = num(_facc);\n_fok = false;\n}}\n", .{acc});
    try e.out.print("var _fs{d}: f64 = 0.0;\n", .{id});
    for (0..n_caps) |ci| try e.out.print("_fs{d} += Collection.getLength(Collection.getNumBorrowed(_mv{d}, {d}.0)).asNum();\n", .{ id, id, caps[ci] });
    if (e.isNumSlot(acc)) try e.out.print("n_{d} += _fs{d};\n", .{ acc, id }) else try e.out.print("Ops.addInPlace(&vars[{d}], num(_fs{d}));\n", .{ acc, id });
    try e.put("}\n}\n");
    e.invalidateTypeofSlot(acc);
    return true;
}
