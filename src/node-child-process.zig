// Native node:child_process runtime: sync execution, async spawn, and piped stdio streams.
const ChildStreamObj = struct {
    const StreamKind = enum { stdout, stderr, stdin };
    kind: StreamKind,
    data_listeners: std.ArrayList(V) = .empty,
    end_listeners: std.ArrayList(V) = .empty,
    stdin_file: ?std.Io.File = null,
    ended: bool = false,
    buffered_chunks: std.ArrayList([]u8) = .empty,

    fn create(kind: StreamKind) *ChildStreamObj {
        const self = allocator.create(ChildStreamObj) catch @panic("out of memory");
        self.* = .{ .kind = kind };
        return self;
    }
    fn closeStdin(self: *ChildStreamObj) void {
        self.ended = true;
        if (self.stdin_file) |f| {
            self.stdin_file = null;
            f.close(global_io);
        }
    }
    fn clearListeners(self: *ChildStreamObj) void {
        NodeHttpClient.clearVLists(.{ &self.data_listeners, &self.end_listeners });
    }
    fn deinit(self: *ChildStreamObj) void {
        self.closeStdin();
        self.clearListeners();
        for (self.buffered_chunks.items) |chunk| allocator.free(chunk);
        self.buffered_chunks.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const ChildStreamObj, target: *Collection) bool {
        return NodeHttpClient.reachesLists(.{ self.data_listeners.items, self.end_listeners.items }, target);
    }
    fn flushBuffered(self: *ChildStreamObj) void {
        if (self.buffered_chunks.items.len == 0 or self.data_listeners.items.len == 0) return;
        var saved = self.buffered_chunks;
        self.buffered_chunks = .empty;
        var i: usize = 0;
        defer saved.deinit(allocator);
        defer for (saved.items[i..]) |chunk| allocator.free(chunk);
        while (i < saved.items.len and pending == null and self.data_listeners.items.len > 0) {
            const buf_v = BufferBuiltin.makeFromRaw(saved.items[i], true);
            i += 1;
            defer buf_v.drop();
            const snap = EventLoop.copyArgs(self.data_listeners.items);
            defer allocator.free(snap);
            defer Builtins.release(snap);
            NodeHttpClient.callListeners(snap, &.{buf_v});
        }
    }
    fn emitChunk(self: *ChildStreamObj, bytes: []const u8) void {
        if (bytes.len == 0) return;
        self.buffered_chunks.append(allocator, allocator.dupe(u8, bytes) catch @panic("out of memory")) catch @panic("out of memory");
        self.flushBuffered();
    }
    fn emitEnd(self: *ChildStreamObj) void {
        if (self.ended) return;
        self.ended = true;
        if (pending == null) self.flushBuffered();
        ChildProcessRuntime.fireList(&self.end_listeners, &.{});
        self.clearListeners();
    }
};

