// Expression, call, literal (including 8B strLit), and slot emission helpers.
const std = @import("std");
const native = @import("codegen-native.zig");
const aot_re = @import("codegen-aot-re.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops = @import("codegen-ops.zig");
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
    if (is(op, "math") or is(op, "method") or is(op, "isArray") or is(op, "builtin")) {
        const method = is(op, "method");
        if (method and try @import("codegen-fast-methods.zig").tryEmitFastMethod(e, args)) {
            return true;
        }

        const test_array = is(op, "isArray");
        if (test_array) {
            try e.put("Builtins.isArray(");
        } else {
            try e.put(if (method) "ShapeTable.methodIC(\"" else if (is(op, "builtin")) "Builtins.call(\"" else "Builtins.math(\"");
            try e.escaped(args[0].string);
            try e.put("\", ");
            if (method) {
                try e.emit(args[1]);
                try e.put(", ");
            }
        }

        try e.put("&.{");
        try ops.emitArgList(e, args[if (test_array) 0 else if (method) 2 else 1..]);
        if (method) {
            try e.out.print("}}, &method_ics[{d}])", .{e.nextIC("method_ic_count")});
        } else {
            try e.put("})");
        }
    } else if (is(op, "named") or is(op, "closure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        const custom = !is(fk, "normal");
        try e.out.print("Callable.{s}(jex_fn_{d}, {d}, {d}, &.{{", .{ if (custom) "makeKind" else "make", args[0].integer, args[1].integer, if (is(op, "named")) args[0].integer else 0 });
        try ops.emitArgList(e, args[2..]);
        if (custom) try e.out.print("}}, .{s})", .{fk}) else try e.put("})");
    } else if (is(op, "selfClosure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        if (e.async_mode) {
            try e.out.print("RtHelpers.cloneClosure(jex_fn_{d}, {d}, af.env, .{s})", .{ args[0].integer, args[1].integer, fk });
        } else {
            try e.out.print("RtHelpers.selfClosure(jex_fn_{d}, {d}, frame.self_env, frame.env, .{s})", .{ args[0].integer, args[1].integer, fk });
        }
    } else if (is(op, "bindClosure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        try e.out.print("RtHelpers.bindClosure(jex_fn_{d}, {d}, ", .{ args[0].integer, args[1].integer });
        try e.emit(args[2]);
        try e.out.print(", .{s})", .{fk});
    } else if (is(op, "invoke")) {
        try e.put(if (is(tag(args[0]), "target")) "Class.invoke(" else "Callable.invoke(");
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

pub fn isLiteralNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    return is(op, "str") or is(op, "num") or is(op, "special") or is(op, "bool") or is(op, "null") or is(op, "undefined");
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
        try e.put(if (is(args[0].string, "NaN")) "num(std.math.nan(f64))" else "num(std.math.inf(f64))");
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

fn emitSlotAndLiteral(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!e.async_mode and try native_fn.tryEmitSlotOp(e, op, args)) return true;
    if (try emitLiteral(e, op, args)) return true;
    if (is(op, "parameter")) {
        if (e.direct_fn) {
            try e.out.print("p_{d}", .{args[0].integer});
        } else if (e.exceptions) try e.out.print("frame.take(&consumed,{d})", .{args[0].integer}) else try e.out.print("Builtins.arg(frame.args,{d})", .{args[0].integer});
    } else if (is(op, "rest")) {
        try e.out.print("Pack.rest(frame.args,{d})", .{args[0].integer});
    } else if (is(op, "global")) {
        try e.out.print("globalSlot({d}).read()", .{args[0].integer});
    } else if (is(op, "globalInit")) {
        try e.out.print("globals[{d}] = ", .{args[0].integer});
        try e.emit(args[1]);
        try e.put(";\n");
    } else if (is(op, "globalSet")) {
        try e.out.print("V.replace(globalSlot({d}), ", .{args[0].integer});
        try e.emit(args[1]);
        try e.put(");\n");
    } else if (is(op, "stepCell") or is(op, "stepLocal") or is(op, "stepGlobal")) {
        if (is(op, "stepCell")) {
            try e.put("V.stepCell(");
            try e.emit(args[0]);
        } else if (is(op, "stepLocal")) {
            try e.put("V.step(&");
            if (e.async_mode) {
                try e.emitAsyncSlotPtr(args[0].integer);
            } else {
                try e.out.print("vars[{d}]", .{args[0].integer});
            }
        } else try e.out.print("V.step(globalSlot({d})", .{args[0].integer});
        try e.out.print(", {}, {})", .{ args[1].bool, args[2].bool });
    } else if (is(op, "init")) {
        const s = args[0].integer;
        if (e.async_mode) {
            try e.put("V.replace(&");
            try e.emitAsyncSlotPtr(s);
            try e.put(", ");
            try e.emit(args[1]);
            try e.put(");\n");
        } else {
            e.serial += 1;
            try e.out.print("vars[{d}] = ", .{s});
            if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) try e.emit(args[1]);
            if (e.isStrSlot(@intCast(s))) try e.out.print("; sm_{d}.valid = false; sm_{d}.fast_ascii = false", .{ s, s });
            try e.out.print(";\ndefer vars[{d}].drop();\n", .{s});
            e.invalidateTypeofSlot(@intCast(s));
            if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(@intCast(s), @intCast(at(tsrc, 1).integer));
                }
            }
        }
    } else if (is(op, "set")) {
        try e.put("V.replace(&");
        if (e.async_mode) {
            try e.emitAsyncSlotPtr(args[0].integer);
        } else {
            try e.out.print("vars[{d}]", .{args[0].integer});
        }

        try e.put(", ");
        if (e.async_mode) {
            try e.emit(args[1]);
        } else {
            e.serial += 1;
            if (!try @import("codegen-fast-methods.zig").tryEmitNumPropLocal(e, args[1], e.serial, .boxed_val)) try e.emit(args[1]);
        }
        try e.put(");\n");

        if (!e.async_mode) {
            const ds: usize = @intCast(args[0].integer);
            if (e.isStrSlot(ds)) try e.out.print("sm_{d}.valid = false; sm_{d}.fast_ascii = false;\n", .{ ds, ds });
            e.invalidateTypeofSlot(ds);
            if (args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "typeof")) {
                const tsrc = at(args[1], 1);
                if (tsrc == .array and tsrc.array.items.len == 2 and is(tag(tsrc), "local")) {
                    e.setTypeofSlot(ds, @intCast(at(tsrc, 1).integer));
                }
            }
        }
    } else if (is(op, "argv")) {
        try e.out.print("argument({d})", .{args[0].integer});
    } else if (is(op, "env") or is(op, "local")) {
        if (is(op, "local") and e.async_mode) {
            try e.emitAsyncSlotPtr(args[0].integer);
            try e.put(".read()");
        } else try e.out.print("{s}[{d}].read()", .{ if (is(op, "env")) (if (e.async_mode) "af.env" else "frame.env") else "vars", args[0].integer });
    } else return false;
    return true;
}

