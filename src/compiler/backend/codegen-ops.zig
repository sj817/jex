const std = @import("std");
const native = @import("codegen-native.zig");
const aot_re = @import("codegen-aot-re.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops_expr = @import("codegen-ops-expr.zig");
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

pub fn emitArgList(e: anytype, items: []const Json) WriteError!void {
    for (items, 0..) |arg, i| {
        if (i != 0) try e.put(", ");
        try e.emit(arg);
    }
}

pub fn tryEmitDirectCall(e: anytype, args: []const Json, id: usize, safe: bool) WriteError!bool {
    if (args.len == 0 or args[0] != .integer) return false;
    const fn_id: usize = @intCast(args[0].integer);
    const arity = e.fnArity(fn_id);
    const call_args = args[1..];
    if (!e.isDirectFn(fn_id) or call_args.len > arity) return false;
    for (call_args) |a| {
        if (a == .array and is(tag(a), "spread")) return false;
    }
    if (safe and call_args.len >= 2) {
        try e.out.print("build{d}: {{ var sent{d}=false;\n", .{ id, id });
        for (call_args, 0..) |arg, i| {
            try e.out.print("const a{d}_{d}:V=", .{ id, i });
            try e.emit(arg);
            if (i + 1 < call_args.len) {
                try e.out.print("; defer if(!sent{d}) a{d}_{d}.drop();\n", .{ id, id, i });
            } else {
                try e.put(";\n");
            }
        }
        try e.out.print("sent{d}=true; break :build{d} jex_direct_{d}(", .{ id, id, fn_id });
        for (0..arity) |i| {
            if (i < call_args.len) {
                try e.out.print("{s}a{d}_{d}", .{ if (i != 0) ", " else "", id, i });
            } else {
                try e.out.print("{s}V.undef", .{if (i != 0) ", " else ""});
            }
        }
        try e.put("); }");
        return true;
    }
    try e.out.print("jex_direct_{d}(", .{fn_id});
    try emitArgList(e, call_args);
    for (call_args.len..arity) |i| try e.out.print("{s}V.undef", .{if (i != 0) ", " else ""});
    try e.put(")");
    return true;
}

pub fn selection(e: anytype, args: []const Json, id: usize) WriteError!void {
    try e.out.print("{{ const selector{d}:V=", .{id});
    try e.emit(args[0]);
    try e.out.print("; defer selector{d}.drop();\n", .{id});
    if (args.len == 1) return e.put("}\n");
    var fallback = args.len;
    for (args[1..], 0..) |item, i| if (is(tag(at(item, 1)), "none")) {
        fallback = i;
    };
    try e.out.print("var case{d}:usize={d}; _=&case{d};\n", .{ id, args.len, id });
    for (args[1..], 0..) |item, i| {
        const condition = at(item, 1);
        if (is(tag(condition), "none")) continue;
        if (e.isBorrowable(condition)) {
            try e.out.print("if(case{d}=={d}){{if(V.same(selector{d},", .{ id, args.len, id });
            try e.emitBorrowed(condition);
            try e.out.print("))case{d}={d};}}\n", .{ id, i });
        } else {
            try e.out.print("if(case{d}=={d}){{const test{d}:V=", .{ id, args.len, id });
            try e.emit(condition);
            try e.out.print("; defer test{d}.drop(); if(V.same(selector{d},test{d}))case{d}={d};}}\n", .{ id, id, id, id, i });
        }
    }
    if (fallback != args.len) {
        try e.out.print("if(case{d}=={d})case{d}={d};\n", .{ id, args.len, id, fallback });
    }
    const previous = try e.beginZone();
    for (args[1..], 0..) |item, i| {
        try e.out.print("if(case{d}<={d})", .{ id, i });
        try e.emit(at(item, 2));
    }
    try e.endZone(previous);
    try e.put("if(flow.kind==.stop and flow.label==0)flow.kind=.normal;\n");
    try e.propagate();
    try e.put("}\n");
}

pub fn expanded(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    if (is(op, "call") and try tryEmitDirectCall(e, args, id, true)) return;
    if (is(op, "method") and try @import("codegen-fast-methods.zig").tryEmitPushFastSafe(e, args)) return;
    if (is(op, "method") and try @import("codegen-fast-methods.zig").tryEmitSliceFastSafe(e, args, id)) return;
    if (is(op, "object") and try ops_expr.tryEmitShapedObjLit(e, args, id)) return;
    if (is(op, "builtin") and try @import("codegen-fast-methods.zig").tryEmitDefineValueFast(e, args)) return;
    const object = is(op, "object");
    const method = is(op, "method");
    const invoke = is(op, "invoke");
    const call_priv = is(op, "callPriv");
    const start: usize = if (call_priv) 4 else if (method) 2 else if (invoke or is(op, "call") or is(op, "math") or is(op, "builtin")) 1 else 0;
    try e.out.print("build{d}: {{ var pack{d}:Pack=.{{}}; defer pack{d}.free();\n", .{ id, id, id });
    if (e.exceptions) {
        try e.out.print("var sent{d}=false; defer if(!sent{d}) Builtins.release(pack{d}.values.items);\n", .{ id, id, id });
    }

    const brw_method = method and @import("codegen-fast-methods.zig").canBorrowMethodBase(e, args[1], args[2..]);
    if (invoke or method or call_priv) {
        try e.out.print("const base{d}: {s} = ", .{ id, if (invoke and is(tag(args[0]), "target")) "Class.Target" else "V" });
        if (brw_method) try e.emitBorrowed(args[1]) else try e.emit(if (call_priv) args[2] else args[start - 1]);
        try e.put(";\n");
        if (e.exceptions and !brw_method) {
            const target = invoke and is(tag(args[0]), "target");
            if (!target or !is(at(args[0], 1).string, "base")) try e.out.print("defer if(!sent{d}) base{d}{s}.drop();\n", .{ id, id, if (target) ".base" else "" });
        }
    }
    var i = start;
    while (i < args.len) : (i += 1) {
        try e.out.print("pack{d}.", .{id});
        if (is(tag(args[i]), "spread")) {
            try e.put(if (object) "merge(" else "expand(");
            try e.emit(at(args[i], 1));
            if (object) try e.put(", &.{}");
        } else {
            try e.put(if (object) "field(" else "add(");
            try e.emit(args[i]);
            if (object) {
                i += 1;
                try e.put(", ");
                try e.emit(args[i]);
            }
        }
        try e.put(");\n");
    }
    if (e.exceptions) try e.out.print("sent{d}=true; ", .{id});
    try e.out.print("break :build{d} ", .{id});
    if (object or is(op, "array")) try e.put(if (object) "Collection.make(false," else "Collection.make(true,") else if (invoke) try e.out.print("{s}.invoke(base{d},", .{ if (is(tag(args[0]), "target")) "Class" else "Callable", id }) else if (is(op, "call")) try e.out.print("jex_fn_{d}(.{{.args=", .{args[0].integer}) else if (call_priv) {
        try e.out.print("LangOps.callPriv({d},{},base{d},\"", .{ args[0].integer, args[1].bool, id });
        try e.escaped(at(args[3], 1).string);
        try e.put("\",");
    } else if (method and brw_method) {
        try @import("codegen-xmm-acc.zig").emitExpandedMethodBorrowedIC(e, args[0].string, id);
    } else if (method) {
        try e.put("ShapeTable.methodIC(\"");
        try e.escaped(args[0].string);
        try e.out.print("\",base{d},", .{id});
    } else if (is(op, "builtin")) try e.out.print("Builtins.call(\"{s}\",", .{args[0].string}) else if (is(op, "math")) try e.out.print("Builtins.math(\"{s}\",", .{args[0].string}) else if (is(op, "isArray")) try e.put("Builtins.isArray(") else try e.put("log(");
    if (!brw_method) try e.out.print("pack{d}.values.items", .{id});
    if (method and !brw_method) try e.out.print(",&method_ics[{d}]", .{e.nextIC("method_ic_count")});
    if (is(op, "call")) try e.put("}");
    try e.put(if (brw_method) "; }" else "); }");
}

pub fn emitOwnedBinary(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    const write, const get_op = .{ is(op, "write"), is(op, "get") };
    const static_key = (if (write) args.len == 3 else get_op and args.len == 2) and args[1] == .array and is(tag(args[1]), "str");
    if (write and static_key and try @import("codegen-fast-methods.zig").tryEmitNumPropWrite(e, args[0], at(args[1], 1).string, args[2], id)) return;
    if (write) try e.put("{") else try e.out.print("operands{d}: {{", .{id});
    var any_drop = false;
    for (args, 0..) |arg, i| {
        if (static_key and i == 1) continue;
        if (!ops_expr.isLiteralNode(arg) and (e.async_mode or (!native.isProvablyNum(e, arg) and !native.isProvablyBool(e, arg)))) {
            any_drop = true;
            break;
        }
    }
    if (any_drop) try e.out.print("var sent{d}=false;\n", .{id});
    for (args, 0..) |arg, i| {
        if (static_key and i == 1) continue;
        const drop_needed = !ops_expr.isLiteralNode(arg) and (e.async_mode or (!native.isProvablyNum(e, arg) and !native.isProvablyBool(e, arg)));
        try e.out.print("const op{d}_{d}:V=", .{ id, i });
        try e.emit(arg);
        if (drop_needed) {
            try e.out.print("; defer if(!sent{d}) op{d}_{d}.drop();\n", .{ id, id, i });
        } else {
            try e.put(";\n");
        }
    }

    if (any_drop) try e.out.print("sent{d}=true; ", .{id});
    if (static_key) {
        if (!write and is(at(args[1], 1).string, "length")) {
            try e.out.print("break :operands{d} Collection.getLength(op{d}_0); }}", .{ id, id });
            return;
        }
        if (write) {
            try e.out.print("Collection.setStrIC(op{d}_0, \"", .{id});
        } else {
            try e.out.print("break :operands{d} Collection.getStrIC(op{d}_0, \"", .{ id, id });
        }

        try e.escaped(at(args[1], 1).string);
        if (write) {
            try e.out.print("\", op{d}_2, &prop_ics[{d}]); }}", .{ id, e.nextIC("prop_ic_count") });
        } else {
            try e.out.print("\", &prop_ics[{d}]); }}", .{e.nextIC("prop_ic_count")});
        }

        if (write and e.exceptions) try e.propagate();
        return;
    }

    if (!write) try e.out.print("break :operands{d} ", .{id});
    const equality = is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=");
    const helper: S = if (write) "Collection.set(" else if (is(op, "get")) "Collection.get(" else if (is(op, "in")) "LangOps.hasProp(" else if (is(op, "delete")) "LangOps.deleteProp(" else if (is(op, "instance")) "Class.instance(" else if (is(op, "+")) "plus(" else if (is(op, "===")) "boolean(V.equal(" else if (is(op, "!==")) "boolean(!V.equal(" else if (is(op, "==")) "boolean(LangOps.looseEqual(" else if (is(op, "!=")) "boolean(!LangOps.looseEqual(" else if (is(op, "-")) "Ops.sub(" else if (is(op, "*")) "Ops.mul(" else if (is(op, "/")) "Ops.div(" else if (is(op, "%")) "Ops.rem(" else if (is(op, "**")) "Ops.pow(" else if (is(op, "&")) "Ops.band(" else if (is(op, "|")) "Ops.bor(" else if (is(op, "^")) "Ops.bxor(" else if (is(op, "<<")) "Ops.shl(" else if (is(op, ">>")) "Ops.shr(" else if (is(op, ">>>")) "Ops.ushr(" else if (is(op, "<")) "Ops.lt(" else if (is(op, "<=")) "Ops.le(" else if (is(op, ">")) "Ops.gt(" else "Ops.ge(";
    try e.put(helper);
    for (args, 0..) |_, i| try e.out.print("op{d}_{d},", .{ id, i });
    try e.put(if (equality) ")); }" else "); }");
    if (write and e.exceptions) try e.propagate();
}

fn emitMemberKey(e: anytype, k: Json) WriteError!void {
    if (k == .array and k.array.items.len >= 2 and is(k.array.items[0].string, "str")) {
        try e.put("\"");
        try e.escaped(k.array.items[1].string);
        try e.put("\"");
        return;
    }

    try e.emit(k);
    try e.put(".asStr().bytes");
}

fn emitClassMembers(e: anytype, members: []const Json) WriteError!void {
    for (members) |m| {
        try e.out.print(".{{.kind=.{s},.name=", .{at(m, 1).string});
        try emitMemberKey(e, at(m, 2));
        try e.out.print(",.code=jex_fn_{d}}},", .{at(at(m, 3), 1).integer});
    }

    try e.put("})");
}

fn emitPrivOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "hasPriv") or is(op, "getPriv") or is(op, "stepPriv")) {
        try e.out.print("LangOps.{s}({d},{},", .{ op, args[0].integer, args[1].bool });
        try e.emit(args[2]);
        if (!is(op, "hasPriv")) {
            try e.put(",\"");
            try e.escaped(at(args[3], 1).string);
            try e.put("\"");
            if (is(op, "stepPriv")) try e.out.print(",{},{}", .{ args[4].bool, args[5].bool });
        }

        try e.put(")");
    } else if (is(op, "setPriv")) {
        e.serial += 1;
        const id = e.serial;
        try e.out.print("{{ const pbase{d}:V=", .{id});
        try e.emit(args[2]);
        try e.out.print("; var psent{d}=false; defer if(!psent{d}) pbase{d}.drop(); const pval{d}:V=", .{ id, id, id, id });
        try e.emit(args[4]);
        try e.out.print("; psent{d}=true; LangOps.setPriv({d},{},pbase{d},\"", .{ id, args[0].integer, args[1].bool, id });
        try e.escaped(at(args[3], 1).string);
        try e.out.print("\",pval{d}); }}\n", .{id});
        if (e.exceptions) try e.propagate();
    } else if (is(op, "callPriv")) {
        try e.out.print("LangOps.callPriv({d},{},", .{ args[0].integer, args[1].bool });
        try e.emit(args[2]);
        try e.put(",\"");
        try e.escaped(at(args[3], 1).string);
        try e.put("\",&.{");
        try emitArgList(e, args[4..]);
        try e.put("})");
    } else return false;
    return true;
}

