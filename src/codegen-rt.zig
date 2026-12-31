const std = @import("std");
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
    stack_api: bool = false,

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
    return f.binary or f.zlib or f.v8 or f.child_proc or (f.async_rt and f.timers_obj) or f.perf_extra or f.events or f.streams or f.net or
        f.http_web or f.http_node or f.util_web or f.crypto or f.crypto_asym or f.als_diag or
        f.ws or f.constants or f.mc or f.tls or f.test_rt or f.mod_builtin or f.fs_core;
}

fn hasNodeDispatch39(f: Features) bool {
    return f.fs_core or f.proc_more or f.process_binding or f.napi or f.util_web or (f.async_rt and f.perf_extra) or
        f.http_node or f.net or f.mc or f.crypto or f.crypto_asym or (f.tls and f.mbedtls) or f.http2 or
        f.test_rt or f.cp_ipc or f.intl or f.sqlite or f.brotli or f.mod_builtin or f.stack_api;
}

fn hasProcessBuiltin(f: Features) bool {
    return f.proc_base or f.proc_more or f.bigint or f.node_os or f.child_proc or f.cp_ipc or
        f.net or f.mod_builtin or f.util_web or f.mc or f.perf_extra;
}

fn hasFullNodeDispatch(f: Features) bool {
    return f.proc_base or f.bigint or f.url or f.node_os or f.fs_core or f.fs_async or hasNodeExtra(f) or
        f.proc_more or f.intl or f.sqlite or f.brotli or f.mbedtls or f.http2 or f.cp_ipc or
        f.process_binding or f.napi or f.stack_api;
}

fn hasOnlyNodePath(f: Features) bool {
    return f.fs_os and f.node_path and !hasFullNodeDispatch(f);
}

const rt_helpers_stub =
    "const RtHelpers = struct { " ++
    "fn makeStr(s: []const u8) V { return String.copy(s); } " ++
    "fn cloneClosure(code: *const fn (Frame) V, arity: usize, env_slice: []const V, kind: Callable.FnKind) V { const vals = allocator.alloc(V, env_slice.len) catch @panic(\"out of memory\"); defer allocator.free(vals); for (env_slice, 0..) |v, i| vals[i] = v.read(); return Callable.makeKind(code, arity, 0, vals, kind); } " ++
    "fn selfClosure(code: *const fn (Frame) V, arity: usize, self_env: ?*Collection, env_slice: []const V, kind: Callable.FnKind) V { return if (self_env) |e| .{ .callable = .{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = 0, .env = e.read().collection, .fn_kind = kind } } else cloneClosure(code, arity, env_slice, kind); } " ++
    "fn bindClosure(code: *const fn (Frame) V, arity: usize, env_v: V, kind: Callable.FnKind) V { return .{ .callable = .{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = 0, .env = env_v.collection, .fn_kind = kind } }; } " ++
    "fn hasPendingCalls() bool { return false; } fn drainPendingCalls() bool { return false; } fn cleanupPendingCalls() void {} };\n";

fn isMinimalCore(f: Features, has_stack: bool, has_str_extra: bool, has_class: bool) bool {
    if (has_stack or has_str_extra or has_class) return false;
    inline for (@typeInfo(Features).@"struct".fields) |field| {
        if (@field(f, field.name)) return false;
    }
    return true;
}

const builtins_min_stub =
    "const Builtins = struct { " ++
    "const eq = std.mem.eql; const nan = std.math.nan(f64); const inf = std.math.inf(f64); " ++
    "fn arg(args: []const V, i: usize) V { return if (i < args.len) args[i] else .undef; } " ++
    "fn release(args: []const V) void { for (args) |v| v.drop(); } " ++
    "fn size(n: usize) V { return num(@floatFromInt(n)); } " ++
    "fn asText(v: V, buf: *[64]u8) []const u8 { if (v == .num and v.num == 0) return \"0\"; return v.text(buf); } " ++
    "fn integer(v: V) f64 { const n = v.numeric(); return if (std.math.isNan(n)) 0 else @trunc(n); } " ++
    "fn position(v: V, len: usize, fallback: usize, relative: bool) usize { if (v == .undef) return fallback; const limit: f64 = @floatFromInt(len); var n = integer(v); if (relative and n < 0) n += limit; if (n <= 0) return 0; if (n >= limit) return len; return @intFromFloat(n); } " ++
    "fn at(v: V, len: usize) ?usize { const n = integer(v); const limit: f64 = @floatFromInt(len); if (n < -limit or n >= limit) return null; return @intFromFloat(if (n < 0) n + limit else n); } " ++
    "fn isAscii(bytes: []const u8) bool { var i: usize = 0; while (i + 8 <= bytes.len) : (i += 8) if ((std.mem.readInt(u64, bytes[i..][0..8], .little) & 0x8080808080808080) != 0) return false; while (i < bytes.len) : (i += 1) if (bytes[i] >= 0x80) return false; return true; } " ++
    "fn units(bytes: []const u8) []u16 { return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail(\"invalid UTF-8\"); } " ++
    "fn fromUnits(u: []const u16) V { if (u.len == 0) return str(\"\"); if (u.len == 1 and u[0] < 128) return str(ascii_chars[u[0]..][0..1]); return String.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, u) catch fail(\"isolated UTF-16 surrogate\")); } " ++
    "fn failMethod() noreturn { fail(\"method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance\"); } " ++
    "fn array(comptime _: []const u8, base: V, _: *Collection, args: []const V) V { base.drop(); release(args); unreachable; } " ++
    "fn stringProperty(s_val: String, key: []const u8) V { const bytes = s_val.bytes; if (eq(u8, key, \"length\")) return size(if (String.isAscii(s_val)) bytes.len else std.unicode.calcUtf16LeLen(bytes) catch fail(\"invalid UTF-8\")); if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef; for (key) |c| if (c < '0' or c > '9') return .undef; const i = std.fmt.parseInt(usize, key, 10) catch return .undef; if (String.isAscii(s_val)) return if (i < bytes.len) str(ascii_chars[bytes[i]..][0..1]) else .undef; const u = units(bytes); defer allocator.free(u); return if (i < u.len) fromUnits(u[i..][0..1]) else .undef; } " ++
    "fn method(comptime _: []const u8, base: V, args: []const V) V { base.drop(); release(args); unreachable; } };\n";

