// Extended node:sqlite backup() and backupSync() helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeSqlite = _zls.NodeSqlite;
const NodeSqliteExtra = _zls.NodeSqliteExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeSqliteBackup = struct {
    const Sqlite3 = NodeSqliteExtra.Sqlite3;
    const Sqlite3Backup = NodeSqliteExtra.Sqlite3Backup;
    const BackupOpts = NodeSqliteExtra.BackupOpts;
    const SQLITE_OK = NodeSqliteExtra.SQLITE_OK;
    const SQLITE_DONE = NodeSqliteExtra.SQLITE_DONE;
    const SQLITE_BUSY = NodeSqliteExtra.SQLITE_BUSY;
    const SQLITE_LOCKED = NodeSqliteExtra.SQLITE_LOCKED;
    const SQLITE_ERROR = NodeSqliteExtra.SQLITE_ERROR;
    const dupeZ = NodeSqliteExtra.dupeZ;
    const readOptStr = NodeSqliteExtra.readOptStr;
    const readOptFn = NodeSqliteExtra.readOptFn;
    const sqlite3_backup_init = NodeSqliteExtra.sqlite3_backup_init;
    const sqlite3_backup_step = NodeSqliteExtra.sqlite3_backup_step;
    const sqlite3_backup_finish = NodeSqliteExtra.sqlite3_backup_finish;
    const sqlite3_backup_remaining = NodeSqliteExtra.sqlite3_backup_remaining;
    const sqlite3_backup_pagecount = NodeSqliteExtra.sqlite3_backup_pagecount;

    fn parseBackupOpts(opts_v: V) ?BackupOpts {
        var opts = BackupOpts{};

        if (opts_v.isUndef()) return opts;

        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeSqlite.failNull(
                BackupOpts,
                NodeSqlite.throwType("The \"options\" argument must be of type object"),
            );
        }

        const o = opts_v.asCol();
        var src_opt: ?[]const u8 = opts.source;
        var dst_opt: ?[]const u8 = opts.target;
        var prog_opt: ?V = null;
        if (!readOptStr(
            o,
            "source",
            &src_opt,
            false,
            "The \"options.source\" argument must be of type string",
        ) or
            !readOptStr(
                o,
                "target",
                &dst_opt,
                false,
                "The \"options.target\" argument must be of type string",
            ) or
            !readOptFn(
                o,
                "progress",
                &prog_opt,
                "The \"options.progress\" argument must be of type function",
            )) return null;
        opts.source = src_opt.?;
        opts.target = dst_opt.?;
        if (prog_opt) |pv| opts.progress = pv.asCall();
        if (o.lookup("rate")) |rs| {
            if (!rs.*.isUndef()) {
                if (!rs.*.isNum()) {
                    return NodeSqlite.failNull(
                        BackupOpts,
                        NodeSqlite.throwType("The \"options.rate\" argument must be of type number"),
                    );
                }

                if (!std.math.isFinite(rs.asNum()) or @trunc(rs.asNum()) != rs.asNum() or
                    rs.asNum() < 1 or rs.asNum() > @as(
                    f64,
                    @floatFromInt(NodeSqlite.max_c_int),
                )) {
                    return NodeSqlite.failNull(
                        BackupOpts,
                        NodeSqlite.throwRange("The \"options.rate\" argument must be a positive integer."),
                    );
                }
                opts.rate = @intFromFloat(rs.asNum());
            }
        }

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
            if (step_rc != SQLITE_OK and step_rc != SQLITE_BUSY and step_rc != SQLITE_LOCKED) {
                break;
            }
            busy_retries = if (step_rc == SQLITE_OK) 0 else busy_retries + 1;
            if (busy_retries > 64) break;
            if (progress_cb) |cb| {
                cb.call(&.{Collection.make(false, &.{
                    str("totalPages"),
                    num(@floatFromInt(total_pages)),
                    str("remainingPages"),
                    num(@floatFromInt(remaining)),
                })}).drop();
                if (pending != null) {
                    cb_failed = true;
                    break;
                }
            }
        }
        const finish_rc = sqlite3_backup_finish(bk);
        if (cb_failed) return .undef;
        if (step_rc != SQLITE_DONE) return NodeSqlite.throwSqliteErr(dest_db, step_rc, null);

        if (finish_rc == SQLITE_OK) {
            return num(@floatFromInt(total_pages));
        }
        return NodeSqlite.throwSqliteErr(dest_db, finish_rc, null);
    }

    fn backupSync(args: []const V) V {
        defer Builtins.release(args);
        const src_db =
            NodeSqlite.lookupDbVal(
                Builtins.arg(args, 0),
                true,
                "The \"sourceDb\" argument must be an instance of DatabaseSync",
            ) orelse return .undef;
        const path_v = Builtins.arg(args, 1);
        const path_bytes: []const u8 = b145: {
            if (path_v.isStr()) {
                break :b145 path_v.asStr().bytes;
            } else if (comptime feat.binary) {
                break :b145 BinaryViews.extractBytes(path_v) orelse
                    return NodeSqlite.throwType(
                        "The \"path\" argument must be of type string or Buffer",
                    );
            } else {
                return NodeSqlite.throwType("The \"path\" argument must be of type string");
            }
        };
        const opts = parseBackupOpts(Builtins.arg(args, 2)) orelse return .undef;
        const path_z = dupeZ(path_bytes);
        defer allocator.free(path_z);
        const src_z = dupeZ(opts.source);
        defer allocator.free(src_z);
        const dst_z = dupeZ(opts.target);
        defer allocator.free(dst_z);
        var dest_db: ?*Sqlite3 = null;
        const open_rc =
            NodeSqlite.sqlite3_open_v2(
                path_z.ptr,
                &dest_db,
                NodeSqlite.SQLITE_OPEN_READWRITE | NodeSqlite.SQLITE_OPEN_CREATE,
                null,
            );
        if (open_rc != SQLITE_OK) {
            _ = NodeSqlite.throwSqliteErr(dest_db, open_rc, null);
            if (dest_db != null) _ = NodeSqlite.sqlite3_close_v2(dest_db);

            return .undef;
        }
        defer _ = NodeSqlite.sqlite3_close_v2(dest_db);
        const bk = sqlite3_backup_init(dest_db.?, dst_z.ptr, src_db.handle.?, src_z.ptr) orelse
            return NodeSqlite.throwSqliteErr(dest_db, SQLITE_ERROR, null);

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
// @jex-rt:end
