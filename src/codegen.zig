const std = @import("std");
const ops = @import("codegen-ops.zig");
const async_gen = @import("codegen-async.zig");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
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
pub fn isEqOp(op: S) bool {
    return is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=");
}
fn isOwnedBinary(op: S) bool {
    return isEqOp(op) or is(op, "in") or is(op, "delete") or is(op, "get") or is(op, "write") or is(op, "instance") or isArithOrRel(op);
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
    chunk_mode: bool = false,
    zone: usize = 0,
    native_meta: native_fn.NativeMeta = .{},
    cur_fn_id: usize = 0,
    unbox_locals: bool = true,
    direct_fn: bool = false,
    dense_arr_slot: ?usize = null,
    dense_idx_slot: ?usize = null,
    prop_ic_count: usize = 0,
    method_ic_count: usize = 0,
    lit_shape_count: usize = 0,
    define_ic_count: usize = 0,

    pub fn nextIC(self: *Emitter, comptime f: S) usize {
        const p = &@field(self, f);
        const idx = p.*;
        p.* += 1;
        return idx;
    }

    fn canUnboxFn(self: *const Emitter, id: usize) bool {
        return !self.async_mode and id != 0 and id < self.funcs.len and self.funcs[id].array.items.len < 4;
    }
    pub fn isNumFn(self: *const Emitter, id: usize) bool {
        return self.canUnboxFn(id) and self.native_meta.hasFn("num_fns", id);
    }
    pub fn isBoolFn(self: *const Emitter, id: usize) bool {
        return self.canUnboxFn(id) and !self.native_meta.hasFn("num_fns", id) and self.native_meta.hasFn("bool_fns", id);
    }
    pub fn isNoThrowFn(self: *const Emitter, id: usize) bool {
        return self.canUnboxFn(id) and self.native_meta.hasFn("no_throw_fns", id);
    }
    pub fn isDirectFn(self: *const Emitter, id: usize) bool {
        return id != 0 and id < self.funcs.len and self.funcs[id].array.items.len < 4 and self.native_meta.hasFn("direct_fns", id);
    }
    pub fn fnArity(self: *const Emitter, id: usize) usize {
        return if (id < self.funcs.len) @intCast(at(self.funcs[id], 0).integer) else 0;
    }
    fn hasSlot(self: *const Emitter, comptime f: S, slot: usize) bool {
        return !self.async_mode and self.unbox_locals and self.native_meta.hasSlot(f, self.cur_fn_id, slot);
    }
    pub fn isI32Slot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("i32_slots", s);
    }
    pub fn isU32Slot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("u32_slots", s);
    }
    pub fn isBit32Slot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("bit32_slots", s);
    }
    pub fn isNumSlot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("num_slots", s) or self.hasSlot("i32_slots", s) or self.hasSlot("u32_slots", s) or self.hasSlot("bit32_slots", s);
    }
    pub fn isBoolSlot(self: *const Emitter, s: usize) bool {
        return !self.isNumSlot(s) and self.hasSlot("bool_slots", s);
    }
    pub fn isPrimSlot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("prim_slots", s);
    }
    pub fn isStrSlot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("str_slots", s);
    }
    pub fn isArrSlot(self: *const Emitter, s: usize) bool {
        return !self.isNumArrSlot(s) and self.hasSlot("arr_slots", s);
    }
    pub fn isNumArrSlot(self: *const Emitter, s: usize) bool {
        return self.hasSlot("num_arr_slots", s);
    }

    pub fn fnKindTag(self: *const Emitter, id: usize) S {
        if (id >= self.funcs.len or self.funcs[id].array.items.len < 4) return "normal";
        const items = self.funcs[id].array.items;
        if (items.len >= 5) return if (is(items[4].string, "gen")) "gen_fn" else if (is(items[4].string, "async_gen")) "async_gen_fn" else "async_fn";
        return "async_fn";
    }

    fn canThrowOp(self: *const Emitter, op: S) bool {
        if (canThrow(op)) return true;
        if (self.has_accessors and (is(op, "get") or is(op, "stepField"))) return true;
        if (self.has_proxy and (is(op, "get") or is(op, "stepField") or is(op, "isArray") or is(op, "object") or is(op, "array") or is(op, "omit") or is(op, "asArray"))) return true;
        if (self.has_bigint and (isArithOrRel(op) or is(op, "neg") or is(op, "pos") or is(op, "~"))) return true;
        return self.has_symbol and (is(op, "+") or is(op, "object"));
    }
    fn isNoThrowCall(self: *const Emitter, n: Json) bool {
        if (self.async_mode or !is(tag(n), "call") or n.array.items.len < 2 or at(n, 1) != .integer) return false;
        if (!self.isNoThrowFn(@intCast(at(n, 1).integer))) return false;
        for (n.array.items[2..]) |a| if (a == .array and a.array.items.len > 0 and is(tag(a), "spread")) return false;
        return true;
    }
    fn canThrowNode(self: *const Emitter, n: Json) bool {
        if (!self.async_mode and (native.isProvablyNum(self, n) or native.isProvablyBool(self, n))) return false;
        return !self.isNoThrowCall(n) and self.canThrowOp(tag(n));
    }
    fn containsThrowing(self: *const Emitter, items: []const Json) bool {
        for (items) |item| {
            if (item != .array) continue;
            if (!self.async_mode and (native.isProvablyNum(self, item) or native.isProvablyBool(self, item))) continue;
            const op = tag(item);
            const self_throws = !self.isNoThrowCall(item) and (self.canThrowOp(op) or is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn"));
            if (self_throws or self.containsThrowing(item.array.items[1..])) return true;
        }
        return false;
    }

    pub fn put(self: *Emitter, s: S) WriteError!void {
        try self.out.writeAll(s);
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
        return self.out.print("if({s}) break :exit{d};\n", .{ if (self.async_mode) "process_exiting or pending!=null" else "flow.abrupt()", self.zone });
    }
    fn hasLoopControl(self: *const Emitter, n: Json) bool {
        if (n != .array or n.array.items.len == 0) return false;
        const op = tag(n);
        if (is(op, "stop") or is(op, "next") or is(op, "return") or is(op, "throw") or is(op, "try") or is(op, "tryDispose")) return true;
        if (self.exceptions) {
            if (!self.async_mode and native_fn.isNumArrOp(self, op, n.array.items[1..])) {
                const start: usize = if (is(op, "method")) 3 else 2;
                for (n.array.items[start..]) |ch| if (self.hasLoopControl(ch)) return true;
                return false;
            }
            if (self.canThrowNode(n)) return true;
            if (is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn")) return true;
        }
        for (n.array.items[1..]) |ch| if (self.hasLoopControl(ch)) return true;
        return false;
    }
    pub fn loopBody(self: *Emitter, body: Json, labels: []const Json) WriteError!void {
        if (!self.control or !self.hasLoopControl(body)) return self.emit(body);
        try self.region(body);
        try self.put("if(flow.kind==.stop){if(flow.label==0");
        for (labels) |lb| try self.out.print(" or flow.label=={d}", .{lb.integer});
        try self.put("){flow.kind=.normal;flow.label=0;}break;} if(flow.kind==.next){if(flow.label==0");
        for (labels) |lb| try self.out.print(" or flow.label=={d}", .{lb.integer});
        try self.put("){flow.kind=.normal;flow.label=0;}else break;}\n");
        try self.propagate();
    }
    pub fn isBorrowable(self: *const Emitter, n: Json) bool {
        if (n != .array or n.array.items.len == 0) return false;
        const op = tag(n);
        if (is(op, "local")) {
            const s: usize = @intCast(at(n, 1).integer);
            return !self.isBit32Slot(s) and !self.isNumArrSlot(s);
        }
        if (is(op, "env") or is(op, "global") or is(op, "receiver") or is(op, "str") or is(op, "num") or is(op, "special") or is(op, "bool") or is(op, "null") or is(op, "undefined")) return true;
        return is(op, "typeof") and n.array.items.len == 2 and self.isBorrowable(at(n, 1));
    }
    pub fn isHeapBorrowable(self: *const Emitter, n: Json) bool {
        if (n != .array or n.array.items.len == 0) return false;
        const op = tag(n);
        if (is(op, "local")) {
            const s: usize = @intCast(at(n, 1).integer);
            return !self.isNumSlot(s) and !self.isBoolSlot(s) and !self.isPrimSlot(s) and !self.isNumArrSlot(s);
        }
        return is(op, "env") or is(op, "global") or is(op, "receiver") or (is(op, "typeof") and n.array.items.len == 2 and self.isBorrowable(at(n, 1)));
    }
    pub fn isBorrowableWriteBase(self: *const Emitter, n: Json) bool {
        if (n != .array or n.array.items.len == 0) return false;
        const op = tag(n);
        if (is(op, "local")) {
            const s: usize = @intCast(at(n, 1).integer);
            return !self.isNumSlot(s) and !self.isBoolSlot(s) and !self.isNumArrSlot(s);
        }
        return is(op, "env") or is(op, "receiver") or (is(op, "global") and !self.has_accessors and !self.has_proxy);
    }
    pub fn isSimpleNonMutating(self: *const Emitter, n: Json) bool {
        if (self.isBorrowable(n)) return true;
        if (n != .array or n.array.items.len == 0) return false;
        const op = tag(n);
        const args = n.array.items[1..];
        if (is(op, "typeof") or is(op, "!") or is(op, "void")) return args.len == 1 and self.isSimpleNonMutating(args[0]);
        if (is(op, "neg") or is(op, "pos") or is(op, "~"))
            return args.len == 1 and (!self.has_bigint or native.isProvablyNum(self, n)) and self.isSimpleNonMutating(args[0]);
        if (isEqOp(op)) return args.len == 2 and self.isSimpleNonMutating(args[0]) and self.isSimpleNonMutating(args[1]);
        if (isArithOrRel(op)) {
            const safe = (!self.has_bigint and (!self.has_symbol or !is(op, "+"))) or native.isProvablyNum(self, n) or native.isProvablyBool(self, n);
            return args.len == 2 and safe and self.isSimpleNonMutating(args[0]) and self.isSimpleNonMutating(args[1]);
        }
        if (is(op, "?:")) return args.len == 3 and self.isSimpleNonMutating(args[0]) and self.isSimpleNonMutating(args[1]) and self.isSimpleNonMutating(args[2]);
        if (is(op, "lazy")) return args.len == 3 and self.isSimpleNonMutating(args[1]) and self.isSimpleNonMutating(args[2]);
        if ((is(op, "closure") or is(op, "named") or is(op, "selfClosure")) and args.len >= 2) {
            for (args[2..]) |a| if (!self.isSimpleNonMutating(a)) return false;
            return true;
        }
        if (is(op, "array") and !self.has_proxy) {
            for (args) |a| if ((a == .array and is(tag(a), "spread")) or !self.isSimpleNonMutating(a)) return false;
            return true;
        }
        if (is(op, "object") and !self.has_proxy and !self.has_symbol) {
            var i: usize = 0;
            while (i + 1 < args.len) : (i += 2) {
                if (args[i] != .array or !is(tag(args[i]), "str")) return false;
                const k = at(args[i], 1).string;
                if ((k.len > 0 and k[0] == 0) or !self.isSimpleNonMutating(args[i + 1])) return false;
            }
            return i == args.len;
        }
        return false;
    }
    pub fn emitBorrowed(self: *Emitter, n: Json) WriteError!void {
        const op = tag(n);
        const args = n.array.items[1..];
        if (is(op, "local")) {
            const s: usize = @intCast(args[0].integer);
            if (self.isI32Slot(s)) return self.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s});
            if (self.isU32Slot(s)) return self.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s});
            if (self.isNumSlot(s)) return self.out.print("num(n_{d})", .{s});
            if (self.isBoolSlot(s)) return self.out.print("boolean(b_{d})", .{s});
            return self.out.print("{s}[{d}]", .{ if (self.async_mode) "af.slots" else "vars", s });
        }
        if (is(op, "env")) return self.out.print("{s}[{d}]", .{ if (self.async_mode) "af.env" else "frame.env", args[0].integer });
        if (is(op, "global")) return self.out.print("globalSlot({d}).*", .{args[0].integer});
        if (is(op, "receiver")) return self.put(if (self.async_mode) "af.receiver" else "frame.receiver");
        if (is(op, "typeof")) {
            try self.put("Flow.typeNameBorrowed(");
            try self.emitBorrowed(args[0]);
            return self.put(")");
        }
        _ = try ops.emitLiteral(self, op, args);
    }
    pub fn emitEqPrefix(self: *Emitter, op: S) WriteError!void {
        try self.put(if (is(op, "===")) "V.same(" else if (is(op, "!==")) "!V.same(" else if (is(op, "==")) "LangOps.looseEqBorrowed(" else "!LangOps.looseEqBorrowed(");
    }
    fn tryEmitBorrowedCond(self: *Emitter, cond: Json) WriteError!bool {
        if (cond != .array or cond.array.items.len == 0) return false;
        const op = tag(cond);
        const args = cond.array.items[1..];
        if (is(op, "!") and args.len == 1) {
            try self.put("(!(");
            try self.emitCond(args[0]);
            try self.put("))");
        } else if (is(op, "lazy") and args.len == 3 and (is(args[0].string, "&&") or is(args[0].string, "||"))) {
            try self.put("((");
            try self.emitCond(args[1]);
            try self.put(if (is(args[0].string, "&&")) ") and (" else ") or (");
            try self.emitCond(args[2]);
            try self.put("))");
        } else if (isEqOp(op) and args.len == 2 and self.isBorrowable(args[0]) and self.isBorrowable(args[1])) {
            try self.put("(");
            try self.emitEqPrefix(op);
            try self.emitBorrowed(args[0]);
            try self.put(", ");
            try self.emitBorrowed(args[1]);
            try self.put("))");
        } else if (self.isBorrowable(cond)) {
            try self.put("V.truthy(");
            try self.emitBorrowed(cond);
            try self.put(")");
        } else return false;
        return true;
    }
    pub fn emitCond(self: *Emitter, cond: Json) WriteError!void {
        if (!self.async_mode and native.isFastCond(self, cond)) return native.emitFastCond(self, cond);
        if (try self.tryEmitBorrowedCond(cond)) return;
        try self.put("V.truth(");
        try self.emit(cond);
        try self.put(")");
    }
    pub fn emit(self: *Emitter, n: Json) WriteError!void {
        if (self.exceptions and self.canThrowNode(n)) {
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
        const num_arr_op = native_fn.isNumArrOp(self, op, args);
        if (hasDynamicObjKey(op, args)) return ops.expanded(self, op, args, id);
        if (!num_arr_op and self.exceptions and isPackable(op) and self.containsThrowing(args)) return ops.expanded(self, op, args, id);
        // Keep earlier operands owned until every operand has completed.
        if (!num_arr_op and self.exceptions and isOwnedBinary(op) and self.containsThrowing(args[1..])) return ops.emitOwnedBinary(self, op, args, id);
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
                try self.put("if(!process_exiting and pending!=null){\n");
                try self.region(args[1]);
                try self.put("}\n");
            }
            if (!is(tag(args[2]), "none")) {
                try self.out.print("if(!process_exiting){{\nconst prior{d}=flow.pause();\n", .{id});
                try self.region(args[2]);
                try self.out.print("flow.restore(prior{d});\n}}\n", .{id});
            }
            try self.propagate();
        } else if (is(op, "tryDispose")) {
            try self.region(args[1]);
            try self.out.print("if(!process_exiting){{\nconst prior{d}=flow.pause();\n{{ const dv{d}:V=", .{ id, id });
            try self.emit(args[0]);
            try self.out.print("; defer dv{d}.drop(); Es2025Extra.disposeSync(dv{d}); }}\nif(!process_exiting and pending!=null and prior{d}.saved!=null){{ const de{d}=Flow.caught(); pending=Es2025Extra.combineSuppressed(de{d},prior{d}.saved.?); var p{d}=prior{d}; p{d}.saved=null; flow.restore(p{d}); }} else {{ flow.restore(prior{d}); }}\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, id });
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
            for (args) |s| {
                try self.emit(s);
                if (!self.control and native_fn.definitelyReturns(s)) break;
            }
            try self.put("}\n");
        } else if (is(op, "discard")) {
            if (!self.async_mode and try native_fn.tryEmitDiscard(self, args[0])) return true;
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
            if (is(op, "while") and core_len == 3 and !self.hasLoopControl(args[1]) and !self.hasLoopControl(args[2]) and try native_fn.tryEmitDenseNumArrLoop(self, args[0], args[1], args[2])) return true;
            try self.put("while(true){\n");
            if (is(op, "while")) {
                try self.put("if(!");
                try self.emitCond(args[0]);
                try self.put(") break;\n");
            }
            try self.loopBody(args[1], labels);
            const dead_tail = !self.control and native_fn.definitelyReturns(args[1]);
            if (core_len == 3 and !dead_tail) try self.emit(args[2]);
            if (is(op, "do") and !dead_tail) {
                try self.put("if(!");
                try self.emitCond(args[0]);
                try self.put(") break;\n");
            }
            try self.put("}\n");
            if (self.control) try self.propagate();
        } else if (is(op, "if")) {
            try self.put("if (");
            try self.emitCond(args[0]);
            try self.put(") ");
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
        self.cur_fn_id = id;
        const arity: usize = @intCast(at(n, 0).integer);
        const slots: usize = @intCast(at(n, 1).integer);
        const body = at(n, 2).array.items;
        const is_num_fn = self.isNumFn(id);
        const is_bool_fn = !is_num_fn and self.isBoolFn(id);
        const is_direct = self.isDirectFn(id);
        if (is_num_fn or is_bool_fn) try native_fn.emitPureFunction(self, n, id, is_bool_fn);
        try native_fn.emitFnHeader(self, id, arity, is_direct);
        if (is_num_fn or is_bool_fn) {
            try native_fn.emitFastGuard(self, arity, id, is_bool_fn);
            if (arity == 0) return self.put("}\n");
        }
        const saved_ex, const saved_ctrl, const prev_unbox, const prev_direct = .{ self.exceptions, self.control, self.unbox_locals, self.direct_fn };
        defer {
            self.exceptions = saved_ex;
            self.control = saved_ctrl;
            self.unbox_locals = prev_unbox;
            self.direct_fn = prev_direct;
        }
        self.direct_fn = is_direct;
        if (is_num_fn or is_bool_fn) self.unbox_locals = false;
        if (id != 0 and self.isNoThrowFn(id)) {
            self.exceptions = false;
            if (!needsFlowObj(body)) self.control = false;
        }
        if (self.exceptions) try self.out.print("CallStack.push({d}); defer CallStack.pop();\n", .{id});
        if (id != 0 and !is_direct) {
            if (self.exceptions and arity > 0) try self.put("var consumed:usize=0; defer frame.releaseExtra(consumed);\n") else try self.out.print("defer frame.releaseExtra({d});\n", .{arity});
        }
        try native_fn.emitSlotDecls(self, slots);
        if (self.control) try self.put("var flow:Flow=.{}; _=&flow;\n");
        const previous = if (self.control) try self.beginZone() else 0;
        var returned = false;
        for (body) |s| {
            try self.emit(s);
            if (!self.control and native_fn.definitelyReturns(s)) {
                returned = true;
                break;
            }
        }
        if (self.control) {
            try self.endZone(previous);
            try self.put("return flow.value;\n");
        } else if (!returned) try self.put("return .undef;\n");
        try self.put("}\n");
        if (is_direct) try native_fn.emitDirectTrampoline(self, id, arity);
    }
};

