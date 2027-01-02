// Pruned minimal-core and disabled-feature runtime stubs emitted by codegen-rt.

pub const call_stack_stub =
    "const CallStack = struct { fn push(_: usize) void {} fn pop() void {} fn attach(_: *Collection) " ++
    "void {} fn cleanup() void {} fn captureStackTrace(_: []const V) V { unreachable; } fn getLimit(_" ++
    ": []const V) V { unreachable; } fn setLimit(_: []const V) V { unreachable; } fn getPrepareStackT" ++
    "race(_: []const V) V { unreachable; } fn setPrepareStackTrace(_: []const V) V { unreachable; } f" ++
    "n getCallSites(_: []const V) V { unreachable; } };\n";

pub const minimal_core_gc_ic_stub =
    "const CycleGc = struct { const PURPLE_BIT: u8 = 0x20; const collecting: bool = false; inline fn " ++
    "clearMeta(_: *Collection) void {} inline fn isAcyclic(_: *const Collection) bool { return true; " ++
    "} inline fn possibleRoot(_: *Collection) void {} inline fn collectCycles() void {} inline fn dra" ++
    "inAll() void {} inline fn cleanup() void {} };\nconst MegaIC = struct { const empty: u32 = std.m" ++
    "ath.maxInt(u32); const absent_slot: u32 = 0xFFFF_FFFE; const PropEntry = struct { shape: u32 = e" ++
    "mpty, epoch: u32 = 0, slot: u32 = 0, can_set: bool = true, key: []const u8 = &.{} }; const MethE" ++
    "ntry = struct { shape: u32 = empty, epoch: u32 = 0, slot: u32 = 0, key: []const u8 = &.{}, code:" ++
    " ?*const fn (Frame) V = null }; inline fn curEpoch() u32 { return 1; } inline fn getProp(_: u32," ++
    " _: []const u8, _: u32, _: bool, _: u32) ?PropEntry { return null; } inline fn putProp(_: u32, _" ++
    ": []const u8, _: u32, _: u32, _: bool) void {} inline fn getMeth(_: u32, _: []const u8, _: u32) " ++
    "?MethEntry { return null; } inline fn putMeth(_: u32, _: []const u8, _: u32, _: u32, _: ?*const " ++
    "fn (Frame) V) void {} inline fn cleanup() void {} };\nconst ProtoSlackIC = struct { " ++
    "pub const PROTO_OBJ_BIT: u8 = 0x40; " ++
    "inline fn markProtoSetter() void {} " ++
    "inline fn hasAnyProtoSetter() bool { return false; } " ++
    "inline fn constructCached(_: Callable) ?V { return null; } " ++
    "inline fn ep" ++
    "och() u32 { return 1; } inline fn bumpProtoEpoch() void {} " ++
    "inline fn bumpIfProtoObj(_: *const Collection) void {} inline fn ensureProtoRoot(_: *Collect" ++
    "ion) u32 { return 0; } inline fn inheritShape(_: u32, _: u32) void {} inline fn hasProtoRoot(_: " ++
    "u32) bool { return false; } inline fn getProtoForShape(_: u32) ?*Collection { return null; } inl" ++
    "ine fn getProto(_: *const Collection) ?*Collection { return null; } inline fn constructObj(_: Ca" ++
    "llable, _: V) V { unreachable; } inline fn recordCtorObj(_: Callable, _: V) void {} inline fn lo" ++
    "okupProtoHit(_: u64, _: []const u8) ?V { return null; } inline fn recordProtoHit(_: u64, _: []co" ++
    "nst u8, _: *Collection, _: usize) void {} inline fn materializeOnDeopt(_: *Collection, _: u32) " ++
    "void {} inline fn cleanup() void {} };\n";

pub const lang_ops_stub =
    "const LangOps = struct { fn lookupAccessor(_: *Collection, _: []const u8, _: []const u8) ?*V { r" ++
    "eturn null; } fn isErrorHiddenKey(c: *const Collection, k: []const u8) bool { if (!c.is_error) r" ++
    "eturn false; return std.mem.eql(u8, k, \"name\") or std.mem.eql(u8, k, \"message\") or std.mem.e" ++
    "ql(u8, k, \"cause\") or std.mem.eql(u8, k, \"errors\") or std.mem.eql(u8, k, \"stack\"); } fn bu" ++
    "iltinErrorName(_: *const Collection) ?[]const u8 { return null; } fn ownKeyName(raw: []const u8)" ++
    " ?[]const u8 { return if (raw.len > 0 and raw[0] == 0) null else raw; } fn hasOwnPublic(self: *C" ++
    "ollection, name: []const u8) bool { return self.lookup(name) != null; } fn readOwnProp(base: V, " ++
    "key: []const u8) ?V { return if (base.asCol().lookup(key)) |sl| sl.read() else null; } fn initBu" ++
    "iltinError(_: []const u8, _: V, _: []const V) void { unreachable; } };\n";

