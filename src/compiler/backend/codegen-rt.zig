const rt_embed = @import("rt_embed");
const std = @import("std");
const rt_stubs = @import("codegen-rt-stubs.zig");
const rt_table = @import("codegen-rt-table.zig");
const Json = std.json.Value;
const WriteError = std.Io.Writer.Error;

pub const Features = struct {
    lang_ops: bool = false,
    array_extra: bool = false,
    weak: bool = false,
    obj_extra: bool = false,
    obj_core: bool = false,
    number_fmt: bool = false,
    iter_helpers: bool = false,
    disposable: bool = false,
    bigint: bool = false,
    symbol: bool = false,
    v8: bool = false,
    json: bool = false,
    date: bool = false,
    regex: bool = false,
    async_rt: bool = false,
    gen_rt: bool = false,
    promise_comb: bool = false,
    timers_obj: bool = false,
    perf_extra: bool = false,
    binary: bool = false,
    fs_os: bool = false,
    node_path: bool = false,
    node_os: bool = false,
    fs_core: bool = false,
    fs_async: bool = false,
    url: bool = false,
    events: bool = false,
    crypto: bool = false,
    crypto_asym: bool = false,
    zlib: bool = false,
    child_proc: bool = false,
    http_web: bool = false,
    fetch: bool = false,
    http_node: bool = false,
    net: bool = false,
    streams: bool = false,
    tls: bool = false,
    ws: bool = false,
    mc: bool = false,
    test_rt: bool = false,
    als_diag: bool = false,
    util_web: bool = false,
    constants: bool = false,
    mod_builtin: bool = false,
    proc_base: bool = false,
    proc_more: bool = false,
    intl: bool = false,
    sqlite: bool = false,
    brotli: bool = false,
    mbedtls: bool = false,
    http2: bool = false,
    proxy: bool = false,
    cp_ipc: bool = false,
    process_binding: bool = false,
    napi: bool = false,
    ffi: bool = false,
    stack_api: bool = false,
    strict_acyclic: bool = false,

    pub fn fromJson(ir: Json) Features {
        var f = Features{};
        const obj = if (ir.object.get("features")) |fv| fv.object else return f;
        inline for (@typeInfo(Features).@"struct".fields) |field| {
            if (obj.get(field.name)) |val| @field(f, field.name) = val.bool;
        }

        return f;
    }
};

fn hasNodeExtra(f: Features) bool {
    return f.binary or f.zlib or f.v8 or f.child_proc or (f.async_rt and f.timers_obj) or
        f.perf_extra or f.events or f.streams or f.net or f.http_web or f.http_node or
        f.util_web or f.crypto or f.crypto_asym or f.als_diag or f.ws or f.constants or
        f.mc or f.tls or f.test_rt or f.mod_builtin or f.fs_core;
}

fn hasNodeDispatch39(f: Features) bool {
    return f.fs_core or f.proc_more or f.process_binding or f.napi or f.ffi or f.util_web or
        (f.async_rt and f.perf_extra) or f.http_node or f.net or f.mc or f.crypto or
        f.crypto_asym or (f.tls and f.mbedtls) or f.http2 or f.test_rt or f.cp_ipc or
        f.intl or f.sqlite or f.brotli or f.mod_builtin or f.stack_api;
}

fn hasProcessBuiltin(f: Features) bool {
    return f.proc_base or f.proc_more or f.bigint or f.node_os or f.child_proc or f.cp_ipc or
        f.net or f.mod_builtin or f.util_web or f.mc or f.perf_extra;
}

fn hasFullNodeDispatch(f: Features) bool {
    return f.proc_base or f.bigint or f.url or f.node_os or f.fs_core or f.fs_async or hasNodeExtra(f) or
        f.proc_more or f.intl or f.sqlite or f.brotli or f.mbedtls or f.http2 or f.cp_ipc or
        f.process_binding or f.napi or f.ffi or f.stack_api;
}

fn hasOnlyNodePath(f: Features) bool {
    return f.fs_os and f.node_path and !hasFullNodeDispatch(f);
}

fn isMinimalCore(f: Features, has_stack: bool, has_str_extra: bool, has_class: bool) bool {
    if (has_stack or has_str_extra or has_class) return false;
    inline for (@typeInfo(Features).@"struct".fields) |field| {
        if (@field(f, field.name)) return false;
    }

    return true;
}