const SpawnJob = struct {
    const work_alloc = std.heap.smp_allocator;
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const WinApi = if (is_windows) struct {
        const W = std.os.windows;
        extern "kernel32" fn GetProcessId(Process: W.HANDLE) callconv(.winapi) W.DWORD;
        extern "kernel32" fn TerminateProcess(hProcess: W.HANDLE, uExitCode: W.UINT) callconv(.winapi) W.BOOL;
        extern "kernel32" fn DuplicateHandle(sP: W.HANDLE, sH: W.HANDLE, tP: W.HANDLE, tH: *W.HANDLE, acc: W.DWORD, inh: W.BOOL, opt: W.DWORD) callconv(.winapi) W.BOOL;
    } else struct {};
    cp_col: *Collection,
    child: ?std.process.Child = null,
    kill_handle: if (is_windows) ?std.os.windows.HANDLE else void = if (is_windows) null else {},
    posix_pid: if (!is_windows) ?std.posix.pid_t else void = if (!is_windows) null else {},
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    has_chunks: std.atomic.Value(bool) = .init(false),
    killed_by_us: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init,
    chunks: [2]std.ArrayList([]u8) = .{ .empty, .empty },
    exit_code: ?i64 = null,
    term_signal: ?[]const u8 = null,
    spawn_err_code: ?[]const u8 = null,
    spawn_err_msg: []u8 = &.{},

    fn getChildPid(id: std.process.Child.Id) i64 {
        return if (comptime is_windows) @intCast(WinApi.GetProcessId(id)) else if (comptime builtin.os.tag == .wasi) 0 else @intCast(id);
    }
    fn termToExit(term: std.process.Child.Term) struct { status: ?i64, signal: ?[]const u8 } {
        if (term == .exited) return .{ .status = @intCast(term.exited), .signal = null };
        if (comptime !is_windows and std.posix.SIG != void) if (term == .signal) {
            inline for (.{ .{ .HUP, "SIGHUP" }, .{ .INT, "SIGINT" }, .{ .QUIT, "SIGQUIT" }, .{ .KILL, "SIGKILL" }, .{ .ABRT, "SIGABRT" } }) |p| if (term.signal == p[0]) return .{ .status = null, .signal = p[1] };
            return .{ .status = null, .signal = "SIGTERM" };
        };
        return .{ .status = null, .signal = null };
    }
    fn terminate(self: *SpawnJob) void {
        if (self.done.load(.acquire)) return;
        self.killed_by_us.store(true, .release);
        if (comptime is_windows) {
            if (self.kill_handle) |h| _ = WinApi.TerminateProcess(h, 1);
        } else if (self.posix_pid) |pid| std.posix.kill(pid, .TERM) catch {};
    }
    fn freeWorkMemory(self: *SpawnJob) void {
        if (comptime is_windows) if (self.kill_handle) |h| std.os.windows.CloseHandle(h);
        for (&self.chunks) |*list| {
            for (list.items) |chunk| work_alloc.free(chunk);
            list.deinit(work_alloc);
        }
        NodeHttpClient.freeBytes(work_alloc, self.spawn_err_msg);
        work_alloc.destroy(self);
    }
};

const ChildProcessObj = struct {
    pid: i64 = 0,
    exit_code: ?i64 = null,
    killed: bool = false,
    stdout_col: *Collection,
    stderr_col: *Collection,
    stdin_col: *Collection,
    exit_listeners: std.ArrayList(V) = .empty,
    close_listeners: std.ArrayList(V) = .empty,
    error_listeners: std.ArrayList(V) = .empty,
    job: ?*SpawnJob = null,

    fn clearListeners(self: *ChildProcessObj) void {
        NodeHttpClient.clearVLists(.{ &self.exit_listeners, &self.close_listeners, &self.error_listeners });
        inline for (.{ self.stdout_col, self.stderr_col }) |col| col.child_stream.?.clearListeners();
    }
    fn deinit(self: *ChildProcessObj) void {
        if (std.mem.indexOfScalar(*ChildProcessObj, ChildProcessRuntime.all_procs.items, self)) |i| _ = ChildProcessRuntime.all_procs.swapRemove(i);
        self.clearListeners();
        inline for (.{ self.stdout_col, self.stderr_col, self.stdin_col }) |col| col.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const ChildProcessObj, target: *Collection) bool {
        if (self.stdout_col.reaches(target) or self.stderr_col.reaches(target) or self.stdin_col.reaches(target)) return true;
        return NodeHttpClient.reachesLists(.{ self.exit_listeners.items, self.close_listeners.items, self.error_listeners.items }, target);
    }
};