pub const array_extra_stub =
    "const ArrayExtra = struct { fn method(comptime _: []const u8, _: V, _: *Collection, _: []const V" ++
    ") ?V { return null; } }; ";

pub const process_builtin_stub =
    "const ProcessBuiltin = struct { fn init(_: *std.process.Environ.Map) void {} fn initMinimal(_: s" ++
    "td.process.Environ) void {} fn cleanup() void {} }; ";

pub const process_more_stub =
    "const ProcessExtra = struct { var exit_code: ?u8 = null; }; const ProcessStdin = struct { fn cle" ++
    "anup() void {} }; const ProcessMore = struct {}; const ProcessExtra39 = struct { fn cleanup() vo" ++
    "id {} fn tryHandleUncaught(_: V) bool { return false; } }; ";

pub const node_dispatch_39_stub =
    "const NodeDispatch39 = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; " ++
    "} }; ";

pub const node_dispatch_extra_stub =
    "const NodeDispatchExtra = struct { fn call(comptime _: []const u8, _: []const V) ?V { return nul" ++
    "l; } fn readExtended(_: *Collection) ?V { return null; } fn dropExtended(_: *Collection) void { " ++
    "unreachable; } fn getExtendedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reac" ++
    "hesExtended(_: *Collection, _: *Collection) bool { return false; } fn extendedMethod(comptime _:" ++
    " []const u8, _: V, _: []const V) V { unreachable; } }; ";

pub const node_dispatch_stub =
    "const NodeDispatch = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } " ++
    "fn readExtended(_: *Collection) ?V { return null; } fn dropExtended(_: *Collection) void { unrea" ++
    "chable; } fn getExtendedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reachesEx" ++
    "tended(_: *Collection, _: *Collection) bool { return false; } fn extendedMethod(comptime _: []co" ++
    "nst u8, _: V, _: []const V) V { unreachable; } };\n";

pub const rt_helpers_stub =
    "const RtHelpers = struct { fn makeStr(s: []const u8) V { return String.copy(s); } " ++
    "fn cloneClosure(code: *const fn (Frame) V, arity: usize, env_slice: []const V, " ++
    "kind: Callable.FnKind) V { " ++
    "if (env_slice.len == 0) return Callable.makeKind(code, arity, 0, &.{}, kind); " ++
    "if (env_slice.len <= 16) { var buf: [16]V = undefined; " ++
    "for (env_slice, 0..) |v, i| buf[i] = v.read(); " ++
    "return Callable.makeKind(code, arity, 0, buf[0..env_slice.len], kind); } " ++
    "const vals = allocator.alloc(V, env_slice.len) catch @panic(\"out of memory\"); " ++
    "defer allocator.free(vals); for (env_slice, 0..) |v, i| vals[i] = v.read(); " ++
    "return Callable.makeKind(code, arity, 0, vals, kind); } " ++
    "fn selfClosure(code: *const fn (Frame) V, arity: usize, self_env: ?*Collection, " ++
    "env_slice: []const V, kind: Callable.FnKind) V { return if (self_env) |e| V.makeCall(.{ .code = " ++
    "code, .arity = @intCast(@min(arity, 65535)), .named = 0, .env = e.read().asCol(), .fn_kind = kin" ++
    "d }) else cloneClosure(code, arity, env_slice, kind); } fn bindClosure(code: *const fn (Frame) V" ++
    ", arity: usize, env_v: V, kind: Callable.FnKind) V { return V.makeCall(.{ .code = code, .arity =" ++
    " @intCast(@min(arity, 65535)), .named = 0, .env = env_v.asCol(), .fn_kind = kind }); } fn hasPen" ++
    "dingCalls() bool { return false; } fn drainPendingCalls() bool { return false; } fn cleanupPendi" ++
    "ngCalls() void {} };\n";

