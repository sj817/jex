const std = @import("std");
const ops = @import("codegen-ops.zig");
const async_gen = @import("codegen-async.zig");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
const rt_gen = @import("codegen-rt.zig");
const aot_re = @import("codegen-aot-re.zig");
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

const em = @import("codegen-emitter.zig");
const borrow = @import("codegen-borrow.zig");

pub const isEqOp = em.isEqOp;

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
    entry_chunk_mode: bool = false,
    async_states: []const Json = &.{},
    async_slot_map: []const i32 = &.{},
    async_stack_slots: []const bool = &.{},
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
    class_cap_hints: []const Json = &.{},
    typeof_slots: [64]?usize = @splat(null),
    dead_typeof_mask: u64 = 0,

    pub fn setTypeofSlot(self: *Emitter, ty: usize, src: ?usize) void {
        for (&self.typeof_slots) |*entry| {
            if (entry.* == ty) entry.* = null;
        }
        if (ty < self.typeof_slots.len) {
            self.typeof_slots[ty] = if (src) |s| (if (s != ty) s else null) else null;
        }
    }

    pub fn invalidateTypeofSlot(self: *Emitter, slot: usize) void {
        if (slot < self.typeof_slots.len) self.typeof_slots[slot] = null;
        for (&self.typeof_slots) |*entry| {
            if (entry.* == slot) entry.* = null;
        }
    }

    pub fn typeofSrcSlot(self: *const Emitter, ty: usize) ?usize {
        return if (ty < self.typeof_slots.len) self.typeof_slots[ty] else null;
    }

    pub fn emitAsyncSlotPtr(self: *Emitter, s: i64) WriteError!void {
        const u: usize = @intCast(s);
        if (u < self.async_stack_slots.len and self.async_stack_slots[u]) {
            return self.out.print("_t_{d}", .{u});
        }
        const m = if (u < self.async_slot_map.len and self.async_slot_map[u] >= 0) self.async_slot_map[u] else s;
        return self.out.print("slots[{d}]", .{m});
    }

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

    fn canThrowNode(self: *const Emitter, n: Json) bool {
        return em.canThrowNode(self, n);
    }

    pub fn containsThrowing(self: *const Emitter, items: []const Json) bool {
        return em.containsThrowing(self, items);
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
        if (self.async_mode) {
            try self.out.print("exit{d}: {{ if(process_exiting or pending!=null or flow.kind!=.normal) break :exit{d};\n", .{ self.zone, self.zone });
        } else {
            try self.out.print("exit{d}: {{ if(flow.kind!=.normal) break :exit{d};\n", .{ self.zone, self.zone });
        }
        return previous;
    }

    pub fn endZone(self: *Emitter, previous: usize) WriteError!void {
        try self.put("}\n");
        self.zone = previous;
    }

    pub fn region(self: *Emitter, body: Json) WriteError!void {
        const previous = try self.beginZone();
        try self.emit(body);
        try self.endZone(previous);
    }

    pub fn propagate(self: *Emitter) WriteError!void {
        return self.out.print("if({s}) break :exit{d};\n", .{ if (self.async_mode) "process_exiting or pending!=null or flow.kind!=.normal" else "flow.abrupt()", self.zone });
    }

    pub fn hasLoopControl(self: *const Emitter, n: Json) bool {
        return em.hasLoopControl(self, n);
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
        return em.isBorrowable(self, n);
    }

    pub fn isHeapBorrowable(self: *const Emitter, n: Json) bool {
        return em.isHeapBorrowable(self, n);
    }

    pub fn isBorrowableWriteBase(self: *const Emitter, n: Json) bool {
        return em.isBorrowableWriteBase(self, n);
    }

    pub fn isSimpleNonMutating(self: *const Emitter, n: Json) bool {
        return em.isSimpleNonMutating(self, n);
    }

    pub fn emitBorrowed(self: *Emitter, n: Json) WriteError!void {
        const op = tag(n);
        const args = n.array.items[1..];
        if (is(op, "local")) {
            const s: usize = @intCast(args[0].integer);
            if (self.isI32Slot(s)) {
                return self.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s});
            }
            if (self.isU32Slot(s)) {
                return self.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s});
            }
            if (self.isNumSlot(s)) return self.out.print("num(n_{d})", .{s});
            if (self.isBoolSlot(s)) return self.out.print("boolean(b_{d})", .{s});
            if (self.async_mode) return self.emitAsyncSlotPtr(@intCast(s));
            return self.out.print("vars[{d}]", .{s});
        }
        if (is(op, "env")) {
            return self.out.print("{s}[{d}]", .{ if (self.async_mode) "af.env" else "frame.env", args[0].integer });
        }
        if (is(op, "global")) return self.out.print("globalSlot({d}).*", .{args[0].integer});
        if (is(op, "receiver")) {
            return self.put(if (self.async_mode) "af.receiver" else "frame.receiver");
        }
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
        } else if (try em.tryEmitTypeofCmp(self, op, args, false)) {
            return true;
        } else if (try borrow.tryEmitPropEqStrLit(self, op, args, self.serial, false)) {
            return true;
        } else if (isEqOp(op) and args.len == 2 and self.isBorrowable(args[0]) and self.isBorrowable(args[1])) {
            try self.put("(");
            try self.emitEqPrefix(op);
            try self.emitBorrowed(args[0]);
            try self.put(", ");
            try self.emitBorrowed(args[1]);
            try self.put("))");
        } else if (isEqOp(op) and args.len == 2 and (self.isHeapBorrowable(args[1]) or ops.isLiteralNode(args[1]))) {
            self.serial += 1;
            const eid = self.serial;
            try self.out.print("eq{d}: {{ const _e{d}: V = ", .{ eid, eid });
            try self.emit(args[0]);
            try self.out.print("; defer _e{d}.drop(); break :eq{d} ", .{ eid, eid });
            try self.emitEqPrefix(op);
            try self.out.print("_e{d}, ", .{eid});
            try self.emitBorrowed(args[1]);
            try self.put("); }");
        } else if (self.isBorrowable(cond)) {
            try self.put("V.truthy(");
            try self.emitBorrowed(cond);
            try self.put(")");
        } else return false;
        return true;
    }

    pub fn emitCond(self: *Emitter, cond: Json) WriteError!void {
        if (!self.async_mode and native.isFastCond(self, cond)) {
            return native.emitFastCond(self, cond);
        }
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
        if (is(op, "initialize")) {
            if (aot_re.lookupClassCapHint(self.class_cap_hints, args[0].integer)) |cap| {
                try self.out.print("Class.hintCap({d}, {d});\n", .{ args[0].integer, cap });
            }
        }
        const num_arr_op = native_fn.isNumArrOp(self, op, args);
        if (em.hasDynamicObjKey(op, args)) return ops.expanded(self, op, args, id);
        if (!num_arr_op and self.exceptions and em.isPackable(op) and self.containsThrowing(args)) {
            return ops.expanded(self, op, args, id);
        }
        // Keep earlier operands owned until every operand has completed.
        if (!num_arr_op and self.exceptions and em.isOwnedBinary(op) and self.containsThrowing(args[1..])) {
            return ops.emitOwnedBinary(self, op, args, id);
        }
        for (args) |arg| {
            if (arg == .array and is(tag(arg), "spread")) {
                return ops.expanded(self, op, args, id);
            }
        }
        if (try em.emitControl(self, op, args, id)) return;
        if (try ops.emitClassAndCollection(self, op, args)) return;
        if (try ops.emitCall(self, op, args)) return;
        try ops.emitExpr(self, op, args, id);
    }

    fn flattenTopStmts(a: std.mem.Allocator, stmts: []const Json, out: *std.ArrayList(Json)) !void {
        for (stmts) |st| {
            if (st == .array and st.array.items.len > 0 and is(tag(st), "block")) {
                try flattenTopStmts(a, st.array.items[1..], out);
            } else try out.append(a, st);
        }
    }

    fn emitChunkedEntry(self: *Emitter, flat: []const Json, slots: usize, a: std.mem.Allocator) WriteError!void {
        const saved_unbox, const saved_chunk, const saved_out = .{ self.unbox_locals, self.entry_chunk_mode, self.out };
        defer {
            self.unbox_locals, self.entry_chunk_mode, self.out = .{ saved_unbox, saved_chunk, saved_out };
        }
        self.unbox_locals, self.entry_chunk_mode = .{ false, true };
        var num_chunks: usize = 0;
        var idx: usize = 0;
        while (idx < flat.len) : (idx += 48) {
            var cb = std.Io.Writer.Allocating.init(a);
            self.out = &cb.writer;
            const previous = if (self.control) try self.beginZone() else 0;
            _ = try borrow.emitStmtList(self, flat[idx..@min(idx + 48, flat.len)], false);
            if (self.control) try self.endZone(previous);
            self.out = saved_out;
            const body = cb.written();
            const uv = std.mem.indexOf(u8, body, "vars[") != null or std.mem.indexOf(u8, body, "&vars") != null;
            const uf = !self.control or std.mem.indexOf(u8, body, "flow.") != null or std.mem.indexOf(u8, body, "&flow") != null;
            try self.out.print("\nfn jex_init_chunk_{d}({s}vars: *[{d}]V) void {{\n@branchHint(.cold);\n{s}{s}{s}}}\n", .{ num_chunks, if (self.control) "flow: *Flow, " else "", slots, if (!uv) "_ = vars;\n" else "", if (!uf) "_ = flow;\n" else "", body });
            num_chunks += 1;
        }
        try self.out.print("\nfn entry() V {{\n@branchHint(.cold);\nvar vars: [{d}]V = @splat(.undef);\ndefer for (&vars) |*v| v.drop();\n", .{slots});
        if (self.control) try self.put("var flow: Flow = .{}; _ = &flow;\n");
        for (0..num_chunks) |k| {
            try self.out.print("@call(.never_inline, jex_init_chunk_{d}, .{{ {s}&vars }});\n", .{ k, if (self.control) "&flow, " else "" });
            if (self.control) try self.put("if (flow.kind != .normal) return flow.value;\n");
        }
        try self.put(if (self.control) "return flow.value;\n}\n" else "return .undef;\n}\n");
    }

    // A function record holds its arity, total local slot count and statement list.
    fn function(self: *Emitter, n: Json, id: usize, a: std.mem.Allocator) WriteError!void {
        if (n.array.items.len >= 4) return async_gen.emitAsyncFunction(self, n, id);
        self.cur_fn_id = id;
        if (id == 0 and !self.async_mode) {
            var flat: std.ArrayList(Json) = .empty;
            flattenTopStmts(a, at(n, 2).array.items, &flat) catch @panic("oom");
            if (flat.items.len > 64) {
                self.typeof_slots = @splat(null);
                const saved_dto = self.dead_typeof_mask;
                defer self.dead_typeof_mask = saved_dto;
                self.dead_typeof_mask = 0;
                return self.emitChunkedEntry(flat.items, @intCast(at(n, 1).integer), a);
            }
        }
        self.typeof_slots = @splat(null);
        const saved_dto = self.dead_typeof_mask;
        defer self.dead_typeof_mask = saved_dto;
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
            if (!aot_re.needsFlowObj(body)) self.control = false;
        }
        if (self.exceptions and em.needsCallStack(self, body)) {
            try self.out.print("CallStack.push({d}); defer CallStack.pop();\n", .{id});
        }
        if (id != 0 and !is_direct) {
            if (self.exceptions and arity > 0) {
                try self.put("var consumed:usize=0; defer frame.releaseExtra(consumed);\n");
            } else {
                try self.out.print("defer frame.releaseExtra({d});\n", .{arity});
            }
        }
        try native_fn.emitSlotDecls(self, slots);
        if (self.control) try self.put("var flow:Flow=.{}; _=&flow;\n");
        const previous = if (self.control) try self.beginZone() else 0;
        self.dead_typeof_mask = if (self.async_mode) 0 else borrow.analyzeDeadTypeofSlots(body);
        const returned = try borrow.emitStmtList(self, body, true);
        if (self.control) {
            try self.endZone(previous);
            try self.put("return flow.value;\n");
        } else if (!returned) try self.put("return .undef;\n");
        try self.put("}\n");
        if (is_direct) try native_fn.emitDirectTrampoline(self, id, arity);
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
    var fn_buf = std.Io.Writer.Allocating.init(a);
    const features = rt_gen.Features.fromJson(ir);
    const funcs = ir.object.get("functions").?.array.items;
    var emitter = Emitter{ .out = &buffer.writer, .funcs = funcs, .control = ir.object.get("control").?.bool, .exceptions = ir.object.get("exceptions").?.bool, .has_bigint = features.bigint, .has_symbol = features.symbol, .has_accessors = if (ir.object.get("hasAccessors")) |v| v.bool else false, .has_proxy = features.proxy, .native_meta = native_fn.NativeMeta.fromJson(ir), .class_cap_hints = if (ir.object.get("classCapHints")) |v| if (v == .array) v.array.items else &.{} else &.{} };
    const has_str_extra = features.obj_extra or features.regex or aot_re.hasAnyOp(funcs, &.{ "method", "builtin" });
    const has_class = features.obj_extra or features.json or emitter.exceptions or aot_re.hasAnyOp(funcs, &.{ "class", "classError", "classExpr", "classExprError", "instance", "target", "initialize" });
    try rt_gen.emitRuntime(&buffer.writer, features, emitter.exceptions, has_str_extra, has_class);
    try aot_re.emitFnMeta(&emitter, ir);
    try emitter.out.print("\nconst use_arc = {};\nconst report_memory = {};\nvar globals: [{d}]?V = @splat(null);\n", .{ is(args[3], "arc"), is(args[4], "stats"), ir.object.get("globals").?.integer });
    try aot_re.emitLazyGlobals(&emitter, ir);
    emitter.out = &fn_buf.writer;
    for (funcs, 0..) |n, i| try emitter.function(n, i, a);
    try native_fn.emitHelpers(&buffer.writer, fn_buf.written());
    try buffer.writer.print("var prop_ics: [{d}]PropIC = @splat(.{{}});\nvar method_ics: [{d}]MethodIC = @splat(.{{}});\nvar lit_shapes: [{d}]u32 = @splat(0);\n", .{ emitter.prop_ic_count, emitter.method_ic_count, emitter.lit_shape_count });
    if (emitter.define_ic_count > 0) {
        try buffer.writer.print("var define_ics: [{d}]DefineIC = @splat(.{{}});\n", .{emitter.define_ic_count});
    }
    try aot_re.emitRegexAot(&buffer.writer, ir);
    try buffer.writer.writeAll(fn_buf.written());
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