const ChildProcessRuntime = struct {
    var jobs: std.ArrayList(*SpawnJob) = .empty;
    var all_procs: std.ArrayList(*ChildProcessObj) = .empty;

    fn hasActive() bool {
        return jobs.items.len > 0;
    }
    fn fireList(list: *std.ArrayList(V), args: []const V) void {
        var cbs = list.*;
        list.* = .empty;
        defer NodeHttpClient.dropList(&cbs);
        if (pending == null) NodeHttpClient.callListeners(cbs.items, args);
    }
    fn readPipe(file: std.Io.File, dst: ?*std.ArrayList(u8), job_opt: ?*SpawnJob, idx: u1) void {
        defer file.close(global_io);
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = file.readStreaming(global_io, &.{&buf}) catch break;
            if (n == 0) break;
            if (job_opt) |job| {
                const copy = SpawnJob.work_alloc.dupe(u8, buf[0..n]) catch @panic("out of memory");
                job.mutex.lockUncancelable(global_io);
                job.chunks[idx].append(SpawnJob.work_alloc, copy) catch @panic("out of memory");
                job.mutex.unlock(global_io);
                job.has_chunks.store(true, .release);
            } else dst.?.appendSlice(SpawnJob.work_alloc, buf[0..n]) catch @panic("out of memory");
        }
    }
    fn spawnWorker(job: *SpawnJob, out_f: std.Io.File, err_f: std.Io.File) void {
        defer job.done.store(true, .release);
        const err_t = std.Thread.spawn(.{}, readPipe, .{ err_f, @as(?*std.ArrayList(u8), null), @as(?*SpawnJob, job), @as(u1, 1) }) catch null;
        readPipe(out_f, null, job, 0);
        if (err_t) |t| t.join() else readPipe(err_f, null, job, 1);
        if (job.child) |*ch| {
            const res = SpawnJob.termToExit(ch.wait(global_io) catch std.process.Child.Term{ .unknown = 1 });
            job.exit_code = res.status;
            job.term_signal = res.signal;
        }
    }
    fn drainJobChunks(job: *SpawnJob) void {
        job.mutex.lockUncancelable(global_io);
        var saved = job.chunks;
        job.chunks = .{ .empty, .empty };
        job.mutex.unlock(global_io);
        const cp = job.cp_col.child_process.?;
        const streams = [2]*ChildStreamObj{ cp.stdout_col.child_stream.?, cp.stderr_col.child_stream.? };
        for (&saved, streams) |*list, st| {
            defer list.deinit(SpawnJob.work_alloc);
            defer for (list.items) |chunk| SpawnJob.work_alloc.free(chunk);
            for (list.items) |chunk| if (pending == null) st.emitChunk(chunk);
        }
    }
    fn finishJob(job: *SpawnJob, deliver: bool) void {
        if (job.thread) |t| t.join();
        const cp = job.cp_col.child_process.?;
        cp.job = null;
        defer job.freeWorkMemory();
        defer job.cp_col.drop();
        defer cp.clearListeners();
        cp.stdin_col.child_stream.?.closeStdin();
        if (!deliver) return;
        if (job.spawn_err_code) |code| {
            inline for (.{ cp.stdout_col, cp.stderr_col }) |col| col.child_stream.?.ended = true;
            if (pending != null) return;
            const err_v = NodeChildProcess.makeSpawnError(code, job.spawn_err_msg);
            if (cp.error_listeners.items.len == 0) pending = err_v else {
                defer err_v.drop();
                fireList(&cp.error_listeners, &.{err_v});
            }
            return;
        }
        if (pending == null) drainJobChunks(job);
        inline for (.{ cp.stdout_col, cp.stderr_col }) |col| col.child_stream.?.emitEnd();
        const win_killed = (comptime SpawnJob.is_windows) and job.killed_by_us.load(.acquire);
        cp.exit_code = if (win_killed) null else job.exit_code;
        const code_v: V = if (cp.exit_code) |c| num(@floatFromInt(c)) else .nil;
        const sig_v: V = if (win_killed) str("SIGTERM") else if (job.term_signal) |s| str(s) else .nil;
        inline for (.{ &cp.exit_listeners, &cp.close_listeners }) |l| fireList(l, &.{ code_v, sig_v });
    }
    fn poll() bool {
        var chunk_jobs: std.ArrayList(*SpawnJob) = .empty;
        defer chunk_jobs.deinit(allocator);
        var finished: std.ArrayList(*SpawnJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) {
            if (jobs.items[i].done.load(.acquire)) {
                finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory");
            } else {
                if (jobs.items[i].has_chunks.swap(false, .acq_rel)) chunk_jobs.append(allocator, jobs.items[i]) catch @panic("out of memory");
                i += 1;
            }
        }
        for (chunk_jobs.items) |job| if (pending == null) drainJobChunks(job);
        for (finished.items) |job| finishJob(job, true);
        return chunk_jobs.items.len > 0 or finished.items.len > 0;
    }
    fn cleanup() void {
        var active = jobs;
        jobs = .empty;
        for (active.items) |job| {
            job.cp_col.child_process.?.stdin_col.child_stream.?.closeStdin();
            job.terminate();
        }
        for (active.items) |job| finishJob(job, false);
        active.deinit(allocator);
        while (all_procs.items.len > 0) all_procs.pop().?.clearListeners();
        all_procs.deinit(allocator);
        all_procs = .empty;
    }
};

