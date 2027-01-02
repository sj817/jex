// Expression, call, literal (including 8B strLit), and slot emission helpers.
const std = @import("std");
const native = @import("codegen-native.zig");
const aot_re = @import("codegen-aot-re.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops = @import("codegen-ops.zig");
const ops_access = @import("codegen-ops-access.zig");
const str_chain = @import("codegen-str-chain.zig");
const ops_slot = @import("codegen-ops-slot.zig");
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

pub fn emitCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!e.async_mode and try native.tryEmitCall(e, op, args)) return true;

    if (is(op, "builtin") and try str_chain.tryEmitJson1(e, args)) return true;
    if (is(op, "builtin") and try aot_re.tryEmitRegexAotCall(e, op, args)) return true;
    const fm = @import("codegen-fast-methods.zig");
    if (is(op, "builtin") and try fm.tryEmitDefineValueFast(e, args)) return true;
    if (is(op, "math") or is(op, "method") or is(op, "isArray") or is(op, "builtin")) {
        const method = is(op, "method");
        if (method and try @import("codegen-fast-methods.zig").tryEmitFastMethod(e, args)) {
            return true;
        }

        const test_array = is(op, "isArray");
        if (method and fm.canBorrowMethodBase(e, args[1], args[2..])) {
            return try @import("codegen-xmm-acc.zig").emitMethodBorrowedICRet(e, args);
        }

        if (test_array) try e.put("Builtins.isArray(") else {
            const pfx: S = if (method)
                "ShapeTable.methodIC(\""
            else if (is(op, "builtin"))
                "Builtins.call(\""
            else
                "Builtins.math(\"";
            try e.put(pfx);
            try e.escaped(args[0].string);
            try e.put("\", ");
            if (method) {
                try e.emit(args[1]);
                try e.put(", ");
            }
        }

        try e.put("&.{");
        const start_arg: usize = blk: {
            if (test_array) break :blk 0;
            if (method) break :blk 2;
            break :blk 1;
        };
        try ops.emitArgList(e, args[start_arg..]);
        if (method) {
            try e.out.print("}}, &method_ics[{d}])", .{e.nextIC("method_ic_count")});
        } else {
            try e.put("})");
        }
    } else if (is(op, "named") or is(op, "closure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        const custom = !is(fk, "normal");
        const mk: S = if (custom) "makeKind" else "make";
        const fn_id = if (is(op, "named")) args[0].integer else 0;
        try e.out.print(
            "Callable.{s}(jex_fn_{d}, {d}, {d}, &.{{",
            .{ mk, args[0].integer, args[1].integer, fn_id },
        );
        try ops.emitArgList(e, args[2..]);
        if (custom) try e.out.print("}}, .{s})", .{fk}) else try e.put("})");
    } else if (is(op, "selfClosure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        if (e.async_mode) {
            try e.out.print(
                "RtHelpers.cloneClosure(jex_fn_{d}, {d}, af.env, .{s})",
                .{ args[0].integer, args[1].integer, fk },
            );
        } else {
            try e.out.print(
                "RtHelpers.selfClosure(jex_fn_{d}, {d}, frame.self_env, frame.env, .{s})",
                .{ args[0].integer, args[1].integer, fk },
            );
        }
    } else if (is(op, "bindClosure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        try e.out.print("RtHelpers.bindClosure(jex_fn_{d}, {d}, ", .{ args[0].integer, args[1].integer });
        try e.emit(args[2]);
        try e.out.print(", .{s})", .{fk});
    } else if (is(op, "invoke")) {
        const inv: S = if (is(tag(args[0]), "target"))
            "Class.invoke("
        else
            "Callable.invoke(";
        try e.put(inv);
        try e.emit(args[0]);
        try e.put(", &.{");
        try ops.emitArgList(e, args[1..]);
        try e.put("})");
    } else if (is(op, "call") or is(op, "log")) {
        const call = is(op, "call");
        if (call and try ops.tryEmitDirectCall(e, args, 0, false)) return true;
        if (call) {
            try e.out.print("jex_fn_{d}(.{{.args=&.{{", .{args[0].integer});
        } else {
            try e.put("log(&.{");
        }

        try ops.emitArgList(e, args[@intFromBool(call)..]);
        try e.put(if (call) "}})" else "})");
    } else return false;
    return true;
}

pub fn isNoThrowDirectArg(n: Json) bool {
    if (isLiteralNode(n)) return true;
    return n == .array and n.array.items.len == 2 and is(tag(n), "local");
}

pub fn isLiteralNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    return is(op, "str") or is(op, "num") or is(op, "special") or
        is(op, "bool") or is(op, "null") or is(op, "undefined");
}

pub fn emitLiteral(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "str")) {
        try e.put("strLit(\"");
        try e.escaped(args[0].string);
        try e.put("\")");
    } else if (is(op, "bigint")) {
        try e.put("BigIntBuiltin.literal(\"");
        try e.escaped(args[0].string);
        try e.put("\")");
    } else if (is(op, "special")) {
        if (is(args[0].string, "NaN")) {
            try e.put("num(std.math.nan(f64))");
        } else {
            try e.put("num(std.math.inf(f64))");
        }
    } else if (is(op, "num")) {
        const f = switch (args[0]) {
            .float => |v| v,
            .integer => |v| @as(f64, @floatFromInt(v)),
            .number_string => |s| std.fmt.parseFloat(f64, s) catch unreachable,
            else => unreachable,
        };

        try e.out.print("num(@bitCast(@as(u64, {d})))", .{@as(u64, @bitCast(f))});
    } else if (is(op, "bool")) {
        try e.put(if (args[0].bool) "boolean(true)" else "boolean(false)");
    } else if (is(op, "null") or is(op, "undefined")) {
        try e.put(if (is(op, "null")) "V.nil" else "V.undef");
    } else return false;
    return true;
}

