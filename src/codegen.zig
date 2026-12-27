const std = @import("std");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;
var out: *std.Io.Writer = undefined;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}
fn tag(n: Json) S {
    return at(n, 0).string;
}
fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn put(s: S) WriteError!void {
    try out.writeAll(s);
}
fn index(n: Json) WriteError!void {
    try out.print("{d}", .{n.integer});
}

var serial: usize = 0;
fn expanded(op: S, args: []const Json, id: usize) WriteError!void {
    const object = is(op, "object");
    const method = is(op, "method");
    const invoke = is(op, "invoke");
    const start: usize = if (method) 2 else if (invoke or is(op, "call") or is(op, "math")) 1 else 0;
    try out.print("build{d}: {{ var pack{d}:Pack=.{{}}; defer pack{d}.free();\n", .{ id, id, id });
    if (invoke or method) {
        try out.print("const base{d}: {s} = ", .{ id, if (invoke and is(tag(args[0]), "target")) "Class.Target" else "V" });
        try emit(args[start - 1]);
        try put(";\n");
    }
    var i = start;
    while (i < args.len) : (i += 1) {
        try out.print("pack{d}.", .{id});
        if (is(tag(args[i]), "spread")) {
            try put(if (object) "merge(" else "expand(");
            try emit(at(args[i], 1));
            if (object) try put(", &.{}");
        } else {
            try put(if (object) "field(" else "add(");
            try emit(args[i]);
            if (object) {
                i += 1;
                try put(", ");
                try emit(args[i]);
            }
        }
        try put(");\n");
    }
    try out.print("break :build{d} ", .{id});
    if (object or is(op, "array")) try put(if (object) "Collection.make(false," else "Collection.make(true,") else if (invoke) try out.print("{s}.invoke(base{d},", .{ if (is(tag(args[0]), "target")) "Class" else "Callable", id }) else if (is(op, "call")) try out.print("jex_fn_{d}(.{{.args=", .{args[0].integer}) else if (method) {
        try put("Builtins.method(\"");
        for (args[0].string) |b| try out.print("\\x{x:0>2}", .{b});
        try out.print("\",base{d},", .{id});
    } else if (is(op, "math")) try out.print("Builtins.math(\"{s}\",", .{args[0].string}) else if (is(op, "isArray")) try put("Builtins.isArray(") else try put("log(");
    try out.print("pack{d}.values.items", .{id});
    if (is(op, "call")) try put("}");
    try put("); }");
}
fn emit(n: Json) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    serial += 1;
    const id = serial;
    for (args) |arg| if (arg == .array and is(tag(arg), "spread")) return expanded(op, args, id);
    if (is(op, "class")) {
        try out.print("Class.create({d}, ", .{args[0].integer});
        try emit(args[1]);
        try out.print(", {}, comptime &.{{", .{args[2].bool});
        for (args[3..]) |m| {
            try out.print(".{{.kind=.{s},.name=", .{at(m, 1).string});
            try emit(at(m, 2));
            try out.print(".str.bytes,.code=jex_fn_{d}}},", .{at(at(m, 3), 1).integer});
        }
        try put("})");
    } else if (is(op, "initialize")) {
        try out.print("Class.initialize({d});\n", .{args[0].integer});
    } else if (is(op, "receiver")) {
        try put("frame.receiver.read()");
    } else if (is(op, "define")) {
        try put("Collection.define(frame.receiver,");
        try emit(args[0]);
        try put(",");
        try emit(args[1]);
        try put(");\n");
    } else if (is(op, "target")) {
        try out.print("Class.Target{{.kind=.{s},.slot={d},.base=", .{ args[0].string, args[1].integer });
        if (is(args[0].string, "base")) try put("frame.receiver") else try emit(args[2]);
        try put(",.key=");
        try emit(args[3]);
        try put(".str.bytes}");
    } else if (is(op, "instance") or is(op, "stepField")) {
        try put(if (is(op, "instance")) "Class.instance(" else "Collection.stepField(");
        try emit(args[0]);
        try put(",");
        try emit(args[1]);
        if (is(op, "stepField")) try out.print(",{},{}", .{ args[2].bool, args[3].bool });
        try put(")");
    } else if (is(op, "lazy")) {
        const kind = args[0].string;
        try out.print("lazy{d}: {{ const lhs{d}: V = ", .{ id, id });
        try emit(args[1]);
        try put("; if (");
        if (is(kind, "??")) try out.print("lhs{d}!=.nil and lhs{d}!=.undef", .{ id, id }) else if (is(kind, "default")) try out.print("lhs{d}!=.undef", .{id}) else try out.print("{s}lhs{d}.truthy()", .{ if (is(kind, "&&")) "!" else "", id });
        try out.print(") break :lazy{d} lhs{d}; lhs{d}.drop(); break :lazy{d} ", .{ id, id, id, id });
        try emit(args[2]);
        try put("; }");
    } else if (is(op, "guard")) {
        const slot = args[0].integer;
        try out.print("guard{d}: {{ vars[{d}]=", .{ id, slot });
        try emit(args[1]);
        try out.print("; defer vars[{d}].drop(); if(vars[{d}]==.nil or vars[{d}]==.undef) break :guard{d} V.undef; break :guard{d} ", .{ slot, slot, slot, id, id });
        try emit(args[2]);
        try put("; }");
    } else if (is(op, "each")) {
        const slot = args[0].integer;
        try out.print("{{ var iter{d}=Iterator{{.source=", .{id});
        try emit(args[1]);
        try out.print("}}; defer iter{d}.source.drop(); while(iter{d}.next())|element{d}|{{ vars[{d}]=element{d}; defer vars[{d}].drop();\n", .{ id, id, id, slot, id, slot });
        try emit(args[2]);
        try put("} }\n");
    } else if (is(op, "parameter")) {
        // Each fixed argument is consumed once by its binding pattern.
        try out.print("Builtins.arg(frame.args,{d})", .{args[0].integer});
    } else if (is(op, "rest")) {
        try out.print("Pack.rest(frame.args,{d})", .{args[0].integer});
    } else if (is(op, "omit")) {
        try put("Pack.omit(");
        try emit(args[0]);
        try put(",&.{");
        for (args[1..]) |key| {
            try emit(key);
            try put(",");
        }
        try put("})");
    } else if (is(op, "asArray") or is(op, "asObject")) {
        try put("Pack.pattern(");
        try emit(args[0]);
        try put(if (is(op, "asArray")) ",true)" else ",false)");
    } else if (is(op, "block")) {
        try put("{\n");
        for (args) |s| try emit(s);
        try put("}\n");
    } else if (is(op, "global")) {
        try put("globalSlot(");
        try index(args[0]);
        try put(").read()");
    } else if (is(op, "globalInit")) {
        try put("globals[");
        try index(args[0]);
        try put("] = ");
        try emit(args[1]);
        try put(";\n");
    } else if (is(op, "stepCell") or is(op, "stepLocal") or is(op, "stepGlobal")) {
        if (is(op, "stepCell")) {
            try put("V.stepCell(");
            try emit(args[0]);
        } else {
            const local = is(op, "stepLocal");
            try put(if (local) "V.step(&vars[" else "V.step(globalSlot(");
            try index(args[0]);
            try put(if (local) "]" else ")");
        }
        try out.print(", {}, {})", .{ args[1].bool, args[2].bool });
    } else if (is(op, "globalSet")) {
        try put("V.replace(globalSlot(");
        try index(args[0]);
        try put("), ");
        try emit(args[1]);
        try put(");\n");
    } else if (is(op, "init")) {
        try put("vars[");
        try index(args[0]);
        try put("] = ");
        try emit(args[1]);
        try put(";\ndefer vars[");
        try index(args[0]);
        try put("].drop();\n");
    } else if (is(op, "set")) {
        try put("V.replace(&vars[");
        try index(args[0]);
        try put("], ");
        try emit(args[1]);
        try put(");\n");
    } else if (is(op, "discard")) {
        try put("V.drop(");
        try emit(args[0]);
        try put(");\n");
    } else if (is(op, "return")) {
        try put("return ");
        try emit(args[0]);
        try put(";\n");
    } else if (is(op, "if") or is(op, "while")) {
        try put(if (is(op, "if")) "if (V.truth(" else "while (V.truth(");
        try emit(args[0]);
        try put(")) ");
        try emit(args[1]);
        if (args.len == 3) {
            try put("else ");
            try emit(args[2]);
        }
    } else if (is(op, "argv")) {
        try put("argument(");
        try index(args[0]);
        try put(")");
    } else if (is(op, "env")) {
        try put("frame.env[");
        try index(args[0]);
        try put("].read()");
    } else if (is(op, "local")) {
        try put("vars[");
        try index(args[0]);
        try put("].read()");
    } else if (is(op, "str")) {
        try put("str(\"");
        for (args[0].string) |b| try out.print("\\x{x:0>2}", .{b});
        try put("\")");
    } else if (is(op, "special")) {
        try put(if (is(args[0].string, "NaN")) "num(std.math.nan(f64))" else "num(std.math.inf(f64))");
    } else if (is(op, "math") or is(op, "method") or is(op, "isArray")) {
        const method = is(op, "method");
        const test_array = is(op, "isArray");
        if (test_array) {
            try put("Builtins.isArray(");
        } else {
            try put(if (method) "Builtins.method(\"" else "Builtins.math(\"");
            for (args[0].string) |b| try out.print("\\x{x:0>2}", .{b});
            try put("\", ");
            if (method) {
                try emit(args[1]);
                try put(", ");
            }
        }
        try put("&.{");
        const start: usize = if (test_array) 0 else if (method) 2 else 1;
        for (args[start..], 0..) |arg, i| {
            if (i != 0) try put(", ");
            try emit(arg);
        }
        try put("})");
    } else if (is(op, "num")) {
        const f = switch (args[0]) {
            .float => |v| v,
            .integer => |v| @as(f64, @floatFromInt(v)),
            .number_string => |s| std.fmt.parseFloat(f64, s) catch unreachable,
            else => unreachable,
        };
        try out.print("num(@bitCast(@as(u64, {d})))", .{@as(u64, @bitCast(f))});
    } else if (is(op, "bool")) {
        try put(if (args[0].bool) "boolean(true)" else "boolean(false)");
    } else if (is(op, "null") or is(op, "undefined")) {
        try put(if (is(op, "null")) "V.nil" else "V.undef");
    } else if (is(op, "get") and is(tag(args[0]), "global") and (is(tag(args[1]), "str") or is(tag(args[1]), "num"))) {
        // A computed key may call code that rebinds the global. Borrow only
        // when the key is a literal, otherwise retain an owned snapshot.
        try put("Collection.getBorrowed(globalSlot(");
        try index(at(args[0], 1));
        try put(").*, ");
        try emit(args[1]);
        try put(")");
    } else if (is(op, "get") and (is(tag(args[0]), "local") or is(tag(args[0]), "env"))) {
        // A captured mutable slot holds a stable cell. Read the cell's value
        // before evaluating keys that might invoke a closure.
        try put(if (is(tag(args[0]), "env")) "Collection.getBorrowed(frame.env[" else "Collection.getBorrowed(vars[");
        try index(at(args[0], 1));
        try put("], ");
        try emit(args[1]);
        try put(")");
    } else if (is(op, "get") or is(op, "write")) {
        const write = is(op, "write");
        try put(if (write) "Collection.set(" else "Collection.get(");
        for (args, 0..) |arg, i| {
            if (i != 0) try put(", ");
            try emit(arg);
        }
        try put(if (write) ");\n" else ")");
    } else if (is(op, "array") or is(op, "object")) {
        try put(if (is(op, "array")) "Collection.make(true, &.{" else "Collection.make(false, &.{");
        for (args, 0..) |arg, i| {
            if (i != 0) try put(", ");
            try emit(arg);
        }
        try put("})");
    } else if (is(op, "named") or is(op, "closure")) {
        try put("Callable.make(jex_fn_");
        try index(args[0]);
        try put(", ");
        try index(args[1]);
        try put(", ");
        if (is(op, "named")) try index(args[0]) else try put("0");
        try put(", &.{");
        for (args[2..], 0..) |arg, i| {
            if (i > 0) try put(", ");
            try emit(arg);
        }
        try put("})");
    } else if (is(op, "invoke")) {
        try put(if (is(tag(args[0]), "target")) "Class.invoke(" else "Callable.invoke(");
        try emit(args[0]);
        try put(", &.{");
        for (args[1..], 0..) |arg, i| {
            if (i > 0) try put(", ");
            try emit(arg);
        }
        try put("})");
    } else if (is(op, "call") or is(op, "log")) {
        const call = is(op, "call");
        if (call) {
            try put("jex_fn_");
            try index(args[0]);
            try put("(.{.args=&.{");
        } else try put("log(&.{");
        for (args[@intFromBool(call)..], 0..) |arg, i| {
            if (i != 0) try put(", ");
            try emit(arg);
        }
        try put(if (call) "}})" else "})");
    } else if (is(op, "?:")) {
        try put("(if (V.truth(");
        try emit(args[0]);
        try put(")) ");
        try emit(args[1]);
        try put(" else ");
        try emit(args[2]);
        try put(")");
    } else if (is(op, "!") or is(op, "neg") or is(op, "pos")) {
        try put(if (is(op, "!")) "boolean(!V.truth(" else if (is(op, "neg")) "num(-V.number(" else "num(V.number(");
        try emit(args[0]);
        try put("))");
    } else if (is(op, "+") or is(op, "===") or is(op, "!==")) {
        try put(if (is(op, "+")) "plus(" else if (is(op, "===")) "boolean(V.equal(" else "boolean(!V.equal(");
        try emit(args[0]);
        try put(", ");
        try emit(args[1]);
        try put(if (is(op, "+")) ")" else "))");
    } else {
        const code: S = if (is(op, "<")) "<" else if (is(op, ">")) ">" else if (is(op, "<=")) "<=" else if (is(op, ">=")) ">=" else if (is(op, "-")) "-" else if (is(op, "*")) "*" else if (is(op, "/")) "/" else if (is(op, "%")) "%" else unreachable;
        const rem = is(code, "%");
        try put(if (rem) "num(@rem(V.number(" else if (code[0] == '<' or code[0] == '>') "boolean(V.number(" else "num(V.number(");
        try emit(args[0]);
        if (rem) try put("), V.number(") else {
            try put(") ");
            try put(code);
            try put(" V.number(");
        }
        try emit(args[1]);
        try put(if (rem) ")))" else "))");
    }
}

