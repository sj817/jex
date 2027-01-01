// Native node:sqlite (DatabaseSync, StatementSync, constants) backed by static SQLite 3.49.1.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeSqliteDb = _zls.NodeSqliteDb;
const NodeSqliteStmt = _zls.NodeSqliteStmt;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
const sqlite_root = @This();
pub const sqlite_has_extra = @hasDecl(sqlite_root, "NodeSqliteExtra");

pub const NodeSqlite = struct {
    const Extra = if (sqlite_has_extra) @field(
        sqlite_root,
        "NodeSqliteExtra",
    ) else struct {};
    const eq = std.mem.eql;
    const Sqlite3 = opaque {};
    const Sqlite3Stmt = opaque {};
    const SqliteDestructor = ?*const anyopaque;

    const SQLITE_OK: c_int = 0;
    const SQLITE_ROW: c_int = 100;
    const SQLITE_DONE: c_int = 101;
    const SQLITE_INTEGER: c_int = 1;
    const SQLITE_FLOAT: c_int = 2;
    const SQLITE_TEXT: c_int = 3;
    const SQLITE_BLOB: c_int = 4;
    const SQLITE_NULL: c_int = 5;
    const SQLITE_OPEN_READONLY: c_int = 1;
    const SQLITE_OPEN_READWRITE: c_int = 2;
    const SQLITE_OPEN_CREATE: c_int = 4;
    const SQLITE_TRANSIENT: SqliteDestructor = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
    const max_safe_int: i64 = 9007199254740991;
    const max_c_int: usize = @intCast(std.math.maxInt(c_int));

    extern "c" fn sqlite3_open_v2(
        filename: [*:0]const u8,
        ppDb: *?*Sqlite3,
        flags: c_int,
        zVfs: ?[*:0]const u8,
    ) c_int;
    extern "c" fn sqlite3_close_v2(db: ?*Sqlite3) c_int;
    extern "c" fn sqlite3_exec(
        db: *Sqlite3,
        sql: [*:0]const u8,
        cb: ?*const anyopaque,
        arg: ?*anyopaque,
        errmsg: ?*?[*:0]u8,
    ) c_int;
    extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
    extern "c" fn sqlite3_prepare_v2(
        db: *Sqlite3,
        zSql: [*]const u8,
        nByte: c_int,
        ppStmt: *?*Sqlite3Stmt,
        pzTail: ?*?[*]const u8,
    ) c_int;
    extern "c" fn sqlite3_step(stmt: *Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_reset(stmt: *Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_clear_bindings(stmt: *Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_finalize(stmt: ?*Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_changes64(db: *Sqlite3) i64;
    extern "c" fn sqlite3_last_insert_rowid(db: *Sqlite3) i64;
    extern "c" fn sqlite3_errcode(db: *Sqlite3) c_int;
    extern "c" fn sqlite3_extended_errcode(db: *Sqlite3) c_int;
    extern "c" fn sqlite3_errmsg(db: *Sqlite3) [*:0]const u8;
    extern "c" fn sqlite3_errstr(code: c_int) [*:0]const u8;
    extern "c" fn sqlite3_db_filename(db: *Sqlite3, zDbName: [*:0]const u8) ?[*:0]const u8;
    extern "c" fn sqlite3_sql(stmt: *Sqlite3Stmt) ?[*:0]const u8;
    extern "c" fn sqlite3_expanded_sql(stmt: *Sqlite3Stmt) ?[*:0]u8;
    extern "c" fn sqlite3_bind_parameter_count(stmt: *Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_bind_parameter_name(stmt: *Sqlite3Stmt, idx: c_int) ?[*:0]const u8;
    extern "c" fn sqlite3_bind_null(stmt: *Sqlite3Stmt, idx: c_int) c_int;
    extern "c" fn sqlite3_bind_int64(stmt: *Sqlite3Stmt, idx: c_int, val: i64) c_int;
    extern "c" fn sqlite3_bind_double(stmt: *Sqlite3Stmt, idx: c_int, val: f64) c_int;
    extern "c" fn sqlite3_bind_text(
        stmt: *Sqlite3Stmt,
        idx: c_int,
        val: [*]const u8,
        len: c_int,
        dest: SqliteDestructor,
    ) c_int;
    extern "c" fn sqlite3_bind_blob(
        stmt: *Sqlite3Stmt,
        idx: c_int,
        val: ?[*]const u8,
        len: c_int,
        dest: SqliteDestructor,
    ) c_int;
    extern "c" fn sqlite3_column_count(stmt: *Sqlite3Stmt) c_int;
    extern "c" fn sqlite3_column_name(stmt: *Sqlite3Stmt, col: c_int) ?[*:0]const u8;
    extern "c" fn sqlite3_column_type(stmt: *Sqlite3Stmt, col: c_int) c_int;
    extern "c" fn sqlite3_column_int64(stmt: *Sqlite3Stmt, col: c_int) i64;
    extern "c" fn sqlite3_column_double(stmt: *Sqlite3Stmt, col: c_int) f64;
    extern "c" fn sqlite3_column_text(stmt: *Sqlite3Stmt, col: c_int) ?[*]const u8;
    extern "c" fn sqlite3_column_blob(stmt: *Sqlite3Stmt, col: c_int) ?[*]const u8;
    extern "c" fn sqlite3_column_bytes(stmt: *Sqlite3Stmt, col: c_int) c_int;
    extern "c" fn sqlite3_column_database_name(stmt: *Sqlite3Stmt, col: c_int) ?[*:0]const u8;
    extern "c" fn sqlite3_column_table_name(stmt: *Sqlite3Stmt, col: c_int) ?[*:0]const u8;
    extern "c" fn sqlite3_column_origin_name(stmt: *Sqlite3Stmt, col: c_int) ?[*:0]const u8;
    extern "c" fn sqlite3_column_decltype(stmt: *Sqlite3Stmt, col: c_int) ?[*:0]const u8;

    const DbState = struct {
        id: u64,
        handle: ?*Sqlite3 = null,
        path: []u8 = &.{},
        read_only: bool = false,
        fk_enabled: bool = true,
        read_bigints: bool = false,
        allow_bare: bool = true,
        allow_unknown: bool = false,
        return_arrays: bool = false,
    };

    const RowCache = struct {
        col_count: usize,
        unique_count: usize,
        shape_id: u32,
        has_dups: bool,
        has_special: bool,
        key_vals: []V,
        slot_map: []u32,
    };

    const StmtState = struct {
        id: u64,
        db_id: u64,
        handle: ?*Sqlite3Stmt = null,
        read_bigints: bool = false,
        allow_bare: bool = true,
        allow_unknown: bool = false,
        return_arrays: bool = false,
        row_cache: ?RowCache = null,
    };

    const OpenStmtCtx = struct { st: *StmtState, stmt: *Sqlite3Stmt, db: *Sqlite3 };

    const DbSimpleOp = enum {
        is_open,
        open,
        close,
        dispose,
    };

    var dbs: std.ArrayList(DbState) = .empty;
    var stmts: std.ArrayList(StmtState) = .empty;
    var next_id: u64 = 1;

    fn cleanup() void {
        if (comptime sqlite_has_extra) Extra.cleanupSessions();
        for (stmts.items) |*s| {
            if (comptime sqlite_has_extra) Extra.freeRowCache(&s.row_cache);
            if (s.handle) |h| _ = sqlite3_finalize(h);
        }
        stmts.deinit(allocator);
        stmts = .empty;
        for (dbs.items) |d| {
            if (d.handle) |h| _ = sqlite3_close_v2(h);
            RtHelpers.freeBytes(allocator, d.path);
        }
        dbs.deinit(allocator);
        dbs = .empty;
        next_id = 1;
    }

    fn failBool(v: V) bool {
        _ = v;
        return false;
    }

    fn failNull(comptime T: type, v: V) ?T {
        _ = v;
        return null;
    }

    fn throwType(msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }

    fn throwRange(msg: []const u8) V {
        return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", msg);
    }

    fn throwNotOpen() V {
        return RtHelpers.throwCodeError("Error", "ERR_SQLITE_ERROR", "database is not open");
    }

    fn setErr(value: V) V {
        value.asCol().is_error = true;
        CallStack.attach(value.asCol());
        pending = value;
        return .undef;
    }

    fn throwSqliteErr(db: ?*Sqlite3, fallback_code: c_int, custom_msg: ?[]const u8) V {
        const ext_code = if (db) |h| blk: {
            const ec = sqlite3_extended_errcode(h);
            break :blk if (ec != SQLITE_OK) ec else fallback_code;
        } else fallback_code;
        const errstr_s = std.mem.span(sqlite3_errstr(ext_code));
        const msg_s: []const u8 = custom_msg orelse
            (if (db) |h| std.mem.span(sqlite3_errmsg(h)) else errstr_s);
        return setErr(Collection.make(false, &.{
            str("name"),
            str("Error"),
            str("message"),
            RtHelpers.makeStr(msg_s),
            str("code"),
            str("ERR_SQLITE_ERROR"),
            str("errcode"),
            num(@floatFromInt(ext_code)),
            str("errstr"),
            RtHelpers.makeStr(errstr_s),
        }));
    }

    fn valId(val: V, expected_tag: []const u8) ?u64 {
        if (!val.isCol() or val.asCol().kind != .object) return null;
        const c = val.asCol();
        const tag = c.lookup("\x00tag") orelse return null;
        if (!tag.*.isStr() or !eq(u8, tag.asStr().bytes, expected_tag)) return null;
        const id_sl = c.lookup("\x00id") orelse return null;
        if (id_sl.*.isNum()) {
            return @intFromFloat(id_sl.asNum());
        }
        return null;
    }

    fn receiverId(frame: Frame, expected_tag: []const u8) ?u64 {
        return valId(frame.receiver, expected_tag);
    }

    fn lookupDbVal(val: V, must_open: bool, bad_type_msg: []const u8) ?*DbState {
        const id = valId(val, "DatabaseSync") orelse
            return failNull(*DbState, Flow.throwError("TypeError", bad_type_msg));
        for (dbs.items) |*db| {
            if (db.id == id) {
                if (!must_open or db.handle != null) return db;
                return failNull(*DbState, throwNotOpen());
            }
        }
        return failNull(*DbState, throwNotOpen());
    }

    fn requireDb(frame: Frame, must_open: bool) ?*DbState {
        return lookupDbVal(frame.receiver, must_open, "Illegal invocation");
    }

    fn requireOpenStmt(frame: Frame) ?OpenStmtCtx {
        const id = receiverId(frame, "StatementSync") orelse
            return failNull(OpenStmtCtx, Flow.throwError("TypeError", "Illegal invocation"));
        for (stmts.items) |*st| {
            if (st.id == id) {
                if (st.handle) |stmt| {
                    for (dbs.items) |*db_st| {
                        if (db_st.id == st.db_id) {
                            if (db_st.handle) |db_h| {
                                return .{ .st = st, .stmt = stmt, .db = db_h };
                            }
                        }
                    }
                }
                break;
            }
        }
        return failNull(OpenStmtCtx, throwNotOpen());
    }

    fn parseOptBool(obj: *Collection, key: []const u8, default_val: bool) ?bool {
        const slot = obj.lookup(key) orelse return default_val;
        if (slot.*.isUndef()) return default_val;
        if (slot.*.isBool()) {
            return slot.asBool();
        }
        return failNull(bool, throwType("Invalid boolean option"));
    }

    fn openDbState(st: *DbState) bool {
        if (st.handle != null) {
            return failBool(RtHelpers.throwCodeError(
                "Error",
                "ERR_SQLITE_ERROR",
                "database is already open",
            ));
        }
        const flags: c_int = b283: {
            if (st.read_only) break :b283 SQLITE_OPEN_READONLY;
            break :b283 (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE);
        };
        if (std.mem.indexOfScalar(u8, st.path, 0) != null) {
            return failBool(RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'path' must be a string without null bytes",
            ));
        }
        const path_z = allocator.dupeZ(u8, st.path) catch @panic("out of memory");
        defer allocator.free(path_z);
        var h: ?*Sqlite3 = null;
        const rc = sqlite3_open_v2(path_z.ptr, &h, flags, null);
        if (rc != SQLITE_OK) {
            _ = throwSqliteErr(h, rc, null);
            if (h != null) {
                _ = sqlite3_close_v2(h);
            }
            return false;
        }
        st.handle = h;
        if (st.fk_enabled and !st.read_only) {
            _ = sqlite3_exec(h.?, "PRAGMA foreign_keys = ON", null, null, null);
        }
        return true;
    }

    fn closeDbState(st: *DbState) void {
        if (comptime sqlite_has_extra) Extra.closeDbSessions(st.id);
        for (stmts.items) |*s| if (s.db_id == st.id) {
            if (comptime sqlite_has_extra) Extra.freeRowCache(&s.row_cache);
            if (s.handle != null) {
                _ = sqlite3_finalize(s.handle);
                s.handle = null;
            }
        };
        if (st.handle) |h| {
            _ = sqlite3_close_v2(h);
            st.handle = null;
        }
    }

    fn makeDbObject(id: u64) V {
        return NodeSqliteDb.makeDbObject(id);
    }

    fn newDatabaseSync(args: []const V) V {
        return NodeSqliteDb.newDatabaseSync(args);
    }

    fn constants(args: []const V) V {
        return NodeSqliteDb.constants(args);
    }

    pub const int64ToV = NodeSqliteStmt.int64ToV;
    pub const meth = NodeSqliteStmt.meth;
    pub const readColValue = NodeSqliteStmt.readColValue;
};
