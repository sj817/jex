// Extended node:sqlite APIs: backup(), DatabaseSync.function/aggregate/createSession/applyChangeset, and
// Session.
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
const NodeSqliteExtraOps = _zls.NodeSqliteExtraOps;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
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

    extern "c" fn sqlite3_backup_init(
        pDest: *Sqlite3,
        zDestName: [*:0]const u8,
        pSource: *Sqlite3,
        zSourceName: [*:0]const u8,
    ) ?*Sqlite3Backup;
    extern "c" fn sqlite3_backup_step(p: *Sqlite3Backup, nPage: c_int) c_int;
    extern "c" fn sqlite3_backup_finish(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_backup_remaining(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_backup_pagecount(p: *Sqlite3Backup) c_int;
    extern "c" fn sqlite3_create_function_v2(
        db: *Sqlite3,
        zFunctionName: [*:0]const u8,
        nArg: c_int,
        eTextRep: c_int,
        pApp: ?*anyopaque,
        xFunc: ?FuncCb,
        xStep: ?FuncCb,
        xFinal: ?FinalCb,
        xDestroy: ?DestroyCb,
    ) c_int;
    extern "c" fn sqlite3_create_window_function(
        db: *Sqlite3,
        zFunctionName: [*:0]const u8,
        nArg: c_int,
        eTextRep: c_int,
        pApp: ?*anyopaque,
        xStep: ?FuncCb,
        xFinal: ?FinalCb,
        xValue: ?FinalCb,
        xInverse: ?FuncCb,
        xDestroy: ?DestroyCb,
    ) c_int;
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
    extern "c" fn sqlite3_result_text(
        ctx: *Sqlite3Ctx,
        val: [*]const u8,
        len: c_int,
        dest: NodeSqlite.SqliteDestructor,
    ) void;
    extern "c" fn sqlite3_result_blob(
        ctx: *Sqlite3Ctx,
        val: ?[*]const u8,
        len: c_int,
        dest: NodeSqlite.SqliteDestructor,
    ) void;
    extern "c" fn sqlite3_result_error(ctx: *Sqlite3Ctx, msg: [*]const u8, len: c_int) void;
    extern "c" fn sqlite3_result_error_nomem(ctx: *Sqlite3Ctx) void;
    extern "c" fn sqlite3session_create(db: *Sqlite3, zDb: [*:0]const u8, ppSession: *?*Sqlite3Session) c_int;
    extern "c" fn sqlite3session_delete(pSession: *Sqlite3Session) void;
    extern "c" fn sqlite3session_attach(pSession: *Sqlite3Session, zTab: ?[*:0]const u8) c_int;
    extern "c" fn sqlite3session_changeset(
        pSession: *Sqlite3Session,
        pnChangeset: *c_int,
        ppChangeset: *?*anyopaque,
    ) c_int;
    extern "c" fn sqlite3session_patchset(
        pSession: *Sqlite3Session,
        pnPatchset: *c_int,
        ppPatchset: *?*anyopaque,
    ) c_int;
    extern "c" fn sqlite3changeset_apply(
        db: *Sqlite3,
        nChangeset: c_int,
        pChangeset: ?*const anyopaque,
        xFilter: ?FilterCb,
        xConflict: ?ConflictCb,
        pCtx: ?*anyopaque,
    ) c_int;

    const FuncOpts = struct { flags: c_int, use_bigint: bool, varargs: bool };

    const UdfCtx = struct { fn_val: V, use_bigint: bool };

    const AggCtx = struct {
        start_val: V,
        step_fn: V,
        result_fn: ?V,
        inverse_fn: ?V,
        use_bigint: bool,
    };

    const AggState = struct { inited: bool, failed: bool, acc: V };

    const SessionState = struct { id: u64, db_id: u64, handle: ?*Sqlite3Session = null };

    const ApplyCtx = struct {
        filter_fn: ?V = null,
        conflict_fn: ?V = null,
        js_threw: bool = false,
    };

    const BackupOpts = struct {
        source: []const u8 = "main",
        target: []const u8 = "main",
        rate: c_int = 100,
        progress: ?Callable = null,
    };

    var sessions: std.ArrayList(SessionState) = .empty;

    fn dupeZ(s: []const u8) [:0]u8 {
        return allocator.dupeZ(u8, s) catch @panic("out of memory");
    }

    fn readOptStr(
        obj: *Collection,
        key: []const u8,
        out: *?[]const u8,
        allow_nil: bool,
        msg: []const u8,
    ) bool {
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
        for (sessions.items) |*s| {
            if (s.db_id == db_id) {
                if (s.handle) |h| {
                    sqlite3session_delete(h);
                    s.handle = null;
                }
            }
        }
    }

    fn freeRowCache(rc_opt: *?NodeSqlite.RowCache) void {
        const rc = rc_opt.* orelse return;
        for (rc.key_vals) |kv| kv.drop();
        allocator.free(rc.key_vals);
        allocator.free(rc.slot_map);
        rc_opt.* = null;
    }

    fn ensureRowCache(
        st: *NodeSqlite.StmtState,
        stmt: *NodeSqlite.Sqlite3Stmt,
        count: usize,
    ) *const NodeSqlite.RowCache {
        if (st.row_cache) |*c| {
            if (c.col_count == count) return c;
        }
        freeRowCache(&st.row_cache);
        const slot_map = allocator.alloc(u32, count) catch @panic("out of memory");
        var keys: std.ArrayList(V) = .empty;
        var shape: u32 = ShapeTable.empty_obj_shape;
        var has_dups = false;
        var has_special = false;
        for (0..count) |i| {
            const cname = blk: {
                if (NodeSqlite.sqlite3_column_name(stmt, @intCast(i))) |p| {
                    break :blk std.mem.span(p);
                } else {
                    break :blk "";
                }
            };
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
                if (shape != ShapeTable.dict_shape) {
                    shape = ShapeTable.transition(shape, cname);
                }
                slot_map[i] = @intCast(keys.items.len * 2 + 1);
                keys.append(allocator, kv) catch @panic("out of memory");
            }
        }
        const key_vals = keys.toOwnedSlice(allocator) catch @panic("out of memory");
        st.row_cache = .{
            .col_count = count,
            .unique_count = key_vals.len,
            .shape_id = if (has_special) ShapeTable.dict_shape else shape,
            .has_dups = has_dups,
            .has_special = has_special,
            .key_vals = key_vals,
            .slot_map = slot_map,
        };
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
                V.drop(V.makeCol(obj));
                return null;
            };
            if (cache.has_dups) {
                obj.items[cache.slot_map[i]].replace(val);
            } else {
                obj.items[i * 2 + 1] = val;
            }
        }
        if (cache.has_special) {
            for (cache.key_vals) |kv| obj.noteSpecialKey(kv.asStr().bytes);
        }
        obj.shape_id = cache.shape_id;
        return V.makeCol(obj);
    }

    fn cleanupSessions() void {
        for (sessions.items) |s| {
            if (s.handle) |h| sqlite3session_delete(h);
        }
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
                if (ptr == null or n <= 0) break :blk str("");
                break :blk RtHelpers.makeStr(ptr.?[0..@intCast(n)]);
            },
            NodeSqlite.SQLITE_BLOB => blk: {
                const ptr = sqlite3_value_blob(val);
                const n = sqlite3_value_bytes(val);
                if (comptime !feat.binary) break :blk Collection.make(true, &.{});
                const raw = b300: {
                    if (ptr == null or
                        n <= 0) break :b300 allocator.alloc(u8, 0) catch @panic("out of memory");
                    break :b300 allocator.dupe(u8, ptr.?[0..@intCast(n)]) catch @panic("out of memory");
                };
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
        switch (val.view()) {
            .nil, .undef => sqlite3_result_null(sctx),
            .num => |n| if (std.math.isFinite(n) and @trunc(n) == n and
                n >= -0x1p63 and n < 0x1p63) sqlite3_result_int64(
                sctx,
                @intFromFloat(n),
            ) else sqlite3_result_double(sctx, n),
            .str => |s| if (s.bytes.len > NodeSqlite.max_c_int) sqlite3_result_error(
                sctx,
                "String value is too large",
                -1,
            ) else sqlite3_result_text(
                sctx,
                if (s.bytes.len == 0) "".ptr else s.bytes.ptr,
                @intCast(s.bytes.len),
                NodeSqlite.SQLITE_TRANSIENT,
            ),
            .collection => |c| {
                if (comptime feat.bigint) {
                    if (c.kind == .bigint) {
                        if (c.data.bigint.?.toI64Exact()) |i| {
                            sqlite3_result_int64(sctx, i);
                        } else {
                            sqlite3_result_error(
                                sctx,
                                "BigInt value is too large",
                                -1,
                            );
                            return;
                        }
                    }
                    if (comptime feat.binary) {
                        if (BinaryViews.extractBytes(val)) |bytes| {
                            if (bytes.len > NodeSqlite.max_c_int) {
                                sqlite3_result_error(sctx, "Blob value is too large", -1);
                            } else {
                                sqlite3_result_blob(
                                    sctx,
                                    if (bytes.len == 0) "".ptr else bytes.ptr,
                                    @intCast(bytes.len),
                                    NodeSqlite.SQLITE_TRANSIENT,
                                );
                            }
                            return;
                        }
                    }
                    sqlite3_result_error(
                        sctx,
                        "Returned JavaScript value cannot be converted to a SQLite value",
                        -1,
                    );
                }
            },
            else => sqlite3_result_error(
                sctx,
                "Returned JavaScript value cannot be converted to a SQLite value",
                -1,
            ),
        }
    }

    fn reportPendingErr(sctx: *Sqlite3Ctx) void {
        const err = Flow.caught();
        defer err.drop();
        var buf: [64]u8 = undefined;
        const msg: []const u8 = blk: {
            if (err.isCol() and err.asCol().kind == .object) {
                if (err.asCol().lookup("message")) |ms| {
                    if (ms.*.isStr()) break :blk ms.asStr().bytes;
                }
            }
            break :blk err.text(&buf);
        };
        if (msg.len == 0) {
            sqlite3_result_error(sctx, "JavaScript function threw an error", -1);
        } else {
            sqlite3_result_error(sctx, msg.ptr, @intCast(@min(msg.len, NodeSqlite.max_c_int)));
        }
    }

    fn parseFuncOpts(opts_v: V) ?FuncOpts {
        var out = FuncOpts{ .flags = SQLITE_UTF8, .use_bigint = false, .varargs = false };
        if (opts_v.isUndef()) return out;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeSqlite.failNull(
                FuncOpts,
                NodeSqlite.throwType("The \"options\" argument must be of type object"),
            );
        }
        const o = opts_v.asCol();
        if (NodeSqlite.parseOptBool(o, "deterministic", false) orelse return null) {
            out.flags |= SQLITE_DETERMINISTIC;
        }
        if (NodeSqlite.parseOptBool(o, "directOnly", false) orelse return null) {
            out.flags |= SQLITE_DIRECTONLY;
        }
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
        const heap_args: ?[]V = if (argc > stack_args.len) allocator.alloc(V, argc) catch
            @panic("out of memory") else null;
        defer if (heap_args) |ha| allocator.free(ha);
        const js_args = if (heap_args) |ha| ha else stack_args[0..argc];
        if (!convertSqlArgs(argv_c, argc, ctx.use_bigint, js_args)) {
            return reportPendingErr(sctx);
        }
        const res = ctx.fn_val.asCall().call(js_args);
        defer res.drop();
        if (pending != null) return reportPendingErr(sctx);
        setSqliteResult(sctx, res);
    }

    fn dbFunctionFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const name_v = Builtins.arg(frame.args, 0);
        if (!name_v.isStr()) {
            return NodeSqlite.throwType("The \"name\" argument must be of type string");
        }
        const a1 = Builtins.arg(frame.args, 1);
        const a2 = Builtins.arg(frame.args, 2);
        const two_arg = frame.args.len <= 2 or (a1.isCall() and a2.isUndef());
        const opts = parseFuncOpts(if (two_arg) .undef else a1) orelse return .undef;
        const fn_v: V = if (two_arg) a1 else a2;
        if (!fn_v.isCall()) {
            return NodeSqlite.throwType("The \"function\" argument must be of type function");
        }
        const n_arg: c_int = blk: {
            if (opts.varargs) {
                break :blk -1;
            } else {
                const a = fn_v.asCall().arity;
                break :blk @intCast(if (a >= 64) 0 else a);
            }
        };
        const name_z = dupeZ(name_v.asStr().bytes);
        defer allocator.free(name_z);
        const ctx = allocator.create(UdfCtx) catch @panic("out of memory");
        ctx.* = .{ .fn_val = fn_v.read(), .use_bigint = opts.use_bigint };
        const rc =
            sqlite3_create_function_v2(
                db.handle.?,
                name_z.ptr,
                n_arg,
                opts.flags,
                ctx,
                udfFunc,
                null,
                null,
                udfDestroy,
            );
        if (rc == SQLITE_OK) {
            return .undef;
        }
        return NodeSqlite.throwSqliteErr(db.handle, rc, null);
    }

    const dbAggregateFn = NodeSqliteExtraOps.dbAggregateFn;
    const dbCreateSessionFn = NodeSqliteExtraOps.dbCreateSessionFn;
    const dbApplyChangesetFn = NodeSqliteExtraOps.dbApplyChangesetFn;
    const backup = NodeSqliteExtraOps.backup;
};