pub fn emitExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    if (try ops_slot.emitSlotAndLiteral(e, op, args)) return;

    if (!e.async_mode and try native.tryEmitExpr(e, op, args)) return;
    const em = @import("codegen-emitter.zig");
    const brw = @import("codegen-borrow.zig");
    if (try em.tryEmitTypeofCmp(e, op, args, true) or
        try brw.tryEmitPropEqStrLit(e, op, args, id, true)) return;
    if (try aot_re.tryEmitBorrowedExpr(e, op, args, id) or try aot_re.tryEmitFlowOp(e, op, args)) return;
    if (is(op, "seq")) {
        try e.out.print("seq{d}: {{ ", .{id});
        for (args[0 .. args.len - 1]) |s| try e.emit(s);
        try e.out.print("break :seq{d} ", .{id});
        try e.emit(args[args.len - 1]);
        try e.put("; }");
    } else if (is(op, "lazy")) {
        const kind = args[0].string;
        try e.out.print("lazy{d}: {{ const lhs{d}: V = ", .{ id, id });
        try e.emit(args[1]);
        try e.put("; if (");
        if (is(kind, "??")) {
            try e.out.print("!lhs{d}.isNil() and !lhs{d}.isUndef()", .{ id, id });
        } else if (is(kind, "default")) {
            try e.out.print("!lhs{d}.isUndef()", .{id});
        } else {
            const neg: S = if (is(kind, "&&")) "!" else "";
            try e.out.print("{s}lhs{d}.truthy()", .{ neg, id });
        }

        try e.out.print(") break :lazy{d} lhs{d}; lhs{d}.drop(); break :lazy{d} ", .{ id, id, id, id });
        try e.emit(args[2]);
        try e.put("; }");
    } else if (is(op, "guard")) {
        const slot = args[0].integer;
        if (e.async_mode) {
            try e.out.print("guard{d}: {{ V.replace(&", .{id});
            try e.emitAsyncSlotPtr(slot);
            try e.put(", ");
            try e.emit(args[1]);
            try e.put("); if(");
            try e.emitAsyncSlotPtr(slot);
            try e.put(".isNil() or ");
            try e.emitAsyncSlotPtr(slot);
            try e.out.print(".isUndef()) break :guard{d} V.undef; const gres{d}:V=", .{ id, id });
            try e.emit(args[2]);
            try e.put("; V.replace(&");
            try e.emitAsyncSlotPtr(slot);
            try e.out.print(", V.undef); break :guard{d} gres{d}; }}", .{ id, id });
        } else {
            try e.out.print("guard{d}: {{ V.replace(&vars[{d}], ", .{ id, slot });
            try e.emit(args[1]);
            try e.out.print(
                \\);
                \\defer V.replace(&vars[{d}], .undef);
                \\if (vars[{d}].isNil() or vars[{d}].isUndef()) break :guard{d} V.undef;
                \\break :guard{d} 
            ,
                .{ slot, slot, slot, id, id },
            );
            try e.emit(args[2]);
            try e.put("; }");
        }
    } else if (is(op, "?:")) {
        try e.put("(if (");
        try e.emitCond(args[0]);
        try e.put(") ");
        try e.emit(args[1]);
        try e.put(" else ");
        try e.emit(args[2]);
        try e.put(")");
    } else if (is(op, "pos") and !e.async_mode and !e.has_bigint and
        args[0] == .array and args[0].array.items.len == 2 and is(tag(args[0]), "local"))
    {
        const s: usize = @intCast(at(args[0], 1).integer);
        if (@import("codegen-emitter.zig").isKnownNumLocal(s)) {
            try e.out.print("vars[{d}]", .{s});
        } else if (!e.isNumSlot(s) and !e.isBoolSlot(s) and
            !e.isNumArrSlot(s) and !e.isBit32Slot(s))
        {
            try e.out.print(
                "(if (vars[{d}].isNum()) vars[{d}] else Ops.pos(vars[{d}].read()))",
                .{ s, s, s },
            );
        } else {
            try e.put("Ops.pos(");
            try e.emit(args[0]);
            try e.put(")");
        }
    } else if (is(op, "!")) {
        try @import("codegen-xmm-acc.zig").emitNotExpr(e, args[0]);
    } else if (is(op, "neg") or is(op, "pos") or is(op, "~")) {
        const ufn: S = if (is(op, "neg"))
            "Ops.neg("
        else if (is(op, "~"))
            "Ops.bnot("
        else
            "Ops.pos(";
        try e.put(ufn);
        try e.emit(args[0]);
        try e.put(")");
    } else if (try str_chain.tryEmitConcatChain(e, op, args)) {
        return;
    } else if (is(op, "&") and !e.async_mode and !e.has_bigint and
        args[0] == .array and args[0].array.items.len == 2 and
        is(tag(args[0]), "local") and ops_slot.int32ConstOf(args[1]) != null)
    {
        const s: usize = @intCast(at(args[0], 1).integer);
        const mask = ops_slot.int32ConstOf(args[1]).?;
        if (@import("codegen-emitter.zig").isKnownNumLocal(s)) {
            try e.out.print(
                \\(if (vars[{d}].isNum()) num(@floatFromInt(
                \\NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d})))
                \\else Ops.band(vars[{d}].read(), 
            ,
                .{ s, s, mask, s },
            );
        } else if (!e.isNumSlot(s) and !e.isBoolSlot(s) and
            !e.isNumArrSlot(s) and !e.isBit32Slot(s))
        {
            try e.out.print(
                \\(if (vars[{d}].isNum()) num(@floatFromInt(
                \\NativeMath.i32Of(vars[{d}].asNum()) & @as(i32, {d})))
                \\else Ops.band(vars[{d}].read(), 
            ,
                .{ s, s, mask, s },
            );
            try e.emit(args[1]);
            try e.put("))");
        } else {
            try e.put("Ops.band(");
            try e.emit(args[0]);
            try e.put(", ");
            try e.emit(args[1]);
            try e.put(")");
        }
    } else if (is(op, "+") or is(op, "===") or is(op, "!==") or
        is(op, "==") or is(op, "!=") or is(op, "in") or is(op, "delete"))
    {
        const bfn = ops_access.binaryOpHelper(op, false);
        try e.put(bfn);
        try e.emit(args[0]);
        try e.put(", ");
        try e.emit(args[1]);
        const is_eq = is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=");
        try e.put(if (is_eq) "))" else ")");
    } else {
        const raw = ops_access.binaryOpHelper(op, false);
        const helper = raw[0 .. raw.len - 1];

        try e.out.print("{s}(", .{helper});
        try e.emit(args[0]);
        try e.put(", ");
        try e.emit(args[1]);
        try e.put(")");
    }
}

pub fn canShapeObjLit(e: anytype, args: []const Json) bool {
    if (e.has_proxy or args.len < 2 or args.len > 24 or (args.len & 1) != 0) return false;

    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        if (!ops_slot.isStrLit(args[i])) return false;
        const k = at(args[i], 1).string;
        if (k.len == 0 or k[0] == 0 or is(k, "__proto__")) return false;
        var j: usize = 0;
        while (j < i) : (j += 2) {
            if (is(at(args[j], 1).string, k)) return false;
        }

        if (args[i + 1] == .array and args[i + 1].array.items.len > 0 and
            is(tag(args[i + 1]), "spread")) return false;
    }
    return true;
}