const collections_min_stub =
    "const IterMode = enum { keys, values, entries }; " ++
    "const MapTable = struct { const Entry = struct { active: bool, key: V, value: V }; entries: std.ArrayList(Entry) = .empty, count: usize = 0, iterators: usize = 0, fn clone(_: *MapTable) *MapTable { unreachable; } fn compact(_: *MapTable) void {} fn deinit(self: *MapTable) void { self.entries.deinit(allocator); allocator.destroy(self); } }; " ++
    "const IterState = struct { target: ?*Collection = null, mode: IterMode = .values, regex: ?*RegexObject = null, input_v: V = .undef, input_u16: []u16 = &.{}, str_v: V = .undef, cursor: usize = 0, done: bool = false, fn finish(self: *IterState) void { if (self.done) return; self.done = true; if (self.str_v != .undef) { self.str_v.drop(); self.str_v = .undef; } if (self.target) |t| { self.target = null; t.drop(); } } fn deinit(self: *IterState) void { self.finish(); allocator.destroy(self); } }; " ++
    "const Collections = struct { fn getProperty(_: *Collection, _: []const u8) ?V { return null; } };\n";
const objects_min_stub =
    "const Objects = struct { " ++
    "const eq = std.mem.eql; const IndexPair = struct { index: u32, pos: usize }; " ++
    "var proto_sentinels: [12]?*Collection = .{null} ** 12; " ++
    "fn protoSentinel(comptime idx: usize, args: []const V) V { defer Builtins.release(args); if (proto_sentinels[idx] == null) proto_sentinels[idx] = Collection.make(false, &.{}).collection; return (V{ .collection = proto_sentinels[idx].? }).read(); } " ++
    "fn cleanup() void { for (&proto_sentinels) |*slot| if (slot.*) |c| { slot.* = null; c.drop(); }; } " ++
    "fn arrayIndex(key: []const u8) ?u32 { if (key.len == 0 or key.len > 10) return null; if (key.len > 1 and key[0] == '0') return null; for (key) |c| if (c < '0' or c > '9') return null; const n = std.fmt.parseInt(u64, key, 10) catch return null; return if (n < 0xFFFFFFFF) @intCast(n) else null; } " ++
    "fn keyString(v: V) V { if (v == .str) return v.read(); var buf: [64]u8 = undefined; return String.adopt(allocator.dupe(u8, Collection.property(v, &buf)) catch @panic(\"out of memory\")); } " ++
    "fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool { return a.index < b.index; } " ++
    "fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V { const items = c.items; var seen: std.ArrayList([]const u8) = .empty; defer seen.deinit(allocator); var nc: usize = 0; var i: usize = 0; while (i < items.len) : (i += 2) { if (items[i] != .str) continue; const kn = LangOps.ownKeyName(items[i].str.bytes) orelse continue; if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kn)) continue; var dup = false; for (seen.items) |prev| if (eq(u8, prev, kn)) { dup = true; break; }; if (dup) continue; seen.append(allocator, kn) catch @panic(\"out of memory\"); if (arrayIndex(kn) != null) nc += 1; } const out_k = allocator.alloc(V, seen.items.len) catch @panic(\"out of memory\"); if (nc == 0) { for (seen.items, 0..) |kn, k| out_k[k] = RtHelpers.makeStr(kn); return out_k; } const idxs = allocator.alloc(IndexPair, nc) catch @panic(\"out of memory\"); defer allocator.free(idxs); var ni: usize = 0; var si: usize = nc; for (seen.items, 0..) |kn, p| { if (arrayIndex(kn)) |idx| { idxs[ni] = .{ .index = idx, .pos = p }; ni += 1; } else { out_k[si] = RtHelpers.makeStr(kn); si += 1; } } std.mem.sort(IndexPair, idxs, {}, lessIndex); for (idxs, 0..) |ip, k| out_k[k] = RtHelpers.makeStr(seen.items[ip.pos]); return out_k; } };\n";

const node_path_dispatch_stub =
    "const NodeDispatch = struct { " ++
    "fn callPathMode(comptime suffix: []const u8, comptime win: bool, args: []const V) ?V { " ++
    "if (comptime std.mem.eql(u8, suffix, \"sep\")) { Builtins.release(args); return NodePath.sepStr(win); } " ++
    "if (comptime std.mem.eql(u8, suffix, \"delimiter\")) { Builtins.release(args); return NodePath.delimStr(win); } " ++
    "if (comptime std.mem.eql(u8, suffix, \"isAbsolute\")) return NodePath.isAbsolute(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"normalize\")) return NodePath.normalize(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"join\")) return NodePath.join(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"resolve\")) return NodePath.resolve(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"dirname\")) return NodePath.dirname(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"basename\")) return NodePath.basename(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"extname\")) return NodePath.extname(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"parse\")) return NodePath.parse(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"format\")) return NodePath.format(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"relative\")) return NodePath.relative(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"toNamespacedPath\")) return NodePath.toNamespacedPath(args, win); " ++
    "if (comptime std.mem.eql(u8, suffix, \"matchesGlob\")) return NodePath.matchesGlob(args, win); " ++
    "return null; } " ++
    "fn call(comptime name: []const u8, args: []const V) ?V { " ++
    "if (comptime std.mem.startsWith(u8, name, \"path_\")) return callPathMode(name[5..], NodePath.native_win, args); " ++
    "if (comptime std.mem.startsWith(u8, name, \"posix_\")) return callPathMode(name[6..], false, args); " ++
    "if (comptime std.mem.startsWith(u8, name, \"win32_\")) return callPathMode(name[6..], true, args); " ++
    "return null; } " ++
    "fn readExtended(_: *Collection) ?V { return null; } fn dropExtended(_: *Collection) void { unreachable; } " ++
    "fn getExtendedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reachesExtended(_: *Collection, _: *Collection) bool { return false; } " ++
    "fn extendedMethod(comptime _: []const u8, _: V, _: []const V) V { unreachable; } };\n";