pub const builtins_min_stub =
    "const Builtins = struct { const eq = std.mem.eql; const nan = std.math.nan(f64); const inf = std" ++
    ".math.inf(f64); fn arg(args: []const V, i: usize) V { return if (i < args.len) args[i] else .und" ++
    "ef; } fn release(args: []const V) void { for (args) |v| v.drop(); } fn size(n: usize) V { return" ++
    " num(@floatFromInt(n)); } fn asText(v: V, buf: *[64]u8) []const u8 { if (v.isNum() and v.asNum()" ++
    " == 0) return \"0\"; return v.text(buf); } fn integer(v: V) f64 { const n = v.numeric(); return " ++
    "if (std.math.isNan(n)) 0 else @trunc(n); } fn position(v: V, len: usize, fallback: usize, relati" ++
    "ve: bool) usize { if (v.isUndef()) return fallback; const limit: f64 = @floatFromInt(len); var n" ++
    " = integer(v); if (relative and n < 0) n += limit; if (n <= 0) return 0; if (n >= limit) return " ++
    "len; return @intFromFloat(n); } fn at(v: V, len: usize) ?usize { const n = integer(v); const lim" ++
    "it: f64 = @floatFromInt(len); if (n < -limit or n >= limit) return null; return @intFromFloat(if" ++
    " (n < 0) n + limit else n); } fn isAscii(bytes: []const u8) bool { var i: usize = 0; while (i + " ++
    "8 <= bytes.len) : (i += 8) if ((std.mem.readInt(u64, bytes[i..][0..8], .little) & 0x808080808080" ++
    "8080) != 0) return false; while (i < bytes.len) : (i += 1) if (bytes[i] >= 0x80) return false; r" ++
    "eturn true; } fn units(bytes: []const u8) []u16 { return std.unicode.utf8ToUtf16LeAlloc(allocato" ++
    "r, bytes) catch fail(\"invalid UTF-8\"); } fn fromUnits(u: []const u16) V { if (u.len == 0) retu" ++
    "rn str(\"\"); if (u.len == 1 and u[0] < 128) return str(ascii_chars[u[0]..][0..1]); return Strin" ++
    "g.adopt(std.unicode.utf16LeToUtf8Alloc(allocator, u) catch fail(\"isolated UTF-16 surrogate\"));" ++
    " } fn failMethod() noreturn { fail(\"method requires string, array, Map, Set, Date, RegExp, Prom" ++
    "ise, Buffer or class instance\"); } fn array(comptime _: []const u8, base: V, _: *Collection, ar" ++
    "gs: []const V) V { base.drop(); release(args); unreachable; } fn stringProperty(s_val: String, k" ++
    "ey: []const u8) V { const bytes = s_val.bytes; if (eq(u8, key, \"length\")) return size(if (Stri" ++
    "ng.isAscii(s_val)) bytes.len else std.unicode.calcUtf16LeLen(bytes) catch fail(\"invalid UTF-8\"" ++
    ")); if (key.len == 0 or (key.len > 1 and key[0] == '0')) return .undef; for (key) |c| if (c < '0" ++
    "' or c > '9') return .undef; const i = std.fmt.parseInt(usize, key, 10) catch return .undef; if " ++
    "(String.isAscii(s_val)) return if (i < bytes.len) str(ascii_chars[bytes[i]..][0..1]) else .undef" ++
    "; const u = units(bytes); defer allocator.free(u); return if (i < u.len) fromUnits(u[i..][0..1])" ++
    " else .undef; } fn method(comptime _: []const u8, base: V, args: []const V) V { base.drop(); rel" ++
    "ease(args); unreachable; } };\n";

pub const collections_min_stub =
    "const IterMode = enum { keys, values, entries }; const MapTable = struct { const Entry = struct " ++
    "{ active: bool, key: V, value: V }; entries: std.ArrayList(Entry) = .empty, count: usize = 0, it" ++
    "erators: usize = 0, fn clone(_: *MapTable) *MapTable { unreachable; } fn compact(_: *MapTable) v" ++
    "oid {} fn deinit(self: *MapTable) void { self.entries.deinit(allocator); allocator.destroy(self)" ++
    "; } }; const IterState = struct { target: ?*Collection = null, mode: IterMode = .values, regex: " ++
    "?*RegexObject = null, input_v: V = .undef, input_u16: []u16 = &.{}, str_v: V = .undef, cursor: u" ++
    "size = 0, done: bool = false, fn finish(self: *IterState) void { if (self.done) return; self.don" ++
    "e = true; if (!self.str_v.isUndef()) { self.str_v.drop(); self.str_v = .undef; } if (self.target" ++
    ") |t| { self.target = null; t.drop(); } } fn deinit(self: *IterState) void { self.finish(); allo" ++
    "cator.destroy(self); } }; const Collections = struct { fn getProperty(_: *Collection, _: []const" ++
    " u8) ?V { return null; } };\n";

