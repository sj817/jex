// Zig code generation for compiled async, sync generator, and async generator state machines.
const std = @import("std");
const slots_mod = @import("codegen-async-slots.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn isTrampoline(states: []const Json, pc: i64) ?i64 {
    if (pc < 0 or @as(usize, @intCast(pc)) >= states.len) return null;

    const stmts = at(states[@intCast(pc)], 2).array.items;
    if (stmts.len != 1 or stmts[0] != .array or stmts[0].array.items.len < 2) return null;

    if (!is(at(stmts[0], 0).string, "asyncGoto")) return null;

    const target = at(stmts[0], 1).integer;
    return if (target != pc) target else null;
}

fn resolvePc(e: anytype, pc: i64) i64 {
    var cur = pc;
    var hops: usize = 0;
    while (hops < 16) : (hops += 1) {
        cur = isTrampoline(e.async_states, cur) orelse break;
    }

    return cur;
}

fn directYieldInfo(e: anytype, yield_pc: i64, rv: i64) ?i64 {
    const resolved = resolvePc(e, yield_pc);
    if (resolved < 0 or @as(usize, @intCast(resolved)) >= e.async_states.len) return null;

    const stmts = at(e.async_states[@intCast(resolved)], 2).array.items;
    if (stmts.len != 1 or stmts[0] != .array or stmts[0].array.items.len < 3) return null;

    const s0 = stmts[0];
    if (!is(at(s0, 0).string, "genYield")) return null;

    const arg0 = at(s0, 1);
    if (arg0 != .array or arg0.array.items.len < 2 or !is(at(arg0, 0).string, "local")) {
        return null;
    }

    if (at(arg0, 1).integer != rv) return null;

    return resolvePc(e, at(s0, 2).integer);
}