pub fn tryEmitShapedObjLit(e: anytype, args: []const Json, id: usize) WriteError!bool {
    if (!canShapeObjLit(e, args)) return false;
    const count = args.len >> 1;
    var need_temps = false;
    if (e.exceptions) {
        var i: usize = 1;
        while (i < args.len) : (i += 2) {
            if (e.containsThrowing(args[i .. i + 1])) {
                need_temps = true;
                break;
            }
        }
    }

    try e.out.print("obj{d}: {{ ", .{id});
    if (need_temps) {
        try e.out.print("var _osent{d} = false;\n", .{id});
        for (0..count) |i| {
            try e.out.print("const _ov{d}_{d}: V = ", .{ id, i });
            try e.emit(args[i * 2 + 1]);
            try e.out.print("; defer if (!_osent{d}) _ov{d}_{d}.drop();\n", .{ id, id, i });
        }
        try e.out.print("_osent{d} = true;\n", .{id});
    }

    const sic = e.nextIC("lit_shape_count");
    try e.out.print("break :obj{d} ShapeTable.makeShapedObj({d}, .{{ ", .{ id, count });
    for (0..count) |i| {
        if (i != 0) try e.put(", ");
        try e.put("\"");
        try e.escaped(at(args[i * 2], 1).string);
        try e.put("\"");
    }

    try e.put(" }, .{ ");
    for (0..count) |i| {
        if (i != 0) try e.put(", ");
        if (need_temps) {
            try e.out.print("_ov{d}_{d}", .{ id, i });
        } else {
            try e.emit(args[i * 2 + 1]);
        }
    }

    try e.out.print(" }}, &lit_shapes[{d}]); }}", .{sic});
    return true;
}
