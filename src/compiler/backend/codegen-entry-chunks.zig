// Entry chunk flattening and cold chunked entry emission.
const std = @import("std");
const borrow = @import("codegen-borrow.zig");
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

pub fn flattenTopStmts(
    a: std.mem.Allocator,
    stmts: []const Json,
    out: *std.ArrayList(Json),
) !void {
    for (stmts) |st| {
        if (st == .array and st.array.items.len > 0 and is(tag(st), "block")) {
            try flattenTopStmts(a, st.array.items[1..], out);
        } else {
            try out.append(a, st);
        }
    }
}

pub fn emitChunkedEntry(
    e: anytype,
    flat: []const Json,
    slots: usize,
    a: std.mem.Allocator,
) WriteError!void {
    const saved_unbox = e.unbox_locals;
    const saved_chunk = e.entry_chunk_mode;
    const saved_out = e.out;
    defer {
        e.unbox_locals = saved_unbox;
        e.entry_chunk_mode = saved_chunk;
        e.out = saved_out;
    }

    e.unbox_locals = false;
    e.entry_chunk_mode = true;
    var num_chunks: usize = 0;
    var idx: usize = 0;

    while (idx < flat.len) {
        var cb = std.Io.Writer.Allocating.init(a);
        e.out = &cb.writer;
        const previous = if (e.control)
            try e.beginZone()
        else
            0;
        const limit = @min(idx + 48, flat.len);
        while (idx < limit) : (idx += 1) {
            _ = try borrow.emitStmtList(e, flat[idx .. idx + 1], false);
            if (cb.written().len >= 24576) {
                idx += 1;
                break;
            }
        }
        if (e.control) try e.endZone(previous);
        e.out = saved_out;
        const body = cb.written();
        const uv = std.mem.indexOf(u8, body, "vars[") != null or
            std.mem.indexOf(u8, body, "&vars") != null;
        const uf = !e.control or
            std.mem.indexOf(u8, body, "flow.") != null or
            std.mem.indexOf(u8, body, "&flow") != null;
        const flow_param: S = if (e.control)
            "flow: *Flow, "
        else
            "";
        const disc_vars: S = if (!uv)
            "_ = vars;\n"
        else
            "";
        const disc_flow: S = if (!uf)
            "_ = flow;\n"
        else
            "";
        try e.out.print(
            "\nfn jex_init_chunk_{d}({s}vars: *[{d}]V) void {{\n@branchHint(.cold);\n{s}{s}{s}}}\n",
            .{ num_chunks, flow_param, slots, disc_vars, disc_flow, body },
        );
        num_chunks += 1;
    }

    try e.out.print(
        "\nfn entry() V {{\n@branchHint(.cold);\nvar vars: [{d}]V = @splat(.undef);\n" ++
            "defer for (&vars) |*v| v.drop();\n",
        .{slots},
    );
    if (e.control) {
        try e.put("var flow: Flow = .{}; _ = &flow;\n");
    }
    for (0..num_chunks) |k| {
        const flow_arg: S = if (e.control)
            "&flow, "
        else
            "";
        try e.out.print(
            "@call(.never_inline, jex_init_chunk_{d}, .{{ {s}&vars }});\n",
            .{ k, flow_arg },
        );
        if (e.control) {
            try e.put("if (flow.kind != .normal) return flow.value;\n");
        }
    }
    if (e.control) {
        try e.put("return flow.value;\n}\n");
    } else {
        try e.put("return .undef;\n}\n");
    }
}

pub fn emitProgram(
    init: std.process.Init,
    comptime EmitterT: type,
    comptime rt_gen: type,
    comptime native_fn: type,
    comptime aot_re: type,
) !void {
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
    const has_accessors = if (ir.object.get("hasAccessors")) |v| v.bool else false;
    const class_cap_hints: []const Json = blk: {
        const v = ir.object.get("classCapHints") orelse break :blk &.{};
        if (v == .array) break :blk v.array.items;
        break :blk &.{};
    };

    var emitter = EmitterT{
        .out = &buffer.writer,
        .funcs = funcs,
        .control = ir.object.get("control").?.bool,
        .exceptions = ir.object.get("exceptions").?.bool,
        .has_bigint = features.bigint,
        .has_symbol = features.symbol,
        .has_accessors = has_accessors,
        .has_proxy = features.proxy,
        .native_meta = native_fn.NativeMeta.fromJson(ir),
        .class_cap_hints = class_cap_hints,
    };
    const has_str_extra = features.obj_extra or features.regex or
        aot_re.hasAnyOp(funcs, &.{ "method", "builtin" });
    const class_ops: []const S = &.{
        "class", "classError", "classExpr", "classExprError", "instance", "target", "initialize",
    };
    const has_class = features.obj_extra or features.json or emitter.exceptions or
        aot_re.hasAnyOp(funcs, class_ops);
    try rt_gen.emitRuntime(&buffer.writer, features, emitter.exceptions, has_str_extra, has_class);
    try aot_re.emitFnMeta(&emitter, ir);
    const tls_kw: []const u8 = if (features.mc) "threadlocal " else "";
    const entry_path: S = if (ir.object.get("entryPath")) |ev|
        (if (ev == .string) ev.string else "")
    else
        "";
    try emitter.out.print(
        "\nconst use_arc = {};\nconst report_memory = {};\n" ++
            "const jex_entry_path: []const u8 = \"{f}\";\n" ++
            "{s}var globals: [{d}]?V = @splat(null);\n",
        .{
            is(args[3], "arc"),
            is(args[4], "stats"),
            std.zig.fmtString(entry_path),
            tls_kw,
            ir.object.get("globals").?.integer,
        },
    );
    try aot_re.emitLazyGlobals(&emitter, ir);

    emitter.out = &fn_buf.writer;
    for (funcs, 0..) |n, i| try emitter.function(n, i, a);
    try native_fn.emitHelpers(&buffer.writer, fn_buf.written());
    try buffer.writer.print(
        "{s}var prop_ics: [{d}]PropIC = @splat(.{{}});\n" ++
            "{s}var method_ics: [{d}]MethodIC = @splat(.{{}});\n" ++
            "{s}var lit_shapes: [{d}]u32 = @splat(0);\n",
        .{ tls_kw, emitter.prop_ic_count, tls_kw, emitter.method_ic_count, tls_kw, emitter.lit_shape_count },
    );
    if (emitter.define_ic_count > 0) {
        try buffer.writer.print(
            "{s}var define_ics: [{d}]DefineIC = @splat(.{{}});\n",
            .{ tls_kw, emitter.define_ic_count },
        );
    }

    try aot_re.emitRegexAot(&buffer.writer, ir);
    try buffer.writer.writeAll("\n// @jex-fn-sec:begin\n");
    try buffer.writer.writeAll(fn_buf.written());
    try buffer.writer.writeAll("\n// @jex-fn-sec:end\n");
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = buffer.written() });
}