fn emitGenStmt(e: anytype, op: S, args: []const Json) WriteError!bool {
    const ret_stmt: S = if (e.chunk_mode) "return 2;" else "return;";

    if (is(op, "genYield")) {
        try e.put("{ const yv:V=");
        try e.emit(args[0]);
        try e.out.print(
            "; GeneratorOps.onYield(af_col,yv,{d}); {s} }}\n",
            .{ resolvePc(e, args[1].integer), ret_stmt },
        );
    } else if (is(op, "genResume")) {
        const dst = args[0].integer;
        const ret_pc = args[1].integer;
        try e.out.print("if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\n", .{e.zone});
        if (ret_pc >= 0) {
            try e.put("if(af.takeResumeReturn())|ret_v|{V.replace(&");
            try e.emitAsyncSlotPtr(dst);
            try e.out.print(",ret_v);af.pc={d};break :exit{d};}}\n", .{ resolvePc(e, ret_pc), e.zone });
        } else {
            try e.out.print(
                "if(af.takeResumeReturn())|ret_v|{{af.finishResolve(ret_v);{s}}}\n",
                .{ret_stmt},
            );
        }
        try e.put("V.replace(&");
        try e.emitAsyncSlotPtr(dst);
        try e.put(",af.takeResumeVal());\n");
    } else if (is(op, "genResumeRaw")) {
        const vs = args[0].integer;
        const ms = args[1].integer;
        try e.put("if(af.takeResumeThrow())|ev|{V.replace(&");
        try e.emitAsyncSlotPtr(vs);
        try e.put(",ev);V.replace(&");
        try e.emitAsyncSlotPtr(ms);
        try e.put(",num(2));}else if(af.takeResumeReturn())|rv|{V.replace(&");
        try e.emitAsyncSlotPtr(vs);
        try e.put(",rv);V.replace(&");
        try e.emitAsyncSlotPtr(ms);
        try e.put(",num(1));}else{V.replace(&");
        try e.emitAsyncSlotPtr(vs);
        try e.put(",af.takeResumeVal());V.replace(&");
        try e.emitAsyncSlotPtr(ms);
        try e.put(",num(0));}\n");
    } else if (is(op, "genDelInit")) {
        try e.put("V.replace(&");
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.put(",GeneratorOps.syncDelegateInit(");
        try e.emit(args[1]);
        try e.out.print(")); if(process_exiting or pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "genDelStep")) {
        const it, const ms, const vs, const rv = .{
            args[0].integer,
            args[1].integer,
            args[2].integer,
            args[3].integer,
        };
        try e.put("{ const dm:u8=@intFromFloat(");
        try e.emitAsyncSlotPtr(ms);
        try e.put(".asNum()); const din:V=");
        try e.emitAsyncSlotPtr(vs);
        try e.put("; ");
        try e.emitAsyncSlotPtr(vs);
        try e.put("=V.undef; const step=GeneratorOps.syncDelegateStepRaw(");
        try e.emitAsyncSlotPtr(it);
        try e.out.print(
            ",dm,din); if(process_exiting or pending!=null){{step.value.drop();" ++
                "break :exit{d};}} if(step.done){{V.replace(&",
            .{e.zone},
        );
        try e.emitAsyncSlotPtr(rv);
        try e.put(",step.value);V.replace(&");
        try e.emitAsyncSlotPtr(it);
        try e.out.print(
            ",V.undef);af.pc={d};break :exit{d};}}",
            .{ resolvePc(e, args[5].integer), e.zone },
        );
        if (directYieldInfo(e, args[4].integer, rv)) |resume_pc| {
            try e.out.print(
                "GeneratorOps.onYield(af_col,step.value,{d}); {s} }}\n",
                .{ resume_pc, ret_stmt },
            );
        } else {
            try e.put("V.replace(&");
            try e.emitAsyncSlotPtr(rv);
            try e.out.print(
                ",step.value);af.pc={d};break :exit{d}; }}\n",
                .{ resolvePc(e, args[4].integer), e.zone },
            );
        }
    } else if (is(op, "asyncForAwaitInit")) {
        try e.put("V.replace(&");
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.put(",AsyncIterOps.init(");
        try e.emit(args[1]);
        try e.out.print(")); if(process_exiting or pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncForAwaitNext")) {
        try e.put("{ const am:u8=@intFromFloat(V.number(");
        try e.emit(args[1]);
        try e.put(")); const aarg:V=");
        try e.emit(args[2]);
        try e.put("; const next_p:V=AsyncIterOps.callMethod(");
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.out.print(
            ",am,aarg); af.pc={d}; PromiseBuiltin.awaitValue(af_col,next_p); {s} }}\n",
            .{ resolvePc(e, args[3].integer), ret_stmt },
        );
    } else if (is(op, "asyncForAwaitStep")) {
        try e.out.print("if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\n", .{e.zone});
        try e.out.print(
            "{{ const stv:V=af.takeResumeVal(); defer stv.drop(); " ++
                "if(!stv.isCol() or stv.asCol().kind!=.object){{" ++
                "pending=Flow.makeNamedError(\"TypeError\",str(\"Iterator result is not an object\"));" ++
                "break :exit{d};}} " ++
                "const is_d:bool=if(stv.asCol().lookup(\"done\"))|d| d.truthy() else false; " ++
                "const val_v:V=if(stv.asCol().lookup(\"value\"))|v| v.read() else .undef; V.replace(&",
            .{e.zone},
        );
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.out.print(
            ",val_v); af.pc=if(is_d) {d} else {d}; break :exit{d}; }}\n",
            .{ resolvePc(e, args[2].integer), resolvePc(e, args[1].integer), e.zone },
        );
    } else return false;
    return true;
}

pub fn emitAsyncStmt(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (try emitGenStmt(e, op, args)) return true;
    const ret_stmt: S = if (e.chunk_mode) "return 2;" else "return;";
    if (is(op, "asyncResume")) {
        try e.out.print(
            "if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\nV.replace(&",
            .{e.zone},
        );
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.put(",af.takeResumeVal());\n");
    } else if (is(op, "asyncAwait")) {
        try e.put("{ const awaited_v:V=");
        try e.emit(args[0]);
        try e.out.print(
            "; af.pc={d}; PromiseBuiltin.awaitValue(af_col,awaited_v); {s} }}\n",
            .{ resolvePc(e, args[1].integer), ret_stmt },
        );
    } else if (is(op, "asyncGoto")) {
        try e.out.print("af.pc={d}; break :exit{d};\n", .{ resolvePc(e, args[0].integer), e.zone });
    } else if (is(op, "asyncBranch")) {
        try e.put("{ const cond_b:bool=");
        try e.emitCond(args[0]);
        try e.put(";");
        for (args[3..]) |slot| {
            try e.put(" V.replace(&");
            try e.emitAsyncSlotPtr(slot.integer);
            try e.put(",V.undef);");
        }
        try e.out.print(
            " af.pc=if(cond_b) {d} else {d}; break :exit{d}; }}\n",
            .{ resolvePc(e, args[1].integer), resolvePc(e, args[2].integer), e.zone },
        );
    } else if (is(op, "asyncReturn")) {
        try e.put("{ const ret_v:V=");
        try e.emit(args[0]);
        try e.out.print("; af.finishResolve(ret_v); {s} }}\n", .{ret_stmt});
    } else if (is(op, "asyncThrow")) {
        try e.put("pending=");
        try e.emit(args[0]);
        try e.out.print("; break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncClear")) {
        for (args) |slot| {
            try e.put("V.replace(&");
            try e.emitAsyncSlotPtr(slot.integer);
            try e.put(",V.undef);\n");
        }
    } else if (is(op, "asyncIterInit")) {
        try e.put("V.replace(&");
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.put(",Collection.makeForOf(");
        try e.emit(args[1]);
        try e.out.print(")); if(process_exiting or pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncIterNext")) {
        try e.put("if(GeneratorOps.iterNextStep(");
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.put("))|it_v|{V.replace(&");
        try e.emitAsyncSlotPtr(args[1].integer);
        try e.out.print(
            ",it_v);af.pc={d};}}else if(process_exiting or pending!=null)" ++
                "{{break :exit{d};}}else{{V.replace(&",
            .{ resolvePc(e, args[2].integer), e.zone },
        );
        try e.emitAsyncSlotPtr(args[0].integer);
        try e.out.print(
            ",V.undef);af.pc={d};}} break :exit{d};\n",
            .{ resolvePc(e, args[3].integer), e.zone },
        );
    } else if (is(op, "asyncFinDispatch")) {
        const ks = args[0].integer;
        try e.put("{ const fk:i64=@intFromFloat(");
        try e.emitAsyncSlotPtr(ks);
        try e.put(".asNum()); V.replace(&");
        try e.emitAsyncSlotPtr(ks);
        try e.out.print(
            ",V.undef); af.pc=switch(fk){{ 0=>{d}, 1=>{d}, 2=>{d}",
            .{
                resolvePc(e, args[1].integer),
                resolvePc(e, args[2].integer),
                resolvePc(e, args[3].integer),
            },
        );
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 2) {
            try e.out.print(", {d}=>{d}", .{ args[idx].integer, resolvePc(e, args[idx + 1].integer) });
        }
        try e.out.print(", else=>unreachable }}; break :exit{d}; }}\n", .{e.zone});
    } else return false;
    return true;
}

