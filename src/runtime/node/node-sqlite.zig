// Native node:sqlite (DatabaseSync, StatementSync, constants) backed by static SQLite 3.49.1.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const Objects = _zls.Objects;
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
const sqlite_has_extra = @hasDecl(sqlite_root, "NodeSqliteExtra");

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

    const DbState = struct { id: u64, handle: ?*Sqlite3 = null, path: []u8 = &.{}, read_only: bool = false, fk_enabled: bool = true, read_bigints: bool = false, allow_bare: bool = true, allow_unknown: bool = false, return_arrays: bool = false };
    const RowCache = struct { col_count: usize, unique_count: usize, shape_id: u32, has_dups: bool, has_special: bool, key_vals: []V, slot_map: []u32 };
    const StmtState = struct { id: u64, db_id: u64, handle: ?*Sqlite3Stmt = null, read_bigints: bool = false, allow_bare: bool = true, allow_unknown: bool = false, return_arrays: bool = false, row_cache: ?RowCache = null };
    const OpenStmtCtx = struct { st: *StmtState, stmt: *Sqlite3Stmt, db: *Sqlite3 };
    const DbSimpleOp = enum { is_open, open, close, dispose };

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
        return setErr(Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg_s), str("code"), str("ERR_SQLITE_ERROR"), str("errcode"), num(@floatFromInt(ext_code)), str("errstr"), RtHelpers.makeStr(errstr_s) }));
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
        if (st.handle != null) return failBool(RtHelpers.throwCodeError("Error", "ERR_SQLITE_ERROR", "database is already open"));
        const flags: c_int = if (st.read_only) SQLITE_OPEN_READONLY else (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE);
        if (std.mem.indexOfScalar(u8, st.path, 0) != null) return failBool(RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'path' must be a string without null bytes"));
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
        if (!a0.isUndef() and !a0.isStr()) return throwType("The \"dbName\" argument must be of type string");
        if (!a0.isUndef() and std.mem.indexOfScalar(u8, a0.asStr().bytes, 0) != null) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'dbName' must be a string without null bytes");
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
        if (!a0.isBool()) return throwType("The \"readOnly\" argument must be of type boolean");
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
        if (std.mem.indexOfScalar(u8, a0.asStr().bytes, 0) != null) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'sql' must be a string without null bytes");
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
        stmts.append(allocator, .{ .id = sid, .db_id = db.id, .handle = ready, .read_bigints = db.read_bigints, .allow_bare = db.allow_bare, .allow_unknown = db.allow_unknown, .return_arrays = db.return_arrays }) catch @panic("out of memory");
        return makeStmtObject(sid);
    }

    fn bindOne(stmt: *Sqlite3Stmt, db: *Sqlite3, idx: c_int, val: V) bool {
        const rc: c_int = switch (val.view()) {
            .nil, .undef => sqlite3_bind_null(stmt, idx),
            .num => |n| if (std.math.isFinite(n) and @trunc(n) == n and n >= -0x1p63 and n < 0x1p63) sqlite3_bind_int64(stmt, idx, @intFromFloat(n)) else sqlite3_bind_double(stmt, idx, n),
            .str => |s| blk: {
                if (s.bytes.len > max_c_int) return failBool(throwRange("String value is too large to bind"));
                break :blk sqlite3_bind_text(stmt, idx, if (s.bytes.len == 0) "".ptr else s.bytes.ptr, @intCast(s.bytes.len), SQLITE_TRANSIENT);
            },
            .collection => |c| blk: {
                if (comptime feat.bigint) {
                    if (c.kind == .bigint) {
                        const i = c.data.bigint.?.toI64Exact() orelse return failBool(throwRange("BigInt value is too large to bind"));
                        break :blk sqlite3_bind_int64(stmt, idx, i);
                    }
                }
                if (comptime feat.binary) {
                    if (BinaryViews.extractBytes(val)) |bytes| {
                        if (bytes.len > max_c_int) return failBool(throwRange("Blob value is too large to bind"));
                        break :blk sqlite3_bind_blob(stmt, idx, if (bytes.len == 0) "".ptr else bytes.ptr, @intCast(bytes.len), SQLITE_TRANSIENT);
                    }
                }
                return failBool(throwType("Provided value cannot be bound to SQLite parameter"));
            },
            else => return failBool(throwType("Provided value cannot be bound to SQLite parameter")),
        };
        return if (rc == SQLITE_OK) true else failBool(throwSqliteErr(db, rc, null));
    }
    fn bindNamedParams(st: *StmtState, db: *Sqlite3, stmt: *Sqlite3Stmt, param_count: c_int, obj_v: V) bool {
        const obj = obj_v.asCol();
        const keys = Objects.ownVisibleKeys(obj, false);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        for (keys) |kv| {
            const key = kv.asStr().bytes;
            var exact_idx: c_int = 0;
            var bare_idx: c_int = 0;
            var bare_name: []const u8 = "";
            var bare_hits: usize = 0;
            var i: c_int = 1;
            while (i <= param_count) : (i += 1) {
                const pname = std.mem.span(sqlite3_bind_parameter_name(stmt, i) orelse continue);
                if (pname.len == 0 or (pname[0] != ':' and pname[0] != '@' and pname[0] != '$')) continue;
                if (eq(u8, pname, key)) {
                    exact_idx = i;
                    break;
                }
                if (st.allow_bare and pname.len > 1 and eq(u8, pname[1..], key)) {
                    bare_idx = i;
                    bare_name = pname;
                    bare_hits += 1;
                }
            }
            if (exact_idx == 0 and bare_hits > 1) return failBool(RtHelpers.throwCodeError("Error", "ERR_INVALID_STATE", "Cannot create bare named parameter because of conflicting names"));
            const target_idx = if (exact_idx != 0) exact_idx else bare_idx;
            if (target_idx == 0) {
                if (st.allow_unknown) continue;
                const msg = std.mem.concat(allocator, u8, &.{ "Unknown named parameter '", key, "'" }) catch @panic("out of memory");
                defer allocator.free(msg);
                return failBool(setErr(Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str("ERR_INVALID_STATE") })));
            }
            if (exact_idx == 0 and LangOps.hasOwnPublic(obj, bare_name)) continue;
            const val = LangOps.readOwnProp(obj_v, key) orelse .undef;
            defer val.drop();
            if (pending != null or !bindOne(stmt, db, target_idx, val)) return false;
        }
        return true;
    }
    fn bindParams(st: *StmtState, db: *Sqlite3, stmt: *Sqlite3Stmt, args: []const V) bool {
        _ = sqlite3_reset(stmt);
        _ = sqlite3_clear_bindings(stmt);
        const param_count = sqlite3_bind_parameter_count(stmt);
        const has_named = args.len > 0 and args[0].isCol() and args[0].asCol().kind == .object;
        if (has_named and !bindNamedParams(st, db, stmt, param_count, args[0])) return false;
        const pos_args = if (has_named) args[1..] else args;
        var anon_cursor: usize = 0;
        var i: c_int = 1;
        while (i <= param_count) : (i += 1) {
            const raw = sqlite3_bind_parameter_name(stmt, i);
            if (raw == null) {
                if (anon_cursor < pos_args.len and !bindOne(stmt, db, i, pos_args[anon_cursor])) return false;
                anon_cursor += 1;
                continue;
            }
            const pname = std.mem.span(raw.?);
            if (pname.len > 1 and pname[0] == '?') {
                const pos = std.fmt.parseInt(usize, pname[1..], 10) catch continue;
                if (pos >= 1 and pos - 1 < pos_args.len and !bindOne(stmt, db, i, pos_args[pos - 1])) return false;
            }
        }
        return true;
    }

    fn int64ToV(v: i64, as_bigint: bool) ?V {
        if (as_bigint) return if (comptime feat.bigint) BigIntBuiltin.fromI64V(v) else num(@floatFromInt(v));
        return if (v < -max_safe_int or v > max_safe_int) failNull(V, throwRange("Value is too large to be represented as a JavaScript number")) else num(@floatFromInt(v));
    }
    fn readColValue(stmt: *Sqlite3Stmt, col: c_int, read_bigints: bool) ?V {
        return switch (sqlite3_column_type(stmt, col)) {
            SQLITE_NULL => .nil,
            SQLITE_INTEGER => int64ToV(sqlite3_column_int64(stmt, col), read_bigints),
            SQLITE_FLOAT => num(sqlite3_column_double(stmt, col)),
            SQLITE_TEXT => blk: {
                const ptr = sqlite3_column_text(stmt, col);
                const n = sqlite3_column_bytes(stmt, col);
                break :blk if (ptr == null or n <= 0) str("") else RtHelpers.makeStr(ptr.?[0..@intCast(n)]);
            },
            SQLITE_BLOB => blk: {
                const ptr = sqlite3_column_blob(stmt, col);
                const n = sqlite3_column_bytes(stmt, col);
                if (comptime !feat.binary) break :blk Collection.make(true, &.{});
                const raw = if (ptr == null or n <= 0) allocator.alloc(u8, 0) catch @panic("out of memory") else allocator.dupe(u8, ptr.?[0..@intCast(n)]) catch @panic("out of memory");
                break :blk BufferBuiltin.makeFromRaw(raw, false);
            },
            else => .nil,
        };
    }
    fn readRow(st: *StmtState, stmt: *Sqlite3Stmt) ?V {
        const count_c = sqlite3_column_count(stmt);
        const count: usize = if (count_c > 0) @intCast(count_c) else 0;
        if (st.return_arrays) {
            const items = allocator.alloc(V, count) catch @panic("out of memory");
            defer allocator.free(items);
            for (0..count) |i| items[i] = readColValue(stmt, @intCast(i), st.read_bigints) orelse {
                Builtins.release(items[0..i]);
                return null;
            };
            return Collection.make(true, items);
        }
        if (comptime sqlite_has_extra) return Extra.readRowObj(st, stmt, count) else unreachable;
    }
    fn collectRows(ctx: OpenStmtCtx, args: []const V) ?V {
        if (!bindParams(ctx.st, ctx.db, ctx.stmt, args)) return null;
        defer _ = sqlite3_reset(ctx.stmt);
        var rows: std.ArrayList(V) = .empty;
        defer rows.deinit(allocator);
        while (true) {
            const rc = sqlite3_step(ctx.stmt);
            if (rc == SQLITE_DONE) break;
            if (rc != SQLITE_ROW) {
                Builtins.release(rows.items);
                return failNull(V, throwSqliteErr(ctx.db, rc, null));
            }
            const row = readRow(ctx.st, ctx.stmt) orelse {
                Builtins.release(rows.items);
                return null;
            };
            rows.append(allocator, row) catch @panic("out of memory");
        }
        return Collection.make(true, rows.items);
    }

    fn optCStr(p: ?[*:0]const u8) V {
        return if (p) |s| RtHelpers.makeStr(std.mem.span(s)) else .nil;
    }
    fn stmtSourceSqlFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        return RtHelpers.makeStr(std.mem.span(sqlite3_sql(ctx.stmt) orelse return str("")));
    }
    fn stmtExpandedSqlFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        const raw = sqlite3_expanded_sql(ctx.stmt) orelse return .undef;
        defer sqlite3_free(raw);
        return RtHelpers.makeStr(std.mem.span(raw));
    }
    fn stmtRunFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        if (!bindParams(ctx.st, ctx.db, ctx.stmt, frame.args)) return .undef;
        defer _ = sqlite3_reset(ctx.stmt);
        while (true) {
            const rc = sqlite3_step(ctx.stmt);
            if (rc == SQLITE_DONE) break;
            if (rc != SQLITE_ROW) return throwSqliteErr(ctx.db, rc, null);
        }
        const changes_v = int64ToV(sqlite3_changes64(ctx.db), ctx.st.read_bigints) orelse return .undef;
        const rowid_v = int64ToV(sqlite3_last_insert_rowid(ctx.db), ctx.st.read_bigints) orelse {
            changes_v.drop();
            return .undef;
        };
        return Collection.make(false, &.{ str("changes"), changes_v, str("lastInsertRowid"), rowid_v });
    }
    fn stmtGetFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        if (!bindParams(ctx.st, ctx.db, ctx.stmt, frame.args)) return .undef;
        defer _ = sqlite3_reset(ctx.stmt);
        const rc = sqlite3_step(ctx.stmt);
        if (rc == SQLITE_DONE) return .undef;
        return if (rc == SQLITE_ROW) (readRow(ctx.st, ctx.stmt) orelse .undef) else throwSqliteErr(ctx.db, rc, null);
    }
    fn stmtAllFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        return collectRows(ctx, frame.args) orelse .undef;
    }
    fn stmtIterateFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        const arr = collectRows(ctx, frame.args) orelse return .undef;
        defer arr.drop();
        return Collection.makeIterator(arr.asCol(), .values);
    }
    fn stmtColumnsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx = requireOpenStmt(frame) orelse return .undef;
        const count_c = sqlite3_column_count(ctx.stmt);
        const count: usize = if (count_c > 0) @intCast(count_c) else 0;
        const items = allocator.alloc(V, count) catch @panic("out of memory");
        defer allocator.free(items);
        for (0..count) |i| {
            const col: c_int = @intCast(i);
            items[i] = Collection.make(false, &.{ str("column"), optCStr(sqlite3_column_origin_name(ctx.stmt, col)), str("database"), optCStr(sqlite3_column_database_name(ctx.stmt, col)), str("name"), optCStr(sqlite3_column_name(ctx.stmt, col)), str("table"), optCStr(sqlite3_column_table_name(ctx.stmt, col)), str("type"), optCStr(sqlite3_column_decltype(ctx.stmt, col)) });
        }
        return Collection.make(true, items);
    }
    fn StmtFlagSetter(comptime field: []const u8) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ctx = requireOpenStmt(frame) orelse return .undef;
                const a0 = Builtins.arg(frame.args, 0);
                if (!a0.isBool()) return throwType("The \"enabled\" argument must be of type boolean");
                @field(ctx.st, field) = a0.asBool();
                return .undef;
            }
        };
    }

    fn meth(code: *const fn (Frame) V, arity: u16, id: u32) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = id, .env = null });
    }
    fn makeStmtObject(id: u64) V {
        return Collection.make(false, &.{
            str("\x00tag"),                     str("StatementSync"),                                       str("\x00id"),                         num(@floatFromInt(id)),
            str("\x00g:sourceSQL"),             meth(stmtSourceSqlFn, 0, 0x5351_0010),                      str("\x00g:expandedSQL"),              meth(stmtExpandedSqlFn, 0, 0x5351_0011),
            str("run"),                         meth(stmtRunFn, 0, 0x5351_0012),                            str("get"),                            meth(stmtGetFn, 0, 0x5351_0013),
            str("all"),                         meth(stmtAllFn, 0, 0x5351_0014),                            str("iterate"),                        meth(stmtIterateFn, 0, 0x5351_0015),
            str("columns"),                     meth(stmtColumnsFn, 0, 0x5351_0016),                        str("setReadBigInts"),                 meth(StmtFlagSetter("read_bigints").call, 1, 0x5351_0017),
            str("setAllowBareNamedParameters"), meth(StmtFlagSetter("allow_bare").call, 1, 0x5351_0018),    str("setAllowUnknownNamedParameters"), meth(StmtFlagSetter("allow_unknown").call, 1, 0x5351_0019),
            str("setReturnArrays"),             meth(StmtFlagSetter("return_arrays").call, 1, 0x5351_001a),
        });
    }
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
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) return throwType("The \"options\" argument must be of type object");
            const o = opts_v.asCol();
            open_now = parseOptBool(o, "open", true) orelse return .undef;
            inline for (.{ .{ "readOnly", "read_only" }, .{ "enableForeignKeyConstraints", "fk_enabled" }, .{ "readBigInts", "read_bigints" }, .{ "allowBareNamedParameters", "allow_bare" }, .{ "allowUnknownNamedParameters", "allow_unknown" }, .{ "returnArrays", "return_arrays" } }) |spec| {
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