const class_stub =
    "const Class = struct { " ++
    "const Kind = enum { ctor, method, static_method, getter, setter, static_getter, static_setter, fields, statics }; " ++
    "const Method = struct { kind: Kind, name: []const u8, code: *const fn (Frame) V }; " ++
    "parent: ?usize = null, builtin_error: ?[]const u8 = null, methods: []const Method = &.{}, inst_shape: u32 = 0, cls_shape: u32 = 0, has_accessors: bool = false, " ++
    "var table: [1]Class = @splat(.{}); var proto_epoch: u32 = 1; fn bumpProtoEpoch() void {} " ++
    "fn find(_: usize, _: Kind, _: []const u8) ?Method { return null; } " ++
    "fn findMethod(_: usize, _: bool, _: []const u8) ?Method { return null; } " ++
    "fn call(_: []const u8, _: usize, base: V, args: []const V) V { base.drop(); Builtins.release(args); return .undef; } " ++
    "fn instance(v: V, c: V) V { v.drop(); c.drop(); return boolean(false); } " ++
    "fn findAccessor(_: usize, _: bool, _: bool, _: []const u8) ?Method { return null; } " ++
    "fn hasDynProps(_: usize) bool { return false; } fn canCacheSet(_: usize) bool { return false; } " ++
    "fn lookupSymbol(_: *Collection, _: u64, _: V) ?V { return null; } " ++
    "fn lookupDynProp(_: *Collection, _: []const u8, _: V) ?V { return null; } };\n";

pub fn emitRuntime(out: *std.Io.Writer, raw_f: Features, has_stack: bool, has_str_extra: bool, has_class: bool) WriteError!void {
    var f = raw_f;
    if (f.http_node or f.mc or f.als_diag or f.ws or f.util_web) f.events = true;
    try out.writeAll(@embedFile("runtime.zig"));
    if (has_stack) try out.writeAll(@embedFile("error-stack.zig")) else try out.writeAll("const CallStack = struct { fn push(_: usize) void {} fn pop() void {} fn attach(_: *Collection) void {} fn cleanup() void {} fn captureStackTrace(_: []const V) V { unreachable; } fn getLimit(_: []const V) V { unreachable; } fn setLimit(_: []const V) V { unreachable; } fn getPrepareStackTrace(_: []const V) V { unreachable; } fn setPrepareStackTrace(_: []const V) V { unreachable; } fn getCallSites(_: []const V) V { unreachable; } };\n");
    try out.writeAll("\nconst feat = struct {");
    inline for (@typeInfo(Features).@"struct".fields) |field| {
        try out.print(" const {s} = {};", .{ field.name, @field(f, field.name) });
    }
    try out.writeAll(" };\n");
    try out.writeAll(if (hasFullNodeDispatch(f)) @embedFile("rt-helpers.zig") else rt_helpers_stub);
    try out.writeAll(@embedFile("ops.zig"));
    try out.writeAll(@embedFile("prop-index.zig"));
    try out.writeAll(@embedFile("prop-shape.zig"));
    try out.writeAll(@embedFile("container.zig"));
    try out.writeAll(@embedFile("container-ops.zig"));
    try out.writeAll(@embedFile("iter-pack.zig"));
    try out.writeAll(if (has_class) @embedFile("class.zig") else class_stub);
    try out.writeAll(@embedFile("fn-props.zig"));
    if (f.lang_ops) {
        try out.writeAll(@embedFile("lang-ops.zig"));
    } else {
        try out.writeAll(
            "const LangOps = struct { " ++
                "fn lookupAccessor(_: *Collection, _: []const u8, _: []const u8) ?*V { return null; } " ++
                "fn isErrorHiddenKey(c: *const Collection, k: []const u8) bool { if (!c.is_error) return false; return std.mem.eql(u8, k, \"name\") or std.mem.eql(u8, k, \"message\") or std.mem.eql(u8, k, \"cause\") or std.mem.eql(u8, k, \"errors\") or std.mem.eql(u8, k, \"stack\"); } " ++
                "fn builtinErrorName(_: *const Collection) ?[]const u8 { return null; } " ++
                "fn ownKeyName(raw: []const u8) ?[]const u8 { return if (raw.len > 0 and raw[0] == 0) null else raw; } " ++
                "fn hasOwnPublic(self: *Collection, name: []const u8) bool { return self.lookup(name) != null; } " ++
                "fn readOwnProp(base: V, key: []const u8) ?V { return if (base.collection.lookup(key)) |sl| sl.read() else null; } " ++
                "fn initBuiltinError(_: []const u8, _: V, _: []const V) void { unreachable; } };\n",
        );
    }
    const minimal_core = isMinimalCore(f, has_stack, has_str_extra, has_class);
    try out.writeAll(if (minimal_core) builtins_min_stub else @embedFile("builtins.zig"));
    try out.writeAll(@embedFile("number.zig"));
    if (has_str_extra) {
        try out.writeAll(@embedFile("string-extra.zig"));
    } else {
        try out.writeAll("const StringExtra = struct {}; ");
    }
    if (f.array_extra) {
        try out.writeAll(@embedFile("array-extra.zig"));
    } else {
        try out.writeAll("const ArrayExtra = struct { fn method(comptime _: []const u8, _: V, _: *Collection, _: []const V) ?V { return null; } }; ");
    }
    try out.writeAll(if (minimal_core) collections_min_stub else @embedFile("collections.zig"));
    try out.writeAll(if (minimal_core) objects_min_stub else @embedFile("objects.zig"));
    if (hasProcessBuiltin(f)) {
        try out.writeAll(@embedFile("process.zig"));
    } else {
        try out.writeAll("const ProcessBuiltin = struct { fn init(_: *std.process.Environ.Map) void {} fn initMinimal(_: std.process.Environ) void {} fn cleanup() void {} }; ");
    }
    if (f.proc_more) {
        try out.writeAll(@embedFile("process-extra.zig"));
        try out.writeAll(@embedFile("process-stdin.zig"));
        try out.writeAll(@embedFile("process-more.zig"));
        try out.writeAll(@embedFile("process-extra39.zig"));
    } else {
        try out.writeAll("const ProcessExtra = struct { var exit_code: ?u8 = null; }; const ProcessStdin = struct { fn cleanup() void {} }; const ProcessMore = struct {}; const ProcessExtra39 = struct { fn cleanup() void {} fn tryHandleUncaught(_: V) bool { return false; } }; ");
    }
    try emitOptionalModules(out, f);
    if (hasNodeDispatch39(f)) {
        try out.writeAll(@embedFile("node-dispatch-39.zig"));
    } else {
        try out.writeAll("const NodeDispatch39 = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } }; ");
    }
    if (hasNodeExtra(f)) {
        try out.writeAll(@embedFile("node-dispatch-extra.zig"));
    } else {
        try out.writeAll("const NodeDispatchExtra = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } fn readExtended(_: *Collection) ?V { return null; } fn dropExtended(_: *Collection) void { unreachable; } fn getExtendedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reachesExtended(_: *Collection, _: *Collection) bool { return false; } fn extendedMethod(comptime _: []const u8, _: V, _: []const V) V { unreachable; } }; ");
    }
    if (hasFullNodeDispatch(f)) {
        try out.writeAll(@embedFile("node-dispatch.zig"));
    } else if (hasOnlyNodePath(f)) {
        try out.writeAll(node_path_dispatch_stub);
    } else {
        try out.writeAll("const NodeDispatch = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } fn readExtended(_: *Collection) ?V { return null; } fn dropExtended(_: *Collection) void { unreachable; } fn getExtendedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reachesExtended(_: *Collection, _: *Collection) bool { return false; } fn extendedMethod(comptime _: []const u8, _: V, _: []const V) V { unreachable; } };\n");
    }
}

