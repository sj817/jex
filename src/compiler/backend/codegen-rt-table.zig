// Embedded runtime optional module tables and pruned subsystem stubs.
const rt_embed = @import("rt_embed");
const std = @import("std");
const rt = @import("codegen-rt.zig");
const rt_node = @import("codegen-rt-node.zig");
const Features = rt.Features;
const WriteError = std.Io.Writer.Error;

fn emitFragment(out: *std.Io.Writer, raw: []const u8) WriteError!void {
    const begin = std.mem.indexOf(u8, raw, "// @jex-zls:begin") orelse return out.writeAll(raw);
    const end_marker = std.mem.indexOfPos(u8, raw, begin, "// @jex-zls:end") orelse return out.writeAll(raw);
    var after = end_marker + "// @jex-zls:end".len;
    if (after < raw.len and raw[after] == 10) after += 1;
    try out.writeAll(raw[0..begin]);
    try out.writeAll(raw[after..]);
}

pub const rt_helpers_stub =
    "const RtHelpers = struct { " ++
    "fn makeStr(s: []const u8) V { return String.copy(s); } " ++
    "fn cloneClosure(code: *const fn (Frame) V, arity: usize, env_slice: []const V, kind: Callable.FnKind) V { const vals = allocator.alloc(V, env_slice.len) catch @panic(\"out of memory\"); defer allocator.free(vals); for (env_slice, 0..) |v, i| vals[i] = v.read(); return Callable.makeKind(code, arity, 0, vals, kind); } " ++
    "fn selfClosure(code: *const fn (Frame) V, arity: usize, self_env: ?*Collection, env_slice: []const V, kind: Callable.FnKind) V { return if (self_env) |e| V.makeCall(.{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = 0, .env = e.read().asCol(), .fn_kind = kind }) else cloneClosure(code, arity, env_slice, kind); } " ++
    "fn bindClosure(code: *const fn (Frame) V, arity: usize, env_v: V, kind: Callable.FnKind) V { return V.makeCall(.{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = 0, .env = env_v.asCol(), .fn_kind = kind }); } " ++
    "fn hasPendingCalls() bool { return false; } fn drainPendingCalls() bool { return false; } fn cleanupPendingCalls() void {} };\n";

pub const builtins_min_stub =
    "const Builtins = struct { " ++
    "const eq = std.mem.eql; const nan = std.math.nan(f64); const inf = std.math.inf(f64); " ++
    "fn arg(args: []const V, i: usize) V { return if (i < args.len) args[i] else .undef; } " ++
    "fn release(args: []const V) void { for (args) |v| v.drop(); } " ++
    "fn size(n: usize) V { return num(@floatFromInt(n)); } " ++
    "fn asText(v: V, buf: *[64]u8) []const u8 { if (v.isNum() and v.asNum() == 0) return \"0\"; return v.text(buf); } " ++
    "fn integer(v: V) f64 { const n = v.numeric(); return if (std.math.isNan(n)) 0 else @trunc(n); } " ++
    "fn position(v: V, len: usize, fallback: usize, relative: bool) usize { if (v.isUndef()) return fallback; const limit: f64 = @floatFromInt(len); var n = integer(v); if (relative and n < 0) n += limit; if (n <= 0) return 0; if (n >= limit) return len; return @intFromFloat(n); } " ++
    "fn at(v: V, len: usize) ?usize { const n = integer(v); const limit: f64 = @floatFromInt(len); if (n < -limit or n >= limit) return null; return @intFromFloat(if (n < 0) n + limit else n); } " ++
    "fn isAscii(bytes: []const u8) bool { var i: usize = 0; while (i + 8 <= bytes.len) : (i += 8) if ((std.mem.readInt(u64, bytes[i..][0..8], .little) & 0x8080808080808080) != 0) return false; while (i < bytes.len) : (i += 1) if (bytes[i] >= 0x80) return false; return true; } " ++
    "fn units(bytes: []const u8) []u16 { return std.unicode.utf8ToUtf16LeAlloc(allocator, bytes) catch fail(\"invalid UTF-8\"); } " ++
    "fn fromUnits(u: []const u16) V { if (u.len == 0) return str(\"\"); if (u.len == 1 and u[0] < 128) return str(ascii_chars[u[0]..][0..1]); return String.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, u) catch fail(\"isolated UTF-16 surrogate\")); } " ++
    "fn failMethod() noreturn { fail(\"method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance\"); } " ++
    "fn array(comptime _: []const u8, base: V, _: *Collection, args: []const V) V { base.drop(); release(args); unreachable; } " ++
    "fn stringProperty(s_val: String, key: []const u8) V { const bytes = s_val.bytes; if (eq(u8, key, \"length\")) return size(if (String.isAscii(s_val)) bytes.len else std.unicode.calcUtf16LeLen(bytes) catch fail(\"invalid UTF-8\")); if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef; for (key) |c| if (c < '0' or c > '9') return .undef; const i = std.fmt.parseInt(usize, key, 10) catch return .undef; if (String.isAscii(s_val)) return if (i < bytes.len) str(ascii_chars[bytes[i]..][0..1]) else .undef; const u = units(bytes); defer allocator.free(u); return if (i < u.len) fromUnits(u[i..][0..1]) else .undef; } " ++
    "fn method(comptime _: []const u8, base: V, args: []const V) V { base.drop(); release(args); unreachable; } };\n";

