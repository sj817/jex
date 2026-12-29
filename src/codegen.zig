const std = @import("std");
const ops = @import("codegen-ops.zig");
const async_gen = @import("codegen-async.zig");
const rt_gen = @import("codegen-rt.zig");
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
fn canThrow(op: S) bool {
    return is(op, "invoke") or is(op, "method") or is(op, "call") or is(op, "builtin") or is(op, "in") or is(op, "delete") or is(op, "hasPriv") or is(op, "getPriv") or is(op, "stepPriv") or is(op, "callPriv") or is(op, "classExpr") or is(op, "classExprError");
}
fn isPackable(op: S) bool {
    return is(op, "invoke") or is(op, "method") or is(op, "call") or is(op, "builtin") or is(op, "callPriv") or is(op, "log") or is(op, "math") or is(op, "isArray") or is(op, "array") or is(op, "object");
}
fn isArithOrRel(op: S) bool {
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/") or is(op, "%") or is(op, "**") or is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=");
}
fn isOwnedBinary(op: S) bool {
    return is(op, "+") or is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=") or is(op, "in") or is(op, "delete") or is(op, "get") or is(op, "write") or is(op, "instance") or isArithOrRel(op);
}
fn hasDynamicObjKey(op: S, args: []const Json) bool {
    if (!is(op, "object")) return false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (args[i] == .array and is(tag(args[i]), "spread")) continue;
        if (args[i] != .array or !is(tag(args[i]), "str")) return true;
        i += 1;
    }
    return false;
}
// A call can propagate an explicit throw. Keep direct argument passing when
// evaluating the operands cannot leave the expression early.
fn containsCall(items: []const Json) bool {
    for (items) |item| {
        if (item != .array) continue;
        const op = tag(item);
        if (canThrow(op) or containsCall(item.array.items[1..])) return true;
    }
    return false;
}