fn emitObjExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.obj_core) {
        try out.writeAll(@embedFile("object-extra.zig"));
        try out.writeAll(@embedFile("es2025-extra.zig"));
        try out.writeAll(@embedFile("reflect-func.zig"));
    } else if (f.obj_extra) {
        try out.writeAll(
            "const ErrorExtra = struct {}; const ObjectExtra = struct { fn getPrototypeOf(args: []const V) V { Builtins.release(args); return .nil; } }; const SetExtra = struct { fn setMethodExtra(comptime _: []const u8, _: V, _: []const V) ?V { return null; } }; const RegexEscape = struct {}; " ++
                "const Es2025Extra = struct { fn objCtor(_: Frame) V { unreachable; } fn isObjectInstance(_: V) bool { return false; } fn populateProto(comptime _: usize, _: *Collection) void {} fn cleanupWeakCtors() void {} fn onProtoFreed(_: u64) void {} fn lookupWeakCtor(_: u64) ?V { return null; } fn detachProtoCtor(_: *Collection, _: V) bool { return false; } fn tryAssignWeakCtor(_: *Collection, _: V) bool { return false; } }; " ++
                "const ReflectOps = struct {}; const FuncProtoOps = struct { fn method(comptime _: []const u8, _: V, _: []const V) V { return str(\"function () { [native code] }\"); } }; const ObjectProtoOps = struct { fn toStringCall(args: []const V) V { Builtins.release(args); return str(\"[object Object]\"); } }; const LegacyGlobals = struct {}; const NavigatorOps = struct {};\n",
        );
    } else try out.writeAll("const ErrorExtra = struct {}; const ObjectExtra = struct {}; const SetExtra = struct {}; const RegexEscape = struct {}; const Es2025Extra = struct {}; const ReflectOps = struct {}; const FuncProtoOps = struct {}; const ObjectProtoOps = struct {}; const LegacyGlobals = struct {}; const NavigatorOps = struct {}; ");
    if (f.iter_helpers) try out.writeAll(@embedFile("iterator-helpers.zig")) else try out.writeAll("const IteratorHelpers = struct { fn isHelperObj(_: *Collection) bool { return false; } fn method(comptime _: []const u8, _: V, _: []const V) ?V { return null; } }; ");
    if (f.disposable) try out.writeAll(@embedFile("disposable-stack.zig")) else try out.writeAll("const DisposableStackOps = struct {}; ");
    if (f.number_fmt) try out.writeAll(@embedFile("number-fmt.zig")) else try out.writeAll("const NumberFmt = struct {}; ");
}

fn emitAsyncModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (!f.async_rt) {
        try out.writeAll(
            "const PromiseState = opaque {}; const AsyncFrame = opaque {}; const PromiseBuiltin = struct {}; const GeneratorOps = struct {}; const AsyncIterOps = struct {}; const PromiseComb = struct {}; " ++
                "const Microtasks = struct {}; const EventLoop = struct {}; const PerfHooks = struct {}; const TimerHandles = struct {}; const PerfEntries = struct {}; const PerfHist = struct { fn cleanup() void {} }; const TimersPromises = struct {}; " ++
                "const IoPool = struct { const DoneJob = opaque {}; const OpKind = enum {}; const work_alloc = std.heap.smp_allocator; fn dupeBytes(_: []const u8) []u8 { unreachable; } fn submit(_: anytype) void { unreachable; } fn hasActive() bool { return false; } fn poll() bool { return false; } fn cleanup() void {} };\n",
        );
        return;
    }
    try out.writeAll(@embedFile("promise.zig"));
    if (f.gen_rt) {
        try out.writeAll(@embedFile("generator.zig"));
        try out.writeAll(@embedFile("async-iter.zig"));
    } else try out.writeAll("const GeneratorOps = struct { pub const IterStep = struct { value: V, done: bool }; pub fn syncStepRaw(_: *Collection, _: AsyncFrame.ReqKind, _: V) IterStep { unreachable; } fn finishGen(_: *AsyncFrame, _: V, _: bool) void { unreachable; } fn iterNextStep(_: V) ?V { unreachable; } fn method(comptime _: []const u8, _: V, _: []const V) V { unreachable; } fn selfIterThunk(_: Frame) V { unreachable; } }; const AsyncIterOps = struct {};\n");
    if (f.promise_comb) {
        try out.writeAll(@embedFile("promise-comb.zig"));
    } else try out.writeAll("const PromiseComb = struct { fn resolve(args: []const V) V { if (!use_arc) fail(\"Promise and async require ARC\"); defer Builtins.release(args); return PromiseBuiltin.resolveValue(Builtins.arg(args, 0).read()); } fn reject(args: []const V) V { if (!use_arc) fail(\"Promise and async require ARC\"); defer Builtins.release(args); const p = Collection.makePromise(); PromiseBuiltin.rejectPromise(p.collection, Builtins.arg(args, 0).read()); return p; } };\n");
    if (f.fs_core or f.fs_async or f.zlib) try out.writeAll(@embedFile("io-pool.zig")) else try out.writeAll("const IoPool = struct { fn hasActive() bool { return false; } fn poll() bool { return false; } fn cleanup() void {} }; ");
    try out.writeAll(@embedFile("timers.zig"));
    if (f.timers_obj) {
        try out.writeAll(@embedFile("node-timers-perf.zig"));
    } else try out.writeAll("const PerfHooks = struct { fn init() void {} }; const TimerHandles = struct { fn extractHandleId(_: V, comptime _: []const u8) ?u64 { return null; } fn cleanup() void {} }; const TimersPromises = struct {};\n");
    if (f.perf_extra) {
        try out.writeAll(@embedFile("perf-entries.zig"));
        try out.writeAll(@embedFile("perf-hist.zig"));
    } else try out.writeAll("const PerfEntries = struct { fn cleanup() void {} }; const PerfHist = struct { fn cleanup() void {} };\n");
}

