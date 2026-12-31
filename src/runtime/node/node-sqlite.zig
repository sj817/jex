// Native node:sqlite (DatabaseSync, StatementSync, constants) backed by static SQLite 3.49.1.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeSqliteStmt = _zls.NodeSqliteStmt;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
const sqlite_root = @This();
pub const sqlite_has_extra = @hasDecl(sqlite_root, "NodeSqliteExtra");

pub const NodeSqlite = struct {
    const Extra = if (sqlite_has_extra) @field(sqlite_root, "NodeSqliteExtra") else struct {};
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

    extern "c" fn sqlite3_open_v2(filename: [*:0]const u8, ppDb: *?*Sqlite3, flags: c_int, zVfs: ?[*:0]const u8) c_int;
    extern "c" fn sqlite3_close_v2(db: ?*Sqlite3) c_int;
    extern "c" fn sqlite3_exec(db: *Sqlite3, sql: [*:0]const u8, cb: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
    extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
    extern "c" fn sqlite3_prepare_v2(db: *Sqlite3, zSql: [*]const u8, nByte: c_int, ppStmt: *?*Sqlite3Stmt, pzTail: ?*?[*]const u8) c_int;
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
    extern "c" fn sqlite3_bind_text(stmt: *Sqlite3Stmt, idx: c_int, val: [*]const u8, len: c_int, dest: SqliteDestructor) c_int;
    extern "c" fn sqlite3_bind_blob(stmt: *Sqlite3Stmt, idx: c_int, val: ?[*]const u8, len: c_int, dest: SqliteDestructor) c_int;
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
        const msg_s: []const u8 = custom_msg orelse (if (db) |h| std.mem.span(sqlite3_errmsg(h)) else errstr_s);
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
        return if (id_sl.*.isNum()) @intFromFloat(id_sl.asNum()) else null;
    }

    fn receiverId(frame: Frame, expected_tag: []const u8) ?u64 {
        return valId(frame.receiver, expected_tag);
    }

    fn lookupDbVal(val: V, must_open: bool, bad_type_msg: []const u8) ?*DbState {
        const id = valId(val, "DatabaseSync") orelse return failNull(*DbState, Flow.throwError("TypeError", bad_type_msg));
        for (dbs.items) |*db| if (db.id == id) return if (!must_open or db.handle != null) db else failNull(*DbState, throwNotOpen());
        return failNull(*DbState, throwNotOpen());
    }

    fn requireDb(frame: Frame, must_open: bool) ?*DbState {
        return lookupDbVal(frame.receiver, must_open, "Illegal invocation");
    }

    fn requireOpenStmt(frame: Frame) ?OpenStmtCtx {
        const id = receiverId(frame, "StatementSync") orelse return failNull(OpenStmtCtx, Flow.throwError("TypeError", "Illegal invocation"));
        for (stmts.items) |*st| if (st.id == id) {
            if (st.handle) |stmt| for (dbs.items) |*db_st| if (db_st.id == st.db_id) {
                if (db_st.handle) |db_h| return .{ .st = st, .stmt = stmt, .db = db_h };
            };
            break;
        };
        return failNull(OpenStmtCtx, throwNotOpen());
    }

    fn parseOptBool(obj: *Collection, key: []const u8, default_val: bool) ?bool {
        const slot = obj.lookup(key) orelse return default_val;
        if (slot.*.isUndef()) return default_val;
        return if (slot.*.isBool()) slot.asBool() else failNull(bool, throwType("Invalid boolean option"));
    }

    fn openDbState(st: *DbState) bool {
        if (st.handle != null) {
            return failBool(RtHelpers.throwCodeError("Error", "ERR_SQLITE_ERROR", "database is already open"));
        }
        const flags: c_int = if (st.read_only) SQLITE_OPEN_READONLY else (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE);
        if (std.mem.indexOfScalar(u8, st.path, 0) != null) {
            return failBool(RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'path' must be a string without null bytes"));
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
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'dbName' must be a string without null bytes");
        }
        const raw: ?[*:0]const u8 = if (a0.isUndef()) sqlite3_db_filename(db.handle.?, "main") else blk: {
            const nz = allocator.dupeZ(u8, a0.asStr().bytes) catch @panic("out of memory");
            defer allocator.free(nz);
            break :blk sqlite3_db_filename(db.handle.?, nz.ptr);
        };
        const s = std.mem.span(raw orelse return .nil);
        return if (s.len == 0) .nil else RtHelpers.makeStr(s);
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
            _ = sqlite3_exec(h, if (a0.asBool()) "PRAGMA query_only = ON" else "PRAGMA query_only = OFF", null, null, null);
        }
        return .undef;
    }

    fn dbExecFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const db = requireDb(frame, true) orelse return .undef;
        const a0 = Builtins.arg(frame.args, 0);
        if (!a0.isStr()) return throwType("The \"sql\" argument must be of type string");
        if (std.mem.indexOfScalar(u8, a0.asStr().bytes, 0) != null) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'sql' must be a string without null bytes");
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
        const rc = sqlite3_prepare_v2(db.handle.?, if (sql.len == 0) "".ptr else sql.ptr, @intCast(sql.len), &stmt_h, null);
        if (rc != SQLITE_OK) return throwSqliteErr(db.handle, rc, null);
        const ready = stmt_h orelse return RtHelpers.throwCodeError("Error", "ERR_SQLITE_ERROR", "cannot prepare an empty SQL statement");
        const sid = next_id;
        next_id += 1;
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
            str("\x00tag"),      str("DatabaseSync"),                                 str("\x00id"),   num(@floatFromInt(id)),
            str("\x00g:isOpen"), meth(DbSimpleMethod(.is_open).call, 0, 0x5351_0001), str("exec"),     meth(dbExecFn, 1, 0x5351_0002),
            str("prepare"),      meth(dbPrepareFn, 1, 0x5351_0003),                   str("close"),    meth(DbSimpleMethod(.close).call, 0, 0x5351_0004),
            str("open"),         meth(DbSimpleMethod(.open).call, 0, 0x5351_0005),    str("location"), meth(dbLocationFn, 1, 0x5351_0006),
            str("setReadOnly"),  meth(dbSetReadOnlyFn, 1, 0x5351_0007),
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
        var st = DbState{ .id = next_id };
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
        next_id += 1;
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
};
