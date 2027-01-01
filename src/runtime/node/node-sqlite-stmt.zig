// Native node:sqlite StatementSync binding, execution, and row reading.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NodeSqlite = _zls.NodeSqlite;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const sqlite_has_extra = _zls.sqlite_has_extra;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeSqliteStmt = struct {
    const Sqlite3 = NodeSqlite.Sqlite3;
    const Sqlite3Stmt = NodeSqlite.Sqlite3Stmt;
    const StmtState = NodeSqlite.StmtState;
    const OpenStmtCtx = NodeSqlite.OpenStmtCtx;
    const SQLITE_OK = NodeSqlite.SQLITE_OK;
    const SQLITE_ROW = NodeSqlite.SQLITE_ROW;
    const SQLITE_DONE = NodeSqlite.SQLITE_DONE;
    const SQLITE_TRANSIENT = NodeSqlite.SQLITE_TRANSIENT;
    const failBool = NodeSqlite.failBool;
    const failNull = NodeSqlite.failNull;
    const throwType = NodeSqlite.throwType;
    const throwRange = NodeSqlite.throwRange;
    const throwSqliteErr = NodeSqlite.throwSqliteErr;
    const setErr = NodeSqlite.setErr;
    const requireOpenStmt = NodeSqlite.requireOpenStmt;
    const eq = std.mem.eql;
    const max_safe_int = NodeSqlite.max_safe_int;
    const max_c_int = NodeSqlite.max_c_int;
    const stmt_has_extra = sqlite_has_extra;
    const Extra = NodeSqlite.Extra;
    const SQLITE_INTEGER = NodeSqlite.SQLITE_INTEGER;
    const SQLITE_FLOAT = NodeSqlite.SQLITE_FLOAT;
    const SQLITE_TEXT = NodeSqlite.SQLITE_TEXT;
    const SQLITE_BLOB = NodeSqlite.SQLITE_BLOB;
    const SQLITE_NULL = NodeSqlite.SQLITE_NULL;
    const sqlite3_column_origin_name = NodeSqlite.sqlite3_column_origin_name;
    const sqlite3_column_table_name = NodeSqlite.sqlite3_column_table_name;
    const sqlite3_column_database_name = NodeSqlite.sqlite3_column_database_name;
    const sqlite3_column_decltype = NodeSqlite.sqlite3_column_decltype;
    const sqlite3_bind_null = NodeSqlite.sqlite3_bind_null;
    const sqlite3_bind_int64 = NodeSqlite.sqlite3_bind_int64;
    const sqlite3_bind_double = NodeSqlite.sqlite3_bind_double;
    const sqlite3_bind_text = NodeSqlite.sqlite3_bind_text;
    const sqlite3_bind_blob = NodeSqlite.sqlite3_bind_blob;
    const sqlite3_bind_parameter_count = NodeSqlite.sqlite3_bind_parameter_count;
    const sqlite3_bind_parameter_name = NodeSqlite.sqlite3_bind_parameter_name;
    const sqlite3_clear_bindings = NodeSqlite.sqlite3_clear_bindings;
    const sqlite3_reset = NodeSqlite.sqlite3_reset;
    const sqlite3_step = NodeSqlite.sqlite3_step;
    const sqlite3_column_count = NodeSqlite.sqlite3_column_count;
    const sqlite3_column_name = NodeSqlite.sqlite3_column_name;
    const sqlite3_column_type = NodeSqlite.sqlite3_column_type;
    const sqlite3_column_int64 = NodeSqlite.sqlite3_column_int64;
    const sqlite3_column_double = NodeSqlite.sqlite3_column_double;
    const sqlite3_column_text = NodeSqlite.sqlite3_column_text;
    const sqlite3_column_bytes = NodeSqlite.sqlite3_column_bytes;
    const sqlite3_column_blob = NodeSqlite.sqlite3_column_blob;
    const sqlite3_sql = NodeSqlite.sqlite3_sql;
    const sqlite3_expanded_sql = NodeSqlite.sqlite3_expanded_sql;
    const sqlite3_changes64 = NodeSqlite.sqlite3_changes64;
    const sqlite3_last_insert_rowid = NodeSqlite.sqlite3_last_insert_rowid;
    const sqlite3_free = NodeSqlite.sqlite3_free;

    fn bindOne(stmt: *Sqlite3Stmt, db: *Sqlite3, idx: c_int, val: V) bool {
        const rc: c_int = switch (val.view()) {
            .nil, .undef => sqlite3_bind_null(stmt, idx),
            .num => |n| if (std.math.isFinite(n) and @trunc(n) == n and
                n >= -0x1p63 and n < 0x1p63) sqlite3_bind_int64(
                stmt,
                idx,
                @intFromFloat(n),
            ) else sqlite3_bind_double(stmt, idx, n),
            .str => |s| blk: {
                if (s.bytes.len > max_c_int) {
                    return failBool(throwRange("String value is too large to bind"));
                }

                break :blk sqlite3_bind_text(
                    stmt,
                    idx,
                    if (s.bytes.len == 0) "".ptr else s.bytes.ptr,
                    @intCast(s.bytes.len),
                    SQLITE_TRANSIENT,
                );
            },
            .collection => |c| blk: {
                if (comptime feat.bigint) {
                    if (c.kind == .bigint) {
                        const i = c.data.bigint.?.toI64Exact() orelse
                            return failBool(throwRange("BigInt value is too large to bind"));
                        break :blk sqlite3_bind_int64(stmt, idx, i);
                    }
                }

                if (comptime feat.binary) {
                    if (BinaryViews.extractBytes(val)) |bytes| {
                        if (bytes.len > max_c_int) {
                            return failBool(throwRange("Blob value is too large to bind"));
                        }

                        break :blk sqlite3_bind_blob(
                            stmt,
                            idx,
                            if (bytes.len == 0) "".ptr else bytes.ptr,
                            @intCast(bytes.len),
                            SQLITE_TRANSIENT,
                        );
                    }
                }

                return failBool(throwType("Provided value cannot be bound to SQLite parameter"));
            },
            else => return failBool(throwType("Provided value cannot be bound to SQLite parameter")),
        };

        if (rc == SQLITE_OK) {
            return true;
        }

        return failBool(throwSqliteErr(db, rc, null));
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
                if (pname.len == 0 or (pname[0] != ':' and pname[0] != '@' and pname[0] != '$')) {
                    continue;
                }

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
            if (exact_idx == 0 and bare_hits > 1) {
                return failBool(RtHelpers.throwCodeError(
                    "Error",
                    "ERR_INVALID_STATE",
                    "Cannot create bare named parameter because of conflicting names",
                ));
            }
            const target_idx = if (exact_idx != 0) exact_idx else bare_idx;
            if (target_idx == 0) {
                if (st.allow_unknown) continue;
                const msg = std.mem.concat(allocator, u8, &.{ "Unknown named parameter '", key, "'" }) catch
                    @panic("out of memory");
                defer allocator.free(msg);

                return failBool(setErr(Collection.make(false, &.{
                    str("name"),
                    str("Error"),
                    str("message"),
                    RtHelpers.makeStr(msg),
                    str("code"),
                    str("ERR_INVALID_STATE"),
                })));
            }
            if (exact_idx == 0 and LangOps.hasOwnPublic(obj, bare_name)) continue;
            const val = LangOps.readOwnProp(obj_v, key) orelse V.undef;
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
                if (anon_cursor < pos_args.len and !bindOne(stmt, db, i, pos_args[anon_cursor])) {
                    return false;
                }
                anon_cursor += 1;
                continue;
            }
            const pname = std.mem.span(raw.?);
            if (pname.len > 1 and pname[0] == '?') {
                const pos = std.fmt.parseInt(usize, pname[1..], 10) catch continue;
                if (pos >= 1 and pos - 1 < pos_args.len and !bindOne(stmt, db, i, pos_args[pos - 1])) {
                    return false;
                }
            }
        }

        return true;
    }

    pub fn int64ToV(v: i64, as_bigint: bool) ?V {
        if (as_bigint) {
            if (comptime feat.bigint) return BigIntBuiltin.fromI64V(v);
            return num(@floatFromInt(v));
        }
        if (v < -max_safe_int or v > max_safe_int) {
            return failNull(V, throwRange("Value is too large to be represented as a JavaScript number"));
        }
        return num(@floatFromInt(v));
    }

    pub fn readColValue(stmt: *Sqlite3Stmt, col: c_int, read_bigints: bool) ?V {
        return switch (sqlite3_column_type(stmt, col)) {
            SQLITE_NULL => .nil,
            SQLITE_INTEGER => int64ToV(sqlite3_column_int64(stmt, col), read_bigints),
            SQLITE_FLOAT => num(sqlite3_column_double(stmt, col)),
            SQLITE_TEXT => blk: {
                const ptr = sqlite3_column_text(stmt, col);
                const n = sqlite3_column_bytes(stmt, col);
                if (ptr == null or n <= 0) break :blk str("");
                break :blk RtHelpers.makeStr(ptr.?[0..@intCast(n)]);
            },
            SQLITE_BLOB => blk: {
                const ptr = sqlite3_column_blob(stmt, col);
                const n = sqlite3_column_bytes(stmt, col);
                if (comptime !feat.binary) break :blk Collection.make(true, &.{});
                const raw = b246: {
                    if (ptr == null or
                        n <= 0) break :b246 allocator.alloc(u8, 0) catch @panic("out of memory");
                    break :b246 allocator.dupe(u8, ptr.?[0..@intCast(n)]) catch @panic("out of memory");
                };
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
        if (comptime stmt_has_extra) {
            return Extra.readRowObj(st, stmt, count);
        } else {
            unreachable;
        }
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
        if (p) |s| {
            return RtHelpers.makeStr(std.mem.span(s));
        } else {
            return .nil;
        }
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
        if (rc == SQLITE_ROW) {
            return (readRow(ctx.st, ctx.stmt) orelse .undef);
        }
        return throwSqliteErr(ctx.db, rc, null);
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
            items[i] = Collection.make(false, &.{
                str("column"),
                optCStr(sqlite3_column_origin_name(ctx.stmt, col)),
                str("database"),
                optCStr(sqlite3_column_database_name(ctx.stmt, col)),
                str("name"),
                optCStr(sqlite3_column_name(ctx.stmt, col)),
                str("table"),
                optCStr(sqlite3_column_table_name(ctx.stmt, col)),
                str("type"),
                optCStr(sqlite3_column_decltype(ctx.stmt, col)),
            });
        }
        return Collection.make(true, items);
    }

    fn StmtFlagSetter(comptime field: []const u8) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ctx = requireOpenStmt(frame) orelse return .undef;
                const a0 = Builtins.arg(frame.args, 0);
                if (!a0.isBool()) {
                    return throwType("The \"enabled\" argument must be of type boolean");
                }
                @field(ctx.st, field) = a0.asBool();
                return .undef;
            }
        };
    }

    pub fn meth(code: *const fn (Frame) V, arity: u16, id: u32) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = id, .env = null });
    }

    fn makeStmtObject(id: u64) V {
        return Collection.make(false, &.{
            str("\x00tag"),
            str("StatementSync"),
            str("\x00id"),
            num(@floatFromInt(id)),
            str("\x00g:sourceSQL"),
            meth(
                stmtSourceSqlFn,
                0,
                0x5351_0010,
            ),
            str("\x00g:expandedSQL"),
            meth(
                stmtExpandedSqlFn,
                0,
                0x5351_0011,
            ),
            str("run"),
            meth(
                stmtRunFn,
                0,
                0x5351_0012,
            ),
            str("get"),
            meth(
                stmtGetFn,
                0,
                0x5351_0013,
            ),
            str("all"),
            meth(
                stmtAllFn,
                0,
                0x5351_0014,
            ),
            str("iterate"),
            meth(
                stmtIterateFn,
                0,
                0x5351_0015,
            ),
            str("columns"),
            meth(
                stmtColumnsFn,
                0,
                0x5351_0016,
            ),
            str("setReadBigInts"),
            meth(
                StmtFlagSetter("read_bigints").call,
                1,
                0x5351_0017,
            ),
            str("setAllowBareNamedParameters"),
            meth(
                StmtFlagSetter("allow_bare").call,
                1,
                0x5351_0018,
            ),
            str("setAllowUnknownNamedParameters"),
            meth(
                StmtFlagSetter("allow_unknown").call,
                1,
                0x5351_0019,
            ),
            str("setReturnArrays"),
            meth(StmtFlagSetter("return_arrays").call, 1, 0x5351_001a),
        });
    }
};
// @jex-rt:end
