const std = @import("std");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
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
fn emitArgList(e: anytype, items: []const Json) WriteError!void {
    for (items, 0..) |arg, i| {
        if (i != 0) try e.put(", ");
        try e.emit(arg);
    }
}
fn tryEmitDirectCall(e: anytype, args: []const Json, id: usize, safe: bool) WriteError!bool {
    if (args.len == 0 or args[0] != .integer) return false;
    const fn_id: usize = @intCast(args[0].integer);
    const arity = e.fnArity(fn_id);
    const call_args = args[1..];
    if (!e.isDirectFn(fn_id) or call_args.len > arity) return false;
    for (call_args) |a| if (a == .array and is(tag(a), "spread")) return false;
    if (safe and call_args.len >= 2) {
        try e.out.print("build{d}: {{ var sent{d}=false;\n", .{ id, id });
        for (call_args, 0..) |arg, i| {
            try e.out.print("const a{d}_{d}:V=", .{ id, i });
            try e.emit(arg);
            if (i + 1 < call_args.len) try e.out.print("; defer if(!sent{d}) a{d}_{d}.drop();\n", .{ id, id, i }) else try e.put(";\n");
        }
        try e.out.print("sent{d}=true; break :build{d} jex_direct_{d}(", .{ id, id, fn_id });
        for (0..arity) |i| if (i < call_args.len) try e.out.print("{s}a{d}_{d}", .{ if (i != 0) ", " else "", id, i }) else try e.out.print("{s}V.undef", .{if (i != 0) ", " else ""});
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
    if (fallback != args.len) try e.out.print("if(case{d}=={d})case{d}={d};\n", .{ id, args.len, id, fallback });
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
    const object = is(op, "object");
    const method = is(op, "method");
    const invoke = is(op, "invoke");
    const call_priv = is(op, "callPriv");
    const start: usize = if (call_priv) 4 else if (method) 2 else if (invoke or is(op, "call") or is(op, "math") or is(op, "builtin")) 1 else 0;
    try e.out.print("build{d}: {{ var pack{d}:Pack=.{{}}; defer pack{d}.free();\n", .{ id, id, id });
    if (e.exceptions) try e.out.print("var sent{d}=false; defer if(!sent{d}) Builtins.release(pack{d}.values.items);\n", .{ id, id, id });
    if (invoke or method or call_priv) {
        try e.out.print("const base{d}: {s} = ", .{ id, if (invoke and is(tag(args[0]), "target")) "Class.Target" else "V" });
        try e.emit(if (call_priv) args[2] else args[start - 1]);
        try e.put(";\n");
        if (e.exceptions) {
            const target = invoke and is(tag(args[0]), "target");
            if (!target or !is(at(args[0], 1).string, "base"))
                try e.out.print("defer if(!sent{d}) base{d}{s}.drop();\n", .{ id, id, if (target) ".base" else "" });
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
    } else if (method) {
        try e.put("ShapeTable.methodIC(\"");
        try e.escaped(args[0].string);
        try e.out.print("\",base{d},", .{id});
    } else if (is(op, "builtin")) try e.out.print("Builtins.call(\"{s}\",", .{args[0].string}) else if (is(op, "math")) try e.out.print("Builtins.math(\"{s}\",", .{args[0].string}) else if (is(op, "isArray")) try e.put("Builtins.isArray(") else try e.put("log(");
    try e.out.print("pack{d}.values.items", .{id});
    if (method) try e.out.print(",&method_ics[{d}]", .{e.nextIC("method_ic_count")});
    if (is(op, "call")) try e.put("}");
    try e.put("); }");
}

pub fn emitOwnedBinary(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    const write = is(op, "write");
    const static_write = write and args.len == 3 and args[1] == .array and is(tag(args[1]), "str");
    if (write) try e.put("{") else try e.out.print("operands{d}: {{", .{id});
    try e.out.print("var sent{d}=false;\n", .{id});
    for (args, 0..) |arg, i| {
        if (static_write and i == 1) continue;
        try e.out.print("const op{d}_{d}:V=", .{ id, i });
        try e.emit(arg);
        try e.out.print("; defer if(!sent{d}) op{d}_{d}.drop();\n", .{ id, id, i });
    }
    try e.out.print("sent{d}=true; ", .{id});
    if (static_write) {
        try e.out.print("Collection.setStrIC(op{d}_0, \"", .{id});
        try e.escaped(at(args[1], 1).string);
        try e.out.print("\", op{d}_2, &prop_ics[{d}]); }}", .{ id, e.nextIC("prop_ic_count") });
        if (e.exceptions) try e.propagate();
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

fn emitClassMembers(e: anytype, members: []const Json) WriteError!void {
    for (members) |m| {
        try e.out.print(".{{.kind=.{s},.name=", .{at(m, 1).string});
        try e.emit(at(m, 2));
        try e.out.print(".str.bytes,.code=jex_fn_{d}}},", .{at(at(m, 3), 1).integer});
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

fn isBorrowableGetBase(e: anytype, base: Json, key: Json) bool {
    if (!e.isSimpleNonMutating(key)) return false;
    const bt = tag(base);
    if (is(bt, "global")) return is(tag(key), "str") or is(tag(key), "num");
    if (!is(bt, "local")) return is(bt, "env") or is(bt, "receiver");
    const s: usize = @intCast(at(base, 1).integer);
    return !e.isNumSlot(s) and !e.isBoolSlot(s);
}

fn emitGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!void {
    if (try native.tryEmitGetOrWrite(e, write, args)) return;
    const borrow = if (write) e.isBorrowableWriteBase(args[0]) and e.isSimpleNonMutating(args[1]) and e.isSimpleNonMutating(args[2]) else isBorrowableGetBase(e, args[0], args[1]);
    const is_str = args[1] == .array and is(tag(args[1]), "str");
    const is_num = !is_str and !e.async_mode and native.isProvablyNum(e, args[1]);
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
        try e.emit(args[3]);
        try e.put(".str.bytes}");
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
        const cached_obj = is(op, "object") and canCacheObjLit(args);
        try e.put(if (is(op, "array")) "Collection.make(true, &.{" else if (cached_obj) "ShapeTable.makeObjCached(&.{" else "Collection.make(false, &.{");
        try emitArgList(e, args);
        if (cached_obj) try e.out.print("}}, &lit_shapes[{d}])", .{e.nextIC("lit_shape_count")}) else try e.put("})");
    } else return false;
    return true;
}

pub fn emitCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!e.async_mode and try native.tryEmitCall(e, op, args)) return true;
    if (is(op, "math") or is(op, "method") or is(op, "isArray") or is(op, "builtin")) {
        const method = is(op, "method");
        if (method and try @import("codegen-fast-methods.zig").tryEmitFastMethod(e, args)) return true;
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
        try emitArgList(e, args[if (test_array) 0 else if (method) 2 else 1..]);
        if (method) try e.out.print("}}, &method_ics[{d}])", .{e.nextIC("method_ic_count")}) else try e.put("})");
    } else if (is(op, "named") or is(op, "closure")) {
        const fk = e.fnKindTag(@intCast(args[0].integer));
        const custom = !is(fk, "normal");
        try e.out.print("Callable.{s}(jex_fn_{d}, {d}, {d}, &.{{", .{ if (custom) "makeKind" else "make", args[0].integer, args[1].integer, if (is(op, "named")) args[0].integer else 0 });
        try emitArgList(e, args[2..]);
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
        try emitArgList(e, args[1..]);
        try e.put("})");
    } else if (is(op, "call") or is(op, "log")) {
        const call = is(op, "call");
        if (call and try tryEmitDirectCall(e, args, 0, false)) return true;
        if (call) try e.out.print("jex_fn_{d}(.{{.args=&.{{", .{args[0].integer}) else try e.put("log(&.{");
        try emitArgList(e, args[@intFromBool(call)..]);
        try e.put(if (call) "}})" else "})");
    } else return false;
    return true;
}

pub fn emitLiteral(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "str")) {
        try e.put("str(\"");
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
        if (e.direct_fn) try e.out.print("p_{d}", .{args[0].integer}) else if (e.exceptions) try e.out.print("frame.take(&consumed,{d})", .{args[0].integer}) else try e.out.print("Builtins.arg(frame.args,{d})", .{args[0].integer});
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
            try e.out.print("V.step(&{s}[{d}]", .{ if (e.async_mode) "af.slots" else "vars", args[0].integer });
        } else try e.out.print("V.step(globalSlot({d})", .{args[0].integer});
        try e.out.print(", {}, {})", .{ args[1].bool, args[2].bool });
    } else if (is(op, "init")) {
        const s = args[0].integer;
        if (e.async_mode) {
            try e.out.print("V.replace(&af.slots[{d}], ", .{s});
            try e.emit(args[1]);
            try e.put(");\n");
        } else {
            try e.out.print("vars[{d}] = ", .{s});
            try e.emit(args[1]);
            if (e.isStrSlot(@intCast(s))) try e.out.print("; sm_{d}.valid = false", .{s});
            try e.out.print(";\ndefer vars[{d}].drop();\n", .{s});
        }
    } else if (is(op, "set")) {
        try e.out.print("V.replace(&{s}[{d}], ", .{ if (e.async_mode) "af.slots" else "vars", args[0].integer });
        try e.emit(args[1]);
        try e.put(");\n");
        if (!e.async_mode and e.isStrSlot(@intCast(args[0].integer))) try e.out.print("sm_{d}.valid = false;\n", .{args[0].integer});
    } else if (is(op, "argv")) {
        try e.out.print("argument({d})", .{args[0].integer});
    } else if (is(op, "env") or is(op, "local")) {
        try e.out.print("{s}[{d}].read()", .{ if (is(op, "env")) (if (e.async_mode) "af.env" else "frame.env") else (if (e.async_mode) "af.slots" else "vars"), args[0].integer });
    } else return false;
    return true;
}

