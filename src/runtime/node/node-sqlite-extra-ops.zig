// Extended node:sqlite aggregate, session, changeset, and backup operations.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeSqlite = _zls.NodeSqlite;
const NodeSqliteBackup = _zls.NodeSqliteBackup;
const NodeSqliteExtra = _zls.NodeSqliteExtra;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeSqliteExtraOps = struct {
    const Sqlite3 = NodeSqliteExtra.Sqlite3;
    const Sqlite3Backup = NodeSqliteExtra.Sqlite3Backup;
    const Sqlite3Ctx = NodeSqliteExtra.Sqlite3Ctx;
    const Sqlite3Val = NodeSqliteExtra.Sqlite3Val;
    const Sqlite3Session = NodeSqliteExtra.Sqlite3Session;
    const AggCtx = NodeSqliteExtra.AggCtx;
    const AggState = NodeSqliteExtra.AggState;
    const SessionState = NodeSqliteExtra.SessionState;
    const ApplyCtx = NodeSqliteExtra.ApplyCtx;
    const BackupOpts = NodeSqliteExtra.BackupOpts;
    const SQLITE_OK = NodeSqliteExtra.SQLITE_OK;
    const SQLITE_DONE = NodeSqliteExtra.SQLITE_DONE;
    const SQLITE_ABORT = NodeSqliteExtra.SQLITE_ABORT;
    const SQLITE_BUSY = NodeSqliteExtra.SQLITE_BUSY;
    const SQLITE_LOCKED = NodeSqliteExtra.SQLITE_LOCKED;
    const SQLITE_CHANGESET_OMIT = NodeSqliteExtra.SQLITE_CHANGESET_OMIT;
    const SQLITE_CHANGESET_REPLACE = NodeSqliteExtra.SQLITE_CHANGESET_REPLACE;
    const SQLITE_CHANGESET_ABORT = NodeSqliteExtra.SQLITE_CHANGESET_ABORT;
    const dupeZ = NodeSqliteExtra.dupeZ;
    const readOptStr = NodeSqliteExtra.readOptStr;
    const readOptFn = NodeSqliteExtra.readOptFn;
    const convertSqlArgs = NodeSqliteExtra.convertSqlArgs;
    const setSqliteResult = NodeSqliteExtra.setSqliteResult;
    const reportPendingErr = NodeSqliteExtra.reportPendingErr;
    const parseFuncOpts = NodeSqliteExtra.parseFuncOpts;
    const SQLITE_ERROR = NodeSqliteExtra.SQLITE_ERROR;
    const sessions = &NodeSqliteExtra.sessions;
    const sqlite3_aggregate_context = NodeSqliteExtra.sqlite3_aggregate_context;
    const sqlite3_user_data = NodeSqliteExtra.sqlite3_user_data;
    const sqlite3_create_window_function = NodeSqliteExtra.sqlite3_create_window_function;
    const sqlite3session_create = NodeSqliteExtra.sqlite3session_create;
    const sqlite3session_delete = NodeSqliteExtra.sqlite3session_delete;
    const sqlite3session_changeset = NodeSqliteExtra.sqlite3session_changeset;
    const sqlite3session_patchset = NodeSqliteExtra.sqlite3session_patchset;
    const sqlite3changeset_apply = NodeSqliteExtra.sqlite3changeset_apply;
    const sqlite3_backup_init = NodeSqliteExtra.sqlite3_backup_init;
    const sqlite3_backup_step = NodeSqliteExtra.sqlite3_backup_step;
    const sqlite3_backup_finish = NodeSqliteExtra.sqlite3_backup_finish;
    const sqlite3_backup_remaining = NodeSqliteExtra.sqlite3_backup_remaining;
    const sqlite3_backup_pagecount = NodeSqliteExtra.sqlite3_backup_pagecount;
    const sqlite3_result_error_nomem = NodeSqliteExtra.sqlite3_result_error_nomem;
    const sqlite3_create_function_v2 = NodeSqliteExtra.sqlite3_create_function_v2;
    const sqlite3session_attach = NodeSqliteExtra.sqlite3session_attach;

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
                        if (comptime is_final) {
                            if (st.inited) {
                                st.acc.drop();
                                st.inited = false;
                            }
                        }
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
        if (!name_v.isStr()) {
            return NodeSqlite.throwType("The \"name\" argument must be of type string");
        }
        const opts_v = Builtins.arg(frame.args, 1);
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeSqlite.throwType("The \"options\" argument must be of type object");
        }
        const opts = parseFuncOpts(opts_v) orelse return .undef;
        const o = opts_v.asCol();
        const start_sl = o.lookup("start") orelse return NodeSqlite.throwType("The \"options.start\" argument must be provided");
        var step_opt: ?V = null;
        var res_v: ?V = null;
        var inv_v: ?V = null;
        if (!readOptFn(o, "step", &step_opt, "The \"options.step\" argument must be of type function")) {
            return .undef;
        }
        const step_v = step_opt orelse return NodeSqlite.throwType("The \"options.step\" argument must be of type function");
        if (!readOptFn(o, "result", &res_v, "The \"options.result\" argument must be of type function")) {
            return .undef;
        }
        if (!readOptFn(o, "inverse", &inv_v, "The \"options.inverse\" argument must be of type function")) {
            return .undef;
        }
        const n_arg: c_int = if (opts.varargs) -1 else @intCast(@max(aggArgCount(step_v.asCall()), if (inv_v) |iv| aggArgCount(iv.asCall()) else 0));
        const name_z = dupeZ(name_v.asStr().bytes);
        defer allocator.free(name_z);
        const ctx = allocator.create(AggCtx) catch @panic("out of memory");
        ctx.* = .{
            .start_val = start_sl.read(),
            .step_fn = step_v.read(),
            .result_fn = if (res_v) |rv| rv.read() else null,
            .inverse_fn = if (inv_v) |iv| iv.read() else null,
            .use_bigint = opts.use_bigint,
        };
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
            if (s.handle == null) {
                return NodeSqlite.failNull(*SessionState, RtHelpers.throwCodeError("Error", "ERR_INVALID_STATE", "session is not open"));
            }
            for (NodeSqlite.dbs.items) |*d| {
                if (d.id == s.db_id and d.handle != null) return s;
            }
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
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return NodeSqlite.throwType("The \"options\" argument must be of type object");
            }
            if (!readOptStr(opts_v.asCol(), "db", &db_name, false, "The \"options.db\" argument must be of type string")) {
                return .undef;
            }
            if (!readOptStr(opts_v.asCol(), "table", &table_name, true, "The \"options.table\" argument must be of type string")) {
                return .undef;
            }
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
        if (!res.isNum() or !std.math.isFinite(res.asNum()) or @trunc(res.asNum()) != res.asNum()) {
            return applyFail(ctx, SQLITE_CHANGESET_ABORT, NodeSqlite.throwType("The \"onConflict\" callback must return an integer"));
        }
        const code: i64 = @intFromFloat(res.asNum());
        if (code != SQLITE_CHANGESET_OMIT and code != SQLITE_CHANGESET_REPLACE and code != SQLITE_CHANGESET_ABORT) {
            return applyFail(ctx, SQLITE_CHANGESET_ABORT, NodeSqlite.throwRange("Invalid conflict resolution value"));
        }
        return @intCast(code);
    }

    fn dbApplyChangesetFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const bytes: []const u8 = if (comptime feat.binary) (BinaryViews.extractBytes(Builtins.arg(frame.args, 0)) orelse return NodeSqlite.throwType("The \"changeset\" argument must be an instance of Uint8Array")) else return NodeSqlite.throwType("The \"changeset\" argument must be an instance of Uint8Array");
        if (bytes.len > NodeSqlite.max_c_int) {
            return NodeSqlite.throwRange("Changeset is too large");
        }
        var actx = ApplyCtx{};
        const opts_v = Builtins.arg(frame.args, 1);
        if (!opts_v.isUndef()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return NodeSqlite.throwType("The \"options\" argument must be of type object");
            }
            if (!readOptFn(opts_v.asCol(), "filter", &actx.filter_fn, "The \"options.filter\" argument must be of type function")) {
                return .undef;
            }
            if (!readOptFn(opts_v.asCol(), "onConflict", &actx.conflict_fn, "The \"options.onConflict\" argument must be of type function")) {
                return .undef;
            }
        }
        const ptr: ?*const anyopaque = if (bytes.len == 0) null else @ptrCast(bytes.ptr);
        const rc = sqlite3changeset_apply(db.handle.?, @intCast(bytes.len), ptr, if (actx.filter_fn != null) applyFilter else null, applyConflict, &actx);
        if (actx.js_threw or pending != null) return .undef;
        return if (rc == SQLITE_OK) boolean(true) else if (rc == SQLITE_ABORT) boolean(false) else NodeSqlite.throwSqliteErr(db.handle, rc, null);
    }

    const backup = NodeSqliteBackup.backup;
};
// @jex-rt:end