fn canCacheObjLit(args: []const Json) bool {
    if (args.len == 0 or args.len >= 24 or (args.len & 1) != 0) return false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        if (args[i] != .array or !is(tag(args[i]), "str")) return false;
        const k = at(args[i], 1).string;
        if (k.len == 0 or k[0] == 0) return false;
    }

    return true;
}

pub fn isBorrowableGetBase(e: anytype, base: Json, key: Json) bool {
    if (!e.isSimpleNonMutating(key)) return false;
    const bt = tag(base);
    if (is(bt, "global")) return is(tag(key), "str") or is(tag(key), "num");
    if (!is(bt, "local")) return is(bt, "env") or is(bt, "receiver");
    const s: usize = @intCast(at(base, 1).integer);
    return !e.isNumSlot(s) and !e.isBoolSlot(s);
}

fn constUintOf(n: Json) ?u32 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num") or at(n, 1) != .integer) return null;
    const v = at(n, 1).integer;
    return if (v >= 0 and v <= std.math.maxInt(u32)) @intCast(v) else null;
}

fn sameGetExpr(a: Json, b: Json) bool {
    if (a != .array or b != .array or a.array.items.len != b.array.items.len) return false;
    for (a.array.items, b.array.items) |x, y| {
        if (x == .string and y == .string and is(x.string, y.string)) continue;
        if (x == .integer and y == .integer and x.integer == y.integer) continue;
        if (x == .array and y == .array and sameGetExpr(x, y)) continue;
        return false;
    }
    return true;
}

