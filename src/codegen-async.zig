// Zig code generation for compiled async function state machines.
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

pub fn emitAsyncStmt(e: anytype, op: S, args: []const Json) WriteError!bool {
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
        try e.put("));\n");
    } else if (is(op, "asyncIterNext")) {
        const it = args[0].integer;
        const elem = args[1].integer;
        try e.out.print("if(af.slots[{d}].collection.iter.?.step())|it_v|{{V.replace(&af.slots[{d}],it_v);af.pc={d};}}else{{V.replace(&af.slots[{d}],V.undef);af.pc={d};}} break :exit{d};\n", .{ it, elem, args[2].integer, it, args[3].integer, e.zone });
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

    try e.out.print("\nfn jex_fn_{d}(frame: Frame) V {{\n", .{id});
    try e.out.print("return AsyncFrame.start({d}, jex_init_{d}, jex_step_{d}, frame);\n}}\n", .{ slots, id, id });
}