fn emitFsOsModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.node_os) {
        try out.writeAll(@embedFile("node-os.zig"));
        try out.writeAll(@embedFile("node-os-extra.zig"));
    } else try out.writeAll("const NodeOs = struct {}; const NodeOsExtra = struct {}; ");
    if (f.node_path) try out.writeAll(@embedFile("node-path.zig")) else try out.writeAll("const NodePath = struct {}; ");
    if (f.fs_core) {
        try out.writeAll(@embedFile("node-fs.zig"));
        try out.writeAll(@embedFile("node-fs-extra.zig"));
        try out.writeAll(@embedFile("node-fs-fd.zig"));
        try out.writeAll(@embedFile("node-fs-handle-extra.zig"));
        try out.writeAll(@embedFile("node-fs-high.zig"));
        try out.writeAll(@embedFile("node-fs-extra37.zig"));
        try out.writeAll(@embedFile("node-fs-extra39.zig"));
    } else if (f.fs_os) {
        try out.writeAll(
            "const NodeFs = struct { fn throwFsError(_: anyerror, _: []const u8, _: []const u8) V { unreachable; } }; const NodeFsExtra = struct {}; " ++
                "const FsFdTable = struct { const Entry = struct { writable: bool = false }; var table: std.AutoHashMapUnmanaged(i32, Entry) = .empty; fn writeBytesAt(_: *Entry, _: []const u8, _: ?u64) ?usize { unreachable; } fn cleanup() void {} }; " ++
                "const FsDirObj = struct { closed: bool = true, fn deinit(_: *FsDirObj) void { unreachable; } fn getProperty(_: *FsDirObj, _: []const u8) ?V { unreachable; } fn method(comptime _: []const u8, _: V, _: []const V) V { unreachable; } }; " ++
                "const FsFileHandleObj = struct { fn deinit(_: *FsFileHandleObj) void { unreachable; } fn getProperty(_: *FsFileHandleObj, _: []const u8) ?V { unreachable; } fn method(comptime _: []const u8, _: V, _: []const V) V { unreachable; } }; " ++
                "const FsHandleExtra = struct {}; const NodeFsHigh = struct {}; const NodeFs37 = struct { fn cleanup() void {} }; const NodeFs39 = struct {}; ",
        );
    } else try out.writeAll("const NodeFs = struct {}; const NodeFsExtra = struct {}; const FsFdTable = struct {}; const FsDirObj = opaque {}; const FsFileHandleObj = opaque {}; const FsHandleExtra = struct {}; const NodeFsHigh = struct {}; const NodeFs37 = struct { fn cleanup() void {} }; const NodeFs39 = struct {}; ");
    if (f.fs_async) {
        try out.writeAll(@embedFile("node-fs-cb.zig"));
        try out.writeAll(@embedFile("node-fs-watch.zig"));
    } else try out.writeAll("const NodeFsCb = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } }; const NodeFsWatch = struct {}; ");
}

