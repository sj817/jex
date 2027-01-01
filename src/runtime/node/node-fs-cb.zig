// Native node:fs callback-style asynchronous APIs (gated by feat.fs_os and feat.async_rt).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsDirObj = _zls.FsDirObj;
const FsFdTable = _zls.FsFdTable;
const IoPool = _zls.IoPool;
const Microtasks = _zls.Microtasks;
const NodeFs = _zls.NodeFs;
const NodeFsCbStats = _zls.NodeFsCbStats;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeFsHigh = _zls.NodeFsHigh;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFsCb = struct {
    const eq = std.mem.eql;

    const CbArgs = struct { cb: V, prefix: []const V };

    const SyncSpec = struct { []const u8, *const fn ([]const V) V };

    const single_ops = [_]SyncSpec{
        .{ "fs_cb_readFile", NodeFs.readFileSync },
        .{ "fs_cb_stat", statForCb },
        .{ "fs_cb_lstat", lstatForCb },
        .{ "fs_cb_readdir", NodeFs.readdirSync },
        .{ "fs_cb_mkdtemp", NodeFsExtra.mkdtempSync },
        .{ "fs_cb_realpath", NodeFs.realpathSync },
        .{ "fs_cb_readlink", NodeFsExtra.readlinkSync },
        .{ "fs_cb_open", FsFdTable.openSync },
        .{ "fs_cb_fstat", fstatForCb },
        .{ "fs_cb_opendir", FsDirObj.opendirSync },
        .{ "fs_cb_statfs", NodeFsHigh.statfsSync },
    };

    const void_ops = [_]SyncSpec{
        .{ "fs_cb_writeFile", NodeFs.writeFileSync },
        .{ "fs_cb_appendFile", NodeFs.appendFileSync },
        .{ "fs_cb_access", NodeFs.accessSync },
        .{ "fs_cb_mkdir", NodeFs.mkdirSync },
        .{ "fs_cb_unlink", NodeFs.unlinkSync },
        .{ "fs_cb_rmdir", NodeFs.rmdirSync },
        .{ "fs_cb_rm", NodeFs.rmSync },
        .{ "fs_cb_rename", NodeFs.renameSync },
        .{ "fs_cb_copyFile", NodeFs.copyFileSync },
        .{ "fs_cb_symlink", NodeFsExtra.symlinkSync },
        .{ "fs_cb_truncate", NodeFsExtra.truncateSync },
        .{ "fs_cb_chmod", NodeFsExtra.chmodSync },
        .{ "fs_cb_utimes", NodeFsExtra.utimesSync },
        .{ "fs_cb_close", FsFdTable.closeSync },
        .{ "fs_cb_fsync", FsFdTable.fsyncSync },
        .{ "fs_cb_ftruncate", FsFdTable.ftruncateSync },
        .{ "fs_cb_futimes", FsFdTable.futimesSync },
        .{ "fs_cb_cp", NodeFsHigh.cpSync },
        .{ "fs_cb_link", NodeFsHigh.linkSync },
    };

    fn cbFsErrCode(err: anyerror) []const u8 {
        if (err == error.NameTooLong) return "ENAMETOOLONG";
        return NodeFs.errCode(err);
    }

    fn throwCbFsError(err: anyerror, op: []const u8, path: []const u8) V {
        const code = cbFsErrCode(err);
        const msg = std.fmt.allocPrint(
            allocator,
            "{s}: {s} '{s}'",
            .{ code, op, path },
        ) catch @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
            str("path"),    String.adopt(allocator.dupe(u8, path) catch @panic("out of memory")),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    const makeStatDate = NodeFsCbStats.makeStatDate;
    const buildStatsObj = NodeFsCbStats.buildStatsObj;

    fn statPathForCb(args: []const V, comptime follow: bool, comptime op: []const u8) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = follow }) catch |err|
            return throwCbFsError(err, op, path);
        return buildStatsObj(st);
    }

    fn statForCb(args: []const V) V {
        return statPathForCb(args, true, "stat");
    }

    fn lstatForCb(args: []const V) V {
        return statPathForCb(args, false, "lstat");
    }

    fn fstatForCb(args: []const V) V {
        defer Builtins.release(args);
        const fd = FsFdTable.requireFd(Builtins.arg(args, 0), "fstat") orelse return .undef;
        const ent = FsFdTable.getEntry(fd, "fstat", false, false) orelse return .undef;
        const st = ent.file.stat(global_io) catch |err| return throwCbFsError(err, "fstat", "");
        return buildStatsObj(st);
    }

    fn cbThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = frame.env[0];
        const call_args = cloneSlice(frame.env[1..]);
        defer allocator.free(call_args);
        cb.asCall().call(call_args).drop();
        return .undef;
    }

    fn scheduleErr(cb: V, err_v: V) void {
        Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), err_v }) });
    }

    fn scheduleOk(cb: V, res_v: ?V) void {
        if (res_v) |val| {
            Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), V.nil, val }) });
        } else {
            Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), V.nil }) });
        }
    }

    fn scheduleOk2(cb: V, v1: V, v2: V) void {
        Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), V.nil, v1, v2 }) });
    }

    fn extractCb(args: []const V) ?CbArgs {
        if (args.len == 0 or !args[args.len - 1].isCall()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"cb\" argument must be of type function",
            );
            return null;
        }
        return .{ .cb = args[args.len - 1], .prefix = args[0 .. args.len - 1] };
    }

    fn cloneSlice(slice: []const V) []V {
        const out = allocator.alloc(V, slice.len) catch @panic("out of memory");
        for (slice, 0..) |v, i| out[i] = v.read();
        return out;
    }

    fn runSingle(args: []const V, comptime sync_fn: *const fn ([]const V) V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const cloned = cloneSlice(parts.prefix);
        defer allocator.free(cloned);
        const res = sync_fn(cloned);
        if (pending != null) {
            const err_v = Flow.caught();
            res.drop();
            scheduleErr(parts.cb, err_v);
        } else {
            scheduleOk(parts.cb, res);
        }
        return .undef;
    }

    fn runVoid(args: []const V, comptime sync_fn: *const fn ([]const V) V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const cloned = cloneSlice(parts.prefix);
        defer allocator.free(cloned);
        const res = sync_fn(cloned);
        res.drop();
        if (pending != null) {
            scheduleErr(parts.cb, Flow.caught());
        } else {
            scheduleOk(parts.cb, null);
        }
        return .undef;
    }

    fn runRead(args: []const V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const a1 = Builtins.arg(parts.prefix, 1);
        var buf_v = a1;
        var res: V = .undef;
        if (a1.isCol() and a1.asCol().kind == .object) {
            if (a1.asCol().lookup("buffer")) |slot| {
                buf_v = slot.*;
                var packed_args = [3]V{ parts.prefix[0].read(), buf_v.read(), a1.read() };
                res = FsFdTable.readSync(&packed_args);
            } else {
                const cloned = cloneSlice(parts.prefix);
                defer allocator.free(cloned);
                res = FsFdTable.readSync(cloned);
            }
        } else {
            const cloned = cloneSlice(parts.prefix);
            defer allocator.free(cloned);
            res = FsFdTable.readSync(cloned);
        }

        if (pending != null) {
            const err_v = Flow.caught();
            res.drop();
            scheduleErr(parts.cb, err_v);
        } else {
            scheduleOk2(parts.cb, res, buf_v.read());
        }
        return .undef;
    }

    fn runWrite(args: []const V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const data_v = Builtins.arg(parts.prefix, 1);
        const cloned = cloneSlice(parts.prefix);
        defer allocator.free(cloned);
        const res = FsFdTable.writeSync(cloned);
        if (pending != null) {
            const err_v = Flow.caught();
            res.drop();
            scheduleErr(parts.cb, err_v);
        } else {
            scheduleOk2(parts.cb, res, data_v.read());
        }
        return .undef;
    }

    const PoolCtx = struct {
        cb: V,
        enc: ?BufferEncoding = null,
    };

    fn decodeReadUtf8Fast(raw: []const u8) V {
        if (raw.len == 0) return str("");
        if (comptime use_arc) {
            const mem = String.allocInline(raw.len);
            @memcpy(mem.dst, raw);
            if (Builtins.isAscii(mem.dst)) return String.finishInline(mem, raw.len, 1);
            if (std.unicode.utf8ValidateSlice(mem.dst)) {
                return String.finishInline(mem, raw.len, 2);
            }
            String.dropInline(mem);
        }
        return BufferBuiltin.decodeBytes(raw, .utf8);
    }

    fn onPoolDone(done: *IoPool.DoneJob) void {
        const ctx: *PoolCtx = @ptrCast(@alignCast(done.ctx.?));
        const cb = ctx.cb;
        const enc = ctx.enc;
        IoPool.work_alloc.destroy(ctx);
        defer cb.drop();
        if (done.fs_err) |err| {
            _ = throwCbFsError(err, done.err_op, done.err_path orelse "");
            const err_v = Flow.caught();
            defer err_v.drop();
            cb.asCall().call(&.{err_v.read()}).drop();
            return;
        }

        switch (done.kind) {
            .fs_read_file => {
                const raw = done.bytes orelse &.{};
                const val = if (enc) |e|
                    (if (e == .utf8)
                        decodeReadUtf8Fast(raw)
                    else
                        BufferBuiltin.decodeBytes(raw, e))
                else
                    BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
                defer val.drop();
                cb.asCall().call(&.{ V.nil, val.read() }).drop();
            },
            .fs_write_file, .fs_append_file => {
                cb.asCall().call(&.{V.nil}).drop();
            },
            .fs_stat, .fs_lstat => {
                const obj = buildStatsObj(done.stat.?);
                defer obj.drop();
                cb.asCall().call(&.{ V.nil, obj.read() }).drop();
            },
            else => {},
        }
    }

    fn runPoolReadFile(args: []const V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const path = NodeFs.requirePath(parts.prefix, 0) orelse return .undef;
        const opt = Builtins.arg(parts.prefix, 1);
        const has_enc_opt = opt.isStr() or (opt.isCol() and opt.asCol().kind == .object and blk: {
            const slot = opt.asCol().lookup("encoding") orelse break :blk false;
            break :blk !slot.*.isUndef() and !slot.*.isNil();
        });
        const enc = NodeFs.optEncoding(opt);
        if (has_enc_opt and enc == null) {
            _ = Flow.throwError("TypeError", "Unknown encoding");
            return .undef;
        }
        const ctx = IoPool.work_alloc.create(PoolCtx) catch @panic("out of memory");
        ctx.* = .{ .cb = parts.cb.read(), .enc = enc };
        IoPool.submit(.{
            .kind = .fs_read_file,
            .path = IoPool.dupeBytes(path),
            .ctx = ctx,
            .on_done = onPoolDone,
        });
        return .undef;
    }

    fn runPoolWriteFile(args: []const V) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const path = NodeFs.requirePath(parts.prefix, 0) orelse return .undef;
        const opt = Builtins.arg(parts.prefix, 2);
        const enc_in = NodeFs.encodeInput(Builtins.arg(parts.prefix, 1), opt) orelse return .undef;
        defer if (enc_in.owned) |o| allocator.free(o);
        const flag: []const u8 = if (opt.isCol() and opt.asCol().kind == .object) blk: {
            const sl = opt.asCol().lookup("flag") orelse break :blk "w";
            break :blk if (sl.*.isStr()) sl.asStr().bytes else "w";
        } else "w";
        const excl_w = eq(u8, flag, "wx") or eq(u8, flag, "wx+") or eq(u8, flag, "xw") or eq(u8, flag, "xw+");
        const excl_a = eq(u8, flag, "ax") or eq(u8, flag, "ax+") or eq(u8, flag, "xa") or eq(u8, flag, "xa+");
        const append = eq(u8, flag, "a") or eq(u8, flag, "a+");
        const ctx = IoPool.work_alloc.create(PoolCtx) catch @panic("out of memory");
        ctx.* = .{ .cb = parts.cb.read() };
        IoPool.submit(.{
            .kind = .fs_write_file,
            .path = IoPool.dupeBytes(path),
            .data = IoPool.dupeBytes(enc_in.bytes),
            .flag_excl = excl_w or excl_a,
            .flag_trunc = excl_w,
            .flag_append = append,
            .ctx = ctx,
            .on_done = onPoolDone,
        });

        return .undef;
    }

    fn runPoolStat(args: []const V, comptime follow: bool) V {
        if (!use_arc) fail("callback fs APIs require ARC");
        defer Builtins.release(args);
        const parts = extractCb(args) orelse return .undef;
        const path = NodeFs.requirePath(parts.prefix, 0) orelse return .undef;
        const ctx = IoPool.work_alloc.create(PoolCtx) catch @panic("out of memory");
        ctx.* = .{ .cb = parts.cb.read() };
        IoPool.submit(.{
            .kind = if (follow) .fs_stat else .fs_lstat,
            .path = IoPool.dupeBytes(path),
            .ctx = ctx,
            .on_done = onPoolDone,
        });
        return .undef;
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "fs_cb_readFile")) return runPoolReadFile(args);
        if (comptime eq(u8, name, "fs_cb_writeFile")) return runPoolWriteFile(args);
        if (comptime eq(u8, name, "fs_cb_stat")) return runPoolStat(args, true);
        if (comptime eq(u8, name, "fs_cb_lstat")) return runPoolStat(args, false);
        inline for (single_ops) |spec| {
            if (comptime eq(u8, name, spec[0])) return runSingle(args, spec[1]);
        }
        inline for (void_ops) |spec| {
            if (comptime eq(u8, name, spec[0])) return runVoid(args, spec[1]);
        }
        if (comptime eq(u8, name, "fs_cb_read")) return runRead(args);
        if (comptime eq(u8, name, "fs_cb_write")) return runWrite(args);
        return null;
    }
};