pub const objects_min_stub =
    "const Objects = struct { const eq = std.mem.eql; const IndexPair = struct { index: u32, pos: usi" ++
    "ze }; var proto_sentinels: [12]?*Collection = .{null} ** 12; fn protoSentinel(comptime idx: usiz" ++
    "e, args: []const V) V { defer Builtins.release(args); if (proto_sentinels[idx] == null) proto_se" ++
    "ntinels[idx] = Collection.make(false, &.{}).asCol(); return V.makeCol(proto_sentinels[idx].?).re" ++
    "ad(); } fn cleanup() void { for (&proto_sentinels) |*slot| if (slot.*) |c| { slot.* = null; c.dr" ++
    "op(); }; } fn arrayIndex(key: []const u8) ?u32 { if (key.len == 0 or key.len > 10) return null; " ++
    "if (key.len > 1 and key[0] == '0') return null; for (key) |c| if (c < '0' or c > '9') return nul" ++
    "l; const n = std.fmt.parseInt(u64, key, 10) catch return null; return if (n < 0xFFFFFFFF) @intCa" ++
    "st(n) else null; } fn keyString(v: V) V { if (v.isStr()) return v.read(); var buf: [64]u8 = unde" ++
    "fined; return String.adopt(allocator.dupe(u8, Collection.property(v, &buf)) catch @panic(\"out o" ++
    "f memory\")); } fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool { return a.index < b.inde" ++
    "x; } fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V { const items = c.item" ++
    "s; var seen: std.ArrayList([]const u8) = .empty; defer seen.deinit(allocator); var nc: usize = 0" ++
    "; var dkbuf: [ShapeTable.max_dense_props]V = undefined; if (c.isDense()) { const kn_len = ShapeT" ++
    "able.fillKeys(c.shape_id, dkbuf[0..items.len]); for (dkbuf[0..kn_len]) |kv| { const kn = LangOps" ++
    ".ownKeyName(kv.asStr().bytes) orelse continue; if (skip_error_hidden and LangOps.isErrorHiddenKe" ++
    "y(c, kn)) continue; seen.append(allocator, kn) catch @panic(\"out of memory\"); if (arrayIndex(k" ++
    "n) != null) nc += 1; } } var i: usize = if (c.isDense()) items.len else 0; while (i < items.len)" ++
    " : (i += 2) { if (!items[i].isStr()) continue; const kn = LangOps.ownKeyName(items[i].asStr().by" ++
    "tes) orelse continue; if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kn)) continue; var d" ++
    "up = false; for (seen.items) |prev| if (eq(u8, prev, kn)) { dup = true; break; }; if (dup) conti" ++
    "nue; seen.append(allocator, kn) catch @panic(\"out of memory\"); if (arrayIndex(kn) != null) nc " ++
    "+= 1; } const out_k = allocator.alloc(V, seen.items.len) catch @panic(\"out of memory\"); if (nc" ++
    " == 0) { for (seen.items, 0..) |kn, k| out_k[k] = RtHelpers.makeStr(kn); return out_k; } const i" ++
    "dxs = allocator.alloc(IndexPair, nc) catch @panic(\"out of memory\"); defer allocator.free(idxs)" ++
    "; var ni: usize = 0; var si: usize = nc; for (seen.items, 0..) |kn, p| { if (arrayIndex(kn)) |id" ++
    "x| { idxs[ni] = .{ .index = idx, .pos = p }; ni += 1; } else { out_k[si] = RtHelpers.makeStr(kn)" ++
    "; si += 1; } } std.mem.sort(IndexPair, idxs, {}, lessIndex); for (idxs, 0..) |ip, k| out_k[k] = " ++
    "RtHelpers.makeStr(seen.items[ip.pos]); return out_k; } };\n";

pub const node_path_dispatch_stub =
    "const NodeDispatch = struct { fn callPathMode(comptime suffix: []const u8, comptime win: bool, a" ++
    "rgs: []const V) ?V { if (comptime std.mem.eql(u8, suffix, \"sep\")) { Builtins.release(args); re" ++
    "turn NodePath.sepStr(win); } if (comptime std.mem.eql(u8, suffix, \"delimiter\")) { Builtins.rel" ++
    "ease(args); return NodePath.delimStr(win); } if (comptime std.mem.eql(u8, suffix, \"isAbsolute\"" ++
    ")) return NodePath.isAbsolute(args, win); if (comptime std.mem.eql(u8, suffix, \"normalize\")) r" ++
    "eturn NodePath.normalize(args, win); if (comptime std.mem.eql(u8, suffix, \"join\")) return Node" ++
    "Path.join(args, win); if (comptime std.mem.eql(u8, suffix, \"resolve\")) return NodePath.resolve" ++
    "(args, win); if (comptime std.mem.eql(u8, suffix, \"dirname\")) return NodePath.dirname(args, wi" ++
    "n); if (comptime std.mem.eql(u8, suffix, \"basename\")) return NodePath.basename(args, win); if " ++
    "(comptime std.mem.eql(u8, suffix, \"extname\")) return NodePath.extname(args, win); if (comptime" ++
    " std.mem.eql(u8, suffix, \"parse\")) return NodePath.parse(args, win); if (comptime std.mem.eql(" ++
    "u8, suffix, \"format\")) return NodePath.format(args, win); if (comptime std.mem.eql(u8, suffix," ++
    " \"relative\")) return NodePath.relative(args, win); if (comptime std.mem.eql(u8, suffix, \"toNa" ++
    "mespacedPath\")) return NodePath.toNamespacedPath(args, win); if (comptime std.mem.eql(u8, suffi" ++
    "x, \"matchesGlob\")) return NodePath.matchesGlob(args, win); return null; } fn call(comptime nam" ++
    "e: []const u8, args: []const V) ?V { if (comptime std.mem.startsWith(u8, name, \"path_\")) retur" ++
    "n callPathMode(name[5..], NodePath.native_win, args); if (comptime std.mem.startsWith(u8, name, " ++
    "\"posix_\")) return callPathMode(name[6..], false, args); if (comptime std.mem.startsWith(u8, na" ++
    "me, \"win32_\")) return callPathMode(name[6..], true, args); return null; } fn readExtended(_: *" ++
    "Collection) ?V { return null; } fn dropExtended(_: *Collection) void { unreachable; } fn getExte" ++
    "ndedProperty(_: *Collection, _: []const u8) ?V { return null; } fn reachesExtended(_: *Collectio" ++
    "n, _: *Collection) bool { return false; } fn extendedMethod(comptime _: []const u8, _: V, _: []c" ++
    "onst V) V { unreachable; } };\n";