fn emitOptionalModules(out: *std.Io.Writer, f: Features) WriteError!void {
    try emitObjExtraModules(out, f);
    if (f.weak) try out.writeAll(@embedFile("weak-collections.zig")) else try out.writeAll("const WeakTable = opaque {}; const WeakRuntime = struct {}; const WeakCollections = struct {}; ");
    if (f.proxy) {
        try out.writeAll(@embedFile("proxy.zig"));
        try out.writeAll(@embedFile("proxy-hooks.zig"));
    } else try out.writeAll("const ProxyObj = opaque {}; const ProxyOps = struct { fn isProxy(_: V) bool { return false; } fn cleanup() void {} }; const ProxyHooks = struct {}; ");
    if (f.bigint) try out.writeAll(@embedFile("bigint.zig")) else try out.writeAll("const BigIntObj = opaque {}; const BigIntBuiltin = struct {}; ");
    if (f.symbol) try out.writeAll(@embedFile("symbol.zig")) else try out.writeAll("const SymbolObj = opaque {}; const SymbolRuntime = struct {}; ");
    if (f.json) try out.writeAll(@embedFile("json.zig")) else try out.writeAll("const JsonBuiltin = struct {}; ");
    if (f.date) {
        try out.writeAll(@embedFile("date-parse.zig"));
        try out.writeAll(@embedFile("date.zig"));
    } else try out.writeAll("const DateBuiltin = struct {}; ");
    if (f.regex) {
        try out.writeAll(@embedFile("regex-parse.zig"));
        try out.writeAll(@embedFile("regex-ext.zig"));
        try out.writeAll(@embedFile("regex-vm.zig"));
        try out.writeAll(@embedFile("regex-unicode.zig"));
        try out.writeAll(@embedFile("regex-ascii.zig"));
        try out.writeAll(@embedFile("regex-cache.zig"));
        try out.writeAll(@embedFile("regex.zig"));
    } else try out.writeAll("const RegexObject = opaque {}; const RegexExt = struct {}; const RegexBuiltin = struct {}; const RegexVm = struct {}; const RegexAscii = struct {}; const RegexCache = struct { fn cleanup() void {} }; ");
    try emitAsyncModules(out, f);
    if (f.binary) {
        try out.writeAll(@embedFile("buffer.zig"));
        try out.writeAll(@embedFile("buffer-ops.zig"));
        try out.writeAll(@embedFile("buffer-extra.zig"));
        try out.writeAll(@embedFile("buffer-varint.zig"));
        try out.writeAll(@embedFile("typed-arrays.zig"));
        try out.writeAll(@embedFile("binary-es2025.zig"));
        try out.writeAll(@embedFile("text-codec.zig"));
        try out.writeAll(@embedFile("blob-decoder.zig"));
    } else try out.writeAll(
        "const ByteView = opaque {}; const TextCodec = opaque {}; const ArrayBufferObj = opaque {}; " ++
            "const TypedArrayObj = struct { const ElemKind = enum { int8, uint8_clamped, int16, uint16, int32, uint32, float16, float32, float64, bigint64, biguint64 }; }; " ++
            "const DataViewObj = opaque {}; const BlobObj = opaque {}; const StringDecoderObj = opaque {}; " ++
            "const BufferBuiltin = struct {}; const BufferOps = struct {}; const BufferExtra = struct {}; const BufferVarInt = struct {}; const BigIntTypedArray = struct {}; const BinaryViews = struct {}; const ArrayBufferTransfer = struct {}; const ObjectUrlRegistry = struct {}; const BufferEs2025 = struct {}; " ++
            "const TextCodecBuiltin = struct {}; const BlobBuiltin = struct {}; const StringDecoderBuiltin = struct {};\n",
    );
    if (f.intl) {
        try out.writeAll(@embedFile("icu-loader.zig"));
        try out.writeAll(@embedFile("intl.zig"));
    } else try out.writeAll("const IcuLoader = struct {}; const IntlBuiltin = struct {}; ");
    if (f.v8) try out.writeAll(@embedFile("node-v8.zig")) else try out.writeAll("const NodeV8 = struct {}; ");
    try emitFsOsModules(out, f);
    if (f.url) {
        try out.writeAll(@embedFile("url-params.zig"));
        try out.writeAll(@embedFile("url.zig"));
        try out.writeAll(@embedFile("url-extra.zig"));
        try out.writeAll(@embedFile("url-pattern.zig"));
    } else try out.writeAll("const UrlObject = opaque {}; const SearchParams = opaque {}; const UrlBuiltin = struct {}; const UrlParamsBuiltin = struct {}; const UrlExtra = struct {}; const UrlPatternOps = struct {}; ");
    if (f.crypto) {
        try out.writeAll(@embedFile("node-crypto.zig"));
        try out.writeAll(@embedFile("node-crypto-cipher.zig"));
        try out.writeAll(@embedFile("node-crypto-async.zig"));
    } else try out.writeAll("const CryptoHasher = opaque {}; const CryptoCipherObj = opaque {}; const NodeCrypto = struct {}; const NodeCryptoCipher = struct {}; const Aes192 = struct {}; const NodeCryptoAsync = struct {}; ");
    if (f.crypto_asym) {
        try out.writeAll(@embedFile("node-crypto-key.zig"));
        try out.writeAll(@embedFile("node-crypto-asym.zig"));
        try out.writeAll(@embedFile("node-crypto-ec.zig"));
        try out.writeAll(@embedFile("web-crypto-subtle.zig"));
        try out.writeAll(@embedFile("node-crypto-sign.zig"));
        try out.writeAll(@embedFile("node-crypto-dh.zig"));
        try out.writeAll(@embedFile("node-crypto-x509.zig"));
        try out.writeAll(@embedFile("web-crypto-extra.zig"));
    } else try out.writeAll(
        "const CryptoKeyObj = opaque {}; const CryptoSignObj = opaque {}; const CryptoEcdhObj = opaque {}; const CryptoDhObj = opaque {}; const X509CertObj = opaque {}; " ++
            "const NodeCryptoAsym = struct {}; const NodeCryptoEc = struct {}; const WebCryptoSubtle = struct {}; const NodeCryptoSign = struct {}; const CryptoPrime = struct {}; const WebCryptoExtra = struct {}; ",
    );
    if (f.crypto or f.crypto_asym) try out.writeAll(@embedFile("node-crypto-mlkem.zig")) else try out.writeAll("const NodeCryptoMlKem = struct {}; ");
    if (f.mbedtls) try out.writeAll(@embedFile("node-crypto-rsa.zig")) else try out.writeAll("const NodeCryptoRsa = struct {}; ");
    if (f.crypto_asym and f.mbedtls) try out.writeAll(@embedFile("node-crypto-pkcs12.zig")) else try out.writeAll("const NodeCryptoPkcs12 = struct {}; ");
    try emitNetStreamModules(out, f);
}