fn emitGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!void {
    if (try native.tryEmitGetOrWrite(e, write, args)) return;

    if (write and args.len == 3 and args[1] == .array and is(tag(args[1]), "str")) {
        const key = at(args[1], 1).string;
        if (!e.has_accessors and !e.has_proxy and is(tag(args[2]), "?:") and args[2].array.items.len == 4) {
            const c, const t, const f = .{ at(args[2], 1), at(args[2], 2), at(args[2], 3) };
            if (is(tag(c), "get") and c.array.items.len == 3 and sameGetExpr(at(c, 1), args[0]) and sameGetExpr(at(c, 2), args[1]) and is(tag(t), "+") and t.array.items.len == 3 and sameGetExpr(at(t, 1), c) and sameGetExpr(at(t, 2), f) and e.isBorrowableWriteBase(args[0])) {
                try e.put("if (comptime @hasDecl(Collection, \"appendTruthPropInPlace\")) {\nCollection.appendTruthPropInPlace(");
                try e.emitBorrowed(args[0]);
                try e.put(", \"");
                try e.escaped(key);
                try e.put("\", ");
                try e.emit(f);
                try e.out.print(", &prop_ics[{d}]);\n}} else {{\nCollection.setStrBorrowedIC(", .{e.nextIC("prop_ic_count")});
                try e.emitBorrowed(args[0]);
                try e.put(", \"");
                try e.escaped(key);
                try e.put("\", ");
                try e.emit(args[2]);
                try e.out.print(", &prop_ics[{d}]);\n}}\n", .{e.nextIC("prop_ic_count")});
                if (e.exceptions) try e.propagate();
                return;
            }
        }
        e.serial += 1;
        if (try @import("codegen-fast-methods.zig").tryEmitNumPropWrite(e, args[0], key, args[2], e.serial)) return;
    }
    const borrow = if (write) e.isBorrowableWriteBase(args[0]) and e.isSimpleNonMutating(args[1]) and e.isSimpleNonMutating(args[2]) else isBorrowableGetBase(e, args[0], args[1]);
    const is_str = args[1] == .array and is(tag(args[1]), "str");
    if (!write and is_str and is(at(args[1], 1).string, "length")) {
        if (!e.has_accessors and !e.has_proxy and args[0] == .array and args[0].array.items.len == 3 and is(tag(args[0]), "get") and isBorrowableGetBase(e, at(args[0], 1), at(args[0], 2))) {
            if (constUintOf(at(args[0], 2))) |idx| {
                e.serial += 1;
                const bid = e.serial;
                try e.out.print("blen{d}: {{ const _lb{d} = ", .{ bid, bid });
                try e.emitBorrowed(at(args[0], 1));
                try e.out.print("; if (_lb{d}.isCol() and _lb{d}.asCol().kind == .array and {d} < _lb{d}.asCol().items.len) break :blen{d} Collection.getLengthBorrowed(_lb{d}.asCol().items[{d}]); break :blen{d} Collection.getLength(Collection.getNumBorrowed(_lb{d}, {d}.0)); }}", .{ bid, bid, idx, bid, bid, bid, idx, bid, bid, idx });
                return;
            }
        }
        try e.put(if (borrow) "Collection.getLengthBorrowed(" else "Collection.getLength(");
        if (borrow) try e.emitBorrowed(args[0]) else try e.emit(args[0]);
        try e.put(")");
        return;
    }
    const is_num = !is_str and !e.async_mode and native.isProvablyNum(e, args[1]);

    if (!write and !borrow and is_num and !e.has_accessors and !e.has_proxy) {
        if (constUintOf(args[1])) |idx| {
            e.serial += 1;
            const gid = e.serial;
            try e.out.print("gi{d}: {{ const _gb{d}: V = ", .{ gid, gid });
            try e.emit(args[0]);
            try e.out.print("; if (_gb{d}.isCol() and _gb{d}.asCol().kind == .array and {d} < _gb{d}.asCol().items.len) {{ const _gv{d} = _gb{d}.asCol().items[{d}].read(); _gb{d}.drop(); break :gi{d} _gv{d}; }} break :gi{d} Collection.getNum(_gb{d}, {d}.0); }}", .{ gid, gid, idx, gid, gid, gid, idx, gid, gid, gid, gid, gid, idx });
            return;
        }
    }
    const fn_name: S = if (write) (if (is_str) (if (borrow) "Collection.setStrBorrowedIC(" else "Collection.setStrIC(") else if (is_num) (if (borrow) "Collection.setNumBorrowed(" else "Collection.setNum(") else if (borrow) "Collection.setBorrowed(" else "Collection.set(") else (if (is_str) (if (borrow) "Collection.getStrBorrowedIC(" else "Collection.getStrIC(") else if (is_num) (if (borrow) "Collection.getNumBorrowed(" else "Collection.getNum(") else if (borrow) "Collection.getBorrowed(" else "Collection.get(");
    try e.put(fn_name);
    if (borrow) try e.emitBorrowed(args[0]) else try e.emit(args[0]);
    try e.put(", ");
    if (is_str) {
        try e.put("\"");
        try e.escaped(at(args[1], 1).string);
        try e.put("\"");
    } else if (is_num) {
        try native.emitNumExpr(e, args[1], false);
    } else try e.emit(args[1]);
    if (write) {
        try e.put(", ");
        try e.emit(args[2]);
    }

    if (is_str) try e.out.print(", &prop_ics[{d}]", .{e.nextIC("prop_ic_count")});
    try e.put(if (write) ");\n" else ")");
    if (write and e.exceptions) try e.propagate();
}

