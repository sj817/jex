// Native node:child_process runtime: sync execution, async spawn, detached/unref, and multi-FD stdio.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CpSpawnExtra = _zls.CpSpawnExtra;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ChildStreamObj = struct {
    const StreamKind = enum { stdout, stderr, stdin, duplex };
    kind: StreamKind,
    data_listeners: std.ArrayList(V) = .empty,
    end_listeners: std.ArrayList(V) = .empty,
    stdin_file: ?std.Io.File = null,
    extra_job: ?*SpawnJob = null,
    extra_fd: usize = 0,
    ended: bool = false,
    write_ended: bool = false,
    buffered_chunks: std.ArrayList([]u8) = .empty,

    fn create(kind: StreamKind) *ChildStreamObj {
        const self = allocator.create(ChildStreamObj) catch @panic("out of memory");
        self.* = .{ .kind = kind };
        return self;
    }
    fn closeStdin(self: *ChildStreamObj) void {
        self.write_ended = true;
        if (self.kind == .stdin) self.ended = true;
        if (self.stdin_file) |f| f.close(global_io);
        self.stdin_file = null;
    }
    fn clearListeners(self: *ChildStreamObj) void {
        RtHelpers.clearVLists(.{ &self.data_listeners, &self.end_listeners });
    }
    fn deinit(self: *ChildStreamObj) void {
        self.closeStdin();
        self.clearListeners();
        for (self.buffered_chunks.items) |chunk| allocator.free(chunk);
        self.buffered_chunks.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const ChildStreamObj, target: *Collection) bool {
        return RtHelpers.reachesLists(.{ self.data_listeners.items, self.end_listeners.items }, target);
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
            RtHelpers.callListeners(snap, &.{buf_v});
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
    refed: bool = true,
    detached: bool = false,
    done: std.atomic.Value(bool) = .init(false),
    has_chunks: std.atomic.Value(bool) = .init(false),
    killed_by_us: std.atomic.Value(bool) = .init(false),
    orphan_state: std.atomic.Value(u8) = .init(0),
    mutex: std.Io.Mutex = .init,
    chunks: [CpSpawnExtra.max_stdio]std.ArrayList([]u8) = @splat(.empty),
    extra_handles: [CpSpawnExtra.max_stdio]CpSpawnExtra.ExtraHandle = @splat(CpSpawnExtra.null_extra),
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
        for (&self.extra_handles) |*eh| CpSpawnExtra.closeExtra(eh.*);
        for (&self.chunks) |*list| {
            for (list.items) |chunk| work_alloc.free(chunk);
            list.deinit(work_alloc);
        }
        RtHelpers.freeBytes(work_alloc, self.spawn_err_msg);
        work_alloc.destroy(self);
    }
};

pub const ChildProcessObj = struct {
    const ev_names = [_][]const u8{ "exit", "close", "error" };
    pid: i64 = 0,
    exit_code: ?i64 = null,
    signal_code: ?[]const u8 = null,
    killed: bool = false,
    refed: bool = true,
    stdio_col: *Collection,
    listeners: [3]NetEventList = @splat(.{}),
    job: ?*SpawnJob = null,

    fn stdioCol(self: *const ChildProcessObj, idx: usize) ?*Collection {
        if (idx >= self.stdio_col.items.len) return null;
        const v = self.stdio_col.items[idx];
        return if (v.isCol() and v.asCol().kind == .child_stream) v.asCol() else null;
    }
    fn clearListeners(self: *ChildProcessObj) void {
        NetEventList.clearAll(&self.listeners);
        for (self.stdio_col.items) |v| if (v.isCol() and v.asCol().kind == .child_stream) v.asCol().data.child_stream.?.clearListeners();
    }
    fn deinit(self: *ChildProcessObj) void {
        if (std.mem.indexOfScalar(*ChildProcessObj, ChildProcessRuntime.all_procs.items, self)) |i| _ = ChildProcessRuntime.all_procs.swapRemove(i);
        self.clearListeners();
        self.stdio_col.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const ChildProcessObj, target: *Collection) bool {
        return self.stdio_col.reaches(target) or NetEventList.reachesAll(&self.listeners, target);
    }
};

