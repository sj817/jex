// Native node:sqlite (DatabaseSync, StatementSync, constants) backed by static SQLite 3.49.1.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeSqlite = _zls.NodeSqlite;
const NodeSqliteExtra = _zls.NodeSqliteExtra;
const NodeSqliteExtraOps = _zls.NodeSqliteExtraOps;
const NodeSqliteStmt = _zls.NodeSqliteStmt;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const sqlite_has_extra = _zls.sqlite_has_extra;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeSqliteDb = struct {
    const DbSimpleOp = NodeSqlite.DbSimpleOp;
    const DbState = NodeSqlite.DbState;
    const Sqlite3 = NodeSqlite.Sqlite3;
    const sqlite3_db_filename = NodeSqlite.sqlite3_db_filename;
    const SQLITE_OK = NodeSqlite.SQLITE_OK;
    const Sqlite3Stmt = NodeSqlite.Sqlite3Stmt;
    const sqlite3_prepare_v2 = NodeSqlite.sqlite3_prepare_v2;
    const sqlite3_step = NodeSqlite.sqlite3_step;
    const sqlite3_finalize = NodeSqlite.sqlite3_finalize;
    const sqlite3_changes = NodeSqlite.sqlite3_changes;
    const sqlite3_last_insert_rowid = NodeSqlite.sqlite3_last_insert_rowid;
    const sqlite3_exec = NodeSqlite.sqlite3_exec;
    const sqlite3_free = NodeSqlite.sqlite3_free;
    const max_c_int = NodeSqlite.max_c_int;
    const Extra = NodeSqlite.Extra;
    const dbs = &NodeSqlite.dbs;
    const stmts = &NodeSqlite.stmts;
    const requireDb = NodeSqlite.requireDb;
    const throwType = NodeSqlite.throwType;
    const throwRange = NodeSqlite.throwRange;
    const throwNotOpen = NodeSqlite.throwNotOpen;
    const throwSqliteErr = NodeSqlite.throwSqliteErr;
    const parseOptBool = NodeSqlite.parseOptBool;
    const openDbState = NodeSqlite.openDbState;
    const closeDbState = NodeSqlite.closeDbState;
    const setErr = NodeSqlite.setErr;
    const failNull = NodeSqlite.failNull;
    const failBool = NodeSqlite.failBool;
    const next_id = &NodeSqlite.next_id;
    const db_map = &NodeSqlite.db_map;
    const stmt_map = &NodeSqlite.stmt_map;

    fn DbSimpleMethod(comptime op: DbSimpleOp) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const db = requireDb(frame, op == .close) orelse return .undef;
                if (comptime op == .is_open) return boolean(db.handle != null) else {
                    if (comptime op == .open) {
                        _ = openDbState(db);
                    }
                    if (comptime op == .close) closeDbState(db);
                    if (comptime op == .dispose) {
                        if (db.handle != null) closeDbState(db);
                    }
                    return .undef;
                }
            }
        };
    }

    fn dbLocationFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const db = requireDb(frame, true) orelse return .undef;

        const a0 = Builtins.arg(frame.args, 0);

        if (!a0.isUndef() and !a0.isStr()) {
            return throwType("The \"dbName\" argument must be of type string");
        }

        if (!a0.isUndef() and std.mem.indexOfScalar(u8, a0.asStr().bytes, 0) != null) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'dbName' must be a string without null bytes",
            );
        }

        const raw: ?[*:0]const u8 = if (a0.isUndef()) sqlite3_db_filename(
            db.handle.?,
            "main",
        ) else blk: {
            const nz = allocator.dupeZ(u8, a0.asStr().bytes) catch @panic("out of memory");
            defer allocator.free(nz);
            break :blk sqlite3_db_filename(db.handle.?, nz.ptr);
        };

        const s = std.mem.span(raw orelse return .nil);

        if (s.len == 0) {
            return .nil;
        }
        return RtHelpers.makeStr(s);
    }

    fn dbSetReadOnlyFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const db = requireDb(frame, false) orelse return .undef;

        const a0 = Builtins.arg(frame.args, 0);

        if (!a0.isBool()) {
            return throwType("The \"readOnly\" argument must be of type boolean");
        }
        db.read_only = a0.asBool();

        if (db.handle) |h| {
            _ = sqlite3_exec(
                h,
                if (a0.asBool())
                    "PRAGMA query_only = ON"
                else
                    "PRAGMA query_only = OFF",
                null,
                null,
                null,
            );
        }
        return .undef;
    }

    fn dbExecFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const db = requireDb(frame, true) orelse return .undef;
        const a0 = Builtins.arg(frame.args, 0);
        if (!a0.isStr()) return throwType("The \"sql\" argument must be of type string");
        if (std.mem.indexOfScalar(u8, a0.asStr().bytes, 0) != null) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'sql' must be a string without null bytes",
            );
        }
        const sql_z = allocator.dupeZ(u8, a0.asStr().bytes) catch @panic("out of memory");
        defer allocator.free(sql_z);
        var errmsg: ?[*:0]u8 = null;
        defer if (errmsg) |m| sqlite3_free(m);
        const rc = sqlite3_exec(db.handle.?, sql_z.ptr, null, null, &errmsg);
        const custom: ?[]const u8 = if (errmsg) |m| std.mem.span(m) else null;
        if (rc != SQLITE_OK) return throwSqliteErr(db.handle, rc, custom);
        return .undef;
    }

    fn dbPrepareFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = requireDb(frame, true) orelse return .undef;
        const a0 = Builtins.arg(frame.args, 0);
        if (!a0.isStr()) return throwType("The \"sql\" argument must be of type string");
        const sql = a0.asStr().bytes;
        if (sql.len > max_c_int) return throwRange("SQL string is too long");
        var stmt_h: ?*Sqlite3Stmt = null;
        const rc =
            sqlite3_prepare_v2(
                db.handle.?,
                if (sql.len == 0) "".ptr else sql.ptr,
                @intCast(sql.len),
                &stmt_h,
                null,
            );
        if (rc != SQLITE_OK) return throwSqliteErr(db.handle, rc, null);
        const ready = stmt_h orelse
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_SQLITE_ERROR",
                "cannot prepare an empty SQL statement",
            );
        const sid = next_id.*;
        next_id.* += 1;
        stmts.append(allocator, .{
            .id = sid,
            .db_id = db.id,
            .handle = ready,
            .read_bigints = db.read_bigints,
            .allow_bare = db.allow_bare,
            .allow_unknown = db.allow_unknown,
            .return_arrays = db.return_arrays,
        }) catch @panic("out of memory");
        return makeStmtObject(sid);
    }

    const meth = NodeSqliteStmt.meth;
    const makeStmtObject = NodeSqliteStmt.makeStmtObject;
    const bindParams = NodeSqliteStmt.bindParams;
    const readColValue = NodeSqliteStmt.readColValue;
    const int64ToV = NodeSqliteStmt.int64ToV;

    fn makeDbObject(id: u64) V {
        var props: [28]V = undefined;
        const base = [_]V{
            str("\x00tag"),
            str("DatabaseSync"),
            str("\x00id"),
            num(@floatFromInt(id)),
            str("\x00g:isOpen"),
            meth(
                DbSimpleMethod(.is_open).call,
                0,
                0x5351_0001,
            ),
            str("exec"),
            meth(dbExecFn, 1, 0x5351_0002),
            str("prepare"),
            meth(
                dbPrepareFn,
                1,
                0x5351_0003,
            ),
            str("close"),
            meth(DbSimpleMethod(.close).call, 0, 0x5351_0004),
            str("open"),
            meth(
                DbSimpleMethod(.open).call,
                0,
                0x5351_0005,
            ),
            str("location"),
            meth(dbLocationFn, 1, 0x5351_0006),
            str("setReadOnly"),
            meth(
                dbSetReadOnlyFn,
                1,
                0x5351_0007,
            ),
        };
        @memcpy(props[0..base.len], &base);
        var n: usize = base.len;
        if (comptime sqlite_has_extra) {
            const extra = [_]V{
                str("function"),       meth(Extra.dbFunctionFn, 3, 0x5351_0009),
                str("aggregate"),      meth(Extra.dbAggregateFn, 2, 0x5351_000a),
                str("createSession"),  meth(Extra.dbCreateSessionFn, 1, 0x5351_000b),
                str("applyChangeset"), meth(Extra.dbApplyChangesetFn, 2, 0x5351_000c),
            };
            @memcpy(props[n .. n + extra.len], &extra);
            n += extra.len;
        }
        if (comptime feat.symbol) {
            props[n] = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            props[n + 1] = meth(DbSimpleMethod(.dispose).call, 0, 0x5351_0008);
            n += 2;
        }
        return Collection.make(false, props[0..n]);
    }

    fn newDatabaseSync(args: []const V) V {
        defer Builtins.release(args);
        const loc = Builtins.arg(args, 0);
        if (!loc.isStr()) return throwType("The \"location\" argument must be of type string");
        const opts_v = Builtins.arg(args, 1);
        var open_now = true;
        var st = DbState{ .id = next_id.* };
        if (!opts_v.isUndef()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return throwType("The \"options\" argument must be of type object");
            }
            const o = opts_v.asCol();
            open_now = parseOptBool(o, "open", true) orelse return .undef;
            inline for (.{
                .{ "readOnly", "read_only" },
                .{ "enableForeignKeyConstraints", "fk_enabled" },
                .{ "readBigInts", "read_bigints" },
                .{ "allowBareNamedParameters", "allow_bare" },
                .{ "allowUnknownNamedParameters", "allow_unknown" },
                .{ "returnArrays", "return_arrays" },
            }) |spec| {
                @field(st, spec[1]) = parseOptBool(o, spec[0], @field(st, spec[1])) orelse return .undef;
            }
        }
        st.path = RtHelpers.dupeBytes(allocator, loc.asStr().bytes);
        if (open_now and !openDbState(&st)) {
            RtHelpers.freeBytes(allocator, st.path);
            return .undef;
        }
        next_id.* += 1;
        dbs.append(allocator, st) catch @panic("out of memory");
        return makeDbObject(st.id);
    }

    fn constants(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("SQLITE_CHANGESET_OMIT"),       num(0), str("SQLITE_CHANGESET_REPLACE"),     num(1),
            str("SQLITE_CHANGESET_ABORT"),      num(2), str("SQLITE_CHANGESET_DATA"),        num(1),
            str("SQLITE_CHANGESET_NOTFOUND"),   num(2), str("SQLITE_CHANGESET_CONFLICT"),    num(3),
            str("SQLITE_CHANGESET_CONSTRAINT"), num(4), str("SQLITE_CHANGESET_FOREIGN_KEY"), num(5),
        });
    }

    fn applyFail(
        ctx: *NodeSqliteExtra.ApplyCtx,
        ret: c_int,
        _: V,
    ) c_int {
        ctx.js_threw = true;
        return ret;
    }

    fn applyFilter(p: ?*anyopaque, z_tab: [*:0]const u8) callconv(.c) c_int {
        const ptr = p orelse return 1;
        const ctx: *NodeSqliteExtra.ApplyCtx = @ptrCast(@alignCast(ptr));
        if (ctx.js_threw or pending != null) return 0;
        const ffn = ctx.filter_fn orelse return 1;
        const tab = RtHelpers.makeStr(std.mem.span(z_tab));
        const res = ffn.asCall().call(&.{tab});
        if (pending != null) {
            res.drop();
            return applyFail(ctx, 0, .undef);
        }
        if (res.truth()) {
            return 1;
        }
        return 0;
    }

    fn applyConflict(p: ?*anyopaque, e_conflict: c_int, _: ?*anyopaque) callconv(.c) c_int {
        const ctx: *NodeSqliteExtra.ApplyCtx = @ptrCast(
            @alignCast(p orelse return NodeSqliteExtra.SQLITE_CHANGESET_ABORT),
        );
        if (ctx.js_threw or pending != null) {
            return NodeSqliteExtra.SQLITE_CHANGESET_ABORT;
        }
        const cfn = ctx.conflict_fn orelse return NodeSqliteExtra.SQLITE_CHANGESET_ABORT;
        const arg = num(@floatFromInt(e_conflict));
        const res = cfn.asCall().call(&.{arg});
        defer res.drop();
        if (pending != null) return applyFail(ctx, NodeSqliteExtra.SQLITE_CHANGESET_ABORT, .undef);
        if (!res.isNum() or !std.math.isFinite(res.asNum()) or @trunc(res.asNum()) != res.asNum()) {
            return applyFail(
                ctx,
                NodeSqliteExtra.SQLITE_CHANGESET_ABORT,
                NodeSqlite.throwType("The \"onConflict\" callback must return an integer"),
            );
        }
        const code: i64 = @intFromFloat(res.asNum());
        if (code != NodeSqliteExtra.SQLITE_CHANGESET_OMIT and
            code != NodeSqliteExtra.SQLITE_CHANGESET_REPLACE and
            code != NodeSqliteExtra.SQLITE_CHANGESET_ABORT)
        {
            return applyFail(
                ctx,
                NodeSqliteExtra.SQLITE_CHANGESET_ABORT,
                NodeSqlite.throwRange("Invalid conflict resolution value"),
            );
        }
        return @intCast(code);
    }

    pub fn dbApplyChangesetFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = NodeSqlite.requireDb(frame, true) orelse return .undef;
        const bytes: []const u8 = bytes_blk: {
            if (comptime feat.binary) {
                break :bytes_blk BinaryViews.extractBytes(Builtins.arg(frame.args, 0)) orelse
                    return NodeSqlite.throwType(
                        "The \"changeset\" argument must be an instance of Uint8Array",
                    );
            }
            return NodeSqlite.throwType(
                "The \"changeset\" argument must be an instance of Uint8Array",
            );
        };
        if (bytes.len > NodeSqlite.max_c_int) {
            return NodeSqlite.throwRange("Changeset is too large");
        }
        var actx = NodeSqliteExtra.ApplyCtx{};
        const opts_v = Builtins.arg(frame.args, 1);
        if (!opts_v.isUndef()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return NodeSqlite.throwType("The \"options\" argument must be of type object");
            }
            if (!NodeSqliteExtraOps.readOptFn(
                opts_v.asCol(),
                "filter",
                &actx.filter_fn,
                "The \"options.filter\" argument must be of type function",
            )) {
                return .undef;
            }
            if (!NodeSqliteExtraOps.readOptFn(
                opts_v.asCol(),
                "onConflict",
                &actx.conflict_fn,
                "The \"options.onConflict\" argument must be of type function",
            )) {
                return .undef;
            }
        }
        const ptr: ?*const anyopaque = b388: {
            if (bytes.len == 0) break :b388 null;
            break :b388 @ptrCast(bytes.ptr);
        };
        const rc =
            NodeSqliteExtra.sqlite3changeset_apply(
                db.handle.?,
                @intCast(bytes.len),
                ptr,
                if (actx.filter_fn != null) applyFilter else null,
                applyConflict,
                &actx,
            );
        if (actx.js_threw or pending != null) return .undef;
        if (rc == SQLITE_OK) {
            return boolean(true);
        } else if (rc == NodeSqliteExtra.SQLITE_ABORT) {
            return boolean(false);
        } else {
            return NodeSqlite.throwSqliteErr(db.handle, rc, null);
        }
    }
};
