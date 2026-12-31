// Extended node:sqlite APIs: backup(), DatabaseSync.function/aggregate/createSession/applyChangeset, and Session.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeSqlite = _zls.NodeSqlite;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeSqliteExtra = struct {
    const Sqlite3 = NodeSqlite.Sqlite3;
    const Sqlite3Backup = opaque {};
    const Sqlite3Ctx = opaque {};
    const Sqlite3Val = opaque {};
    const Sqlite3Session = opaque {};

    const SQLITE_OK = NodeSqlite.SQLITE_OK;
    const SQLITE_ERROR: c_int = 1;
    const SQLITE_ABORT: c_int = 4;
    const SQLITE_BUSY: c_int = 5;
    const SQLITE_LOCKED: c_int = 6;
    const SQLITE_DONE = NodeSqlite.SQLITE_DONE;
    const SQLITE_UTF8: c_int = 1;
    const SQLITE_DETERMINISTIC: c_int = 0x000000800;
    const SQLITE_DIRECTONLY: c_int = 0x000080000;
    const SQLITE_CHANGESET_OMIT: c_int = 0;
    const SQLITE_CHANGESET_REPLACE: c_int = 1;
    const SQLITE_CHANGESET_ABORT: c_int = 2;

    const FuncCb = *const fn (*Sqlite3Ctx, c_int, ?[*]?*Sqlite3Val) callconv(.c) void;
    const FinalCb = *const fn (*Sqlite3Ctx) callconv(.c) void;
    const DestroyCb = *const fn (?*anyopaque) callconv(.c) void;
    const FilterCb = *const fn (?*anyopaque, [*:0]const u8) callconv(.c) c_int;
    const ConflictCb = *const fn (?*anyopaque, c_int, ?*anyopaque) callconv(.c) c_int;

    extern "c" fn sqlite3_backup_init(pDest: *Sqlite3, zDestName: [*:0]const u8, pSource: *Sqlite3, zSourceName: [*:0]const u8) ?*Sqlite3Backup;
    extern "c" fn sqlite3_backup_step(p: *Sqlite3Backup, nPage: c_int) c_int;
    extern "c" fn sqlite3_backup_finish(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_backup_remaining(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_backup_pagecount(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_create_function_v2(db: *Sqlite3, zFunctionName: [*:0]const u8, nArg: c_int, eTextRep: c_int, pApp: ?*anyopaque, xFunc: ?FuncCb, xStep: ?FuncCb, xFinal: ?FinalCb, xDestroy: ?DestroyCb) c_int;
    extern "c" fn sqlite3_create_window_function(db: *Sqlite3, zFunctionName: [*:0]const u8, nArg: c_int, eTextRep: c_int, pApp: ?*anyopaque, xStep: ?FuncCb, xFinal: ?FinalCb, xValue: ?FinalCb, xInverse: ?FuncCb, xDestroy: ?DestroyCb) c_int;
    extern "c" fn sqlite3_user_data(ctx: *Sqlite3Ctx) ?*anyopaque;
    extern "c" fn sqlite3_aggregate_context(ctx: *Sqlite3Ctx, nBytes: c_int) ?*anyopaque;
    extern "c" fn sqlite3_value_type(val: *Sqlite3Val) c_int;
    extern "c" fn sqlite3_value_int64(val: *Sqlite3Val) i64;
    extern "c" fn sqlite3_value_double(val: *Sqlite3Val) f64;
    extern "c" fn sqlite3_value_text(val: *Sqlite3Val) ?[*]const u8;
    extern "c" fn sqlite3_value_blob(val: *Sqlite3Val) ?[*]const u8;
    extern "c" fn sqlite3_value_bytes(val: *Sqlite3Val) c_int;
    extern "c" fn sqlite3_result_null(ctx: *Sqlite3Ctx) void;
    extern "c" fn sqlite3_result_int64(ctx: *Sqlite3Ctx, val: i64) void;
    extern "c" fn sqlite3_result_double(ctx: *Sqlite3Ctx, val: f64) void;
    extern "c" fn sqlite3_result_text(ctx: *Sqlite3Ctx, val: [*]const u8, len: c_int, dest: NodeSqlite.SqliteDestructor) void;
    extern "c" fn sqlite3_result_blob(ctx: *Sqlite3Ctx, val: ?[*]const u8, len: c_int, dest: NodeSqlite.SqliteDestructor) void;
    extern "c" fn sqlite3_result_error(ctx: *Sqlite3Ctx, msg: [*]const u8, len: c_int) void;
    extern "c" fn sqlite3_result_error_nomem(ctx: *Sqlite3Ctx) void;
    extern "c" fn sqlite3session_create(db: *Sqlite3, zDb: [*:0]const u8, ppSession: *?*Sqlite3Session) c_int;
    extern "c" fn sqlite3session_delete(pSession: *Sqlite3Session) void;
    extern "c" fn sqlite3session_attach(pSession: *Sqlite3Session, zTab: ?[*:0]const u8) c_int;
    extern "c" fn sqlite3session_changeset(pSession: *Sqlite3Session, pnChangeset: *c_int, ppChangeset: *?*anyopaque) c_int;
    extern "c" fn sqlite3session_patchset(pSession: *Sqlite3Session, pnPatchset: *c_int, ppPatchset: *?*anyopaque) c_int;
    extern "c" fn sqlite3changeset_apply(db: *Sqlite3, nChangeset: c_int, pChangeset: ?*const anyopaque, xFilter: ?FilterCb, xConflict: ?ConflictCb, pCtx: ?*anyopaque) c_int;

    const FuncOpts = struct { flags: c_int, use_bigint: bool, varargs: bool };
    const UdfCtx = struct { fn_val: V, use_bigint: bool };
    const AggCtx = struct { start_val: V, step_fn: V, result_fn: ?V, inverse_fn: ?V, use_bigint: bool };
    const AggState = struct { inited: bool, failed: bool, acc: V };
    const SessionState = struct { id: u64, db_id: u64, handle: ?*Sqlite3Session = null };
    const ApplyCtx = struct { filter_fn: ?V = null, conflict_fn: ?V = null, js_threw: bool = false };
    const BackupOpts = struct { source: []const u8 = "main", target: []const u8 = "main", rate: c_int = 100, progress: ?Callable = null };

    var sessions: std.ArrayList(SessionState) = .empty;

    fn dupeZ(s: []const u8) [:0]u8 {
        return allocator.dupeZ(u8, s) catch @panic("out of memory");
    }
    fn readOptStr(obj: *Collection, key: []const u8, out: *?[]const u8, allow_nil: bool, msg: []const u8) bool {
        const sl = obj.lookup(key) orelse return true;
        if (sl.*.isUndef() or (allow_nil and sl.*.isNil())) return true;
        if (!sl.*.isStr()) return NodeSqlite.failBool(NodeSqlite.throwType(msg));
        out.* = sl.asStr().bytes;
        return true;
    }
    fn readOptFn(obj: *Collection, key: []const u8, out: *?V, msg: []const u8) bool {
        const sl = obj.lookup(key) orelse return true;
        if (sl.*.isUndef()) return true;
        if (!sl.*.isCall()) return NodeSqlite.failBool(NodeSqlite.throwType(msg));
        out.* = sl.*;
        return true;
    }
    fn closeDbSessions(db_id: u64) void {
        for (sessions.items) |*s| if (s.db_id == db_id) if (s.handle) |h| {
            sqlite3session_delete(h);
            s.handle = null;
        };
    }
    fn freeRowCache(rc_opt: *?NodeSqlite.RowCache) void {
        const rc = rc_opt.* orelse return;
        for (rc.key_vals) |kv| kv.drop();
        allocator.free(rc.key_vals);
        allocator.free(rc.slot_map);
        rc_opt.* = null;
    }
    fn ensureRowCache(st: *NodeSqlite.StmtState, stmt: *NodeSqlite.Sqlite3Stmt, count: usize) *const NodeSqlite.RowCache {
        if (st.row_cache) |*c| if (c.col_count == count) return c;
        freeRowCache(&st.row_cache);
        const slot_map = allocator.alloc(u32, count) catch @panic("out of memory");
        var keys: std.ArrayList(V) = .empty;
        var shape: u32 = ShapeTable.empty_obj_shape;
        var has_dups = false;
        var has_special = false;
        for (0..count) |i| {
            const cname = if (NodeSqlite.sqlite3_column_name(stmt, @intCast(i))) |p| std.mem.span(p) else "";
            var found: ?usize = null;
            for (keys.items, 0..) |kv, k| if (std.mem.eql(u8, kv.asStr().bytes, cname)) {
                found = k;
                break;
            };
            if (found) |k| {
                has_dups = true;
                slot_map[i] = @intCast(k * 2 + 1);
            } else {
                const kv = RtHelpers.makeStr(cname);
                _ = String.isAscii(kv.asStr());
                if (cname.len > 0 and cname[0] == 0) has_special = true;
                if (shape != ShapeTable.dict_shape) shape = ShapeTable.transition(shape, cname);
                slot_map[i] = @intCast(keys.items.len * 2 + 1);
                keys.append(allocator, kv) catch @panic("out of memory");
            }
        }
        const key_vals = keys.toOwnedSlice(allocator) catch @panic("out of memory");
        st.row_cache = .{ .col_count = count, .unique_count = key_vals.len, .shape_id = if (has_special) ShapeTable.dict_shape else shape, .has_dups = has_dups, .has_special = has_special, .key_vals = key_vals, .slot_map = slot_map };
        return &st.row_cache.?;
    }
    fn readRowObj(st: *NodeSqlite.StmtState, stmt: *NodeSqlite.Sqlite3Stmt, count: usize) ?V {
        const cache = ensureRowCache(st, stmt, count);
        Collection.next_id += 1;
        const obj = Collection.create(.object, cache.unique_count * 2, Collection.next_id);
        for (cache.key_vals, 0..) |kv, k| obj.items[k * 2] = kv.read();
        for (cache.key_vals, 0..) |_, k| obj.items[k * 2 + 1] = .undef;
        for (0..count) |i| {
            const val = NodeSqlite.readColValue(stmt, @intCast(i), st.read_bigints) orelse {
                V.drop(.{ .collection = obj });
                return null;
            };
            if (cache.has_dups) obj.items[cache.slot_map[i]].replace(val) else obj.items[i * 2 + 1] = val;
        }
        if (cache.has_special) for (cache.key_vals) |kv| obj.noteSpecialKey(kv.asStr().bytes);
        obj.shape_id = cache.shape_id;
        return .{ .collection = obj };
    }
    fn cleanupSessions() void {
        for (sessions.items) |s| if (s.handle) |h| sqlite3session_delete(h);
        sessions.deinit(allocator);
        sessions = .empty;
    }

    fn sqlValToV(val: *Sqlite3Val, use_bigint: bool) ?V {
        return switch (sqlite3_value_type(val)) {
            NodeSqlite.SQLITE_NULL => .nil,
            NodeSqlite.SQLITE_INTEGER => NodeSqlite.int64ToV(sqlite3_value_int64(val), use_bigint),
            NodeSqlite.SQLITE_FLOAT => num(sqlite3_value_double(val)),
            NodeSqlite.SQLITE_TEXT => blk: {
                const ptr = sqlite3_value_text(val);
                const n = sqlite3_value_bytes(val);
                break :blk if (ptr == null or n <= 0) str("") else RtHelpers.makeStr(ptr.?[0..@intCast(n)]);
            },
            NodeSqlite.SQLITE_BLOB => blk: {
                const ptr = sqlite3_value_blob(val);
                const n = sqlite3_value_bytes(val);
                if (comptime !feat.binary) break :blk Collection.make(true, &.{});
                const raw = if (ptr == null or n <= 0) allocator.alloc(u8, 0) catch @panic("out of memory") else allocator.dupe(u8, ptr.?[0..@intCast(n)]) catch @panic("out of memory");
                break :blk BufferBuiltin.makeFromRaw(raw, false);
            },
            else => .nil,
        };
    }
    fn convertSqlArgs(argv_c: ?[*]?*Sqlite3Val, argc: usize, use_bigint: bool, dst: []V) bool {
        if (argc == 0) return true;
        const arr = argv_c orelse return true;
        for (0..argc) |i| dst[i] = if (arr[i]) |val| (sqlValToV(val, use_bigint) orelse {
            Builtins.release(dst[0..i]);
            return false;
        }) else .nil;
        return true;
    }
    fn setSqliteResult(sctx: *Sqlite3Ctx, val: V) void {
        switch (val) {
            .nil, .undef => sqlite3_result_null(sctx),
            .num => |n| if (std.math.isFinite(n) and @trunc(n) == n and n >= -0x1p63 and n < 0x1p63) sqlite3_result_int64(sctx, @intFromFloat(n)) else sqlite3_result_double(sctx, n),
            .str => |s| if (s.bytes.len > NodeSqlite.max_c_int) sqlite3_result_error(sctx, "String value is too large", -1) else sqlite3_result_text(sctx, if (s.bytes.len == 0) "".ptr else s.bytes.ptr, @intCast(s.bytes.len), NodeSqlite.SQLITE_TRANSIENT),
            .collection => |c| {
                if (comptime feat.bigint) if (c.kind == .bigint) {
                    if (c.data.bigint.?.toI64Exact()) |i| sqlite3_result_int64(sctx, i) else sqlite3_result_error(sctx, "BigInt value is too large", -1);
                    return;
                };
                if (comptime feat.binary) if (BinaryViews.extractBytes(val)) |bytes| {
                    if (bytes.len > NodeSqlite.max_c_int) sqlite3_result_error(sctx, "Blob value is too large", -1) else sqlite3_result_blob(sctx, if (bytes.len == 0) "".ptr else bytes.ptr, @intCast(bytes.len), NodeSqlite.SQLITE_TRANSIENT);
                    return;
                };
                sqlite3_result_error(sctx, "Returned JavaScript value cannot be converted to a SQLite value", -1);
            },
            else => sqlite3_result_error(sctx, "Returned JavaScript value cannot be converted to a SQLite value", -1),
        }
    }
    fn reportPendingErr(sctx: *Sqlite3Ctx) void {
        const err = Flow.caught();
        defer err.drop();
        var buf: [64]u8 = undefined;
        const msg: []const u8 = blk: {
            if (err.isCol() and err.asCol().kind == .object) if (err.asCol().lookup("message")) |ms| if (ms.*.isStr()) break :blk ms.asStr().bytes;
            break :blk err.text(&buf);
        };
        if (msg.len == 0) sqlite3_result_error(sctx, "JavaScript function threw an error", -1) else sqlite3_result_error(sctx, msg.ptr, @intCast(@min(msg.len, NodeSqlite.max_c_int)));
    }
    fn parseFuncOpts(opts_v: V) ?FuncOpts {
        var out = FuncOpts{ .flags = SQLITE_UTF8, .use_bigint = false, .varargs = false };
        if (opts_v.isUndef()) return out;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeSqlite.failNull(FuncOpts, NodeSqlite.throwType("The \"options\" argument must be of type object"));
        const o = opts_v.asCol();
        if (NodeSqlite.parseOptBool(o, "deterministic", false) orelse return null) out.flags |= SQLITE_DETERMINISTIC;
        if (NodeSqlite.parseOptBool(o, "directOnly", false) orelse return null) out.flags |= SQLITE_DIRECTONLY;
        out.use_bigint = NodeSqlite.parseOptBool(o, "useBigIntArguments", false) orelse return null;
        out.varargs = NodeSqlite.parseOptBool(o, "varargs", false) orelse return null;
        return out;
    }

    fn udfDestroy(p: ?*anyopaque) callconv(.c) void {
        const ctx: *UdfCtx = @ptrCast(@alignCast(p orelse return));
        ctx.fn_val.drop();
        allocator.destroy(ctx);
    }
    fn udfFunc(sctx: *Sqlite3Ctx, argc_c: c_int, argv_c: ?[*]?*Sqlite3Val) callconv(.c) void {
        const ctx: *UdfCtx = @ptrCast(@alignCast(sqlite3_user_data(sctx) orelse return));
        const argc: usize = if (argc_c > 0) @intCast(argc_c) else 0;
        var stack_args: [16]V = undefined;
        const heap_args: ?[]V = if (argc > stack_args.len) allocator.alloc(V, argc) catch @panic("out of memory") else null;
        defer if (heap_args) |ha| allocator.free(ha);
        const js_args = if (heap_args) |ha| ha else stack_args[0..argc];
        if (!convertSqlArgs(argv_c, argc, ctx.use_bigint, js_args)) return reportPendingErr(sctx);
        const res = ctx.fn_val.asCall().call(js_args);
        defer res.drop();
        if (pending != null) return reportPendingErr(sctx);
        setSqliteResult(sctx, res);
    }
    fn dbFunctionFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const name_v = Builtins.arg(frame.args, 0);
        if (!name_v.isStr()) return NodeSqlite.throwType("The \"name\" argument must be of type string");
        const a1 = Builtins.arg(frame.args, 1);
        const a2 = Builtins.arg(frame.args, 2);
        const two_arg = frame.args.len <= 2 or (a1.isCall() and a2.isUndef());
        const opts = parseFuncOpts(if (two_arg) .undef else a1) orelse return .undef;
        const fn_v: V = if (two_arg) a1 else a2;
        if (!fn_v.isCall()) return NodeSqlite.throwType("The \"function\" argument must be of type function");
        const n_arg: c_int = if (opts.varargs) -1 else @intCast(if (fn_v.asCall().arity >= 64) 0 else fn_v.asCall().arity);
        const name_z = dupeZ(name_v.asStr().bytes);
        defer allocator.free(name_z);
        const ctx = allocator.create(UdfCtx) catch @panic("out of memory");
        ctx.* = .{ .fn_val = fn_v.read(), .use_bigint = opts.use_bigint };
        const rc = sqlite3_create_function_v2(db.handle.?, name_z.ptr, n_arg, opts.flags, ctx, udfFunc, null, null, udfDestroy);
        return if (rc == SQLITE_OK) .undef else NodeSqlite.throwSqliteErr(db.handle, rc, null);
    }

    fn aggDestroy(p: ?*anyopaque) callconv(.c) void {
        const ctx: *AggCtx = @ptrCast(@alignCast(p orelse return));
        ctx.start_val.drop();
        ctx.step_fn.drop();
        if (ctx.result_fn) |rf| rf.drop();
        if (ctx.inverse_fn) |iv| iv.drop();
        allocator.destroy(ctx);
    }
    fn initAggAcc(sctx: *Sqlite3Ctx, ctx: *AggCtx) ?V {
        if (!ctx.start_val.isCall()) return ctx.start_val.read();
        const v = ctx.start_val.asCall().call(&.{});
        if (pending == null) return v;
        v.drop();
        reportPendingErr(sctx);
        return null;
    }
    fn ensureAggState(sctx: *Sqlite3Ctx, ctx: *AggCtx) ?*AggState {
        comptime std.debug.assert(@alignOf(AggState) <= 8);
        const raw = sqlite3_aggregate_context(sctx, @sizeOf(AggState)) orelse {
            sqlite3_result_error_nomem(sctx);
            return null;
        };
        const st: *AggState = @ptrCast(@alignCast(raw));
        if (st.failed) return null;
        if (!st.inited) {
            st.acc = initAggAcc(sctx, ctx) orelse {
                st.failed = true;
                return null;
            };
            st.inited = true;
        }
        return st;
    }
    fn AggStepFn(comptime is_inverse: bool) type {
        return struct {
            fn call(sctx: *Sqlite3Ctx, argc_c: c_int, argv_c: ?[*]?*Sqlite3Val) callconv(.c) void {
                const ctx: *AggCtx = @ptrCast(@alignCast(sqlite3_user_data(sctx) orelse return));
                const st = ensureAggState(sctx, ctx) orelse return;
                const argc: usize = if (argc_c > 0) @intCast(argc_c) else 0;
                var stack_args: [16]V = undefined;
                const heap_args: ?[]V = if (argc + 1 > stack_args.len) allocator.alloc(V, argc + 1) catch @panic("out of memory") else null;
                defer if (heap_args) |ha| allocator.free(ha);
                const js_args = if (heap_args) |ha| ha else stack_args[0 .. argc + 1];
                if (!convertSqlArgs(argv_c, argc, ctx.use_bigint, js_args[1..])) {
                    st.failed = true;
                    return reportPendingErr(sctx);
                }
                js_args[0] = st.acc;
                st.inited = false;
                const next_acc = (if (comptime is_inverse) ctx.inverse_fn.? else ctx.step_fn).asCall().call(js_args);
                if (pending != null) {
                    next_acc.drop();
                    st.failed = true;
                    return reportPendingErr(sctx);
                }
                st.acc = next_acc;
                st.inited = true;
            }
        };
    }
    fn finishAggAcc(sctx: *Sqlite3Ctx, ctx: *AggCtx, acc: V, st_opt: ?*AggState) void {
        if (ctx.result_fn) |rf| {
            const out = rf.asCall().call(&.{acc});
            defer out.drop();
            if (pending != null) {
                if (st_opt) |st| st.failed = true;
                return reportPendingErr(sctx);
            }
            setSqliteResult(sctx, out);
        } else {
            defer acc.drop();
            setSqliteResult(sctx, acc);
        }
    }
    fn AggEndFn(comptime is_final: bool) type {
        return struct {
            fn call(sctx: *Sqlite3Ctx) callconv(.c) void {
                const ctx: *AggCtx = @ptrCast(@alignCast(sqlite3_user_data(sctx) orelse return));
                if (sqlite3_aggregate_context(sctx, 0)) |raw| {
                    const st: *AggState = @ptrCast(@alignCast(raw));
                    if (st.failed) {
                        if (comptime is_final) if (st.inited) {
                            st.acc.drop();
                            st.inited = false;
                        };
                        return;
                    }
                    if (st.inited) {
                        if (comptime is_final) {
                            st.inited = false;
                            return finishAggAcc(sctx, ctx, st.acc, null);
                        }
                        return if (ctx.result_fn != null) finishAggAcc(sctx, ctx, st.acc.read(), st) else setSqliteResult(sctx, st.acc);
                    }
                }
                finishAggAcc(sctx, ctx, initAggAcc(sctx, ctx) orelse return, null);
            }
        };
    }
    fn aggArgCount(cb: Callable) usize {
        return if (cb.arity >= 64 or cb.arity == 0) 0 else cb.arity - 1;
    }
    fn dbAggregateFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const name_v = Builtins.arg(frame.args, 0);
        if (!name_v.isStr()) return NodeSqlite.throwType("The \"name\" argument must be of type string");
        const opts_v = Builtins.arg(frame.args, 1);
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeSqlite.throwType("The \"options\" argument must be of type object");
        const opts = parseFuncOpts(opts_v) orelse return .undef;
        const o = opts_v.asCol();
        const start_sl = o.lookup("start") orelse return NodeSqlite.throwType("The \"options.start\" argument must be provided");
        var step_opt: ?V = null;
        var res_v: ?V = null;
        var inv_v: ?V = null;
        if (!readOptFn(o, "step", &step_opt, "The \"options.step\" argument must be of type function")) return .undef;
        const step_v = step_opt orelse return NodeSqlite.throwType("The \"options.step\" argument must be of type function");
        if (!readOptFn(o, "result", &res_v, "The \"options.result\" argument must be of type function")) return .undef;
        if (!readOptFn(o, "inverse", &inv_v, "The \"options.inverse\" argument must be of type function")) return .undef;
        const n_arg: c_int = if (opts.varargs) -1 else @intCast(@max(aggArgCount(step_v.asCall()), if (inv_v) |iv| aggArgCount(iv.asCall()) else 0));
        const name_z = dupeZ(name_v.asStr().bytes);
        defer allocator.free(name_z);
        const ctx = allocator.create(AggCtx) catch @panic("out of memory");
        ctx.* = .{ .start_val = start_sl.read(), .step_fn = step_v.read(), .result_fn = if (res_v) |rv| rv.read() else null, .inverse_fn = if (inv_v) |iv| iv.read() else null, .use_bigint = opts.use_bigint };
        const rc = if (inv_v != null)
            sqlite3_create_window_function(db.handle.?, name_z.ptr, n_arg, opts.flags, ctx, AggStepFn(false).call, AggEndFn(true).call, AggEndFn(false).call, AggStepFn(true).call, aggDestroy)
        else
            sqlite3_create_function_v2(db.handle.?, name_z.ptr, n_arg, opts.flags, ctx, null, AggStepFn(false).call, AggEndFn(true).call, aggDestroy);
        return if (rc == SQLITE_OK) .undef else NodeSqlite.throwSqliteErr(db.handle, rc, null);
    }

    fn requireSession(frame: Frame, must_open: bool) ?*SessionState {
        const id = NodeSqlite.receiverId(frame, "Session") orelse return NodeSqlite.failNull(*SessionState, Flow.throwError("TypeError", "Illegal invocation"));
        for (sessions.items) |*s| if (s.id == id) {
            if (!must_open) return s;
            if (s.handle == null) return NodeSqlite.failNull(*SessionState, RtHelpers.throwCodeError("Error", "ERR_INVALID_STATE", "session is not open"));
            for (NodeSqlite.dbs.items) |*d| if (d.id == s.db_id and d.handle != null) return s;
            return NodeSqlite.failNull(*SessionState, RtHelpers.throwCodeError("Error", "ERR_INVALID_STATE", "database is not open"));
        };
        return NodeSqlite.failNull(*SessionState, RtHelpers.throwCodeError("Error", "ERR_INVALID_STATE", "session is not open"));
    }
    fn SessionExtractFn(comptime is_patch: bool) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const s = requireSession(frame, true) orelse return .undef;
                var n_bytes: c_int = 0;
                var buf_ptr: ?*anyopaque = null;
                const rc = if (comptime is_patch) sqlite3session_patchset(s.handle.?, &n_bytes, &buf_ptr) else sqlite3session_changeset(s.handle.?, &n_bytes, &buf_ptr);
                defer if (buf_ptr) |p| NodeSqlite.sqlite3_free(p);
                if (rc != SQLITE_OK) return NodeSqlite.throwSqliteErr(null, rc, null);
                if (comptime !feat.binary) return Collection.make(true, &.{});
                const len: usize = if (n_bytes > 0) @intCast(n_bytes) else 0;
                const raw = if (buf_ptr == null or len == 0) allocator.alloc(u8, 0) catch @panic("out of memory") else allocator.dupe(u8, @as([*]const u8, @ptrCast(buf_ptr.?))[0..len]) catch @panic("out of memory");
                return BufferBuiltin.makeFromRaw(raw, false);
            }
        };
    }
    fn sessionCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const s = requireSession(frame, false) orelse return .undef;
        if (s.handle) |h| {
            sqlite3session_delete(h);
            s.handle = null;
        }
        return .undef;
    }
    fn makeSessionObject(id: u64) V {
        var props = [12]V{
            str("\x00tag"),   str("Session"),                                                str("\x00id"),   num(@floatFromInt(id)),
            str("changeset"), NodeSqlite.meth(SessionExtractFn(false).call, 0, 0x5351_0020), str("patchset"), NodeSqlite.meth(SessionExtractFn(true).call, 0, 0x5351_0021),
            str("close"),     NodeSqlite.meth(sessionCloseFn, 0, 0x5351_0022),               .undef,          .undef,
        };
        if (comptime feat.symbol) {
            props[10] = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            props[11] = NodeSqlite.meth(sessionCloseFn, 0, 0x5351_0023);
            return Collection.make(false, &props);
        }
        return Collection.make(false, props[0..10]);
    }
    fn dbCreateSessionFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        var db_name: ?[]const u8 = "main";
        var table_name: ?[]const u8 = null;
        const opts_v = Builtins.arg(frame.args, 0);
        if (!opts_v.isUndef()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeSqlite.throwType("The \"options\" argument must be of type object");
            if (!readOptStr(opts_v.asCol(), "db", &db_name, false, "The \"options.db\" argument must be of type string")) return .undef;
            if (!readOptStr(opts_v.asCol(), "table", &table_name, true, "The \"options.table\" argument must be of type string")) return .undef;
        }
        const db_z = dupeZ(db_name.?);
        defer allocator.free(db_z);
        var sess: ?*Sqlite3Session = null;
        const rc1 = sqlite3session_create(db.handle.?, db_z.ptr, &sess);
        if (rc1 != SQLITE_OK) return NodeSqlite.throwSqliteErr(db.handle, rc1, null);
        const tab_z: ?[:0]u8 = if (table_name) |t| dupeZ(t) else null;
        defer if (tab_z) |tz| allocator.free(tz);
        const rc2 = sqlite3session_attach(sess.?, if (tab_z) |tz| tz.ptr else null);
        if (rc2 != SQLITE_OK) {
            sqlite3session_delete(sess.?);
            return NodeSqlite.throwSqliteErr(db.handle, rc2, null);
        }
        const sid = NodeSqlite.next_id;
        NodeSqlite.next_id += 1;
        sessions.append(allocator, .{ .id = sid, .db_id = db.id, .handle = sess }) catch @panic("out of memory");
        return makeSessionObject(sid);
    }

    fn applyFail(ctx: *ApplyCtx, ret: c_int, _: V) c_int {
        ctx.js_threw = true;
        return ret;
    }
    fn applyFilter(p: ?*anyopaque, z_tab: [*:0]const u8) callconv(.c) c_int {
        const ctx: *ApplyCtx = @ptrCast(@alignCast(p orelse return 1));
        if (ctx.js_threw or pending != null) return 0;
        const res = (ctx.filter_fn orelse return 1).asCall().call(&.{RtHelpers.makeStr(std.mem.span(z_tab))});
        if (pending != null) {
            res.drop();
            return applyFail(ctx, 0, .undef);
        }
        return if (res.truth()) 1 else 0;
    }
    fn applyConflict(p: ?*anyopaque, e_conflict: c_int, _: ?*anyopaque) callconv(.c) c_int {
        const ctx: *ApplyCtx = @ptrCast(@alignCast(p orelse return SQLITE_CHANGESET_ABORT));
        if (ctx.js_threw or pending != null) return SQLITE_CHANGESET_ABORT;
        const res = (ctx.conflict_fn orelse return SQLITE_CHANGESET_ABORT).asCall().call(&.{num(@floatFromInt(e_conflict))});
        defer res.drop();
        if (pending != null) return applyFail(ctx, SQLITE_CHANGESET_ABORT, .undef);
        if (!res.isNum() or !std.math.isFinite(res.asNum()) or @trunc(res.asNum()) != res.asNum()) return applyFail(ctx, SQLITE_CHANGESET_ABORT, NodeSqlite.throwType("The \"onConflict\" callback must return an integer"));
        const code: i64 = @intFromFloat(res.asNum());
        if (code != SQLITE_CHANGESET_OMIT and code != SQLITE_CHANGESET_REPLACE and code != SQLITE_CHANGESET_ABORT) return applyFail(ctx, SQLITE_CHANGESET_ABORT, NodeSqlite.throwRange("Invalid conflict resolution value"));
        return @intCast(code);
    }
    fn dbApplyChangesetFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const bytes: []const u8 = if (comptime feat.binary) (BinaryViews.extractBytes(Builtins.arg(frame.args, 0)) orelse return NodeSqlite.throwType("The \"changeset\" argument must be an instance of Uint8Array")) else return NodeSqlite.throwType("The \"changeset\" argument must be an instance of Uint8Array");
        if (bytes.len > NodeSqlite.max_c_int) return NodeSqlite.throwRange("Changeset is too large");
        var actx = ApplyCtx{};
        const opts_v = Builtins.arg(frame.args, 1);
        if (!opts_v.isUndef()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeSqlite.throwType("The \"options\" argument must be of type object");
            if (!readOptFn(opts_v.asCol(), "filter", &actx.filter_fn, "The \"options.filter\" argument must be of type function")) return .undef;
            if (!readOptFn(opts_v.asCol(), "onConflict", &actx.conflict_fn, "The \"options.onConflict\" argument must be of type function")) return .undef;
        }
        const ptr: ?*const anyopaque = if (bytes.len == 0) null else @ptrCast(bytes.ptr);
        const rc = sqlite3changeset_apply(db.handle.?, @intCast(bytes.len), ptr, if (actx.filter_fn != null) applyFilter else null, applyConflict, &actx);
        if (actx.js_threw or pending != null) return .undef;
        return if (rc == SQLITE_OK) boolean(true) else if (rc == SQLITE_ABORT) boolean(false) else NodeSqlite.throwSqliteErr(db.handle, rc, null);
    }

    fn parseBackupOpts(opts_v: V) ?BackupOpts {
        var opts = BackupOpts{};
        if (opts_v.isUndef()) return opts;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return NodeSqlite.failNull(BackupOpts, NodeSqlite.throwType("The \"options\" argument must be of type object"));
        const o = opts_v.asCol();
        var src_opt: ?[]const u8 = opts.source;
        var dst_opt: ?[]const u8 = opts.target;
        var prog_opt: ?V = null;
        if (!readOptStr(o, "source", &src_opt, false, "The \"options.source\" argument must be of type string") or
            !readOptStr(o, "target", &dst_opt, false, "The \"options.target\" argument must be of type string") or
            !readOptFn(o, "progress", &prog_opt, "The \"options.progress\" argument must be of type function")) return null;
        opts.source = src_opt.?;
        opts.target = dst_opt.?;
        if (prog_opt) |pv| opts.progress = pv.asCall();
        if (o.lookup("rate")) |rs| if (!rs.*.isUndef()) {
            if (!rs.*.isNum()) return NodeSqlite.failNull(BackupOpts, NodeSqlite.throwType("The \"options.rate\" argument must be of type number"));
            if (!std.math.isFinite(rs.asNum()) or @trunc(rs.asNum()) != rs.asNum() or rs.asNum() < 1 or rs.asNum() > @as(f64, @floatFromInt(NodeSqlite.max_c_int))) return NodeSqlite.failNull(BackupOpts, NodeSqlite.throwRange("The \"options.rate\" argument must be a positive integer."));
            opts.rate = @intFromFloat(rs.asNum());
        };
        return opts;
    }
    fn runBackupLoop(dest_db: *Sqlite3, bk: *Sqlite3Backup, rate: c_int, progress_cb: ?Callable) V {
        var total_pages: c_int = 0;
        var step_rc: c_int = SQLITE_OK;
        var cb_failed = false;
        var busy_retries: u32 = 0;
        while (true) {
            step_rc = sqlite3_backup_step(bk, rate);
            total_pages = sqlite3_backup_pagecount(bk);
            const remaining = sqlite3_backup_remaining(bk);
            if (step_rc == SQLITE_DONE) break;
            if (step_rc != SQLITE_OK and step_rc != SQLITE_BUSY and step_rc != SQLITE_LOCKED) break;
            busy_retries = if (step_rc == SQLITE_OK) 0 else busy_retries + 1;
            if (busy_retries > 64) break;
            if (progress_cb) |cb| {
                cb.call(&.{Collection.make(false, &.{ str("totalPages"), num(@floatFromInt(total_pages)), str("remainingPages"), num(@floatFromInt(remaining)) })}).drop();
                if (pending != null) {
                    cb_failed = true;
                    break;
                }
            }
        }
        const finish_rc = sqlite3_backup_finish(bk);
        if (cb_failed) return .undef;
        if (step_rc != SQLITE_DONE) return NodeSqlite.throwSqliteErr(dest_db, step_rc, null);
        return if (finish_rc == SQLITE_OK) num(@floatFromInt(total_pages)) else NodeSqlite.throwSqliteErr(dest_db, finish_rc, null);
    }
    fn backupSync(args: []const V) V {
        defer Builtins.release(args);
        const src_db = NodeSqlite.lookupDbVal(Builtins.arg(args, 0), true, "The \"sourceDb\" argument must be an instance of DatabaseSync") orelse return .undef;
        const path_v = Builtins.arg(args, 1);
        const path_bytes: []const u8 = if (path_v.isStr()) path_v.asStr().bytes else if (comptime feat.binary) (BinaryViews.extractBytes(path_v) orelse return NodeSqlite.throwType("The \"path\" argument must be of type string or Buffer")) else return NodeSqlite.throwType("The \"path\" argument must be of type string");
        const opts = parseBackupOpts(Builtins.arg(args, 2)) orelse return .undef;
        const path_z = dupeZ(path_bytes);
        defer allocator.free(path_z);
        const src_z = dupeZ(opts.source);
        defer allocator.free(src_z);
        const dst_z = dupeZ(opts.target);
        defer allocator.free(dst_z);
        var dest_db: ?*Sqlite3 = null;
        const open_rc = NodeSqlite.sqlite3_open_v2(path_z.ptr, &dest_db, NodeSqlite.SQLITE_OPEN_READWRITE | NodeSqlite.SQLITE_OPEN_CREATE, null);
        if (open_rc != SQLITE_OK) {
            _ = NodeSqlite.throwSqliteErr(dest_db, open_rc, null);
            if (dest_db != null) _ = NodeSqlite.sqlite3_close_v2(dest_db);
            return .undef;
        }
        defer _ = NodeSqlite.sqlite3_close_v2(dest_db);
        const bk = sqlite3_backup_init(dest_db.?, dst_z.ptr, src_db.handle.?, src_z.ptr) orelse return NodeSqlite.throwSqliteErr(dest_db, SQLITE_ERROR, null);
        return runBackupLoop(dest_db.?, bk, opts.rate, opts.progress);
    }
    fn backup(args: []const V) V {
        if ((comptime !feat.async_rt) or !use_arc) {
            Builtins.release(args);
            fail("Promise and async require ARC");
        }
        if (comptime feat.async_rt) {
            const res = backupSync(args);
            const p = Collection.makePromise();
            if (pending != null) {
                res.drop();
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            } else PromiseBuiltin.resolvePromise(p.asCol(), res);
            return p;
        }
    }
};
