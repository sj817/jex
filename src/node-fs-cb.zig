// Native node:fs callback-style asynchronous APIs (gated by feat.fs_os and feat.async_rt).
const NodeFsCb = struct {
    const eq = std.mem.eql;
    const CbArgs = struct { cb: V, prefix: []const V };
    const SyncSpec = struct { []const u8, *const fn ([]const V) V };

    const single_ops = [_]SyncSpec{
        .{ "fs_cb_readFile", NodeFs.readFileSync },
        .{ "fs_cb_stat", NodeFs.statSync },
        .{ "fs_cb_lstat", NodeFsExtra.lstatSync },
        .{ "fs_cb_readdir", NodeFs.readdirSync },
        .{ "fs_cb_mkdtemp", NodeFsExtra.mkdtempSync },
        .{ "fs_cb_realpath", NodeFs.realpathSync },
        .{ "fs_cb_readlink", NodeFsExtra.readlinkSync },
        .{ "fs_cb_open", FsFdTable.openSync },
        .{ "fs_cb_fstat", FsFdTable.fstatSync },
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

    fn cbThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = frame.env[0];
        const call_args = cloneSlice(frame.env[1..]);
        defer allocator.free(call_args);
        cb.callable.call(call_args).drop();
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
        if (args.len == 0 or args[args.len - 1] != .callable) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"cb\" argument must be of type function");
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
        if (a1 == .collection and a1.collection.kind == .object) {
            if (a1.collection.lookup("buffer")) |slot| {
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

    fn call(comptime name: []const u8, args: []const V) ?V {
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
