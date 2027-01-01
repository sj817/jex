// Native node:child_process JS-facing APIs (NodeChildProcess).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const ChildProcessApiOps = _zls.ChildProcessApiOps;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildProcessRuntime = _zls.ChildProcessRuntime;
const ChildStreamObj = _zls.ChildStreamObj;
const Collection = _zls.Collection;
const CpSpawnExtra = _zls.CpSpawnExtra;
const Flow = _zls.Flow;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const SpawnJob = _zls.SpawnJob;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeChildProcess = struct {
    const eq = std.mem.eql;

    const SyncMode = enum { exec_file, exec, spawn_sync };

    const ExecSpec = struct {
        argv: std.ArrayList([]const u8) = .empty,
        owned_strs: std.ArrayList([]u8) = .empty,
        cwd: std.process.Child.Cwd = .inherit,
        custom_env: ?std.process.Environ.Map = null,
        enc: ?BufferEncoding = null,
        input: ?[]const u8 = null,
        detached: bool = false,
        has_stdio_opt: bool = false,
        stdio_len: usize = 3,
        stdio_modes: [CpSpawnExtra.max_stdio]CpSpawnExtra.StdioMode =
            .{ .pipe, .pipe, .pipe } ++
            @as([CpSpawnExtra.max_stdio - 3]CpSpawnExtra.StdioMode, @splat(.ignore)),
        fn deinit(self: *ExecSpec) void {
            self.argv.deinit(allocator);
            for (self.owned_strs.items) |s| allocator.free(s);
            self.owned_strs.deinit(allocator);
            if (self.custom_env) |*m| m.deinit();
        }
    };

    fn badType(msg: []const u8) bool {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return false;
    }

    fn badVal(msg: []const u8) bool {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", msg);
        return false;
    }

    fn makeErr(pairs: []const V) V {
        const err_v = Collection.make(false, pairs);
        err_v.asCol().is_error = true;
        return err_v;
    }

    const Pipes = struct { in: ?std.Io.File, out: ?std.Io.File, err: ?std.Io.File };

    fn detachPipes(child: *std.process.Child) Pipes {
        const res: Pipes = .{ .in = child.stdin, .out = child.stdout, .err = child.stderr };
        child.stdin = null;
        child.stdout = null;
        child.stderr = null;
        return res;
    }

    fn optField(opts: *Collection, k: []const u8) ?V {
        const s = opts.lookup(k) orelse return null;
        if (s.isUndef() or s.isNil()) return null;
        return s.*;
    }

    fn parseOptions(
        spec: *ExecSpec,
        opts_v: V,
        force_shell: bool,
        use_shell: *bool,
        shell_path: *?[]const u8,
    ) bool {
        use_shell.* = force_shell;
        if (opts_v.isUndef() or opts_v.isNil()) return true;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return badType("The \"options\" argument must be of type object");
        }
        const opts = opts_v.asCol();
        if (optField(opts, "cwd")) |v| {
            if (!v.isStr()) {
                return badType("The \"options.cwd\" property must be of type string");
            }
            if (v.asStr().bytes.len > 0) spec.cwd = .{ .path = v.asStr().bytes };
        }

        if (optField(opts, "env")) |v| {
            if (!v.isCol() or v.asCol().kind != .object) {
                return badType("The \"options.env\" property must be an object");
            }
            spec.custom_env = CpSpawnExtra.parseEnvMap(v.asCol());
        }

        if (optField(opts, "encoding")) |v| {
            if (!v.isStr() or
                (!std.ascii.eqlIgnoreCase(v.asStr().bytes, "buffer") and
                    BufferBuiltin.parseEncoding(v) == null))
            {
                _ = Flow.throwError("TypeError", "Unknown encoding");
                return false;
            }
            if (!std.ascii.eqlIgnoreCase(v.asStr().bytes, "buffer")) {
                spec.enc = BufferBuiltin.parseEncoding(v);
            }
        }

        if (optField(opts, "input")) |v| {
            if (v.isStr()) {
                spec.input = v.asStr().bytes;
            } else if (v.isCol() and v.asCol().kind == .bytes) {
                spec.input = v.asCol().data.bytes.?.slice();
            } else {
                return badType("The \"options.input\" property must be a string, Buffer, or Uint8Array");
            }
        }
        if (optField(opts, "shell")) |v| {
            if (v.isBool()) {
                use_shell.* = v.asBool() or force_shell;
            } else if (v.isStr() and v.asStr().bytes.len > 0) {
                use_shell.* = true;
                shell_path.* = v.asStr().bytes;
            }
        }

        if (optField(opts, "detached")) |v| spec.detached = v.truthy();
        return CpSpawnExtra.parseStdio(&spec.stdio_modes, &spec.stdio_len, &spec.has_stdio_opt, opts);
    }

    fn parseArgsSpec(spec: *ExecSpec, args: []const V, force_shell: bool) bool {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (!a0.isStr()) return badType("The \"file\" argument must be of type string");
        const opts_2nd = force_shell or
            (a1.isCol() and a1.asCol().kind == .object and Builtins.arg(args, 2).isUndef());
        var use_shell = force_shell;
        var shell_path: ?[]const u8 = null;
        const opts_arg = if (opts_2nd) a1 else Builtins.arg(args, 2);
        if (!parseOptions(spec, opts_arg, force_shell, &use_shell, &shell_path)) return false;
        const args_v = if (opts_2nd) V.undef else a1;
        const has_args = !args_v.isUndef() and !args_v.isNil();

        if (has_args and (!args_v.isCol() or args_v.asCol().kind != .array)) {
            return badType("The \"args\" argument must be an array");
        }
        const items: []const V = if (has_args) args_v.asCol().items else &.{};
        const cmd = a0.asStr().bytes;
        var buf: [64]u8 = undefined;
        if (!use_shell) {
            spec.argv.append(allocator, cmd) catch @panic("out of memory");
            for (items) |item| {
                if (item.isStr()) {
                    spec.argv.append(allocator, item.asStr().bytes) catch @panic("out of memory");
                } else {
                    const dup = allocator.dupe(u8, Builtins.asText(item, &buf)) catch @panic("out of memory");
                    spec.owned_strs.append(allocator, dup) catch @panic("out of memory");
                    spec.argv.append(allocator, dup) catch @panic("out of memory");
                }
            }
            return true;
        }
        var cmd_line: []const u8 = cmd;

        if (items.len > 0) {
            var joined: std.ArrayList(u8) = .empty;
            joined.appendSlice(allocator, cmd) catch @panic("out of memory");
            for (items) |item| {
                joined.append(allocator, ' ') catch @panic("out of memory");
                joined.appendSlice(allocator, Builtins.asText(item, &buf)) catch @panic("out of memory");
            }
            const owned = joined.toOwnedSlice(allocator) catch @panic("out of memory");
            spec.owned_strs.append(allocator, owned) catch @panic("out of memory");
            cmd_line = spec.owned_strs.items[spec.owned_strs.items.len - 1];
        }

        if (comptime SpawnJob.is_windows) {
            const sh = shell_path orelse "cmd.exe";
            spec.argv.append(allocator, sh) catch @panic("out of memory");
            const is_cmd = shell_path == null or
                std.ascii.endsWithIgnoreCase(sh, "cmd.exe") or
                std.ascii.eqlIgnoreCase(sh, "cmd");
            if (is_cmd) {
                spec.argv.appendSlice(
                    allocator,
                    &.{ "/d", "/s", "/c", cmd_line },
                ) catch @panic("out of memory");
            } else {
                spec.argv.appendSlice(allocator, &.{ "-c", cmd_line }) catch @panic("out of memory");
            }
        } else {
            spec.argv.appendSlice(
                allocator,
                &.{ shell_path orelse "/bin/sh", "-c", cmd_line },
            ) catch @panic("out of memory");
        }
        return true;
    }

    const SyncResult = struct {
        pid: i64 = 0,
        status: ?i64 = null,
        signal: ?[]const u8 = null,
        err_code: ?[]const u8 = null,
    };

    fn runSyncProcess(spec: *const ExecSpec, bufs: *[2]std.ArrayList(u8), use_stdio: bool) SyncResult {
        var modes = spec.stdio_modes;
        if (!use_stdio) {
            const in_mode: CpSpawnExtra.StdioMode = if (spec.input != null)
                .pipe
            else
                .ignore;
            modes[0..3].* = .{ in_mode, .pipe, .pipe };
        } else if (spec.input != null) {
            modes[0] = .pipe;
        }
        const env_ptr = if (spec.custom_env) |*m| m else ProcessBuiltin.envMap();
        var spawned = CpSpawnExtra.spawn(
            spec.argv.items,
            spec.cwd,
            env_ptr,
            &modes,
            3,
            false,
        ) catch |err| return .{ .err_code = CpSpawnExtra.mapErrCode(err) };
        const pid = SpawnJob.getChildPid(spawned.child.id.?);
        const pipes = detachPipes(&spawned.child);
        var writer_t: ?std.Thread = null;
        if (pipes.in) |f| {
            if (spec.input != null and spec.input.?.len > 0) {
                writer_t = std.Thread.spawn(
                    .{},
                    CpSpawnExtra.writeStdinWorker,
                    .{ f, spec.input.? },
                ) catch null;
                if (writer_t == null) CpSpawnExtra.writeStdinWorker(f, spec.input.?);
            } else {
                f.close(global_io);
            }
        }
        const err_t: ?std.Thread = if (pipes.err) |ef|
            std.Thread.spawn(.{}, ChildProcessRuntime.readPipe, .{
                ef,
                @as(?*std.ArrayList(u8), &bufs[1]),
                @as(?*SpawnJob, null),
                @as(usize, 2),
            }) catch null
        else
            null;
        if (pipes.out) |of| ChildProcessRuntime.readPipe(of, &bufs[0], null, 1);
        if (err_t) |t| {
            t.join();
        } else if (pipes.err) |ef| {
            ChildProcessRuntime.readPipe(ef, &bufs[1], null, 2);
        }
        if (writer_t) |t| t.join();
        const term = spawned.child.wait(global_io) catch std.process.Child.Term{ .unknown = 1 };
        const res = SpawnJob.termToExit(term);
        return .{ .pid = pid, .status = res.status, .signal = res.signal };
    }

    fn runSync(args: []const V, comptime mode: SyncMode) V {
        defer Builtins.release(args);
        var spec: ExecSpec = .{};
        defer spec.deinit();
        if (!parseArgsSpec(&spec, args, mode == .exec)) return .undef;
        const cmd = args[0].asStr().bytes;
        var bufs: [2]std.ArrayList(u8) = .{ .empty, .empty };
        defer for (&bufs) |*b| b.deinit(SpawnJob.work_alloc);
        const use_stdio = (comptime mode == .spawn_sync) and spec.has_stdio_opt;
        const out = runSyncProcess(&spec, &bufs, use_stdio);

        if (out.err_code) |code| {
            const msg = std.fmt.allocPrint(
                allocator,
                "spawnSync {s} {s}",
                .{ cmd, code },
            ) catch @panic("out of memory");
            if (comptime mode == .spawn_sync) {
                defer allocator.free(msg);
                return Collection.make(false, &.{
                    str("pid"),    num(0),
                    str("output"), Collection.make(true, &.{ .nil, .nil, .nil }),
                    str("stdout"), .nil,
                    str("stderr"), .nil,
                    str("status"), .nil,
                    str("signal"), .nil,
                    str("error"),
                    makeErr(&.{
                        str("name"),    str("Error"),
                        str("message"), RtHelpers.makeStr(msg),
                        str("code"),    str(code),
                    }),
                });
            }
            pending = makeErr(&.{
                str("name"),    str("Error"),
                str("message"), String.adopt(msg),
                str("code"),    str(code),
                str("status"),  .nil,
                str("signal"),  .nil,
                str("stdout"),  .nil,
                str("stderr"),  .nil,
            });
            return .undef;
        }
        const status_v: V = if (out.status) |c| num(@floatFromInt(c)) else .nil;
        const sig_v: V = if (out.signal) |s| str(s) else .nil;

        if (comptime mode == .spawn_sync) {
            const o_v: V = if (!use_stdio or spec.stdio_modes[1] == .pipe)
                CpSpawnExtra.formatOutput(bufs[0].items, spec.enc)
            else
                .nil;
            const e_v: V = if (!use_stdio or spec.stdio_modes[2] == .pipe)
                CpSpawnExtra.formatOutput(bufs[1].items, spec.enc)
            else
                .nil;
            return Collection.make(false, &.{
                str("pid"),    num(@floatFromInt(out.pid)),
                str("output"), Collection.make(true, &.{ .nil, o_v.read(), e_v.read() }),
                str("stdout"), o_v,
                str("stderr"), e_v,
                str("status"), status_v,
                str("signal"), sig_v,
                str("error"),  .undef,
            });
        }
        if (out.status == null or out.status.? != 0 or out.signal != null) {
            const fail_msg = std.fmt.allocPrint(
                allocator,
                "Command failed: {s}",
                .{cmd},
            ) catch @panic("out of memory");
            pending = makeErr(&.{
                str("name"),    str("Error"),
                str("message"), String.adopt(fail_msg),
                str("status"),  status_v,
                str("signal"),  sig_v,
                str("stdout"),  CpSpawnExtra.formatOutput(bufs[0].items, spec.enc),
                str("stderr"),  CpSpawnExtra.formatOutput(bufs[1].items, spec.enc),
                str("pid"),     num(@floatFromInt(out.pid)),
            });
            return .undef;
        }

        return CpSpawnExtra.formatOutput(bufs[0].items, spec.enc);
    }

    fn execFileSync(args: []const V) V {
        return runSync(args, .exec_file);
    }

    fn execSync(args: []const V) V {
        return runSync(args, .exec);
    }

    fn spawnSync(args: []const V) V {
        return runSync(args, .spawn_sync);
    }

    fn spawn(args: []const V) V {
        if (!use_arc) fail("child_process.spawn requires ARC");
        defer Builtins.release(args);
        var spec: ExecSpec = .{};
        defer spec.deinit();
        if (!parseArgsSpec(&spec, args, false)) return .undef;
        var st_items: [CpSpawnExtra.max_stdio]V = @splat(.nil);
        for (0..spec.stdio_len) |i| if (spec.stdio_modes[i] == .pipe) {
            const sk: ChildStreamObj.StreamKind = switch (i) {
                0 => .stdin,
                1 => .stdout,
                2 => .stderr,
                else => .duplex,
            };
            st_items[i] = Collection.makeChildStream(ChildStreamObj.create(sk));
        };
        const cp = allocator.create(ChildProcessObj) catch @panic("out of memory");
        cp.* = .{ .stdio_col = Collection.make(true, st_items[0..spec.stdio_len]).asCol() };
        ChildProcessRuntime.all_procs.append(allocator, cp) catch @panic("out of memory");
        const cp_v = Collection.makeChildProcess(cp);
        const job = SpawnJob.work_alloc.create(SpawnJob) catch @panic("out of memory");
        job.* = .{ .cp_col = cp_v.read().asCol(), .detached = spec.detached };
        const env_ptr = if (spec.custom_env) |*m| m else ProcessBuiltin.envMap();

        if (CpSpawnExtra.spawn(
            spec.argv.items,
            spec.cwd,
            env_ptr,
            &spec.stdio_modes,
            spec.stdio_len,
            spec.detached,
        )) |spawned| {
            var child = spawned.child;
            cp.pid = SpawnJob.getChildPid(child.id.?);
            if (comptime SpawnJob.is_windows) {
                var dup: std.os.windows.HANDLE = undefined;
                const cur_p = std.os.windows.GetCurrentProcess();
                const dup_ok = SpawnJob.WinApi.DuplicateHandle(
                    cur_p,
                    child.id.?,
                    cur_p,
                    &dup,
                    0,
                    .FALSE,
                    0x00000002,
                );
                if (dup_ok.toBool()) {
                    job.kill_handle = dup;
                }
            } else job.posix_pid = child.id.?;
            const pipes = detachPipes(&child);
            if (cp.stdioCol(0)) |c| {
                c.data.child_stream.?.stdin_file = pipes.in;
            } else if (pipes.in) |f| {
                f.close(global_io);
            }
            job.extra_handles = spawned.extras;
            for (3..spec.stdio_len) |fd| if (cp.stdioCol(fd)) |c| {
                c.data.child_stream.?.extra_job = job;
                c.data.child_stream.?.extra_fd = fd;
            };
            job.child = child;
            job.thread = std.Thread.spawn(
                .{},
                ChildProcessRuntime.spawnWorker,
                .{ job, pipes.out, pipes.err },
            ) catch @panic("thread spawn failed");
        } else |err| {
            if (cp.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
            job.spawn_err_code = CpSpawnExtra.mapErrCode(err);
            job.spawn_err_msg = std.fmt.allocPrint(
                SpawnJob.work_alloc,
                "spawn {s} {s}",
                .{ args[0].asStr().bytes, job.spawn_err_code.? },
            ) catch @panic("out of memory");
            job.done.store(true, .release);
            ChildProcessRuntime.wakeLoop();
        }
        cp.job = job;
        ChildProcessRuntime.jobs.append(allocator, job) catch @panic("out of memory");

        return cp_v;
    }

    const procGetProperty = ChildProcessApiOps.procGetProperty;
    const procMethod = ChildProcessApiOps.procMethod;
    const streamGetProperty = ChildProcessApiOps.streamGetProperty;
    const streamMethod = ChildProcessApiOps.streamMethod;
};