// A function record holds its arity, total local slot count and statement list.
fn function(n: Json, id: usize) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots = at(n, 1).integer;
    if (id == 0) try put("\nfn entry(") else try out.print("\nfn jex_fn_{d}(", .{id});
    if (id != 0) try put("frame: Frame");
    try put(") V {\n");
    if (id == 0) try put("defer dropGlobals();\n");
    if (id != 0) try out.print("defer frame.releaseExtra({d});\n", .{arity});
    if (slots > 0) {
        try out.print("var vars: [{d}]V = undefined;\n", .{slots});
    }
    const body = at(n, 2).array.items;
    for (body) |s| try emit(s);
    if (body.len == 0 or !is(tag(body[body.len - 1]), "return")) try put("return .undef;\n");
    try put("}\n");
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) return error.ExpectedInputOutputAndOptions;
    const dir = std.Io.Dir.cwd();
    const bytes = try dir.readFileAlloc(init.io, args[1], a, .limited(64 * 1024 * 1024));
    const ir = try std.json.parseFromSliceLeaky(Json, a, bytes, .{});
    var buffer = std.Io.Writer.Allocating.init(a);
    out = &buffer.writer;
    try put(@embedFile("runtime.zig"));
    try put(@embedFile("builtins.zig"));
    try out.print("\nconst use_arc = {};\nconst report_memory = {};\n", .{ is(args[3], "arc"), is(args[4], "stats") });
    const slots = ir.object.get("globals").?.integer;
    try out.print("var globals: [{d}]?V = @splat(null);\n", .{slots});
    for (ir.object.get("functions").?.array.items, 0..) |n, i| try function(n, i);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