fn writeCompactSlice(out: *std.Io.Writer, slice: []const u8) WriteError!void {
    var it = std.mem.splitScalar(u8, slice, '\n');
    var has_pending_nl = false;
    var can_fold_close = false;
    while (it.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const lead = std.mem.trimStart(u8, line, " \t");
        if (lead.len == 0) continue;
        const is_line_lit = std.mem.startsWith(u8, lead, "\\\\");
        const is_doc = std.mem.startsWith(u8, lead, "///") or std.mem.startsWith(u8, lead, "//!");
        if (!is_doc and std.mem.startsWith(u8, lead, "//")) continue;
        const trimmed = if (is_line_lit) lead else std.mem.trimEnd(u8, lead, " \t");
        const is_close = !is_line_lit and !is_doc and
            (std.mem.eql(u8, trimmed, "}") or std.mem.eql(u8, trimmed, "};"));
        if (is_close and can_fold_close) {
            try out.writeAll(" ");
            try out.writeAll(trimmed);
            has_pending_nl = true;
            can_fold_close = true;
            continue;
        }
        if (has_pending_nl) try out.writeAll("\n");
        try out.writeAll(if (is_line_lit or is_doc) trimmed else line);
        has_pending_nl = true;
        can_fold_close = !is_line_lit and !is_doc and std.mem.indexOf(u8, line, "//") == null;
    }
    if (has_pending_nl) try out.writeAll("\n");
}

pub fn emitFragment(out: *std.Io.Writer, raw: []const u8) WriteError!void {
    const begin = std.mem.indexOf(u8, raw, "// @jex-zls:begin") orelse return writeCompactSlice(out, raw);
    const end_marker = std.mem.indexOfPos(u8, raw, begin, "// @jex-zls:end") orelse return writeCompactSlice(out, raw);
    var after = end_marker + "// @jex-zls:end".len;
    if (after < raw.len and raw[after] == 10) after += 1;
    try writeCompactSlice(out, raw[0..begin]);
    try writeCompactSlice(out, raw[after..]);
}

fn emitRuntimeTail(
    out: *std.Io.Writer,
    f: Features,
    has_stack: bool,
    has_str_extra: bool,
    has_class: bool,
) WriteError!void {
    const minimal_core = isMinimalCore(f, has_stack, has_str_extra, has_class);
    if (minimal_core) {
        try emitFragment(out, rt_table.builtins_min_stub);
    } else {
        try emitFragment(out, rt_embed.read("builtins/builtins.zig"));
        try emitFragment(out, rt_embed.read("builtins/builtins-dispatch.zig"));
        try emitFragment(out, rt_embed.read("builtins/builtins-math.zig"));
        try emitFragment(out, rt_embed.read("builtins/builtins-math-call.zig"));
        try emitFragment(out, rt_embed.read("builtins/builtins-str.zig"));
    }
    try emitFragment(out, rt_embed.read("builtins/number.zig"));
    try emitFragment(out, rt_embed.read("builtins/number-conv.zig"));
    if (has_str_extra) {
        try emitFragment(out, rt_embed.read("builtins/string-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/string-extra-fast.zig"));
        try emitFragment(out, rt_embed.read("builtins/string-case-pad.zig"));
        try emitFragment(out, rt_embed.read("builtins/string-split-search.zig"));
    } else {
        try out.writeAll("const StringExtra = struct {}; ");
    }
    if (f.array_extra) {
        try emitFragment(out, rt_embed.read("collections/array-extra.zig"));
    } else {
        try out.writeAll(rt_stubs.array_extra_stub);
    }
    if (minimal_core) {
        try emitFragment(out, rt_table.collections_min_stub);
    } else {
        try emitFragment(out, rt_embed.read("collections/collections.zig"));
        try emitFragment(out, rt_embed.read("collections/map-set-helpers.zig"));
        try emitFragment(out, rt_embed.read("objects/scoped-arena.zig"));
    }

    if (minimal_core) try out.writeAll(rt_table.objects_min_stub) else {
        try emitFragment(out, rt_embed.read("objects/objects-enum.zig"));
        try emitFragment(out, rt_embed.read("objects/objects-enum-assign.zig"));
        try emitFragment(out, rt_embed.read("objects/objects.zig"));
        try emitFragment(out, rt_embed.read("builtins/string-methods-thunk.zig"));
    }

    if (hasProcessBuiltin(f)) {
        try emitFragment(out, rt_embed.read("builtins/process.zig"));
    } else {
        try out.writeAll(rt_stubs.process_builtin_stub);
    }

    if (f.proc_more) {
        try emitFragment(out, rt_embed.read("builtins/process-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-stdin.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-more.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-extra39.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-sys39.zig"));
    } else {
        try out.writeAll(rt_stubs.process_more_stub);
    }

    try rt_table.emitOptionalModules(out, f);
    if (hasNodeDispatch39(f)) {
        try emitFragment(out, rt_embed.read("node/node-dispatch-39.zig"));
    } else {
        try out.writeAll(rt_stubs.node_dispatch_39_stub);
    }

    if (hasNodeExtra(f)) {
        try emitFragment(out, rt_embed.read("node/node-dispatch-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-dispatch-extra-gc.zig"));
        try emitFragment(out, rt_embed.read("node/node-dispatch-extra-calls.zig"));
        try emitFragment(out, rt_embed.read("node/node-dispatch-extra-web.zig"));
    } else {
        try out.writeAll(rt_stubs.node_dispatch_extra_stub);
    }

    if (hasFullNodeDispatch(f)) {
        try emitFragment(out, rt_embed.read("node/node-dispatch.zig"));
        try emitFragment(out, rt_embed.read("node/node-dispatch-core.zig"));
        try emitFragment(out, rt_embed.read("node/node-dispatch-web.zig"));
    } else if (hasOnlyNodePath(f)) {
        try out.writeAll(rt_table.node_path_dispatch_stub);
    } else {
        try out.writeAll(rt_stubs.node_dispatch_stub);
    }
}