const NodeChildProcess = struct {
    const eq = std.mem.eql;
    const SyncMode = enum { exec_file, exec, spawn_sync };
    const ExecSpec = struct {
        argv: std.ArrayList([]const u8) = .empty,
        owned_strs: std.ArrayList([]u8) = .empty,
        cwd: std.process.Child.Cwd = .inherit,
        custom_env: ?std.process.Environ.Map = null,
        enc: ?BufferEncoding = null,
        input: ?[]const u8 = null,
        fn deinit(self: *ExecSpec) void {
            self.argv.deinit(allocator);
            for (self.owned_strs.items) |s| allocator.free(s);
            self.owned_strs.deinit(allocator);
            if (self.custom_env) |*m| m.deinit();
        }
    };
    fn badType(msg: []const u8) bool {
        _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return false;
    }
    fn makeErr(pairs: []const V) V {
        const err_v = Collection.make(false, pairs);
        err_v.collection.is_error = true;
        return err_v;
    }
    fn makeSpawnError(code: []const u8, msg: []const u8) V {
        return makeErr(&.{ str("name"), str("Error"), str("message"), NodeHttpClient.makeStr(msg), str("code"), str(code) });
    }
    fn mapSpawnErrCode(err: anyerror) []const u8 {
        return switch (err) {
            error.FileNotFound, error.NotDir, error.InvalidName => "ENOENT",
            error.AccessDenied, error.PermissionDenied, error.InvalidExe, error.IsDir => "EACCES",
            error.SystemResources, error.OutOfMemory => "ENOMEM",
            error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded => "EMFILE",
            error.SymLinkLoop => "ELOOP",
            else => "EINVAL",
        };
    }
    fn writeStdinWorker(file: std.Io.File, bytes: []const u8) void {
        defer file.close(global_io);
        file.writeStreamingAll(global_io, bytes) catch {};
    }
    fn formatOutput(bytes: []const u8, enc: ?BufferEncoding) V {
        return if (enc) |e| BufferBuiltin.decodeBytes(bytes, e) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), true);
    }
    const DetachedPipes = struct { in: ?std.Io.File, out: std.Io.File, err: std.Io.File };
    fn detachPipes(child: *std.process.Child) DetachedPipes {
        const res: DetachedPipes = .{ .in = child.stdin, .out = child.stdout.?, .err = child.stderr.? };
        child.stdin = null;
        child.stdout = null;
        child.stderr = null;
        return res;
    }
    fn optField(opts: *Collection, k: []const u8) ?V {
        const s = opts.lookup(k) orelse return null;
        return if (s.* == .undef or s.* == .nil) null else s.*;
    }
    fn parseOptions(spec: *ExecSpec, opts_v: V, force_shell: bool, use_shell: *bool, shell_path: *?[]const u8) bool {
        use_shell.* = force_shell;
        if (opts_v == .undef or opts_v == .nil) return true;
        if (opts_v != .collection or opts_v.collection.kind != .object) return badType("The \"options\" argument must be of type object");
        const opts = opts_v.collection;
        if (optField(opts, "cwd")) |v| {
            if (v != .str) return badType("The \"options.cwd\" property must be of type string");
            if (v.str.bytes.len > 0) spec.cwd = .{ .path = v.str.bytes };
        }
        if (optField(opts, "env")) |v| {
            if (v != .collection or v.collection.kind != .object) return badType("The \"options.env\" property must be an object");
            var env_map = std.process.Environ.Map.init(allocator);
            const order = Objects.ownIndices(v.collection.items);
            defer allocator.free(order);
            var buf: [64]u8 = undefined;
            for (order) |pos| {
                const key = v.collection.items[pos].str.bytes;
                const ev = v.collection.items[pos + 1];
                if (ev != .undef and ev != .collection and ev != .callable and std.process.Environ.Map.validateKeyForPut(key)) env_map.put(key, Builtins.asText(ev, &buf)) catch @panic("out of memory");
            }
            spec.custom_env = env_map;
        }
        if (optField(opts, "encoding")) |v| {
            if (v != .str or (!std.ascii.eqlIgnoreCase(v.str.bytes, "buffer") and BufferBuiltin.parseEncoding(v) == null)) {
                _ = Flow.throwError("TypeError", "Unknown encoding");
                return false;
            }
            if (!std.ascii.eqlIgnoreCase(v.str.bytes, "buffer")) spec.enc = BufferBuiltin.parseEncoding(v);
        }
        if (optField(opts, "input")) |v| {
            if (v == .str) spec.input = v.str.bytes else if (v == .collection and v.collection.kind == .bytes) spec.input = v.collection.bytes.?.slice() else return badType("The \"options.input\" property must be a string, Buffer, or Uint8Array");
        }
        if (optField(opts, "shell")) |v| {
            if (v == .boolean) use_shell.* = v.boolean or force_shell else if (v == .str and v.str.bytes.len > 0) {
                use_shell.* = true;
                shell_path.* = v.str.bytes;
            }
        }
        return true;
    }
    fn parseArgsSpec(spec: *ExecSpec, args: []const V, force_shell: bool) bool {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0 != .str) return badType("The \"file\" argument must be of type string");
        const opts_2nd = force_shell or (a1 == .collection and a1.collection.kind == .object and Builtins.arg(args, 2) == .undef);
        var use_shell = force_shell;
        var shell_path: ?[]const u8 = null;
        if (!parseOptions(spec, if (opts_2nd) a1 else Builtins.arg(args, 2), force_shell, &use_shell, &shell_path)) return false;
        const args_v = if (opts_2nd) V.undef else a1;
        const has_args = args_v != .undef and args_v != .nil;
        if (has_args and (args_v != .collection or args_v.collection.kind != .array)) return badType("The \"args\" argument must be an array");
        const items: []const V = if (has_args) args_v.collection.items else &.{};
        const cmd = a0.str.bytes;
        var buf: [64]u8 = undefined;
        if (!use_shell) {
            spec.argv.append(allocator, cmd) catch @panic("out of memory");
            for (items) |item| if (item == .str) spec.argv.append(allocator, item.str.bytes) catch @panic("out of memory") else {
                const dup = allocator.dupe(u8, Builtins.asText(item, &buf)) catch @panic("out of memory");
                spec.owned_strs.append(allocator, dup) catch @panic("out of memory");
                spec.argv.append(allocator, dup) catch @panic("out of memory");
            };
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
            spec.owned_strs.append(allocator, joined.toOwnedSlice(allocator) catch @panic("out of memory")) catch @panic("out of memory");
            cmd_line = spec.owned_strs.items[spec.owned_strs.items.len - 1];
        }
        if (comptime SpawnJob.is_windows) {
            const sh = shell_path orelse "cmd.exe";
            const is_cmd = shell_path == null or std.ascii.endsWithIgnoreCase(sh, "cmd.exe") or std.ascii.eqlIgnoreCase(sh, "cmd");
            spec.argv.append(allocator, sh) catch @panic("out of memory");
            if (is_cmd) spec.argv.appendSlice(allocator, &.{ "/d", "/s", "/c", cmd_line }) catch @panic("out of memory") else spec.argv.appendSlice(allocator, &.{ "-c", cmd_line }) catch @panic("out of memory");
        } else spec.argv.appendSlice(allocator, &.{ shell_path orelse "/bin/sh", "-c", cmd_line }) catch @panic("out of memory");
        return true;
    }
    fn spawnChild(spec: *const ExecSpec, stdin_mode: std.process.SpawnOptions.StdIo) std.process.SpawnError!std.process.Child {
        const env_ptr = if (spec.custom_env) |*m| m else ProcessBuiltin.environ_map;
        return std.process.spawn(global_io, .{ .argv = spec.argv.items, .cwd = spec.cwd, .environ_map = env_ptr, .stdin = stdin_mode, .stdout = .pipe, .stderr = .pipe, .create_no_window = true });
    }
    fn runSyncProcess(spec: *const ExecSpec, bufs: *[2]std.ArrayList(u8)) struct { pid: i64 = 0, status: ?i64 = null, signal: ?[]const u8 = null, err_code: ?[]const u8 = null } {
        var child = spawnChild(spec, if (spec.input != null) .pipe else .ignore) catch |err| return .{ .err_code = mapSpawnErrCode(err) };
        const pid = SpawnJob.getChildPid(child.id.?);
        const pipes = detachPipes(&child);
        var writer_t: ?std.Thread = null;
        if (pipes.in) |f| if (spec.input.?.len > 0) {
            writer_t = std.Thread.spawn(.{}, writeStdinWorker, .{ f, spec.input.? }) catch null;
            if (writer_t == null) writeStdinWorker(f, spec.input.?);
        } else f.close(global_io);
        const err_t = std.Thread.spawn(.{}, ChildProcessRuntime.readPipe, .{ pipes.err, @as(?*std.ArrayList(u8), &bufs[1]), @as(?*SpawnJob, null), @as(u1, 1) }) catch null;
        ChildProcessRuntime.readPipe(pipes.out, &bufs[0], null, 0);
        if (err_t) |t| t.join() else ChildProcessRuntime.readPipe(pipes.err, &bufs[1], null, 1);
        if (writer_t) |t| t.join();
        const res = SpawnJob.termToExit(child.wait(global_io) catch std.process.Child.Term{ .unknown = 1 });
        return .{ .pid = pid, .status = res.status, .signal = res.signal };
    }
    fn runSync(args: []const V, comptime mode: SyncMode) V {
        defer Builtins.release(args);
        var spec: ExecSpec = .{};
        defer spec.deinit();
        if (!parseArgsSpec(&spec, args, mode == .exec)) return .undef;
        const cmd = args[0].str.bytes;
        var bufs: [2]std.ArrayList(u8) = .{ .empty, .empty };
        defer for (&bufs) |*b| b.deinit(SpawnJob.work_alloc);
        const out = runSyncProcess(&spec, &bufs);
        if (out.err_code) |code| {
            const msg = std.fmt.allocPrint(allocator, "spawnSync {s} {s}", .{ cmd, code }) catch @panic("out of memory");
            if (comptime mode == .spawn_sync) {
                defer allocator.free(msg);
                return Collection.make(false, &.{ str("pid"), num(0), str("output"), Collection.make(true, &.{ .nil, .nil, .nil }), str("stdout"), .nil, str("stderr"), .nil, str("status"), .nil, str("signal"), .nil, str("error"), makeSpawnError(code, msg) });
            }
            pending = makeErr(&.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str(code), str("status"), .nil, str("signal"), .nil, str("stdout"), .nil, str("stderr"), .nil });
            return .undef;
        }
        const status_v: V = if (out.status) |c| num(@floatFromInt(c)) else .nil;
        const sig_v: V = if (out.signal) |s| str(s) else .nil;
        if (comptime mode == .spawn_sync) {
            const o_v = formatOutput(bufs[0].items, spec.enc);
            const e_v = formatOutput(bufs[1].items, spec.enc);
            return Collection.make(false, &.{ str("pid"), num(@floatFromInt(out.pid)), str("output"), Collection.make(true, &.{ .nil, o_v.read(), e_v.read() }), str("stdout"), o_v, str("stderr"), e_v, str("status"), status_v, str("signal"), sig_v, str("error"), .undef });
        }
        if (out.status == null or out.status.? != 0 or out.signal != null) {
            pending = makeErr(&.{ str("name"), str("Error"), str("message"), String.adopt(std.fmt.allocPrint(allocator, "Command failed: {s}", .{cmd}) catch @panic("out of memory")), str("status"), status_v, str("signal"), sig_v, str("stdout"), formatOutput(bufs[0].items, spec.enc), str("stderr"), formatOutput(bufs[1].items, spec.enc), str("pid"), num(@floatFromInt(out.pid)) });
            return .undef;
        }
        return formatOutput(bufs[0].items, spec.enc);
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
        const cp = allocator.create(ChildProcessObj) catch @panic("out of memory");
        cp.* = .{ .stdout_col = Collection.makeChildStream(ChildStreamObj.create(.stdout)).collection, .stderr_col = Collection.makeChildStream(ChildStreamObj.create(.stderr)).collection, .stdin_col = Collection.makeChildStream(ChildStreamObj.create(.stdin)).collection };
        ChildProcessRuntime.all_procs.append(allocator, cp) catch @panic("out of memory");
        const cp_v = Collection.makeChildProcess(cp);
        const job = SpawnJob.work_alloc.create(SpawnJob) catch @panic("out of memory");
        job.* = .{ .cp_col = cp_v.read().collection };
        if (spawnChild(&spec, .pipe)) |spawned| {
            var child = spawned;
            cp.pid = SpawnJob.getChildPid(child.id.?);
            if (comptime SpawnJob.is_windows) {
                var dup: std.os.windows.HANDLE = undefined;
                if (SpawnJob.WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), child.id.?, std.os.windows.GetCurrentProcess(), &dup, 0, .FALSE, 0x00000002).toBool()) job.kill_handle = dup;
            } else job.posix_pid = child.id.?;
            const pipes = detachPipes(&child);
            cp.stdin_col.child_stream.?.stdin_file = pipes.in;
            job.child = child;
            job.thread = std.Thread.spawn(.{}, ChildProcessRuntime.spawnWorker, .{ job, pipes.out, pipes.err }) catch @panic("thread spawn failed");
        } else |err| {
            cp.stdin_col.child_stream.?.ended = true;
            job.spawn_err_code = mapSpawnErrCode(err);
            job.spawn_err_msg = std.fmt.allocPrint(SpawnJob.work_alloc, "spawn {s} {s}", .{ args[0].str.bytes, job.spawn_err_code.? }) catch @panic("out of memory");
            job.done.store(true, .release);
        }
        cp.job = job;
        ChildProcessRuntime.jobs.append(allocator, job) catch @panic("out of memory");
        return cp_v;
    }
    fn procGetProperty(cp: *const ChildProcessObj, name: []const u8) V {
        if (eq(u8, name, "pid")) return num(@floatFromInt(cp.pid));
        if (eq(u8, name, "exitCode")) return if (cp.exit_code) |c| num(@floatFromInt(c)) else .nil;
        if (eq(u8, name, "killed")) return boolean(cp.killed);
        inline for (.{ .{ "stdout", cp.stdout_col }, .{ "stderr", cp.stderr_col }, .{ "stdin", cp.stdin_col } }) |p| if (eq(u8, name, p[0])) return p[1].read();
        if (eq(u8, name, "on") or eq(u8, name, "kill")) fail("ChildProcess methods require direct calls");
        return .undef;
    }
    fn procMethod(comptime name: []const u8, base: V, args: []const V) V {
        const cp = base.collection.child_process.?;
        if (comptime eq(u8, name, "on")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "ChildProcess.on requires event name and callback");
            inline for (.{ .{ "exit", &cp.exit_listeners }, .{ "close", &cp.close_listeners }, .{ "error", &cp.error_listeners } }) |p| if (eq(u8, ev.str.bytes, p[0])) p[1].append(allocator, cb.read()) catch @panic("out of memory");
            return base.read();
        }
        if (comptime eq(u8, name, "kill")) {
            cp.killed = true;
            cp.stdin_col.child_stream.?.closeStdin();
            if (cp.job) |job| job.terminate();
            return boolean(true);
        }
        fail("unsupported ChildProcess method");
    }
    fn streamGetProperty(st: *const ChildStreamObj, name: []const u8) V {
        _ = st;
        if (eq(u8, name, "on") or eq(u8, name, "write") or eq(u8, name, "end")) fail("ChildProcess stream methods require direct calls");
        return .undef;
    }
    fn streamMethod(comptime name: []const u8, base: V, args: []const V) V {
        const st = base.collection.child_stream.?;
        if (comptime eq(u8, name, "on")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Stream.on requires event name and callback");
            if (st.kind != .stdin and eq(u8, ev.str.bytes, "data")) {
                st.data_listeners.append(allocator, cb.read()) catch @panic("out of memory");
                st.flushBuffered();
            } else if (st.kind != .stdin and eq(u8, ev.str.bytes, "end") and !st.ended) st.end_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            return base.read();
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            const is_end = comptime eq(u8, name, "end");
            if (st.kind != .stdin) return Flow.throwError("TypeError", "Stream is not writable");
            if (st.ended) return if (is_end) base.read() else UrlParamsBuiltin.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            const w = NodeHttpClient.parseWriteArgs(args, is_end);
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(allocator);
            if (!NodeHttpClient.appendChunk(&buf, w.chunk, w.enc)) return .undef;
            if (buf.items.len > 0) if (st.stdin_file) |f| f.writeStreamingAll(global_io, buf.items) catch {};
            if (is_end) st.closeStdin();
            if (w.cb) |cb| Microtasks.enqueue(.{ .callback = cb.read() });
            return if (is_end) base.read() else boolean(true);
        }
        fail("unsupported ChildProcess stream method");
    }
};
