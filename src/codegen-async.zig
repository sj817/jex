// Zig code generation for compiled async, sync generator, and async generator state machines.
const std = @import("std");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}
fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn emitGenStmt(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "genYield")) {
        try e.put("{ const yv:V=");
        try e.emit(args[0]);
        try e.out.print("; GeneratorOps.onYield(af_col,yv,{d}); return; }}\n", .{args[1].integer});
    } else if (is(op, "genResume")) {
        const dst = args[0].integer;
        const ret_pc = args[1].integer;
        try e.out.print("if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\n", .{e.zone});
        if (ret_pc >= 0) {
            try e.out.print("if(af.takeResumeReturn())|ret_v|{{V.replace(&af.slots[{d}],ret_v);af.pc={d};break :exit{d};}}\n", .{ dst, ret_pc, e.zone });
        } else {
            try e.put("if(af.takeResumeReturn())|ret_v|{af.finishResolve(ret_v);return;}\n");
        }
        try e.out.print("V.replace(&af.slots[{d}],af.takeResumeVal());\n", .{dst});
    } else if (is(op, "genResumeRaw")) {
        const vs = args[0].integer;
        const ms = args[1].integer;
        try e.out.print("if(af.takeResumeThrow())|ev|{{V.replace(&af.slots[{d}],ev);V.replace(&af.slots[{d}],num(2));}}else if(af.takeResumeReturn())|rv|{{V.replace(&af.slots[{d}],rv);V.replace(&af.slots[{d}],num(1));}}else{{V.replace(&af.slots[{d}],af.takeResumeVal());V.replace(&af.slots[{d}],num(0));}}\n", .{ vs, ms, vs, ms, vs, ms });
    } else if (is(op, "genDelInit")) {
        try e.out.print("V.replace(&af.slots[{d}],GeneratorOps.syncDelegateInit(", .{args[0].integer});
        try e.emit(args[1]);
        try e.out.print(")); if(pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "genDelStep")) {
        const it = args[0].integer;
        const ms = args[1].integer;
        const vs = args[2].integer;
        const rv = args[3].integer;
        try e.out.print("{{ const dm:u8=@intFromFloat(af.slots[{d}].num); const din:V=af.slots[{d}].read(); V.replace(&af.slots[{d}],V.undef); const dres:V=GeneratorOps.syncDelegateStep(af.slots[{d}],dm,din); if(pending!=null){{dres.drop();break :exit{d};}} defer dres.drop(); const ddone:bool=if(dres==.collection and dres.collection.kind==.object)(if(dres.collection.lookup(\"done\"))|d| d.truthy() else false) else false; const dval:V=if(dres==.collection and dres.collection.kind==.object)(if(dres.collection.lookup(\"value\"))|v| v.read() else .undef) else .undef; V.replace(&af.slots[{d}],dval); if(ddone){{V.replace(&af.slots[{d}],V.undef);af.pc={d};}}else{{af.pc={d};}} break :exit{d}; }}\n", .{ ms, vs, vs, it, e.zone, rv, it, args[5].integer, args[4].integer, e.zone });
    } else if (is(op, "asyncForAwaitInit")) {
        try e.out.print("V.replace(&af.slots[{d}],AsyncIterOps.init(", .{args[0].integer});
        try e.emit(args[1]);
        try e.out.print(")); if(pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncForAwaitNext")) {
        const it = args[0].integer;
        try e.out.print("{{ const am:u8=@intFromFloat(V.number(", .{});
        try e.emit(args[1]);
        try e.put(")); const aarg:V=");
        try e.emit(args[2]);
        try e.out.print("; const next_p:V=AsyncIterOps.callMethod(af.slots[{d}],am,aarg); af.pc={d}; PromiseBuiltin.awaitValue(af_col,next_p); return; }}\n", .{ it, args[3].integer });
    } else if (is(op, "asyncForAwaitStep")) {
        const elem = args[0].integer;
        try e.out.print("if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\n", .{e.zone});
        try e.out.print("{{ const stv:V=af.takeResumeVal(); defer stv.drop(); if(stv!=.collection or stv.collection.kind!=.object){{pending=Flow.makeNamedError(\"TypeError\",str(\"Iterator result is not an object\"));break :exit{d};}} const is_d:bool=if(stv.collection.lookup(\"done\"))|d| d.truthy() else false; const val_v:V=if(stv.collection.lookup(\"value\"))|v| v.read() else .undef; V.replace(&af.slots[{d}],val_v); af.pc=if(is_d) {d} else {d}; break :exit{d}; }}\n", .{ e.zone, elem, args[2].integer, args[1].integer, e.zone });
    } else return false;
    return true;
}