pub const collections_min_stub =
    "const IterMode = enum { keys, values, entries }; " ++
    "const MapTable = struct { const Entry = struct { active: bool, key: V, value: V }; entries: std.ArrayList(Entry) = .empty, count: usize = 0, iterators: usize = 0, fn clone(_: *MapTable) *MapTable { unreachable; } fn compact(_: *MapTable) void {} fn deinit(self: *MapTable) void { self.entries.deinit(allocator); allocator.destroy(self); } }; " ++
    "const IterState = struct { target: ?*Collection = null, mode: IterMode = .values, regex: ?*RegexObject = null, input_v: V = .undef, input_u16: []u16 = &.{}, str_v: V = .undef, cursor: usize = 0, done: bool = false, fn finish(self: *IterState) void { if (self.done) return; self.done = true; if (!self.str_v.isUndef()) { self.str_v.drop(); self.str_v = .undef; } if (self.target) |t| { self.target = null; t.drop(); } } fn deinit(self: *IterState) void { self.finish(); allocator.destroy(self); } }; " ++
    "const Collections = struct { fn getProperty(_: *Collection, _: []const u8) ?V { return null; } };\n";

pub const objects_min_stub =
    "const Objects = struct { " ++
    "const eq = std.mem.eql; const IndexPair = struct { index: u32, pos: usize }; " ++
    "var proto_sentinels: [12]?*Collection = .{null} ** 12; " ++
    "fn protoSentinel(comptime idx: usize, args: []const V) V { defer Builtins.release(args); if (proto_sentinels[idx] == null) proto_sentinels[idx] = Collection.make(false, &.{}).asCol(); return V.makeCol(proto_sentinels[idx].?).read(); } " ++
    "fn cleanup() void { for (&proto_sentinels) |*slot| if (slot.*) |c| { slot.* = null; c.drop(); }; } " ++
    "fn arrayIndex(key: []const u8) ?u32 { if (key.len == 0 or key.len > 10) return null; if (key.len > 1 and key[0] == '0') return null; for (key) |c| if (c < '0' or c > '9') return null; const n = std.fmt.parseInt(u64, key, 10) catch return null; return if (n < 0xFFFFFFFF) @intCast(n) else null; } " ++
    "fn keyString(v: V) V { if (v.isStr()) return v.read(); var buf: [64]u8 = undefined; return String.adopt(allocator.dupe(u8, Collection.property(v, &buf)) catch @panic(\"out of memory\")); } " ++
    "fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool { return a.index < b.index; } " ++
    "fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V { const items = c.items; var seen: std.ArrayList([]const u8) = .empty; defer seen.deinit(allocator); var nc: usize = 0; var dkbuf: [ShapeTable.max_dense_props]V = undefined; if (c.isDense()) { const kn_len = ShapeTable.fillKeys(c.shape_id, dkbuf[0..items.len]); for (dkbuf[0..kn_len]) |kv| { const kn = LangOps.ownKeyName(kv.asStr().bytes) orelse continue; if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kn)) continue; seen.append(allocator, kn) catch @panic(\"out of memory\"); if (arrayIndex(kn) != null) nc += 1; } } var i: usize = if (c.isDense()) items.len else 0; while (i < items.len) : (i += 2) { if (!items[i].isStr()) continue; const kn = LangOps.ownKeyName(items[i].asStr().bytes) orelse continue; if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kn)) continue; var dup = false; for (seen.items) |prev| if (eq(u8, prev, kn)) { dup = true; break; }; if (dup) continue; seen.append(allocator, kn) catch @panic(\"out of memory\"); if (arrayIndex(kn) != null) nc += 1; } const out_k = allocator.alloc(V, seen.items.len) catch @panic(\"out of memory\"); if (nc == 0) { for (seen.items, 0..) |kn, k| out_k[k] = RtHelpers.makeStr(kn); return out_k; } const idxs = allocator.alloc(IndexPair, nc) catch @panic(\"out of memory\"); defer allocator.free(idxs); var ni: usize = 0; var si: usize = nc; for (seen.items, 0..) |kn, p| { if (arrayIndex(kn)) |idx| { idxs[ni] = .{ .index = idx, .pos = p }; ni += 1; } else { out_k[si] = RtHelpers.makeStr(kn); si += 1; } } std.mem.sort(IndexPair, idxs, {}, lessIndex); for (idxs, 0..) |ip, k| out_k[k] = RtHelpers.makeStr(seen.items[ip.pos]); return out_k; } };\n";