fn tryEmitBorrowedExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!bool {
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
        if (e.isHeapBorrowable(args[1])) {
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

fn tryEmitFlowOp(e: anytype, op: S, args: []const Json) WriteError!bool {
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

pub fn emitExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!void {
    if (try emitSlotAndLiteral(e, op, args)) return;
    if (!e.async_mode and try native.tryEmitExpr(e, op, args)) return;
    if (try tryEmitBorrowedExpr(e, op, args, id)) return;
    if (try tryEmitFlowOp(e, op, args)) return;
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
        if (is(kind, "??")) try e.out.print("lhs{d}!=.nil and lhs{d}!=.undef", .{ id, id }) else if (is(kind, "default")) try e.out.print("lhs{d}!=.undef", .{id}) else try e.out.print("{s}lhs{d}.truthy()", .{ if (is(kind, "&&")) "!" else "", id });
        try e.out.print(") break :lazy{d} lhs{d}; lhs{d}.drop(); break :lazy{d} ", .{ id, id, id, id });
        try e.emit(args[2]);
        try e.put("; }");
    } else if (is(op, "guard")) {
        const slot = args[0].integer;
        if (e.async_mode) {
            try e.out.print("guard{d}: {{ V.replace(&af.slots[{d}], ", .{ id, slot });
            try e.emit(args[1]);
            try e.out.print("); if(af.slots[{d}]==.nil or af.slots[{d}]==.undef) break :guard{d} V.undef; const gres{d}:V=", .{ slot, slot, id, id });
            try e.emit(args[2]);
            try e.out.print("; V.replace(&af.slots[{d}], V.undef); break :guard{d} gres{d}; }}", .{ slot, id, id });
        } else {
            try e.out.print("guard{d}: {{ vars[{d}]=", .{ id, slot });
            try e.emit(args[1]);
            try e.out.print("; defer vars[{d}].drop(); if(vars[{d}]==.nil or vars[{d}]==.undef) break :guard{d} V.undef; break :guard{d} ", .{ slot, slot, slot, id, id });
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