fn emitNetStreamModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.events) {
        try out.writeAll(@embedFile("node-events.zig"));
        try out.writeAll(@embedFile("node-events-self.zig"));
        try out.writeAll(@embedFile("abort-signal.zig"));
        try out.writeAll(@embedFile("node-events-extra.zig"));
        try out.writeAll(@embedFile("process-events.zig"));
    } else try out.writeAll(
        "const EventEmitterObj = opaque {}; const EventObj = opaque {}; const EventTargetObj = opaque {}; " ++
            "const AbortSignalObj = opaque {}; const AbortControllerObj = opaque {}; " ++
            "const NodeEvents = struct {}; const NodeEventsExtra = struct {}; const WebEventsBuiltin = struct {}; const AbortBuiltin = struct {}; const ProcessEvents = struct {};\n",
    );
    if (f.http_web) {
        try out.writeAll(@embedFile("http-headers.zig"));
        try out.writeAll(@embedFile("form-data.zig"));
        try out.writeAll(@embedFile("http-fetch.zig"));
    } else try out.writeAll(
        "const HeadersObject = opaque {}; const RequestObject = opaque {}; const ResponseObject = opaque {}; const FormDataObj = opaque {}; " ++
            "const HeadersBuiltin = struct {}; const RequestBuiltin = struct {}; const ResponseBuiltin = struct {}; " ++
            "const FormDataBuiltin = struct {}; const FetchBuiltin = struct {}; const FetchRuntime = struct {};\n",
    );
    if (f.http_node) {
        try out.writeAll(@embedFile("node-http-io.zig"));
        try out.writeAll(@embedFile("node-http-server.zig"));
        try out.writeAll(@embedFile("node-http-pool.zig"));
        try out.writeAll(@embedFile("node-http-client.zig"));
        try out.writeAll(@embedFile("node-http-objs.zig"));
        try out.writeAll(@embedFile("node-http-agent.zig"));
    } else try out.writeAll(
        "const HttpServer = opaque {}; const HttpIncoming = opaque {}; const HttpServerRes = opaque {}; const HttpClientReq = opaque {}; " ++
            "const NodeHttpServer = struct {}; const HttpServerRuntime = struct {}; const NodeHttpClient = struct {}; const HttpClientRuntime = struct {}; const NodeHttpAgent = struct { fn isHttpClassInstance(_: []const u8, _: V) bool { return false; } fn cleanup() void {} };\n",
    );
    if (f.http_node or f.mod_builtin) try out.writeAll(@embedFile("node-https-mod.zig")) else try out.writeAll("const NodeHttpsMod = struct {}; ");
    if (f.mod_builtin) {
        try out.writeAll(@embedFile("node-module-extra.zig"));
        try out.writeAll(@embedFile("node-sourcemap.zig"));
        try out.writeAll(@embedFile("node-module-hooks.zig"));
    } else try out.writeAll("const NodeModuleExtra = struct {}; const NodeSourceMap = struct {}; const NodeModuleHooks = struct { fn cleanup() void {} }; ");
    if (f.zlib) {
        try out.writeAll(@embedFile("node-zlib.zig"));
        try out.writeAll(@embedFile("node-zlib-extra.zig"));
    } else try out.writeAll("const NodeZlib = struct {}; const NodeZlibExtra = struct {}; ");
    if (f.brotli) {
        try out.writeAll(@embedFile("node-zlib-brotli.zig"));
    } else try out.writeAll("const NodeZlibBrotli = struct { fn cleanup() void {} }; ");
    if (f.sqlite) {
        try out.writeAll(@embedFile("node-sqlite.zig"));
        try out.writeAll(@embedFile("node-sqlite-extra.zig"));
    } else try out.writeAll("const NodeSqlite = struct { fn cleanup() void {} }; const NodeSqliteExtra = struct {}; ");
    if (f.zlib and f.streams) try out.writeAll(@embedFile("web-compression.zig")) else try out.writeAll("const WebCompression = struct {}; ");
    if (f.child_proc) {
        try out.writeAll(@embedFile("node-child-process.zig"));
        try out.writeAll(@embedFile("node-cp-async.zig"));
    } else try out.writeAll("const ChildProcessObj = opaque {}; const ChildStreamObj = opaque {}; const NodeChildProcess = struct {}; const ChildProcessRuntime = struct {}; const NodeCpAsync = struct {}; ");
    if (f.cp_ipc) {
        try out.writeAll(@embedFile("node-cp-ipc.zig"));
        try out.writeAll(@embedFile("node-cp-handle.zig"));
    } else try out.writeAll("const NodeCpIpc = struct { fn ensureChildIpc() void {} fn processHasChannel() bool { return false; } fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");
    if (f.net) {
        try out.writeAll(@embedFile("node-net.zig"));
        try out.writeAll(@embedFile("node-net-socket.zig"));
        try out.writeAll(@embedFile("node-dgram.zig"));
        try out.writeAll(@embedFile("node-dns.zig"));
        try out.writeAll(@embedFile("node-net-extra.zig"));
        try out.writeAll(@embedFile("node-dns-extra.zig"));
        try out.writeAll(@embedFile("dns-wire.zig"));
        try out.writeAll(@embedFile("node-dns-records.zig"));
    } else try out.writeAll(
        "const NetServerObj = opaque {}; const NetSocketObj = opaque {}; const DgramSocketObj = opaque {}; " ++
            "const NetSocketAddrObj = opaque {}; const NetBlockListObj = opaque {}; " ++
            "const NodeNet = struct {}; const NetRuntime = struct {}; const NetUnix = struct {}; fn netWakeLoop() void {} fn wakeLoopbackAddr(_: std.Io.net.IpAddress) std.Io.net.IpAddress { unreachable; } const NodeDgram = struct {}; " ++
            "const DgramRuntime = struct {}; const NodeDns = struct {}; const DnsRuntime = struct {}; const NodeDnsExtra = struct {}; const DnsWire = struct {}; const DnsRecordRuntime = struct {}; const NodeDnsRecords = struct {}; ",
    );
    if (f.net or f.mc) try out.writeAll(@embedFile("node-net-wt-39.zig")) else try out.writeAll("const NodeNetWt39 = struct { fn isMarkedAsUncloneable(_: V) bool { return false; } fn cleanup() void {} }; ");
    if (f.streams) {
        try out.writeAll(@embedFile("stream-backpressure.zig"));
        try out.writeAll(@embedFile("node-stream.zig"));
        try out.writeAll(@embedFile("node-stream-ops.zig"));
        try out.writeAll(@embedFile("node-stream-io.zig"));
        try out.writeAll(@embedFile("node-readline.zig"));
        try out.writeAll(@embedFile("node-stream-extra.zig"));
        try out.writeAll(@embedFile("web-streams.zig"));
        try out.writeAll(@embedFile("web-streams-ops.zig"));
        try out.writeAll(@embedFile("stream-web-interop.zig"));
    } else try out.writeAll(
        "const NodeStreamObj = struct { const Role = enum { readable, writable, duplex, transform, passthrough }; }; " ++
            "const ReadlineObj = opaque {}; " ++
            "const WebStreamObj = struct { const Kind = enum { readable, writable, transform, compression, decompression }; }; " ++
            "const NodeStream = struct {}; const NodeStreamOps = struct {}; const StreamBp = struct {}; const StreamPipeline = struct {}; const StreamRuntime = struct {}; " ++
            "const NodeStreamIo = struct {}; const NodeReadline = struct {}; const ReadlineRuntime = struct {}; " ++
            "const NodeStreamExtra = struct {}; const NodeReadlineExtra = struct {}; " ++
            "const WebStreams = struct {}; const WebStreamOps = struct {}; const WebStreamRuntime = struct {}; const StreamWebInterop = struct {}; ",
    );
    try emitExtraModules(out, f);
}