pub const class_stub =
    "const Class = struct { const Kind = enum { ctor, method, static_method, getter, setter, static_g" ++
    "etter, static_setter, fields, statics }; const Method = struct { kind: Kind, name: []const u8, c" ++
    "ode: *const fn (Frame) V }; parent: ?usize = null, builtin_error: ?[]const u8 = null, methods: [" ++
    "]const Method = &.{}, inst_shape: u32 = 0, cls_shape: u32 = 0, has_accessors: bool = false, var " ++
    "table: [1]Class = @splat(.{}); var proto_epoch: u32 = 1; fn bumpProtoEpoch() void {} fn find(_: " ++
    "usize, _: Kind, _: []const u8) ?Method { return null; } fn findMethod(_: usize, _: bool, _: []co" ++
    "nst u8) ?Method { return null; } fn call(_: []const u8, _: usize, base: V, args: []const V) V { " ++
    "base.drop(); Builtins.release(args); return .undef; } fn instance(v: V, c: V) V { v.drop(); c.dr" ++
    "op(); return boolean(false); } fn findAccessor(_: usize, _: bool, _: bool, _: []const u8) ?Metho" ++
    "d { return null; } fn hasDynProps(_: usize) bool { return false; } fn canCacheSet(_: usize) bool" ++
    " { return false; } fn lookupSymbol(_: *Collection, _: u64, _: V) ?V { return null; } fn lookupDy" ++
    "nProp(_: *Collection, _: []const u8, _: V) ?V { return null; } };\nconst ClassArray = struct { f" ++
    "n initBuiltinArray(_: anytype, _: anytype) void {} };\nconst ClassCache = struct { fn cleanupPar" ++
    "entCalls() void {} fn lookupSymbol(_: *Collection, _: u64, _: V) ?V { return null; } fn lookup" ++
    "DynProp(_: *Collection, _: []const u8, _: V) ?V { return null; } };\n";

pub const obj_extra_stub =
    "const ErrorExtra = struct {}; const ObjectExtra = struct { fn getPrototypeOf(args: []const V) V " ++
    "{ Builtins.release(args); return .nil; } }; const SetExtra = struct { fn setMethodExtra(comptime" ++
    " _: []const u8, _: V, _: []const V) ?V { return null; } }; const RegexEscape = struct {}; const " ++
    "Es2025Extra = struct { fn objCtor(_: Frame) V { unreachable; } fn isObjectInstance(_: V) bool { " ++
    "return false; } fn populateProto(comptime _: usize, _: *Collection) void {} fn cleanupWeakCtors(" ++
    ") void {} fn onProtoFreed(_: u64) void {} fn lookupWeakCtor(_: u64) ?V { return null; } fn detac" ++
    "hProtoCtor(_: *Collection, _: V) bool { return false; } fn tryAssignWeakCtor(_: *Collection, _: " ++
    "V) bool { return false; } fn registerWeakCtor(_: *Collection, _: Callable) void {} }; const Es20" ++
    "25Disposable = struct {}; const ReflectOps = struct {}; const FuncProtoOps = struct { fn method(" ++
    "comptime _: []const u8, _: V, _: []const V) V { return str(\"function () { [native code] }\"); }" ++
    " }; const ObjectProtoOps = struct { fn toStringCall(args: []const V) V { Builtins.release(args);" ++
    " return str(\"[object Object]\"); } }; const LegacyGlobals = struct {}; const NavigatorOps = str" ++
    "uct {};\n";

pub const obj_min_stub =
    "const ErrorExtra = struct {}; const ObjectExtra = struct {}; const SetExtra = struct {}; const R" ++
    "egexEscape = struct {}; const Es2025Extra = struct {}; const Es2025Disposable = struct {}; const" ++
    " ReflectOps = struct {}; const FuncProtoOps = struct {}; const ObjectProtoOps = struct {}; const" ++
    " LegacyGlobals = struct {}; const NavigatorOps = struct {}; ";

pub const async_min_stub =
    "const PromiseState = opaque {}; const AsyncFrame = opaque {}; const PromiseBuiltin = struct {}; " ++
    "const GeneratorOps = struct {}; const AsyncIterOps = struct {}; const PromiseComb = struct {}; c" ++
    "onst Microtasks = struct {}; const EventLoop = struct {}; const PerfHooks = struct {}; const Tim" ++
    "erHandles = struct {}; const PerfEntries = struct {}; const PerfHist = struct { fn cleanup() voi" ++
    "d {} }; const TimersPromises = struct {}; const IoPool = struct { const DoneJob = opaque {}; con" ++
    "st OpKind = enum {}; const work_alloc = std.heap.smp_allocator; fn dupeBytes(_: []const u8) []u8" ++
    " { unreachable; } fn submit(_: anytype) void { unreachable; } fn hasActive() bool { return false" ++
    "; } fn poll() bool { return false; } fn cleanup() void {} };\n";