pub fn emitRuntime(
    out: *std.Io.Writer,
    raw_f: Features,
    has_stack: bool,
    has_str_extra: bool,
    has_class: bool,
) WriteError!void {
    var f = raw_f;
    if (f.http_node or f.mc or f.als_diag or f.ws or f.util_web) f.events = true;
    try emitFragment(out, rt_embed.read("core/runtime.zig"));
    try emitFragment(out, rt_embed.read("core/rt-flow.zig"));
    try emitFragment(out, rt_embed.read("core/rt-string.zig"));
    try emitFragment(out, rt_embed.read("core/rt-string-ext.zig"));
    try emitFragment(out, rt_embed.read("core/rt-string-utf8.zig"));
    try emitFragment(out, rt_embed.read("core/rt-lifecycle.zig"));
    try out.writeAll("const ValueNanbox = struct {\n");
    const nb = rt_embed.read("core/value-nanbox.zig");
    const nb_b = std.mem.indexOf(u8, nb, "// @jex-rt:begin") orelse unreachable;
    const nb_e = std.mem.indexOfPos(u8, nb, nb_b, "// @jex-rt:end") orelse unreachable;
    try writeCompactSlice(out, nb[nb_b + "// @jex-rt:begin".len .. nb_e]);
    try out.writeAll("};\n");
    if (has_stack) {
        try emitFragment(out, rt_embed.read("core/error-stack.zig"));
    } else {
        try emitFragment(out, rt_stubs.call_stack_stub);
    }
    try out.writeAll("\nconst feat = struct {");
    inline for (@typeInfo(Features).@"struct".fields) |field| {
        try out.print(" const {s} = {};", .{ field.name, @field(f, field.name) });
    }
    try out.writeAll(" };\n");
    const helpers_src = if (hasFullNodeDispatch(f))
        rt_embed.read("core/rt-helpers.zig")
    else
        rt_stubs.rt_helpers_stub;
    try emitFragment(out, helpers_src);
    try emitFragment(out, rt_embed.read("core/ops.zig"));
    try emitFragment(out, rt_embed.read("core/ops-pred.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-index.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-pool.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape-ic.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape-method-ic.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape-ic-ops.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape-ic-method.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape.zig"));
    try emitFragment(out, rt_embed.read("objects/prop-shape-extras.zig"));
    try emitFragment(out, rt_embed.read("objects/container.zig"));
    try emitFragment(out, rt_embed.read("objects/container-ic-fast.zig"));
    try emitFragment(out, rt_embed.read("objects/container-builders.zig"));
    try emitFragment(out, rt_embed.read("objects/container-set.zig"));
    try emitFragment(out, rt_embed.read("objects/container-cycle.zig"));
    if (!isMinimalCore(f, has_stack, has_str_extra, has_class)) {
        try emitFragment(out, rt_embed.read("objects/cycle-gc.zig"));
        try emitFragment(out, rt_embed.read("objects/cycle-gc-sweep.zig"));
        try emitFragment(out, rt_embed.read("objects/mega-ic.zig"));
        try emitFragment(out, rt_embed.read("objects/proto-slack-ic.zig"));
    } else {
        try out.writeAll(rt_stubs.minimal_core_gc_ic_stub);
    }

    try emitFragment(out, rt_embed.read("objects/cycle-diag.zig"));
    try emitFragment(out, rt_embed.read("objects/define-ic.zig"));
    try emitFragment(out, rt_embed.read("objects/container-ops.zig"));
    try emitFragment(out, rt_embed.read("collections/iter-pack.zig"));
    try emitFragment(out, rt_embed.read("collections/iter-proxy.zig"));
    if (has_class) {
        try emitFragment(out, rt_embed.read("objects/class.zig"));
        try emitFragment(out, rt_embed.read("objects/class-invoke.zig"));
        try emitFragment(out, rt_embed.read("objects/class-array.zig"));
        try emitFragment(out, rt_embed.read("objects/class-cache.zig"));
    } else {
        try emitFragment(out, rt_table.class_stub);
    }
    try emitFragment(out, rt_embed.read("objects/fn-props.zig"));
    try emitFragment(out, rt_embed.read("objects/fn-props-meta.zig"));
    try emitFragment(out, rt_embed.read("objects/fn-owner-detach.zig"));
    try emitFragment(out, rt_embed.read("objects/fn-proto-lookup.zig"));
    if (f.lang_ops) {
        try emitFragment(out, rt_embed.read("core/lang-ops.zig"));
        try emitFragment(out, rt_embed.read("core/lang-priv-error.zig"));
    } else {
        try out.writeAll(rt_stubs.lang_ops_stub);
    }
    try emitRuntimeTail(out, f, has_stack, has_str_extra, has_class);
}