pub const node_path_dispatch_stub =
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

pub const class_stub =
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

fn emitObjExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.obj_core) {
        try emitFragment(out, rt_embed.read("objects/object-extra.zig"));
        try emitFragment(out, rt_embed.read("objects/global-statics.zig"));
        try emitFragment(out, rt_embed.read("objects/set-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/es2025-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/es2025-disposable.zig"));
        try emitFragment(out, rt_embed.read("objects/reflect-func.zig"));
        try emitFragment(out, rt_embed.read("objects/reflect-ops.zig"));
        try emitFragment(out, rt_embed.read("objects/legacy-globals.zig"));
    } else if (f.obj_extra) {
        try out.writeAll(
            "const ErrorExtra = struct {}; const ObjectExtra = struct { fn getPrototypeOf(args: []const V) V { Builtins.release(args); return .nil; } }; const SetExtra = struct { fn setMethodExtra(comptime _: []const u8, _: V, _: []const V) ?V { return null; } }; const RegexEscape = struct {}; " ++
                "const Es2025Extra = struct { fn objCtor(_: Frame) V { unreachable; } fn isObjectInstance(_: V) bool { return false; } fn populateProto(comptime _: usize, _: *Collection) void {} fn cleanupWeakCtors() void {} fn onProtoFreed(_: u64) void {} fn lookupWeakCtor(_: u64) ?V { return null; } fn detachProtoCtor(_: *Collection, _: V) bool { return false; } fn tryAssignWeakCtor(_: *Collection, _: V) bool { return false; } }; " ++
                "const ReflectOps = struct {}; const FuncProtoOps = struct { fn method(comptime _: []const u8, _: V, _: []const V) V { return str(\"function () { [native code] }\"); } }; const ObjectProtoOps = struct { fn toStringCall(args: []const V) V { Builtins.release(args); return str(\"[object Object]\"); } }; const LegacyGlobals = struct {}; const NavigatorOps = struct {};\n",
        );
    } else try out.writeAll("const ErrorExtra = struct {}; const ObjectExtra = struct {}; const SetExtra = struct {}; const RegexEscape = struct {}; const Es2025Extra = struct {}; const ReflectOps = struct {}; const FuncProtoOps = struct {}; const ObjectProtoOps = struct {}; const LegacyGlobals = struct {}; const NavigatorOps = struct {}; ");
    if (f.iter_helpers) {
        try emitFragment(out, rt_embed.read("collections/iterator-helpers.zig"));
        try emitFragment(out, rt_embed.read("collections/iterator-comb.zig"));
    } else try emitFragment(out, "const IteratorHelpers = struct { fn isHelperObj(_: *Collection) bool { return false; } fn method(comptime _: []const u8, _: V, _: []const V) ?V { return null; } }; ");
    if (f.disposable) try emitFragment(out, rt_embed.read("collections/disposable-stack.zig")) else try emitFragment(out, "const DisposableStackOps = struct {}; ");
    if (f.number_fmt) try emitFragment(out, rt_embed.read("builtins/number-fmt.zig")) else try emitFragment(out, "const NumberFmt = struct {}; ");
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

    try emitFragment(out, rt_embed.read("async/promise-frame.zig"));
    try emitFragment(out, rt_embed.read("async/promise-microtasks.zig"));
    try emitFragment(out, rt_embed.read("async/promise.zig"));
    if (f.gen_rt) {
        try emitFragment(out, rt_embed.read("async/generator.zig"));
        try emitFragment(out, rt_embed.read("async/async-iter.zig"));
        try emitFragment(out, rt_embed.read("async/async-iter-from.zig"));
    } else try out.writeAll("const GeneratorOps = struct { pub const IterStep = struct { value: V, done: bool }; pub fn syncStepRaw(_: *Collection, _: AsyncFrame.ReqKind, _: V) IterStep { unreachable; } fn finishGen(_: *AsyncFrame, _: V, _: bool) void { unreachable; } fn iterNextStep(_: V) ?V { unreachable; } fn method(comptime _: []const u8, _: V, _: []const V) V { unreachable; } fn selfIterThunk(_: Frame) V { unreachable; } }; const AsyncIterOps = struct {};\n");
    if (f.promise_comb) {
        try emitFragment(out, rt_embed.read("async/promise-comb.zig"));
    } else try out.writeAll("const PromiseComb = struct { fn resolve(args: []const V) V { if (!use_arc) fail(\"Promise and async require ARC\"); defer Builtins.release(args); return PromiseBuiltin.resolveValue(Builtins.arg(args, 0).read()); } fn reject(args: []const V) V { if (!use_arc) fail(\"Promise and async require ARC\"); defer Builtins.release(args); const p = Collection.makePromise(); PromiseBuiltin.rejectPromise(p.asCol(), Builtins.arg(args, 0).read()); return p; } };\n");
    if (f.fs_core or f.fs_async or f.zlib) try emitFragment(out, rt_embed.read("async/io-pool.zig")) else try emitFragment(out, "const IoPool = struct { fn hasActive() bool { return false; } fn poll() bool { return false; } fn cleanup() void {} }; ");
    try emitFragment(out, rt_embed.read("async/timers.zig"));
    try emitFragment(out, rt_embed.read("async/timers-poll.zig"));
    if (f.timers_obj) {
        try emitFragment(out, rt_embed.read("node/node-timers-perf.zig"));
        try emitFragment(out, rt_embed.read("node/node-timers-promises.zig"));
    } else try out.writeAll("const PerfHooks = struct { fn init() void {} }; const TimerHandles = struct { fn extractHandleId(_: V, comptime _: []const u8) ?u64 { return null; } fn cleanup() void {} }; const TimersPromises = struct {};\n");
    if (f.perf_extra) {
        try emitFragment(out, rt_embed.read("builtins/perf-entries.zig"));
        try emitFragment(out, rt_embed.read("builtins/perf-hist.zig"));
        try emitFragment(out, rt_embed.read("builtins/perf-hist-calc.zig"));
    } else try out.writeAll("const PerfEntries = struct { fn cleanup() void {} }; const PerfHist = struct { fn cleanup() void {} };\n");
}