pub const gen_stub =
    "const GeneratorOps = struct { pub const IterStep = struct { value: V, done: bool }; pub fn syncS" ++
    "tepRaw(_: *Collection, _: AsyncFrame.ReqKind, _: V) IterStep { unreachable; } fn finishGen(_: *A" ++
    "syncFrame, _: V, _: bool) void { unreachable; } fn iterNextStep(_: V) ?V { unreachable; } fn met" ++
    "hod(comptime _: []const u8, _: V, _: []const V) V { unreachable; } fn selfIterThunk(_: Frame) V " ++
    "{ unreachable; } }; const AsyncIterOps = struct {};\n";

pub const promise_comb_stub =
    "const PromiseComb = struct { fn resolve(args: []const V) V { if (!use_arc) fail(\"Promise and as" ++
    "ync require ARC\"); defer Builtins.release(args); return PromiseBuiltin.resolveValue(Builtins.ar" ++
    "g(args, 0).read()); } fn reject(args: []const V) V { if (!use_arc) fail(\"Promise and async requ" ++
    "ire ARC\"); defer Builtins.release(args); const p = Collection.makePromise(); PromiseBuiltin.rej" ++
    "ectPromise(p.asCol(), Builtins.arg(args, 0).read()); return p; } };\n";

pub const timers_stub =
    "const PerfHooks = struct { fn init() void {} }; const TimerHandles = struct { fn extractHandleId" ++
    "(_: V, comptime _: []const u8) ?u64 { return null; } fn cleanup() void {} }; const TimersPromise" ++
    "s = struct {};\n";

pub const fs_os_stub =
    "const EmbedVfs = struct { fn lookupFile(_: []const u8) ?[]const u8 { return null; } " ++
    "fn exists(_: []const u8) bool { return false; } " ++
    "fn isDirectory(_: []const u8) bool { return false; } }; " ++
    "const NodeFs = struct { fn throwFsError(_: anyerror, _: []const u8, _: []const u8) V { unreachab" ++
    "le; } }; const NodeFsExtra = struct {}; const FsFdTable = struct { const Entry = struct { writab" ++
    "le: bool = false }; var table: std.AutoHashMapUnmanaged(i32, Entry) = .empty; fn writeBytesAt(_:" ++
    " *Entry, _: []const u8, _: ?u64) ?usize { unreachable; } fn cleanup() void {} }; const FsDirObj " ++
    "= struct { closed: bool = true, fn deinit(_: *FsDirObj) void { unreachable; } fn getProperty(_: " ++
    "*FsDirObj, _: []const u8) ?V { unreachable; } fn method(comptime _: []const u8, _: V, _: []const" ++
    " V) V { unreachable; } }; const FsFileHandleObj = struct { fn deinit(_: *FsFileHandleObj) void {" ++
    " unreachable; } fn getProperty(_: *FsFileHandleObj, _: []const u8) ?V { unreachable; } fn method" ++
    "(comptime _: []const u8, _: V, _: []const V) V { unreachable; } }; const FsHandleExtra = struct " ++
    "{}; const NodeFsHigh = struct {}; const NodeFs37 = struct { fn cleanup() void {} }; const NodeFs" ++
    "39 = struct {}; ";

pub const fs_min_stub =
    "const EmbedVfs = struct { fn lookupFile(_: []const u8) ?[]const u8 { return null; } " ++
    "fn exists(_: []const u8) bool { return false; } " ++
    "fn isDirectory(_: []const u8) bool { return false; } }; " ++
    "const NodeFs = struct {}; const NodeFsExtra = struct {}; const FsFdTable = struct {}; const FsDi" ++
    "rObj = opaque {}; const FsFileHandleObj = opaque {}; const FsHandleExtra = struct {}; const Node" ++
    "FsHigh = struct {}; const NodeFs37 = struct { fn cleanup() void {} }; const NodeFs39 = struct {}" ++
    "; ";

pub const fs_cb_stub =
    "const NodeFsCb = struct { fn call(comptime _: []const u8, _: []const V) ?V { return null; } }; c" ++
    "onst NodeFsWatch = struct {}; ";

pub const proxy_stub =
    "const ProxyObj = opaque {}; const ProxyOps = struct { fn isProxy(_: V) bool { return false; } fn" ++
    " cleanup() void {} }; const ProxyHooks = struct {}; ";

pub const regex_stub =
    "const RegexObject = opaque {}; const RegexExt = struct {}; const RegexBuiltin = struct {}; const" ++
    " RegexVm = struct {}; const RegexAscii = struct {}; const RegexCache = struct { fn cleanup() voi" ++
    "d {} }; const RegexStrMethods = struct { fn tryAsciiRegexMethod(comptime _: []const u8, _: V, _:" ++
    " []const u8, _: []const V) ?V { return null; } }; ";