pub fn emitClassAndCollection(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (try emitPrivOp(e, op, args)) return true;
    if (is(op, "classError")) {
        try e.out.print("Class.createBuiltinError({d}, \"{s}\", comptime &.{{", .{ args[0].integer, at(args[1], 1).string });
        try emitClassMembers(e, args[2..]);
    } else if (is(op, "class")) {
        try e.out.print("Class.create({d}, ", .{args[0].integer});
        try e.emit(args[1]);
        try e.out.print(", {}, comptime &.{{", .{args[2].bool});
        try emitClassMembers(e, args[3..]);
    } else if (is(op, "classExprError")) {
        try e.out.print("Class.createExprBuiltinError({d}, {}, \"{s}\", comptime &.{{", .{ args[0].integer, args[1].bool, at(args[2], 1).string });
        try emitClassMembers(e, args[3..]);
    } else if (is(op, "classExpr")) {
        try e.out.print("Class.createExpr({d}, {}, ", .{ args[0].integer, args[1].bool });
        try e.emit(args[2]);
        try e.out.print(", {}, comptime &.{{", .{args[3].bool});
        try emitClassMembers(e, args[4..]);
    } else if (is(op, "initialize")) {
        try e.out.print("Class.initialize({d});\n", .{args[0].integer});
        if (e.exceptions) try e.propagate();
    } else if (is(op, "receiver")) {
        try e.put(if (e.async_mode) "af.receiver.read()" else "frame.receiver.read()");
    } else if ((is(op, "define") or is(op, "defineOwn")) and !e.async_mode and !e.has_proxy and (is(op, "defineOwn") or !e.has_accessors) and args[0] == .array and is(tag(args[0]), "str")) {
        try e.out.print("ShapeTable.defineStrIC({}, frame.receiver, \"", .{is(op, "defineOwn")});
        try e.escaped(at(args[0], 1).string);
        try e.put("\", ");
        try e.emit(args[1]);
        try e.out.print(", &define_ics[{d}]);\n", .{e.nextIC("define_ic_count")});
        if (e.exceptions) try e.propagate();
    } else if (is(op, "define") or is(op, "defineOwn")) {
        try e.put(if (is(op, "defineOwn")) "LangOps.defineOwn(frame.receiver," else "Collection.define(frame.receiver,");
        try e.emit(args[0]);
        try e.put(",");
        try e.emit(args[1]);
        try e.put(");\n");
        if (e.exceptions) try e.propagate();
    } else if (is(op, "target")) {
        try e.out.print("Class.Target{{.kind=.{s},.slot={d},.base=", .{ args[0].string, args[1].integer });
        if (is(args[0].string, "base")) try e.put("frame.receiver") else try e.emit(args[2]);
        try e.put(",.key=");
        try emitMemberKey(e, args[3]);
        try e.put("}");
    } else if (is(op, "instance") or is(op, "stepField")) {
        try e.put(if (is(op, "instance")) "Class.instance(" else "Collection.stepField(");
        try e.emit(args[0]);
        try e.put(",");
        try e.emit(args[1]);
        if (is(op, "stepField")) try e.out.print(",{},{}", .{ args[2].bool, args[3].bool });
        try e.put(")");
    } else if (is(op, "omit")) {
        try e.put("Pack.omit(");
        try e.emit(args[0]);
        try e.put(",&.{");
        for (args[1..]) |key| {
            try e.emit(key);
            try e.put(",");
        }

        try e.put("})");
    } else if (is(op, "asArray") or is(op, "asObject")) {
        try e.put("Pack.pattern(");
        try e.emit(args[0]);
        try e.put(if (is(op, "asArray")) ",true)" else ",false)");
    } else if (is(op, "get") or is(op, "write")) {
        try emitGetOrWrite(e, is(op, "write"), args);
    } else if (is(op, "array") or is(op, "object")) {
        if (is(op, "object")) {
            e.serial += 1;
            if (try ops_expr.tryEmitShapedObjLit(e, args, e.serial)) return true;
        }
        const cached_obj = is(op, "object") and canCacheObjLit(args);
        try e.put(if (is(op, "array")) "Collection.make(true, &.{" else if (cached_obj) "ShapeTable.makeObjCached(&.{" else "Collection.make(false, &.{");
        try emitArgList(e, args);
        if (cached_obj) {
            try e.out.print("}}, &lit_shapes[{d}])", .{e.nextIC("lit_shape_count")});
        } else {
            try e.put("})");
        }
    } else return false;
    return true;
}

pub const emitCall = ops_expr.emitCall;
pub const isLiteralNode = ops_expr.isLiteralNode;
pub const emitLiteral = ops_expr.emitLiteral;
pub const emitExpr = ops_expr.emitExpr;