pub fn emitExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    if (try emitSlotAndLiteral(e, op, args)) return;
    if (!e.async_mode and try native.tryEmitExpr(e, op, args)) return;
    if (try @import("codegen-emitter.zig").tryEmitTypeofCmp(e, op, args, true)) return;
    if (try aot_re.tryEmitBorrowedExpr(e, op, args, id)) return;
    if (try aot_re.tryEmitFlowOp(e, op, args)) return;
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
        } else if (is(kind, "default")) try e.out.print("!lhs{d}.isUndef()", .{id}) else try e.out.print("{s}lhs{d}.truthy()", .{ if (is(kind, "&&")) "!" else "", id });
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
            try e.out.print("guard{d}: {{ vars[{d}]=", .{ id, slot });
            try e.emit(args[1]);
            try e.out.print("; defer vars[{d}].drop(); if(vars[{d}].isNil() or vars[{d}].isUndef()) break :guard{d} V.undef; break :guard{d} ", .{ slot, slot, slot, id, id });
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
    } else if (is(op, "!") or is(op, "neg") or is(op, "pos") or is(op, "~")) {
        try e.put(if (is(op, "!")) "boolean(!V.truth(" else if (is(op, "neg")) "Ops.neg(" else if (is(op, "~")) "Ops.bnot(" else "Ops.pos(");
        try e.emit(args[0]);
        try e.put(if (is(op, "!")) "))" else ")");
    } else if (is(op, "+") or is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=") or is(op, "in") or is(op, "delete")) {
        try e.put(if (is(op, "+")) "plus(" else if (is(op, "===")) "boolean(V.equal(" else if (is(op, "!==")) "boolean(!V.equal(" else if (is(op, "==")) "boolean(LangOps.looseEqual(" else if (is(op, "!=")) "boolean(!LangOps.looseEqual(" else if (is(op, "in")) "LangOps.hasProp(" else "LangOps.deleteProp(");
        try e.emit(args[0]);
        try e.put(", ");
        try e.emit(args[1]);
        try e.put(if (is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) "))" else ")");
    } else {
        const helper: S = if (is(op, "-")) "Ops.sub" else if (is(op, "*")) "Ops.mul" else if (is(op, "/")) "Ops.div" else if (is(op, "%")) "Ops.rem" else if (is(op, "**")) "Ops.pow" else if (is(op, "&")) "Ops.band" else if (is(op, "|")) "Ops.bor" else if (is(op, "^")) "Ops.bxor" else if (is(op, "<<")) "Ops.shl" else if (is(op, ">>")) "Ops.shr" else if (is(op, ">>>")) "Ops.ushr" else if (is(op, "<")) "Ops.lt" else if (is(op, "<=")) "Ops.le" else if (is(op, ">")) "Ops.gt" else if (is(op, ">=")) "Ops.ge" else unreachable;

        try e.out.print("{s}(", .{helper});

        try e.emit(args[0]);

        try e.put(", ");

        try e.emit(args[1]);

        try e.put(")");
    }
}