fn emitExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.streams or f.events) try out.writeAll(@embedFile("web-extras.zig")) else try out.writeAll("const WebExtras = struct {}; ");
    if (f.http_node or f.util_web or f.als_diag or f.perf_extra) try out.writeAll(@embedFile("node-extra-35.zig")) else try out.writeAll("const HttpValidation = struct {}; const UtilAborted = struct {}; const TracingChannelOps = struct {}; const PerfObserverOps = struct { fn notify(_: V) void {} fn cleanup() void {} }; ");
    if (f.als_diag) {
        try out.writeAll(@embedFile("node-consumers-diag-als.zig"));
        try out.writeAll(@embedFile("node-async-hooks.zig"));
    } else try out.writeAll(
        "const DiagChannelObj = opaque {}; const AsyncLocalObj = opaque {}; const AsyncCtxSnapshot = opaque {}; " ++
            "const NodeStreamConsumers = struct {}; const NodeDiagChannel = struct {}; const DiagChannelRuntime = struct {}; " ++
            "const NodeAsyncHooks = struct {}; const AsyncLocalRuntime = struct {}; " ++
            "const AsyncHooksRuntime = struct { fn cleanup() void {} }; const AsyncResourceOps = struct {}; ",
    );
    if (f.util_web) {
        try out.writeAll(@embedFile("node-util-assert.zig"));
        try out.writeAll(@embedFile("node-assert-extra.zig"));
        try out.writeAll(@embedFile("node-util-parseargs.zig"));
        try out.writeAll(@embedFile("web-globals.zig"));
        try out.writeAll(@embedFile("console-extra.zig"));
        try out.writeAll(@embedFile("node-tty-console-puny.zig"));
        try out.writeAll(@embedFile("node-tty-streams.zig"));
        try out.writeAll(@embedFile("node-util-extra.zig"));
        try out.writeAll(@embedFile("node-util-more.zig"));
        try out.writeAll(@embedFile("node-util-39.zig"));
    } else try out.writeAll(
        "const ConsoleObj = opaque {}; const MimeTypeObj = opaque {}; const MimeParamsObj = opaque {}; " ++
            "const NodeUtil = struct {}; const NodeUtilExtra = struct {}; const NodeUtilTypesExtra = struct {}; const NodeUtilMore = struct {}; const NodeUtil39 = struct {}; const NodeAssert = struct {}; const NodeAssertExtra = struct {}; const NodeParseArgs = struct {}; " ++
            "const NodeQuerystring = struct {}; const WebGlobals = struct {}; const ConsoleExtra = struct { const group_depth: usize = 0; fn cleanup() void {} }; const NodeTty = struct {}; const NodeTtyStreams = struct { fn cleanup() void {} }; const NodeConsole = struct {}; const NodePunycode = struct {}; ",
    );
    if (f.constants) try out.writeAll(@embedFile("node-constants.zig")) else try out.writeAll("const NodeConstants = struct {}; const DomExceptionBuiltin = struct {}; ");
    if (f.mc or f.util_web) try out.writeAll(@embedFile("node-worker-wire.zig")) else try out.writeAll("const NodeWorkerWire = struct {}; ");
    if (f.mc) {
        try out.writeAll(@embedFile("message-channel.zig"));
        try out.writeAll(@embedFile("node-worker.zig"));
        try out.writeAll(@embedFile("broadcast-channel.zig"));
    } else try out.writeAll(
        "const MessageChannelObj = opaque {}; const MessagePortObj = opaque {}; const BroadcastChannelObj = opaque {}; " ++
            "const MessageChannelBuiltin = struct {}; const MessageChannelRuntime = struct {}; const WorkerPortBridge = struct {}; " ++
            "const WorkerBuiltin = struct { fn initWorkerSide() void {} fn isMainThread() bool { return true; } fn onUncaughtError(_: V) void {} fn poll() bool { return false; } fn hasActive() bool { return false; } fn cleanup() void {} fn isWorker(_: V) bool { return false; } }; " ++
            "const BroadcastRuntime = struct {}; const BroadcastChannelBuiltin = struct {}; ",
    );
    if (f.process_binding) try out.writeAll(@embedFile("node-process-binding.zig")) else try out.writeAll("const NodeProcessBinding = struct { fn cleanup() void {} }; ");
    if (f.napi) try out.writeAll(@embedFile("node-napi.zig")) else try out.writeAll("const NodeNapi = struct { fn cleanup() void {} }; ");
    if (f.tls) try out.writeAll(@embedFile("node-tls.zig")) else try out.writeAll("const TlsStream = opaque {}; const TlsSocketObj = opaque {}; const NodeTls = struct {}; const TlsRuntime = struct {}; ");
    if (f.tls and f.mbedtls) try out.writeAll(@embedFile("node-tls-server.zig")) else try out.writeAll("const NodeTlsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");
    if (f.http_node and f.tls and f.mbedtls) try out.writeAll(@embedFile("node-https-server.zig")) else try out.writeAll("const NodeHttpsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");
    if (f.http2) {
        try out.writeAll(@embedFile("node-http2-constants.zig"));
        try out.writeAll(@embedFile("node-http2-io.zig"));
        try out.writeAll(@embedFile("node-http2.zig"));
    } else try out.writeAll("const NodeHttp2Constants = struct {}; const NodeHttp2 = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");
    if (f.ws) try out.writeAll(@embedFile("web-socket.zig")) else try out.writeAll("const WebSocketObj = opaque {}; const WebSocketBuiltin = struct {}; const WebSocketRuntime = struct {}; ");
    if (f.test_rt) {
        try out.writeAll(@embedFile("node-test.zig"));
        try out.writeAll(@embedFile("node-test-mock.zig"));
        try out.writeAll(@embedFile("node-test-pro.zig"));
    } else try out.writeAll("const TestCtxObj = opaque {}; const TestMockObj = opaque {}; const NodeTest = struct {}; const TestRuntime = struct {}; const NodeTestMock = struct {}; const NodeTestPro = struct {};\n");
}