pub const binary_stub =
    "const ByteView = opaque {}; const TextCodec = opaque {}; const ArrayBufferObj = opaque {}; const" ++
    " TypedArrayObj = struct { const ElemKind = enum { int8, uint8_clamped, int16, uint16, int32, uin" ++
    "t32, float16, float32, float64, bigint64, biguint64 }; }; const DataViewObj = opaque {}; const B" ++
    "lobObj = opaque {}; const StringDecoderObj = opaque {}; const BufferBuiltin = struct {}; const B" ++
    "ufferOps = struct {}; const BufferExtra = struct {}; const BufferVarInt = struct {}; const BigIn" ++
    "tTypedArray = struct {}; const BinaryViews = struct {}; const ArrayBufferTransfer = struct {}; c" ++
    "onst ObjectUrlRegistry = struct {}; const BufferEs2025 = struct {}; const TextCodecBuiltin = str" ++
    "uct {}; const BlobBuiltin = struct {}; const StringDecoderBuiltin = struct {}; " ++
    "const SharedArrayBufferBuiltin = struct {}; const AtomicsBuiltin = struct {};\n";

pub const url_stub =
    "const UrlObject = opaque {}; const SearchParams = opaque {}; const UrlBuiltin = struct {}; const" ++
    " UrlParamsBuiltin = struct {}; const UrlExtra = struct {}; const UrlPatternOps = struct {}; ";

pub const crypto_stub =
    "const CryptoHasher = opaque {}; const CryptoCipherObj = opaque {}; const NodeCrypto = struct {};" ++
    " const NodeCryptoCipher = struct {}; const Aes192 = struct {}; const NodeCryptoAsync = struct {}" ++
    "; ";

pub const crypto_asym_stub =
    "const CryptoKeyObj = opaque {}; const CryptoSignObj = opaque {}; const CryptoEcdhObj = opaque {}" ++
    "; const CryptoDhObj = opaque {}; const X509CertObj = opaque {}; const NodeCryptoAsym = struct {}" ++
    "; const NodeCryptoEc = struct {}; const WebCryptoSubtle = struct {}; const NodeCryptoSign = stru" ++
    "ct {}; const CryptoPrime = struct {}; const WebCryptoExtra = struct {}; ";

pub const events_stub =
    "const EventEmitterObj = opaque {}; const EventObj = opaque {}; const EventTargetObj = opaque {};" ++
    " const AbortSignalObj = opaque {}; const AbortControllerObj = opaque {}; const NodeEvents = stru" ++
    "ct {}; const NodeEventsExtra = struct {}; const WebEventsBuiltin = struct {}; const AbortBuiltin" ++
    " = struct {}; const ProcessEvents = struct {};\n";

pub const http_web_stub =
    "const HeadersObject = opaque {}; const RequestObject = opaque {}; const ResponseObject = opaque " ++
    "{}; const FormDataObj = opaque {}; const HeadersBuiltin = struct {}; const RequestBuiltin = stru" ++
    "ct {}; const ResponseBuiltin = struct {}; const FormDataBuiltin = struct {}; const FetchBuiltin " ++
    "= struct {}; const FetchRuntime = struct {};\n";

pub const http_node_stub =
    "const HttpServer = opaque {}; const HttpIncoming = opaque {}; const HttpServerRes = opaque {}; c" ++
    "onst HttpClientReq = opaque {}; const HttpNbIo = struct {}; const NodeHttpServer = struct {}; co" ++
    "nst HttpServerRuntime = struct {}; const NodeHttpClient = struct {}; const HttpClientRuntime = s" ++
    "truct {}; const NodeHttpAgent = struct { fn isHttpClassInstance(_: []const u8, _: V) bool { retu" ++
    "rn false; } fn cleanup() void {} };\n";

pub const mod_builtin_stub =
    "const NodeModuleExtra = struct {}; const NodeSourceMap = struct {}; const NodeModuleHooks = stru" ++
    "ct { fn cleanup() void {} }; ";

pub const child_proc_stub =
    "const ChildProcessObj = opaque {}; const ChildStreamObj = opaque {}; const NodeChildProcess = st" ++
    "ruct {}; const ChildProcessRuntime = struct {}; const NodeCpAsync = struct {}; ";

pub const cp_ipc_stub =
    "const NodeCpIpc = struct { fn ensureChildIpc() void {} fn processHasChannel() bool { return fals" ++
    "e; } fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {" ++
    "} }; ";

pub const net_stub =
    "const NetServerObj = opaque {}; const NetSocketObj = opaque {}; const DgramSocketObj = opaque {}" ++
    "; const NetSocketAddrObj = opaque {}; const NetBlockListObj = opaque {}; const NodeNet = struct " ++
    "{}; const NetRuntime = struct {}; const NetUnix = struct {}; fn netWakeLoop() void {} fn wakeLoo" ++
    "pbackAddr(_: std.Io.net.IpAddress) std.Io.net.IpAddress { unreachable; } const NodeDgram = struc" ++
    "t {}; const DgramRuntime = struct {}; const NodeDns = struct {}; const DnsRuntime = struct {}; c" ++
    "onst NodeDnsExtra = struct {}; const DnsWire = struct {}; const DnsRecordRuntime = struct {}; co" ++
    "nst NodeDnsRecords = struct {}; ";