pub fn emitAsyncStmt(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (try emitGenStmt(e, op, args)) return true;
    if (is(op, "asyncResume")) {
        try e.out.print("if(af.takeResumeThrow())|err_v|{{pending=err_v;break :exit{d};}}\n", .{e.zone});
        try e.out.print("V.replace(&af.slots[{d}],af.takeResumeVal());\n", .{args[0].integer});
    } else if (is(op, "asyncAwait")) {
        try e.put("{ const awaited_v:V=");
        try e.emit(args[0]);
        try e.out.print("; af.pc={d}; PromiseBuiltin.awaitValue(af_col,awaited_v); return; }}\n", .{args[1].integer});
    } else if (is(op, "asyncGoto")) {
        try e.out.print("af.pc={d}; break :exit{d};\n", .{ args[0].integer, e.zone });
    } else if (is(op, "asyncBranch")) {
        try e.put("{ const cond_b:bool=V.truth(");
        try e.emit(args[0]);
        try e.put(");");
        for (args[3..]) |slot| try e.out.print(" V.replace(&af.slots[{d}],V.undef);", .{slot.integer});
        try e.out.print(" af.pc=if(cond_b) {d} else {d}; break :exit{d}; }}\n", .{ args[1].integer, args[2].integer, e.zone });
    } else if (is(op, "asyncReturn")) {
        try e.put("{ const ret_v:V=");
        try e.emit(args[0]);
        try e.put("; af.finishResolve(ret_v); return; }\n");
    } else if (is(op, "asyncThrow")) {
        try e.put("pending=");
        try e.emit(args[0]);
        try e.out.print("; break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncClear")) {
        for (args) |slot| try e.out.print("V.replace(&af.slots[{d}],V.undef);\n", .{slot.integer});
    } else if (is(op, "asyncIterInit")) {
        try e.out.print("V.replace(&af.slots[{d}],Collection.makeForOf(", .{args[0].integer});
        try e.emit(args[1]);
        try e.out.print(")); if(pending!=null) break :exit{d};\n", .{e.zone});
    } else if (is(op, "asyncIterNext")) {
        const it = args[0].integer;
        const elem = args[1].integer;
        try e.out.print("if(GeneratorOps.iterNextStep(af.slots[{d}]))|it_v|{{V.replace(&af.slots[{d}],it_v);af.pc={d};}}else if(pending!=null){{break :exit{d};}}else{{V.replace(&af.slots[{d}],V.undef);af.pc={d};}} break :exit{d};\n", .{ it, elem, args[2].integer, e.zone, it, args[3].integer, e.zone });
    } else if (is(op, "asyncFinDispatch")) {
        const ks = args[0].integer;
        try e.out.print("{{ const fk:i64=@intFromFloat(af.slots[{d}].num); V.replace(&af.slots[{d}],V.undef); af.pc=switch(fk){{ 0=>{d}, 1=>{d}, 2=>{d}", .{ ks, ks, args[1].integer, args[2].integer, args[3].integer });
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 2) {
            try e.out.print(", {d}=>{d}", .{ args[idx].integer, args[idx + 1].integer });
        }
        try e.out.print(", else=>unreachable }}; break :exit{d}; }}\n", .{e.zone});
    } else return false;
    return true;
}

pub fn emitAsyncFunction(e: anytype, n: Json, id: usize) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots = at(n, 1).integer;
    const init_body = at(n, 2).array.items;
    const states = at(n, 3).array.items;
    const fn_kind: S = if (n.array.items.len >= 5) at(n, 4).string else "async";

    const prev_async = e.async_mode;
    const prev_zone = e.zone;
    e.async_mode = true;
    defer {
        e.async_mode = prev_async;
        e.zone = prev_zone;
    }

    try e.out.print("\nfn jex_init_{d}(af_col: *Collection, frame: Frame) void {{\n", .{id});
    if (init_body.len > 0) try e.put("const af = af_col.async_frame.?;\n") else try e.put("_ = af_col;\n");
    if (arity > 0) try e.put("var consumed:usize=0; defer frame.releaseExtra(consumed);\n") else try e.put("defer frame.releaseExtra(0);\n");
    e.serial += 1;
    e.zone = e.serial;
    try e.out.print("exit{d}: {{ if(pending!=null) break :exit{d};\n", .{ e.zone, e.zone });
    for (init_body) |stmt| try e.emit(stmt);
    try e.put("}\n}\n");

    try e.out.print("\nfn jex_step_{d}(af_col: *Collection) void {{\n", .{id});
    if (e.exceptions) try e.out.print("CallStack.push({d}); defer CallStack.pop();\n", .{id});
    try e.put("const af = af_col.async_frame.?;\nwhile(true){\nconst cur = af.pc;\nswitch(cur){\n");
    for (states, 0..) |st, si| {
        e.serial += 1;
        e.zone = e.serial;
        try e.out.print("{d} => exit{d}: {{ if(pending!=null) break :exit{d};\n", .{ si, e.zone, e.zone });
        for (at(st, 2).array.items) |stmt| try e.emit(stmt);
        try e.put("},\n");
    }
    try e.put("else => unreachable,\n}\nif(pending!=null){\nconst err_v = Flow.caught();\nswitch(cur){\n");
    for (states, 0..) |st, si| {
        const hpc = at(st, 0).integer;
        if (hpc >= 0) {
            const eslot = at(st, 1).integer;
            try e.out.print("{d} => {{ ", .{si});
            if (eslot >= 0) try e.out.print("V.replace(&af.slots[{d}],err_v);", .{eslot}) else try e.put("err_v.drop();");
            try e.out.print(" af.pc={d}; continue; }},\n", .{hpc});
        }
    }
    try e.put("else => { af.finishReject(err_v); return; },\n}\n}\n}\n}\n");

    if (id == 0) {
        try e.out.print("\nfn entry() V {{\nreturn AsyncFrame.start({d}, jex_init_0, jex_step_0, .{{ .args = &.{{}} }});\n}}\n", .{slots});
    } else if (is(fn_kind, "gen")) {
        try e.out.print("\nfn jex_fn_{d}(frame: Frame) V {{\nreturn GeneratorOps.startSync({d}, jex_init_{d}, jex_step_{d}, frame);\n}}\n", .{ id, slots, id, id });
    } else if (is(fn_kind, "async_gen")) {
        try e.out.print("\nfn jex_fn_{d}(frame: Frame) V {{\nreturn GeneratorOps.startAsync({d}, jex_init_{d}, jex_step_{d}, frame);\n}}\n", .{ id, slots, id, id });
    } else {
        try e.out.print("\nfn jex_fn_{d}(frame: Frame) V {{\nreturn AsyncFrame.start({d}, jex_init_{d}, jex_step_{d}, frame);\n}}\n", .{ id, slots, id, id });
    }
}