const Emitter = struct {
    out: *std.Io.Writer,
    funcs: []const Json = &.{},
    serial: usize = 0,
    control: bool = false,
    exceptions: bool = false,
    has_bigint: bool = false,
    has_symbol: bool = false,
    has_accessors: bool = false,
    has_proxy: bool = false,
    async_mode: bool = false,
    zone: usize = 0,

    pub fn fnKindTag(self: *const Emitter, id: usize) S {
        if (id >= self.funcs.len) return "normal";
        const items = self.funcs[id].array.items;
        if (items.len < 4) return "normal";
        if (items.len >= 5) {
            if (is(items[4].string, "gen")) return "gen_fn";
            if (is(items[4].string, "async_gen")) return "async_gen_fn";
        }
        return "async_fn";
    }

    fn canThrowOp(self: *const Emitter, op: S) bool {
        if (canThrow(op)) return true;
        if (self.has_accessors and (is(op, "get") or is(op, "stepField"))) return true;
        if (self.has_proxy and (is(op, "get") or is(op, "stepField") or is(op, "isArray") or is(op, "object") or is(op, "array") or is(op, "omit") or is(op, "asArray"))) return true;
        if (self.has_bigint and (isArithOrRel(op) or is(op, "neg") or is(op, "pos") or is(op, "~"))) return true;
        if (self.has_symbol and (is(op, "+") or is(op, "object"))) return true;
        return false;
    }
    fn containsThrowing(self: *const Emitter, items: []const Json) bool {
        for (items) |item| {
            if (item != .array) continue;
            const op = tag(item);
            if (self.canThrowOp(op) or is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn") or self.containsThrowing(item.array.items[1..])) return true;
        }
        return false;
    }

    pub fn put(self: *Emitter, s: S) WriteError!void {
        try self.out.writeAll(s);
    }
    pub fn index(self: *Emitter, n: Json) WriteError!void {
        try self.out.print("{d}", .{n.integer});
    }
    pub fn escaped(self: *Emitter, text: S) WriteError!void {
        for (text) |b| try self.out.print("\\x{x:0>2}", .{b});
    }
    pub fn beginZone(self: *Emitter) WriteError!usize {
        const previous = self.zone;
        self.serial += 1;
        self.zone = self.serial;
        try self.out.print("exit{d}: {{ if(flow.kind!=.normal) break :exit{d};\n", .{ self.zone, self.zone });
        return previous;
    }
    pub fn endZone(self: *Emitter, previous: usize) WriteError!void {
        try self.put("}\n");
        self.zone = previous;
    }
    fn region(self: *Emitter, body: Json) WriteError!void {
        const previous = try self.beginZone();
        try self.emit(body);
        try self.endZone(previous);
    }
    pub fn propagate(self: *Emitter) WriteError!void {
        if (self.async_mode) {
            try self.out.print("if(pending!=null) break :exit{d};\n", .{self.zone});
        } else {
            try self.out.print("if(flow.abrupt()) break :exit{d};\n", .{self.zone});
        }
    }
    fn loopBody(self: *Emitter, body: Json, labels: []const Json) WriteError!void {
        if (!self.control) return self.emit(body);
        try self.region(body);
        try self.put("if(flow.kind==.stop){if(flow.label==0");
        for (labels) |lb| try self.out.print(" or flow.label=={d}", .{lb.integer});
        try self.put("){flow.kind=.normal;flow.label=0;}break;} if(flow.kind==.next){if(flow.label==0");
        for (labels) |lb| try self.out.print(" or flow.label=={d}", .{lb.integer});
        try self.put("){flow.kind=.normal;flow.label=0;}else break;}\n");
        try self.propagate();
    }
    pub fn emit(self: *Emitter, n: Json) WriteError!void {
        const op = tag(n);
        if (self.exceptions and self.canThrowOp(op)) {
            try self.put("(Flow.checked(");
            try self.inner(n);
            try self.out.print(") orelse break :exit{d})", .{self.zone});
        } else try self.inner(n);
    }
    fn inner(self: *Emitter, n: Json) WriteError!void {
        const op = tag(n);
        const args = n.array.items[1..];
        self.serial += 1;
        const id = self.serial;
        if (hasDynamicObjKey(op, args)) return ops.expanded(self, op, args, id);
        if (self.exceptions and isPackable(op) and self.containsThrowing(args)) return ops.expanded(self, op, args, id);
        // Keep earlier operands owned until every operand has completed.
        if (self.exceptions and isOwnedBinary(op) and self.containsThrowing(args[1..])) return ops.emitOwnedBinary(self, op, args, id);
        for (args) |arg| if (arg == .array and is(tag(arg), "spread")) return ops.expanded(self, op, args, id);
        if (try self.emitControl(op, args, id)) return;
        if (try ops.emitClassAndCollection(self, op, args)) return;
        if (try ops.emitCall(self, op, args)) return;
        try ops.emitExpr(self, op, args, id);
    }
    fn emitControl(self: *Emitter, op: S, args: []const Json, id: usize) WriteError!bool {
        if (self.async_mode and try async_gen.emitAsyncStmt(self, op, args)) return true;
        if (is(op, "try")) {
            try self.region(args[0]);
            if (!is(tag(args[1]), "none")) {
                try self.put("if(pending!=null){\n");
                try self.region(args[1]);
                try self.put("}\n");
            }
            if (!is(tag(args[2]), "none")) {
                try self.out.print("const prior{d}=flow.pause();\n", .{id});
                try self.region(args[2]);
                try self.out.print("flow.restore(prior{d});\n", .{id});
            }
            try self.propagate();
        } else if (is(op, "tryDispose")) {
            try self.region(args[1]);
            try self.out.print("const prior{d}=flow.pause();\n{{ const dv{d}:V=", .{ id, id });
            try self.emit(args[0]);
            try self.out.print("; defer dv{d}.drop(); Es2025Extra.disposeSync(dv{d}); }}\nif(pending!=null and prior{d}.saved!=null){{ const de{d}=Flow.caught(); pending=Es2025Extra.combineSuppressed(de{d},prior{d}.saved.?); var p{d}=prior{d}; p{d}.saved=null; flow.restore(p{d}); }} else {{ flow.restore(prior{d}); }}\n", .{ id, id, id, id, id, id, id, id, id, id, id });
            try self.propagate();
        } else if (is(op, "labeled")) {
            try self.region(args[1]);
            try self.out.print("if(flow.kind==.stop and flow.label=={d}){{flow.kind=.normal;flow.label=0;}}\n", .{args[0].integer});
            try self.propagate();
        } else if (is(op, "switch")) {
            try ops.selection(self, args, id);
        } else if (is(op, "caught")) {
            try self.put("Flow.caught()");
        } else if (is(op, "stop") or is(op, "next")) {
            try self.out.print("flow.kind=.{s}; flow.label={d};\n", .{ op, if (args.len > 0) args[0].integer else 0 });
            try self.propagate();
        } else if (is(op, "throw")) {
            try self.put("pending=");
            try self.emit(args[0]);
            try self.put(";\n");
            try self.propagate();
        } else if (is(op, "each")) {
            const has_lbl = args.len >= 4 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
            const labels: []const Json = if (has_lbl) args[args.len - 1].array.items[1..] else &.{};
            const slot = args[0].integer;
            try self.out.print("{{ var iter{d}=Iterator.init(", .{id});
            try self.emit(args[1]);
            try self.out.print("); defer iter{d}.deinit(); while(iter{d}.next())|element{d}|{{ vars[{d}]=element{d}; defer vars[{d}].drop();\n", .{ id, id, id, slot, id, slot });
            try self.loopBody(args[2], labels);
            try self.put("} }\n");
            if (self.control) try self.propagate();
        } else if (is(op, "block")) {
            try self.put("{\n");
            for (args) |s| try self.emit(s);
            try self.put("}\n");
        } else if (is(op, "discard")) {
            try self.put("V.drop(");
            try self.emit(args[0]);
            try self.put(");\n");
        } else if (is(op, "return") and self.control) {
            try self.put("flow.value=");
            try self.emit(args[0]);
            try self.put(";flow.kind=.returned;\n");
            try self.propagate();
        } else if (is(op, "return")) {
            try self.put("return ");
            try self.emit(args[0]);
            try self.put(";\n");
        } else if (is(op, "while") or is(op, "do")) {
            const has_lbl = args.len >= 3 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
            const labels: []const Json = if (has_lbl) args[args.len - 1].array.items[1..] else &.{};
            const core_len = if (has_lbl) args.len - 1 else args.len;
            try self.put("while(true){\n");
            if (is(op, "while")) {
                try self.put("if(!V.truth(");
                try self.emit(args[0]);
                try self.put(")) break;\n");
            }
            try self.loopBody(args[1], labels);
            if (core_len == 3) try self.emit(args[2]);
            if (is(op, "do")) {
                try self.put("if(!V.truth(");
                try self.emit(args[0]);
                try self.put(")) break;\n");
            }
            try self.put("}\n");
            if (self.control) try self.propagate();
        } else if (is(op, "if")) {
            try self.put("if (V.truth(");
            try self.emit(args[0]);
            try self.put(")) ");
            try self.emit(args[1]);
            if (args.len == 3) {
                try self.put("else ");
                try self.emit(args[2]);
            }
        } else return false;
        return true;
    }
    // A function record holds its arity, total local slot count and statement list.
    fn function(self: *Emitter, n: Json, id: usize) WriteError!void {
        if (n.array.items.len >= 4) return async_gen.emitAsyncFunction(self, n, id);
        const arity: usize = @intCast(at(n, 0).integer);
        const slots = at(n, 1).integer;
        if (id == 0) try self.put("\nfn entry(") else try self.out.print("\nfn jex_fn_{d}(", .{id});
        if (id != 0) try self.put("frame: Frame");
        try self.put(") V {\n");
        if (self.exceptions) try self.out.print("CallStack.push({d}); defer CallStack.pop();\n", .{id});
        if (id != 0) {
            if (self.exceptions and arity > 0) try self.put("var consumed:usize=0; defer frame.releaseExtra(consumed);\n") else try self.out.print("defer frame.releaseExtra({d});\n", .{arity});
        }
        if (slots > 0) {
            try self.out.print("var vars: [{d}]V = undefined;\n", .{slots});
        }
        const body = at(n, 2).array.items;
        if (self.control) try self.put("var flow:Flow=.{}; _=&flow;\n");
        const previous = if (self.control) try self.beginZone() else 0;
        for (body) |s| try self.emit(s);
        if (self.control) {
            try self.endZone(previous);
            try self.put("return flow.value;\n");
        } else if (body.len == 0 or !is(tag(body[body.len - 1]), "return")) try self.put("return .undef;\n");
        try self.put("}\n");
    }
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) return error.ExpectedInputOutputAndOptions;
    const dir = std.Io.Dir.cwd();
    const bytes = try dir.readFileAlloc(init.io, args[1], a, .limited(64 * 1024 * 1024));
    const ir = try std.json.parseFromSliceLeaky(Json, a, bytes, .{});
    var buffer = std.Io.Writer.Allocating.init(a);
    const features = rt_gen.Features.fromJson(ir);
    const funcs = ir.object.get("functions").?.array.items;
    var emitter = Emitter{
        .out = &buffer.writer,
        .funcs = funcs,
        .control = ir.object.get("control").?.bool,
        .exceptions = ir.object.get("exceptions").?.bool,
        .has_bigint = features.bigint,
        .has_symbol = features.symbol,
        .has_accessors = if (ir.object.get("hasAccessors")) |v| v.bool else false,
        .has_proxy = features.proxy,
    };
    try rt_gen.emitRuntime(&buffer.writer, features, emitter.exceptions);
    if (emitter.exceptions) {
        try emitter.put("\nconst fn_meta = [_]CallStack.Meta{\n");
        if (ir.object.get("fnMeta")) |meta_v| {
            for (meta_v.array.items) |m| {
                try emitter.put("    .{ .name = \"");
                try emitter.escaped(at(m, 0).string);
                try emitter.put("\", .file = \"");
                try emitter.escaped(at(m, 1).string);
                try emitter.out.print("\", .line = {d} }},\n", .{at(m, 2).integer});
            }
        }
        try emitter.put("};\n");
    }
    try emitter.out.print("\nconst use_arc = {};\nconst report_memory = {};\n", .{ is(args[3], "arc"), is(args[4], "stats") });
    const slots = ir.object.get("globals").?.integer;
    try emitter.out.print("var globals: [{d}]?V = @splat(null);\n", .{slots});
    for (ir.object.get("functions").?.array.items, 0..) |n, i| try emitter.function(n, i);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