fn endsState(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = at(n, 0).string;
    inline for (.{
        "asyncGoto",
        "asyncBranch",
        "asyncReturn",
        "asyncAwait",
        "asyncThrow",
        "asyncIterNext",
        "asyncFinDispatch",
        "asyncForAwaitNext",
        "asyncForAwaitStep",
        "genYield",
        "genDelStep",
    }) |k| {
        if (is(op, k)) return true;
    }
    return false;
}

fn emitAsyncChunksAndStep(
    e: anytype,
    id: usize,
    slots: usize,
    states: []const Json,
    new_slots: usize,
    promoted: []const bool,
    chunk_size: usize,
) WriteError!void {
    for (states, 0..) |st, si| {
        const stmts = at(st, 2).array.items;
        if (stmts.len <= chunk_size) continue;
        const prev_chunk = e.chunk_mode;
        e.chunk_mode = true;
        defer e.chunk_mode = prev_chunk;
        var off: usize = 0;
        var ci: usize = 0;
        while (off < stmts.len) : ({
            off += chunk_size;
            ci += 1;
        }) {
            const end = @min(off + chunk_size, stmts.len);
            try e.out.print(
                "\nfn jex_chunk_{d}_{d}_{d}(af_col: *Collection) u8 {{\n" ++
                    "const af = af_col.data.async_frame.?;\n_ = &af;\n" ++
                    "var flow: Flow = .{{}};\n_ = &flow;\n",
                .{ id, si, ci },
            );
            if (new_slots > 0) try e.put("const slots = af.slots.ptr; _ = &slots;\n");
            e.serial += 1;
            e.zone = e.serial;
            try e.out.print(
                "exit{d}: {{ if(process_exiting or pending!=null) break :exit{d};\n",
                .{ e.zone, e.zone },
            );
            e.async_stack_slots = promoted;
            for (0..slots) |s| {
                if (promoted[s] and slots_mod.stmtsUseSlot(stmts[off..end], @intCast(s))) {
                    try e.out.print("var _t_{d}: V = .undef; defer _t_{d}.drop();\n", .{ s, s });
                }
            }
            for (stmts[off..end]) |stmt| try e.emit(stmt);
            e.async_stack_slots = &.{};
            if (!endsState(stmts[end - 1])) try e.put("return 0;\n");
            try e.put("}\nreturn 1;\n}\n");
        }
    }

    try e.out.print("\nfn jex_step_{d}(af_col: *Collection) void {{\n", .{id});
    if (e.exceptions) try e.out.print("CallStack.push({d}); defer CallStack.pop();\n", .{id});
    try e.put("const af = af_col.data.async_frame.?;\nvar flow: Flow = .{};\n_ = &flow;\n");
    if (new_slots > 0) try e.put("const slots = af.slots.ptr; _ = &slots;\n");
    try e.put("while(true){\nconst cur = af.pc;\nswitch(cur){\n");
    for (states, 0..) |st, si| {
        const stmts = at(st, 2).array.items;

        e.serial += 1;
        e.zone = e.serial;
        try e.out.print(
            "{d} => exit{d}: {{ if(process_exiting or pending!=null) break :exit{d};\n",
            .{ si, e.zone, e.zone },
        );
        if (stmts.len > chunk_size) {
            const chunks = (stmts.len + chunk_size - 1) / chunk_size;
            for (0..chunks) |ci| {
                try e.out.print(
                    "switch(@call(.never_inline, jex_chunk_{d}_{d}_{d}, .{{af_col}},))" ++
                        "{{ 0=>{{}}, 1=>break :exit{d}, else=>return }}\n",
                    .{ id, si, ci, e.zone },
                );
            }
        } else {
            e.async_stack_slots = promoted;
            for (0..slots) |s| {
                if (promoted[s] and slots_mod.stmtsUseSlot(stmts, @intCast(s))) {
                    try e.out.print("var _t_{d}: V = .undef; defer _t_{d}.drop();\n", .{ s, s });
                }
            }

            for (stmts) |stmt| try e.emit(stmt);
            e.async_stack_slots = &.{};
        }

        try e.put("},\n");
    }

    try e.put(
        "else => unreachable,\n}\n" ++
            "if(process_exiting){ af.clear(); return; }\n" ++
            "if(pending!=null){\nconst err_v = Flow.caught();\nswitch(cur){\n",
    );
    for (states, 0..) |st, si| {
        const hpc = at(st, 0).integer;
        if (hpc >= 0) {
            const eslot = at(st, 1).integer;
            try e.out.print("{d} => {{ ", .{si});
            if (eslot >= 0) {
                try e.put("V.replace(&");
                try e.emitAsyncSlotPtr(eslot);
                try e.put(",err_v);");
            } else try e.put("err_v.drop();");
            try e.out.print(" af.pc={d}; continue; }},\n", .{resolvePc(e, hpc)});
        }
    }

    try e.put("else => { af.finishReject(err_v); return; },\n}\n}\n}\n}\n");
}