fn emitFsOsModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.node_os) {
        try emitFragment(out, rt_embed.read("node/node-os.zig"));
        try emitFragment(out, rt_embed.read("node/node-os-extra.zig"));
    } else try out.writeAll("const NodeOs = struct {}; const NodeOsExtra = struct {}; ");
    if (f.node_path) {
        try emitFragment(out, rt_embed.read("node/node-path.zig"));
        try emitFragment(out, rt_embed.read("node/node-path-glob.zig"));
    } else try emitFragment(out, "const NodePath = struct {}; ");
    if (f.fs_core) {
        try emitFragment(out, rt_embed.read("node/node-fs.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-fd.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-dir-handle.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-handle-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-handle-extra-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-high.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra37.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra37-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra39.zig"));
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
        try emitFragment(out, rt_embed.read("node/node-fs-cb.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-watch.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-watch-ops.zig"));
    } else try out.writeAll("const NodeFsCb = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } }; const NodeFsWatch = struct {}; ");
}

pub fn emitOptionalModules(out: *std.Io.Writer, f: Features) WriteError!void {
    try emitObjExtraModules(out, f);
    if (f.weak) {
        try emitFragment(out, rt_embed.read("collections/weak-collections.zig"));
        try emitFragment(out, rt_embed.read("collections/weak-ref-reg.zig"));
    } else try emitFragment(out, "const WeakTable = opaque {}; const WeakRuntime = struct {}; const WeakCollections = struct {}; ");
    if (f.proxy) {
        try emitFragment(out, rt_embed.read("core/proxy.zig"));
        try emitFragment(out, rt_embed.read("core/proxy-invariants.zig"));
        try emitFragment(out, rt_embed.read("core/proxy-hooks.zig"));
    } else try out.writeAll("const ProxyObj = opaque {}; const ProxyOps = struct { fn isProxy(_: V) bool { return false; } fn cleanup() void {} }; const ProxyHooks = struct {}; ");
    if (f.bigint) {
        try emitFragment(out, rt_embed.read("builtins/bigint.zig"));
        try emitFragment(out, rt_embed.read("builtins/bigint-fmt.zig"));
    } else try emitFragment(out, "const BigIntObj = opaque {}; const BigIntBuiltin = struct {}; ");
    if (f.symbol) try emitFragment(out, rt_embed.read("objects/symbol.zig")) else try emitFragment(out, "const SymbolObj = opaque {}; const SymbolRuntime = struct {}; ");
    if (f.json) {
        try emitFragment(out, rt_embed.read("builtins/json-parse.zig"));
        try emitFragment(out, rt_embed.read("builtins/json.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-stringify.zig"));
    } else try out.writeAll("const JsonBuiltin = struct {}; ");
    if (f.date) {
        try emitFragment(out, rt_embed.read("builtins/date-parse.zig"));
        try emitFragment(out, rt_embed.read("builtins/date.zig"));
    } else try out.writeAll("const DateBuiltin = struct {}; ");
    if (f.regex) {
        try emitFragment(out, rt_embed.read("regex/regex-parse.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-parse-class.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ext.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ext-groups.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-vm.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-unicode.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii-fast.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-cache.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-cache-meta.zig"));
        try emitFragment(out, rt_embed.read("regex/regex.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-str-methods.zig"));
    } else try out.writeAll("const RegexObject = opaque {}; const RegexExt = struct {}; const RegexBuiltin = struct {}; const RegexVm = struct {}; const RegexAscii = struct {}; const RegexCache = struct { fn cleanup() void {} }; ");
    try emitAsyncModules(out, f);
    if (f.binary) {
        try emitFragment(out, rt_embed.read("builtins/buffer.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-alloc.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-ops.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-codec.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-varint.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays-ops.zig"));
        try emitFragment(out, rt_embed.read("builtins/binary-es2025.zig"));
        try emitFragment(out, rt_embed.read("builtins/text-codec.zig"));
        try emitFragment(out, rt_embed.read("builtins/blob-decoder.zig"));
    } else try out.writeAll(
        "const ByteView = opaque {}; const TextCodec = opaque {}; const ArrayBufferObj = opaque {}; " ++
            "const TypedArrayObj = struct { const ElemKind = enum { int8, uint8_clamped, int16, uint16, int32, uint32, float16, float32, float64, bigint64, biguint64 }; }; " ++
            "const DataViewObj = opaque {}; const BlobObj = opaque {}; const StringDecoderObj = opaque {}; " ++
            "const BufferBuiltin = struct {}; const BufferOps = struct {}; const BufferExtra = struct {}; const BufferVarInt = struct {}; const BigIntTypedArray = struct {}; const BinaryViews = struct {}; const ArrayBufferTransfer = struct {}; const ObjectUrlRegistry = struct {}; const BufferEs2025 = struct {}; " ++
            "const TextCodecBuiltin = struct {}; const BlobBuiltin = struct {}; const StringDecoderBuiltin = struct {};\n",
    );
    if (f.intl) {
        try emitFragment(out, rt_embed.read("builtins/icu-loader.zig"));
        try emitFragment(out, rt_embed.read("builtins/icu-wrappers.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-locale.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-number-date.zig"));
    } else try out.writeAll("const IcuLoader = struct {}; const IntlBuiltin = struct {}; ");
    if (f.v8) try emitFragment(out, rt_embed.read("node/node-v8.zig")) else try emitFragment(out, "const NodeV8 = struct {}; ");
    try emitFsOsModules(out, f);
    if (f.url) {
        try emitFragment(out, rt_embed.read("web/url-params.zig"));
        try emitFragment(out, rt_embed.read("web/url-params-model.zig"));
        try emitFragment(out, rt_embed.read("web/url.zig"));
        try emitFragment(out, rt_embed.read("web/url-object.zig"));
        try emitFragment(out, rt_embed.read("web/url-codec.zig"));
        try emitFragment(out, rt_embed.read("web/url-extra.zig"));
        try emitFragment(out, rt_embed.read("web/url-pattern.zig"));
        try emitFragment(out, rt_embed.read("web/url-pattern-match.zig"));
    } else try out.writeAll("const UrlObject = opaque {}; const SearchParams = opaque {}; const UrlBuiltin = struct {}; const UrlParamsBuiltin = struct {}; const UrlExtra = struct {}; const UrlPatternOps = struct {}; ");
    if (f.crypto) {
        try emitFragment(out, rt_embed.read("node/node-crypto.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-hasher.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-cipher.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-cipher-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-async.zig"));
    } else try out.writeAll("const CryptoHasher = opaque {}; const CryptoCipherObj = opaque {}; const NodeCrypto = struct {}; const NodeCryptoCipher = struct {}; const Aes192 = struct {}; const NodeCryptoAsync = struct {}; ");
    if (f.crypto_asym) {
        try emitFragment(out, rt_embed.read("node/node-crypto-key.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-asym.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-asym-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec-subtle.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-subtle.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-subtle-keys.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-jwk.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-sign.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-dh.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-prime.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-x509.zig"));

        try emitFragment(out, rt_embed.read("web/web-crypto-extra.zig"));
    } else try out.writeAll(
        "const CryptoKeyObj = opaque {}; const CryptoSignObj = opaque {}; const CryptoEcdhObj = opaque {}; const CryptoDhObj = opaque {}; const X509CertObj = opaque {}; " ++
            "const NodeCryptoAsym = struct {}; const NodeCryptoEc = struct {}; const WebCryptoSubtle = struct {}; const NodeCryptoSign = struct {}; const CryptoPrime = struct {}; const WebCryptoExtra = struct {}; ",
    );

    if (f.crypto or f.crypto_asym) try emitFragment(out, rt_embed.read("node/node-crypto-mlkem.zig")) else try emitFragment(out, "const NodeCryptoMlKem = struct {}; ");

    if (f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-crypto-rsa.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-rsa-ops.zig"));
    } else try emitFragment(out, "const NodeCryptoRsa = struct {}; ");

    if (f.crypto_asym and f.mbedtls) try emitFragment(out, rt_embed.read("node/node-crypto-pkcs12.zig")) else try emitFragment(out, "const NodeCryptoPkcs12 = struct {}; ");

    try rt_node.emitNetStreamModules(out, f);
}
