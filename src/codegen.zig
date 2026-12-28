const std = @import("std");
const ops = @import("codegen-ops.zig");
const async_gen = @import("codegen-async.zig");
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
    return is(op, "invoke") or is(op, "method") or is(op, "call") or is(op, "builtin");
}
fn isPackable(op: S) bool {
    return canThrow(op) or is(op, "log") or is(op, "math") or is(op, "isArray") or is(op, "array") or is(op, "object");
}
fn isOwnedBinary(op: S) bool {
    return is(op, "+") or is(op, "===") or is(op, "!==") or is(op, "get") or is(op, "write") or is(op, "instance");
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
    serial: usize = 0,
    control: bool = false,
    exceptions: bool = false,
    async_mode: bool = false,
    zone: usize = 0,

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
    fn loopBody(self: *Emitter, body: Json) WriteError!void {
        if (!self.control) return self.emit(body);
        try self.region(body);
        try self.put("if(flow.kind==.stop){flow.kind=.normal;break;} if(flow.kind==.next)flow.kind=.normal;\n");
        try self.propagate();
    }
    pub fn emit(self: *Emitter, n: Json) WriteError!void {
        const op = tag(n);
        if (self.exceptions and canThrow(op)) {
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
        if (self.exceptions and isPackable(op) and containsCall(args)) return ops.expanded(self, op, args, id);
        // Keep earlier operands owned until every operand has completed.
        if (self.exceptions and isOwnedBinary(op) and containsCall(args[1..])) return ops.emitOwnedBinary(self, op, args, id);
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
        } else if (is(op, "switch")) {
            try ops.selection(self, args, id);
        } else if (is(op, "caught")) {
            try self.put("Flow.caught()");
        } else if (is(op, "stop") or is(op, "next")) {
            try self.out.print("flow.kind=.{s};\n", .{op});
            try self.propagate();
        } else if (is(op, "throw")) {
            try self.put("pending=");
            try self.emit(args[0]);
            try self.put(";\n");
            try self.propagate();
        } else if (is(op, "each")) {
            const slot = args[0].integer;
            try self.out.print("{{ var iter{d}=Iterator.init(", .{id});
            try self.emit(args[1]);
            try self.out.print("); defer iter{d}.deinit(); while(iter{d}.next())|element{d}|{{ vars[{d}]=element{d}; defer vars[{d}].drop();\n", .{ id, id, id, slot, id, slot });
            try self.loopBody(args[2]);
            try self.put("} }\n");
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
            try self.put("while(true){\n");
            if (is(op, "while")) {
                try self.put("if(!V.truth(");
                try self.emit(args[0]);
                try self.put(")) break;\n");
            }
            try self.loopBody(args[1]);
            if (args.len == 3) try self.emit(args[2]);
            if (is(op, "do")) {
                try self.put("if(!V.truth(");
                try self.emit(args[0]);
                try self.put(")) break;\n");
            }
            try self.put("}\n");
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
        if (n.array.items.len == 4) return async_gen.emitAsyncFunction(self, n, id);
        const arity: usize = @intCast(at(n, 0).integer);
        const slots = at(n, 1).integer;
        if (id == 0) try self.put("\nfn entry(") else try self.out.print("\nfn jex_fn_{d}(", .{id});
        if (id != 0) try self.put("frame: Frame");
        try self.put(") V {\n");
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
    var emitter = Emitter{
        .out = &buffer.writer,
        .control = ir.object.get("control").?.bool,
        .exceptions = ir.object.get("exceptions").?.bool,
    };
    try emitter.put(@embedFile("runtime.zig"));
    try emitter.put(@embedFile("container.zig"));
    try emitter.put(@embedFile("container-ops.zig"));
    try emitter.put(@embedFile("iter-pack.zig"));
    try emitter.put(@embedFile("class.zig"));
    try emitter.put(@embedFile("builtins.zig"));
    try emitter.put(@embedFile("number.zig"));
    try emitter.put(@embedFile("string-extra.zig"));
    try emitter.put(@embedFile("array-extra.zig"));
    try emitter.put(@embedFile("collections.zig"));
    try emitter.put(@embedFile("objects.zig"));
    try emitter.put(@embedFile("date-parse.zig"));
    try emitter.put(@embedFile("date.zig"));
    try emitter.put(@embedFile("regex-parse.zig"));
    try emitter.put(@embedFile("regex-vm.zig"));
    try emitter.put(@embedFile("regex.zig"));
    try emitter.put(@embedFile("promise.zig"));
    try emitter.put(@embedFile("promise-comb.zig"));
    try emitter.put(@embedFile("timers.zig"));
    try emitter.put(@embedFile("buffer.zig"));
    try emitter.put(@embedFile("buffer-ops.zig"));
    try emitter.put(@embedFile("process.zig"));
    try emitter.put(@embedFile("node-os.zig"));
    try emitter.put(@embedFile("node-path.zig"));
    try emitter.put(@embedFile("node-fs.zig"));
    try emitter.put(@embedFile("url-params.zig"));
    try emitter.put(@embedFile("url.zig"));
    try emitter.put(@embedFile("text-codec.zig"));
    try emitter.put(@embedFile("node-crypto.zig"));
    try emitter.put(@embedFile("http-headers.zig"));
    try emitter.put(@embedFile("http-fetch.zig"));
    try emitter.put(@embedFile("node-http-server.zig"));
    try emitter.put(@embedFile("node-http-client.zig"));
    try emitter.put(@embedFile("node-events.zig"));
    try emitter.put(@embedFile("abort-signal.zig"));
    try emitter.put(@embedFile("node-util-assert.zig"));
    try emitter.put(@embedFile("web-globals.zig"));
    try emitter.put(@embedFile("typed-arrays.zig"));
    try emitter.put(@embedFile("blob-decoder.zig"));
    try emitter.put(@embedFile("node-zlib.zig"));
    try emitter.put(@embedFile("node-child-process.zig"));
    try emitter.put(@embedFile("node-timers-perf.zig"));
    try emitter.put(@embedFile("node-stream.zig"));
    try emitter.put(@embedFile("node-stream-ops.zig"));
    try emitter.put(@embedFile("node-net.zig"));
    try emitter.put(@embedFile("node-dgram.zig"));
    try emitter.put(@embedFile("node-dns.zig"));
    try emitter.put(@embedFile("node-stream-io.zig"));
    try emitter.put(@embedFile("node-readline.zig"));
    try emitter.put(@embedFile("web-streams.zig"));
    try emitter.put(@embedFile("web-streams-ops.zig"));
    try emitter.put(@embedFile("form-data.zig"));
    try emitter.put(@embedFile("node-https-mod.zig"));
    try emitter.put(@embedFile("node-crypto-cipher.zig"));
    try emitter.put(@embedFile("web-compression.zig"));
    try emitter.put(@embedFile("node-util-parseargs.zig"));
    try emitter.put(@embedFile("node-tty-console-puny.zig"));
    try emitter.put(@embedFile("node-crypto-key.zig"));
    try emitter.put(@embedFile("node-crypto-ec.zig"));
    try emitter.put(@embedFile("web-crypto-subtle.zig"));
    try emitter.put(@embedFile("node-consumers-diag-als.zig"));
    try emitter.put(@embedFile("node-constants.zig"));
    try emitter.put(@embedFile("message-channel.zig"));
    try emitter.put(@embedFile("node-tls.zig"));
    try emitter.put(@embedFile("node-test.zig"));
    try emitter.put(@embedFile("web-socket.zig"));
    try emitter.put(@embedFile("node-dispatch-extra.zig"));
    try emitter.put(@embedFile("node-dispatch.zig"));
    try emitter.put(@embedFile("json.zig"));
    try emitter.out.print("\nconst use_arc = {};\nconst report_memory = {};\n", .{ is(args[3], "arc"), is(args[4], "stats") });
    const slots = ir.object.get("globals").?.integer;
    try emitter.out.print("var globals: [{d}]?V = @splat(null);\n", .{slots});
    for (ir.object.get("functions").?.array.items, 0..) |n, i| try emitter.function(n, i);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