pub const ChildProcessRuntime = struct {
    var jobs: std.ArrayList(*SpawnJob) = .empty;
    var all_procs: std.ArrayList(*ChildProcessObj) = .empty;

    fn wakeLoop() void {
        if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
    }
    fn hasActive() bool {
        for (jobs.items) |job| if (job.refed) return true;
        return false;
    }
    fn fireList(list: *std.ArrayList(V), args: []const V) void {
        var cbs = list.*;
        list.* = .empty;
        defer RtHelpers.dropList(&cbs);
        if (pending == null) RtHelpers.callListeners(cbs.items, args);
    }
    fn pushJobChunk(job: *SpawnJob, fd: usize, data: []const u8) void {
        const copy = SpawnJob.work_alloc.dupe(u8, data) catch @panic("out of memory");
        job.mutex.lockUncancelable(global_io);
        job.chunks[fd].append(SpawnJob.work_alloc, copy) catch @panic("out of memory");
        job.mutex.unlock(global_io);
        job.has_chunks.store(true, .release);
        wakeLoop();
    }
    fn readPipe(file: std.Io.File, dst: ?*std.ArrayList(u8), job_opt: ?*SpawnJob, fd: usize) void {
        defer file.close(global_io);
        var buf: [4096]u8 = undefined;
        while (true) {
            if (job_opt) |job| if (job.orphan_state.load(.acquire) == 2) break;
            const n = file.readStreaming(global_io, &.{&buf}) catch break;
            if (n == 0) break;
            if (job_opt) |job| pushJobChunk(job, fd, buf[0..n]) else dst.?.appendSlice(SpawnJob.work_alloc, buf[0..n]) catch @panic("out of memory");
        }
    }
    fn readExtraPipe(job: *SpawnJob, fd: usize) void {
        var buf: [4096]u8 = undefined;
        while (job.orphan_state.load(.acquire) != 2) pushJobChunk(job, fd, buf[0..(CpSpawnExtra.readExtra(job.extra_handles[fd], &buf) orelse break)]);
    }
    fn spawnWorker(job: *SpawnJob, out_f: ?std.Io.File, err_f: ?std.Io.File) void {
        defer {
            job.done.store(true, .release);
            wakeLoop();
            if (job.orphan_state.swap(1, .acq_rel) == 2) job.freeWorkMemory();
        }
        const err_t: ?std.Thread = if (err_f) |ef| std.Thread.spawn(.{}, readPipe, .{ ef, @as(?*std.ArrayList(u8), null), @as(?*SpawnJob, job), @as(usize, 2) }) catch null else null;
        var extra_ts: [CpSpawnExtra.max_stdio]?std.Thread = @splat(null);
        for (3..CpSpawnExtra.max_stdio) |fd| if (if (comptime CpSpawnExtra.is_windows or CpSpawnExtra.is_posix) job.extra_handles[fd] != null else false) {
            extra_ts[fd] = std.Thread.spawn(.{}, readExtraPipe, .{ job, fd }) catch null;
        };
        if (out_f) |of| readPipe(of, null, job, 1);
        if (err_t) |t| t.join() else if (err_f) |ef| readPipe(ef, null, job, 2);
        for (extra_ts) |mt| if (mt) |t| t.join();
        if (job.child) |*ch| {
            const res = SpawnJob.termToExit(ch.wait(global_io) catch std.process.Child.Term{ .unknown = 1 });
            job.exit_code = res.status;
            job.term_signal = res.signal;
        }
    }
    fn drainJobChunks(job: *SpawnJob) void {
        job.mutex.lockUncancelable(global_io);
        var saved = job.chunks;
        job.chunks = @splat(.empty);
        job.mutex.unlock(global_io);
        const cp = job.cp_col.data.child_process.?;
        for (&saved, 0..) |*list, fd| {
            defer list.deinit(SpawnJob.work_alloc);
            defer for (list.items) |chunk| SpawnJob.work_alloc.free(chunk);
            if (cp.stdioCol(fd)) |col| for (list.items) |chunk| if (pending == null) col.data.child_stream.?.emitChunk(chunk);
        }
    }
    fn detachJob(cp: *ChildProcessObj) void {
        cp.job = null;
        for (cp.stdio_col.items) |v| if (v.isCol() and v.asCol().kind == .child_stream) {
            v.asCol().data.child_stream.?.extra_job = null;
        };
        if (cp.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
    }
    fn finishJob(job: *SpawnJob, deliver: bool) void {
        if (job.thread) |t| t.join();
        const cp = job.cp_col.data.child_process.?;
        detachJob(cp);
        defer job.freeWorkMemory();
        defer job.cp_col.drop();
        defer cp.clearListeners();
        if (!deliver) return;
        if (job.spawn_err_code) |code| {
            for (1..cp.stdio_col.items.len) |fd| if (cp.stdioCol(fd)) |c| {
                c.data.child_stream.?.ended = true;
            };
            if (pending != null) return;
            const err_v = NodeChildProcess.makeErr(&.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(job.spawn_err_msg), str("code"), str(code) });
            if (cp.listeners[2].items.items.len == 0) pending = err_v else {
                defer err_v.drop();
                cp.listeners[2].emit(&.{err_v});
            }
            return;
        }
        if (pending == null) drainJobChunks(job);
        for (1..cp.stdio_col.items.len) |fd| if (cp.stdioCol(fd)) |c| c.data.child_stream.?.emitEnd();
        const win_killed = (comptime SpawnJob.is_windows) and job.killed_by_us.load(.acquire);
        cp.exit_code = if (win_killed) null else job.exit_code;
        cp.signal_code = if (win_killed) "SIGTERM" else job.term_signal;
        const ev = [2]V{ if (cp.exit_code) |c| num(@floatFromInt(c)) else .nil, if (cp.signal_code) |s| str(s) else .nil };
        inline for (.{ 0, 1 }) |idx| if (pending == null) cp.listeners[idx].emit(&ev);
    }
    fn poll() bool {
        var chunk_jobs: std.ArrayList(*SpawnJob) = .empty;
        defer chunk_jobs.deinit(allocator);
        var finished: std.ArrayList(*SpawnJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) if (jobs.items[i].done.load(.acquire)) finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory") else {
            if (jobs.items[i].has_chunks.swap(false, .acq_rel)) chunk_jobs.append(allocator, jobs.items[i]) catch @panic("out of memory");
            i += 1;
        };
        for (chunk_jobs.items) |job| if (pending == null) drainJobChunks(job);
        for (finished.items) |job| finishJob(job, true);
        return chunk_jobs.items.len > 0 or finished.items.len > 0;
    }
    fn cleanup() void {
        var active = jobs;
        jobs = .empty;
        for (active.items) |job| if (job.done.load(.acquire)) finishJob(job, false) else if (!job.refed) {
            const cp = job.cp_col.data.child_process.?;
            detachJob(cp);
            cp.clearListeners();
            job.cp_col.drop();
            if (job.thread) |t| t.detach();
            job.thread = null;
            if (job.orphan_state.swap(2, .acq_rel) == 1) job.freeWorkMemory();
        } else {
            if (job.cp_col.data.child_process.?.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
            job.terminate();
            finishJob(job, false);
        };
        active.deinit(allocator);
        while (all_procs.items.len > 0) all_procs.pop().?.clearListeners();
        all_procs.deinit(allocator);
        all_procs = .empty;
    }
};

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
        stdio_modes: [CpSpawnExtra.max_stdio]CpSpawnExtra.StdioMode = .{ .pipe, .pipe, .pipe } ++ @as([CpSpawnExtra.max_stdio - 3]CpSpawnExtra.StdioMode, @splat(.ignore)),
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
        return if (s.* == .undef or s.* == .nil) null else s.*;
    }
    fn parseOptions(spec: *ExecSpec, opts_v: V, force_shell: bool, use_shell: *bool, shell_path: *?[]const u8) bool {
        use_shell.* = force_shell;
        if (opts_v.isUndef() or opts_v.isNil()) return true;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return badType("The \"options\" argument must be of type object");
        const opts = opts_v.asCol();
        if (optField(opts, "cwd")) |v| {
            if (!v.isStr()) return badType("The \"options.cwd\" property must be of type string");
            if (v.asStr().bytes.len > 0) spec.cwd = .{ .path = v.asStr().bytes };
        }
        if (optField(opts, "env")) |v| if (!v.isCol() or v.asCol().kind != .object) return badType("The \"options.env\" property must be an object") else {
            spec.custom_env = CpSpawnExtra.parseEnvMap(v.asCol());
        };
        if (optField(opts, "encoding")) |v| {
            if (!v.isStr() or (!std.ascii.eqlIgnoreCase(v.asStr().bytes, "buffer") and BufferBuiltin.parseEncoding(v) == null)) {
                _ = Flow.throwError("TypeError", "Unknown encoding");
                return false;
            }
            if (!std.ascii.eqlIgnoreCase(v.asStr().bytes, "buffer")) spec.enc = BufferBuiltin.parseEncoding(v);
        }
        if (optField(opts, "input")) |v| if (v.isStr()) {
            spec.input = v.asStr().bytes;
        } else if (v.isCol() and v.asCol().kind == .bytes) {
            spec.input = v.asCol().data.bytes.?.slice();
        } else return badType("The \"options.input\" property must be a string, Buffer, or Uint8Array");
        if (optField(opts, "shell")) |v| if (v.isBool()) {
            use_shell.* = v.asBool() or force_shell;
        } else if (v.isStr() and v.asStr().bytes.len > 0) {
            use_shell.* = true;
            shell_path.* = v.asStr().bytes;
        };
        if (optField(opts, "detached")) |v| spec.detached = v.truthy();
        return CpSpawnExtra.parseStdio(&spec.stdio_modes, &spec.stdio_len, &spec.has_stdio_opt, opts);
    }
    fn parseArgsSpec(spec: *ExecSpec, args: []const V, force_shell: bool) bool {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (!a0.isStr()) return badType("The \"file\" argument must be of type string");
        const opts_2nd = force_shell or (a1.isCol() and a1.asCol().kind == .object and Builtins.arg(args, 2).isUndef());
        var use_shell = force_shell;
        var shell_path: ?[]const u8 = null;
        if (!parseOptions(spec, if (opts_2nd) a1 else Builtins.arg(args, 2), force_shell, &use_shell, &shell_path)) return false;
        const args_v = if (opts_2nd) V.undef else a1;
        const has_args = !args_v.isUndef() and !args_v.isNil();
        if (has_args and (!args_v.isCol() or args_v.asCol().kind != .array)) return badType("The \"args\" argument must be an array");
        const items: []const V = if (has_args) args_v.asCol().items else &.{};
        const cmd = a0.asStr().bytes;
        var buf: [64]u8 = undefined;
        if (!use_shell) {
            spec.argv.append(allocator, cmd) catch @panic("out of memory");
            for (items) |item| if (item.isStr()) spec.argv.append(allocator, item.asStr().bytes) catch @panic("out of memory") else {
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
            spec.argv.append(allocator, sh) catch @panic("out of memory");
            if (shell_path == null or std.ascii.endsWithIgnoreCase(sh, "cmd.exe") or std.ascii.eqlIgnoreCase(sh, "cmd")) spec.argv.appendSlice(allocator, &.{ "/d", "/s", "/c", cmd_line }) catch @panic("out of memory") else spec.argv.appendSlice(allocator, &.{ "-c", cmd_line }) catch @panic("out of memory");
        } else spec.argv.appendSlice(allocator, &.{ shell_path orelse "/bin/sh", "-c", cmd_line }) catch @panic("out of memory");
        return true;
    }
    fn runSyncProcess(spec: *const ExecSpec, bufs: *[2]std.ArrayList(u8), use_stdio: bool) struct { pid: i64 = 0, status: ?i64 = null, signal: ?[]const u8 = null, err_code: ?[]const u8 = null } {
        var modes = spec.stdio_modes;
        if (!use_stdio) modes[0..3].* = .{ if (spec.input != null) .pipe else .ignore, .pipe, .pipe } else if (spec.input != null) modes[0] = .pipe;
        const env_ptr = if (spec.custom_env) |*m| m else ProcessBuiltin.envMap();
        var spawned = CpSpawnExtra.spawn(spec.argv.items, spec.cwd, env_ptr, &modes, 3, false) catch |err| return .{ .err_code = CpSpawnExtra.mapErrCode(err) };
        const pid = SpawnJob.getChildPid(spawned.child.id.?);
        const pipes = detachPipes(&spawned.child);
        var writer_t: ?std.Thread = null;
        if (pipes.in) |f| if (spec.input != null and spec.input.?.len > 0) {
            writer_t = std.Thread.spawn(.{}, CpSpawnExtra.writeStdinWorker, .{ f, spec.input.? }) catch null;
            if (writer_t == null) CpSpawnExtra.writeStdinWorker(f, spec.input.?);
        } else f.close(global_io);
        const err_t: ?std.Thread = if (pipes.err) |ef| std.Thread.spawn(.{}, ChildProcessRuntime.readPipe, .{ ef, @as(?*std.ArrayList(u8), &bufs[1]), @as(?*SpawnJob, null), @as(usize, 2) }) catch null else null;
        if (pipes.out) |of| ChildProcessRuntime.readPipe(of, &bufs[0], null, 1);
        if (err_t) |t| t.join() else if (pipes.err) |ef| ChildProcessRuntime.readPipe(ef, &bufs[1], null, 2);
        if (writer_t) |t| t.join();
        const res = SpawnJob.termToExit(spawned.child.wait(global_io) catch std.process.Child.Term{ .unknown = 1 });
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
            const msg = std.fmt.allocPrint(allocator, "spawnSync {s} {s}", .{ cmd, code }) catch @panic("out of memory");
            if (comptime mode == .spawn_sync) {
                defer allocator.free(msg);
                return Collection.make(false, &.{ str("pid"), num(0), str("output"), Collection.make(true, &.{ .nil, .nil, .nil }), str("stdout"), .nil, str("stderr"), .nil, str("status"), .nil, str("signal"), .nil, str("error"), makeErr(&.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code) }) });
            }
            pending = makeErr(&.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str(code), str("status"), .nil, str("signal"), .nil, str("stdout"), .nil, str("stderr"), .nil });
            return .undef;
        }
        const status_v: V = if (out.status) |c| num(@floatFromInt(c)) else .nil;
        const sig_v: V = if (out.signal) |s| str(s) else .nil;
        if (comptime mode == .spawn_sync) {
            const o_v: V = if (!use_stdio or spec.stdio_modes[1] == .pipe) CpSpawnExtra.formatOutput(bufs[0].items, spec.enc) else .nil;
            const e_v: V = if (!use_stdio or spec.stdio_modes[2] == .pipe) CpSpawnExtra.formatOutput(bufs[1].items, spec.enc) else .nil;
            return Collection.make(false, &.{ str("pid"), num(@floatFromInt(out.pid)), str("output"), Collection.make(true, &.{ .nil, o_v.read(), e_v.read() }), str("stdout"), o_v, str("stderr"), e_v, str("status"), status_v, str("signal"), sig_v, str("error"), .undef });
        }
        if (out.status == null or out.status.? != 0 or out.signal != null) {
            pending = makeErr(&.{ str("name"), str("Error"), str("message"), String.adopt(std.fmt.allocPrint(allocator, "Command failed: {s}", .{cmd}) catch @panic("out of memory")), str("status"), status_v, str("signal"), sig_v, str("stdout"), CpSpawnExtra.formatOutput(bufs[0].items, spec.enc), str("stderr"), CpSpawnExtra.formatOutput(bufs[1].items, spec.enc), str("pid"), num(@floatFromInt(out.pid)) });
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
            st_items[i] = Collection.makeChildStream(ChildStreamObj.create(if (i == 0) .stdin else if (i == 1) .stdout else if (i == 2) .stderr else .duplex));
        };
        const cp = allocator.create(ChildProcessObj) catch @panic("out of memory");
        cp.* = .{ .stdio_col = Collection.make(true, st_items[0..spec.stdio_len]).asCol() };
        ChildProcessRuntime.all_procs.append(allocator, cp) catch @panic("out of memory");
        const cp_v = Collection.makeChildProcess(cp);
        const job = SpawnJob.work_alloc.create(SpawnJob) catch @panic("out of memory");
        job.* = .{ .cp_col = cp_v.read().asCol(), .detached = spec.detached };
        const env_ptr = if (spec.custom_env) |*m| m else ProcessBuiltin.envMap();
        if (CpSpawnExtra.spawn(spec.argv.items, spec.cwd, env_ptr, &spec.stdio_modes, spec.stdio_len, spec.detached)) |spawned| {
            var child = spawned.child;
            cp.pid = SpawnJob.getChildPid(child.id.?);
            if (comptime SpawnJob.is_windows) {
                var dup: std.os.windows.HANDLE = undefined;
                if (SpawnJob.WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), child.id.?, std.os.windows.GetCurrentProcess(), &dup, 0, .FALSE, 0x00000002).toBool()) job.kill_handle = dup;
            } else job.posix_pid = child.id.?;
            const pipes = detachPipes(&child);
            if (cp.stdioCol(0)) |c| c.data.child_stream.?.stdin_file = pipes.in else if (pipes.in) |f| f.close(global_io);
            job.extra_handles = spawned.extras;
            for (3..spec.stdio_len) |fd| if (cp.stdioCol(fd)) |c| {
                c.data.child_stream.?.extra_job = job;
                c.data.child_stream.?.extra_fd = fd;
            };
            job.child = child;
            job.thread = std.Thread.spawn(.{}, ChildProcessRuntime.spawnWorker, .{ job, pipes.out, pipes.err }) catch @panic("thread spawn failed");
        } else |err| {
            if (cp.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
            job.spawn_err_code = CpSpawnExtra.mapErrCode(err);
            job.spawn_err_msg = std.fmt.allocPrint(SpawnJob.work_alloc, "spawn {s} {s}", .{ args[0].asStr().bytes, job.spawn_err_code.? }) catch @panic("out of memory");
            job.done.store(true, .release);
            ChildProcessRuntime.wakeLoop();
        }
        cp.job = job;
        ChildProcessRuntime.jobs.append(allocator, job) catch @panic("out of memory");
        return cp_v;
    }
    fn procGetProperty(cp: *const ChildProcessObj, name: []const u8) V {
        if (eq(u8, name, "pid")) return num(@floatFromInt(cp.pid));
        if (eq(u8, name, "exitCode")) return if (cp.exit_code) |c| num(@floatFromInt(c)) else .nil;
        if (eq(u8, name, "signalCode")) return if (cp.signal_code) |s| str(s) else .nil;
        if (eq(u8, name, "killed")) return boolean(cp.killed);
        if (eq(u8, name, "stdio")) return cp.stdio_col.read();
        inline for (.{ .{ "stdin", 0 }, .{ "stdout", 1 }, .{ "stderr", 2 } }) |p| if (eq(u8, name, p[0])) return cp.stdio_col.items[p[1]].read();
        for ([_][]const u8{ "on", "once", "off", "removeListener", "kill", "ref", "unref" }) |m| if (eq(u8, name, m)) fail("ChildProcess methods require direct calls");
        return .undef;
    }
    fn procMethod(comptime name: []const u8, base: V, args: []const V) V {
        const cp = base.asCol().data.child_process.?;
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) return NetEventList.applyMethod(name, base, args, &ChildProcessObj.ev_names, &cp.listeners);
        if (comptime eq(u8, name, "kill")) {
            cp.killed = true;
            if (cp.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
            if (cp.job) |job| job.terminate();
            return boolean(true);
        }
        if (comptime eq(u8, name, "unref") or eq(u8, name, "ref")) {
            cp.refed = comptime eq(u8, name, "ref");
            if (cp.job) |job| job.refed = cp.refed;
            if (!cp.refed) ChildProcessRuntime.wakeLoop();
            return base.read();
        }
        fail("unsupported ChildProcess method");
    }
    fn streamGetProperty(_: *const ChildStreamObj, name: []const u8) V {
        if (eq(u8, name, "on") or eq(u8, name, "write") or eq(u8, name, "end")) fail("ChildProcess stream methods require direct calls");
        return .undef;
    }
    fn streamMethod(comptime name: []const u8, base: V, args: []const V) V {
        const st = base.asCol().data.child_stream.?;
        if (comptime eq(u8, name, "on")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (!ev.isStr() or !cb.isCall()) return Flow.throwError("TypeError", "Stream.on requires event name and callback");
            if (st.kind != .stdin and eq(u8, ev.asStr().bytes, "data")) {
                st.data_listeners.append(allocator, cb.read()) catch @panic("out of memory");
                st.flushBuffered();
            } else if (st.kind != .stdin and eq(u8, ev.asStr().bytes, "end") and !st.ended) st.end_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            return base.read();
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            const is_end = comptime eq(u8, name, "end");
            if (st.kind != .stdin and st.kind != .duplex) return Flow.throwError("TypeError", "Stream is not writable");
            if (st.write_ended) return if (is_end) base.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            const w = RtHelpers.parseWriteArgs(args, is_end);
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(allocator);
            if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
            if (st.kind == .stdin) {
                if (buf.items.len > 0) if (st.stdin_file) |f| f.writeStreamingAll(global_io, buf.items) catch {};
                if (is_end) st.closeStdin();
            } else if (st.extra_job) |job| {
                if (buf.items.len > 0) CpSpawnExtra.writeExtra(job.extra_handles[st.extra_fd], buf.items);
                if (is_end) CpSpawnExtra.endExtra(job.extra_handles[st.extra_fd]);
                if (is_end) st.write_ended = true;
            } else if (is_end) st.write_ended = true;
            if (w.cb) |cb| Microtasks.enqueue(.{ .callback = cb.read() });
            return if (is_end) base.read() else boolean(true);
        }
        fail("unsupported ChildProcess stream method");
    }
};