fn needsFlowObj(items: []const Json) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            if (is(op, "stop") or is(op, "next") or is(op, "labeled") or is(op, "switch") or is(op, "try") or is(op, "tryDispose") or is(op, "throw")) return true;
            if (is(op, "do") and item.array.items.len >= 3 and native_fn.definitelyReturns(at(item, 2))) return true;
        }
        if (needsFlowObj(item.array.items[1..])) return true;
    }
    return false;
}

fn hasAnyOp(items: []const Json, ops_list: []const S) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            for (ops_list) |want| if (is(op, want)) return true;
        }
        if (hasAnyOp(item.array.items, ops_list)) return true;
    }
    return false;
}

fn emitLazyGlobals(emitter: *Emitter, ir: Json) WriteError!void {
    const items: []const Json = if (ir.object.get("lazyJson")) |v| v.array.items else &.{};
    if (items.len == 0) return emitter.put("fn initLazyGlobal(_: usize) ?*V { return null; }\n");
    try emitter.put("fn initLazyGlobal(i: usize) ?*V {\n    @branchHint(.cold);\n    const raw: []const u8 = switch (i) {\n");
    for (items) |entry| {
        try emitter.out.print("        {d} => \"", .{at(entry, 0).integer});
        try emitter.escaped(at(entry, 1).string);
        try emitter.put("\",\n");
    }
    try emitter.put("        else => return null,\n    };\n    globals[i] = JsonBuiltin.parseStatic(raw);\n    return &globals[i].?;\n}\n");
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) return error.ExpectedInputOutputAndOptions;
    const dir = std.Io.Dir.cwd();
    const bytes = try dir.readFileAlloc(init.io, args[1], a, .limited(64 * 1024 * 1024));
    const ir = try std.json.parseFromSliceLeaky(Json, a, bytes, .{});
    var buffer = std.Io.Writer.Allocating.init(a);
    var fn_buf = std.Io.Writer.Allocating.init(a);
    const features = rt_gen.Features.fromJson(ir);
    const funcs = ir.object.get("functions").?.array.items;
    var emitter = Emitter{ .out = &buffer.writer, .funcs = funcs, .control = ir.object.get("control").?.bool, .exceptions = ir.object.get("exceptions").?.bool, .has_bigint = features.bigint, .has_symbol = features.symbol, .has_accessors = if (ir.object.get("hasAccessors")) |v| v.bool else false, .has_proxy = features.proxy, .native_meta = native_fn.NativeMeta.fromJson(ir) };
    const has_str_extra = features.obj_extra or features.regex or hasAnyOp(funcs, &.{ "method", "builtin" });
    const has_class = features.obj_extra or features.json or emitter.exceptions or hasAnyOp(funcs, &.{ "class", "classError", "classExpr", "classExprError", "instance", "target", "initialize" });
    try rt_gen.emitRuntime(&buffer.writer, features, emitter.exceptions, has_str_extra, has_class);
    if (emitter.exceptions) {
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
    try emitter.out.print("\nconst use_arc = {};\nconst report_memory = {};\nvar globals: [{d}]?V = @splat(null);\n", .{ is(args[3], "arc"), is(args[4], "stats"), ir.object.get("globals").?.integer });
    try emitLazyGlobals(&emitter, ir);
    emitter.out = &fn_buf.writer;
    for (funcs, 0..) |n, i| try emitter.function(n, i);
    try native_fn.emitHelpers(&buffer.writer, fn_buf.written());
    try buffer.writer.print("var prop_ics: [{d}]PropIC = @splat(.{{}});\nvar method_ics: [{d}]MethodIC = @splat(.{{}});\nvar lit_shapes: [{d}]u32 = @splat(0);\n", .{ emitter.prop_ic_count, emitter.method_ic_count, emitter.lit_shape_count });
    if (emitter.define_ic_count > 0) try buffer.writer.print("var define_ics: [{d}]DefineIC = @splat(.{{}});\n", .{emitter.define_ic_count});
    try buffer.writer.writeAll(fn_buf.written());
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