pub const streams_stub =
    "const NodeStreamObj = struct { const Role = enum { readable, writable, duplex, transform, passth" ++
    "rough }; }; const ReadlineObj = opaque {}; const WebStreamObj = struct { const Kind = enum { rea" ++
    "dable, writable, transform, compression, decompression }; }; const NodeStream = struct {}; const" ++
    " NodeStreamOps = struct {}; const StreamBp = struct {}; const StreamPipeline = struct {}; const " ++
    "StreamRuntime = struct {}; const NodeStreamIo = struct {}; const NodeReadline = struct {}; const" ++
    " ReadlineRuntime = struct {}; const NodeStreamExtra = struct {}; const NodeReadlineExtra = struc" ++
    "t {}; const WebStreams = struct {}; const WebStreamOps = struct {}; const WebStreamRuntime = str" ++
    "uct {}; const StreamWebInterop = struct {}; ";

pub const extra35_stub =
    "const HttpValidation = struct {}; const UtilAborted = struct {}; const TracingChannelOps = struc" ++
    "t {}; const PerfObserverOps = struct { fn notify(_: V) void {} fn cleanup() void {} }; ";

pub const als_diag_stub =
    "const DiagChannelObj = opaque {}; const AsyncLocalObj = opaque {}; const AsyncCtxSnapshot = opaq" ++
    "ue {}; const NodeStreamConsumers = struct {}; const NodeDiagChannel = struct {}; const DiagChann" ++
    "elRuntime = struct {}; const NodeAsyncHooks = struct {}; const AsyncLocalRuntime = struct {}; co" ++
    "nst AsyncHooksRuntime = struct { fn cleanup() void {} }; const AsyncResourceOps = struct {}; ";

pub const util_web_stub =
    "const ConsoleObj = opaque {}; const MimeTypeObj = opaque {}; const MimeParamsObj = opaque {}; co" ++
    "nst NodeUtil = struct {}; const NodeUtilExtra = struct {}; const NodeUtilTypesExtra = struct {};" ++
    " const NodeUtilMore = struct {}; const NodeUtil39 = struct {}; const NodeAssert = struct {}; con" ++
    "st NodeAssertExtra = struct {}; const NodeParseArgs = struct {}; const NodeQuerystring = struct " ++
    "{}; const WebGlobals = struct {}; const ConsoleExtra = struct { const group_depth: usize = 0; fn" ++
    " cleanup() void {} }; const NodeTty = struct {}; const NodeTtyStreams = struct { fn cleanup() vo" ++
    "id {} }; const NodeConsole = struct {}; const NodePunycode = struct {}; ";

pub const mc_stub =
    "const MessageChannelObj = opaque {}; const MessagePortObj = opaque {}; const BroadcastChannelObj" ++
    " = opaque {}; const MessageChannelBuiltin = struct {}; const MessageChannelRuntime = struct {}; " ++
    "const WorkerPortBridge = struct {}; const WorkerBuiltin = struct { fn initWorkerSide() void {} f" ++
    "n isMainThread() bool { return true; } fn onUncaughtError(_: V) void {} fn poll() bool { return " ++
    "false; } fn hasActive() bool { return false; } fn cleanup() void {} fn isWorker(_: V) bool { ret" ++
    "urn false; } }; const BroadcastRuntime = struct {}; const BroadcastChannelBuiltin = struct {}; ";

pub const tls_stub =
    "const TlsStream = opaque {}; const TlsSocketObj = opaque {}; const NodeTls = struct {}; const Tl" ++
    "sRuntime = struct {}; ";

pub const tls_server_stub =
    "const NodeTlsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return fa" ++
    "lse; } fn cleanup() void {} }; ";

pub const https_server_stub =
    "const NodeHttpsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return " ++
    "false; } fn cleanup() void {} }; ";

pub const http2_stub =
    "const NodeHttp2Constants = struct {}; const NodeHttp2 = struct { fn pump() bool { return false; " ++
    "} fn hasPending() bool { return false; } fn cleanup() void {} }; ";

pub const ws_stub =
    "const WebSocketObj = opaque {}; const WebSocketBuiltin = struct {}; const WebSocketRuntime = str" ++
    "uct {}; ";

pub const test_rt_stub =
    "const TestCtxObj = opaque {}; const TestMockObj = opaque {}; const NodeTest = struct {}; const T" ++
    "estRuntime = struct {}; const NodeTestMock = struct {}; const NodeTestPro = struct {};\n";

pub const perf_stub =
    "const PerfEntries = struct { fn cleanup() void {} }; " ++
    "const PerfHist = struct { fn cleanup() void {} };\n";