pub fn emitAsyncFunction(e: anytype, n: Json, id: usize) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const init_body = at(n, 2).array.items;
    const states = at(n, 3).array.items;
    const fn_kind: S = if (n.array.items.len >= 5) at(n, 4).string else "async";
    const chunk_size: usize = 64;

    const a = std.heap.page_allocator;
    var plan = slots_mod.buildSlotPlan(a, slots, init_body, states, chunk_size);
    defer plan.deinit(a);
    const new_slots = plan.new_slots;
    const promoted = plan.promoted;

    const prev_async, const prev_zone = .{ e.async_mode, e.zone };
    const prev_states, const prev_map, const prev_stack = .{
        e.async_states,
        e.async_slot_map,
        e.async_stack_slots,
    };

    e.async_mode = true;
    e.async_states = states;
    e.async_slot_map = plan.map;
    e.async_stack_slots = &.{};
    defer {
        e.async_mode = prev_async;
        e.zone = prev_zone;
        e.async_states = prev_states;
        e.async_slot_map = prev_map;
        e.async_stack_slots = prev_stack;
    }

    try e.out.print("\nfn jex_init_{d}(af_col: *Collection, frame: Frame) void {{\n", .{id});
    if (init_body.len > 0) {
        try e.put("const af = af_col.data.async_frame.?;\n_ = &af;\nvar flow: Flow = .{};\n_ = &flow;\n");
        if (new_slots > 0) try e.put("const slots = af.slots.ptr; _ = &slots;\n");
    } else try e.put("_ = af_col;\n");
    if (arity > 0) {
        try e.put("var consumed:usize=0; defer frame.releaseExtra(consumed);\n");
    } else {
        try e.put("defer frame.releaseExtra(0);\n");
    }
    e.serial += 1;
    e.zone = e.serial;
    try e.out.print(
        "exit{d}: {{ if(process_exiting or pending!=null) break :exit{d};\n",
        .{ e.zone, e.zone },
    );
    for (init_body) |stmt| try e.emit(stmt);
    try e.put("}\n}\n");

    try emitAsyncChunksAndStep(e, id, slots, states, new_slots, promoted, chunk_size);
    if (id == 0) {
        try e.out.print(
            "\nfn entry() V {{\nreturn AsyncFrame.start({d}, jex_init_0, " ++
                "jex_step_0, .{{ .args = &.{{}} }},);\n}}\n",
            .{new_slots},
        );
    } else if (is(fn_kind, "gen")) {
        try e.out.print(
            "\nfn jex_fn_{d}(frame: Frame) V {{\nreturn GeneratorOps.startSync(" ++
                "{d}, jex_init_{d}, jex_step_{d}, frame,);\n}}\n",
            .{ id, new_slots, id, id },
        );
    } else if (is(fn_kind, "async_gen")) {
        try e.out.print(
            "\nfn jex_fn_{d}(frame: Frame) V {{\nreturn GeneratorOps.startAsync(" ++
                "{d}, jex_init_{d}, jex_step_{d}, frame,);\n}}\n",
            .{ id, new_slots, id, id },
        );
    } else {
        try e.out.print(
            "\nfn jex_fn_{d}(frame: Frame) V {{\nreturn AsyncFrame.start(" ++
                "{d}, jex_init_{d}, jex_step_{d}, frame,);\n}}\n",
            .{ id, new_slots, id, id },
        );
    }
}
