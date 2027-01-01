// Native node:child_process runtime objects, SpawnJob, and ChildProcessRuntime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CpSpawnExtra = _zls.CpSpawnExtra;
const EventLoop = _zls.EventLoop;
const NetEventList = _zls.NetEventList;
const NodeChildProcess = _zls.NodeChildProcess;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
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
        return RtHelpers.reachesLists(
            .{ self.data_listeners.items, self.end_listeners.items },
            target,
        );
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
        const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
        self.buffered_chunks.append(allocator, copy) catch @panic("out of memory");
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

pub const SpawnJob = struct {
    const work_alloc = std.heap.smp_allocator;
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const WinApi = if (is_windows) struct {
        const W = std.os.windows;
        extern "kernel32" fn GetProcessId(Process: W.HANDLE) callconv(.winapi) W.DWORD;
        extern "kernel32" fn TerminateProcess(hProcess: W.HANDLE, uExitCode: W.UINT) callconv(.winapi) W.BOOL;
        extern "kernel32" fn DuplicateHandle(
            sP: W.HANDLE,
            sH: W.HANDLE,
            tP: W.HANDLE,
            tH: *W.HANDLE,
            acc: W.DWORD,
            inh: W.BOOL,
            opt: W.DWORD,
        ) callconv(.winapi) W.BOOL;
    } else struct {};
    cp_col: *Collection,
    child: ?std.process.Child = null,
    kill_handle: if (is_windows)
        ?std.os.windows.HANDLE
    else
        void = if (is_windows) null else {},
    posix_pid: if (!is_windows)
        ?std.posix.pid_t
    else
        void = if (!is_windows) null else {},
    thread: ?std.Thread = null,
    refed: bool = true,
    detached: bool = false,
    done: std.atomic.Value(bool) = .init(false),
    has_chunks: std.atomic.Value(bool) = .init(false),
    killed_by_us: std.atomic.Value(bool) = .init(false),
    orphan_state: std.atomic.Value(u8) = .init(0),
    mutex: std.Io.Mutex = .init,
    chunks: [CpSpawnExtra.max_stdio]std.ArrayList([]u8) = @splat(.empty),
    extra_handles: [CpSpawnExtra.max_stdio]CpSpawnExtra.ExtraHandle =
        @splat(CpSpawnExtra.null_extra),
    exit_code: ?i64 = null,
    term_signal: ?[]const u8 = null,
    spawn_err_code: ?[]const u8 = null,
    spawn_err_msg: []u8 = &.{},

    fn getChildPid(id: std.process.Child.Id) i64 {
        if (comptime is_windows) return @intCast(WinApi.GetProcessId(id));
        if (comptime builtin.os.tag == .wasi) return 0;
        return @intCast(id);
    }

    fn termToExit(term: std.process.Child.Term) struct { status: ?i64, signal: ?[]const u8 } {
        if (term == .exited) return .{ .status = @intCast(term.exited), .signal = null };
        if (comptime !is_windows and std.posix.SIG != void)
            if (term == .signal) {
                inline for (.{
                    .{ .HUP, "SIGHUP" },
                    .{ .INT, "SIGINT" },
                    .{ .QUIT, "SIGQUIT" },
                    .{ .KILL, "SIGKILL" },
                    .{ .ABRT, "SIGABRT" },
                }) |p| {
                    if (term.signal == p[0]) return .{ .status = null, .signal = p[1] };
                }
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
        if (comptime is_windows) {
            if (self.kill_handle) |h| {
                std.os.windows.CloseHandle(h);
            }
        }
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
        if (v.isCol() and v.asCol().kind == .child_stream) return v.asCol();
        return null;
    }

    fn clearListeners(self: *ChildProcessObj) void {
        NetEventList.clearAll(&self.listeners);
        for (self.stdio_col.items) |v| {
            if (v.isCol() and v.asCol().kind == .child_stream) {
                v.asCol().data.child_stream.?.clearListeners();
            }
        }
    }

    fn deinit(self: *ChildProcessObj) void {
        if (std.mem.indexOfScalar(*ChildProcessObj, ChildProcessRuntime.all_procs.items, self)) |i| {
            _ = ChildProcessRuntime.all_procs.swapRemove(i);
        }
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
            if (job_opt) |job| {
                if (job.orphan_state.load(.acquire) == 2) {
                    break;
                }
            }
            const n = file.readStreaming(global_io, &.{&buf}) catch break;
            if (n == 0) break;
            if (job_opt) |job| {
                pushJobChunk(job, fd, buf[0..n]);
            } else {
                dst.?.appendSlice(SpawnJob.work_alloc, buf[0..n]) catch @panic("out of memory");
            }
        }
    }

    fn readExtraPipe(job: *SpawnJob, fd: usize) void {
        var buf: [4096]u8 = undefined;
        while (job.orphan_state.load(.acquire) != 2) {
            const n = CpSpawnExtra.readExtra(job.extra_handles[fd], &buf) orelse break;
            pushJobChunk(job, fd, buf[0..n]);
        }
    }

    fn spawnWorker(job: *SpawnJob, out_f: ?std.Io.File, err_f: ?std.Io.File) void {
        defer {
            job.done.store(true, .release);
            wakeLoop();
            if (job.orphan_state.swap(1, .acq_rel) == 2) job.freeWorkMemory();
        }
        const err_t: ?std.Thread = if (err_f) |ef|
            std.Thread.spawn(.{}, readPipe, .{
                ef,
                @as(?*std.ArrayList(u8), null),
                @as(?*SpawnJob, job),
                @as(usize, 2),
            }) catch null
        else
            null;
        var extra_ts: [CpSpawnExtra.max_stdio]?std.Thread = @splat(null);
        for (3..CpSpawnExtra.max_stdio) |fd| {
            const has_extra = if (comptime CpSpawnExtra.is_windows or CpSpawnExtra.is_posix)
                job.extra_handles[fd] != null
            else
                false;
            if (has_extra) {
                extra_ts[fd] = std.Thread.spawn(.{}, readExtraPipe, .{ job, fd }) catch null;
            }
        }
        if (out_f) |of| readPipe(of, null, job, 1);
        if (err_t) |t| {
            t.join();
        } else if (err_f) |ef| {
            readPipe(ef, null, job, 2);
        }
        for (extra_ts) |mt| if (mt) |t| t.join();
        if (job.child) |*ch| {
            const term = ch.wait(global_io) catch std.process.Child.Term{ .unknown = 1 };
            const res = SpawnJob.termToExit(term);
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
            if (cp.stdioCol(fd)) |col| {
                for (list.items) |chunk| if (pending == null) col.data.child_stream.?.emitChunk(chunk);
            }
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
            const err_v = NodeChildProcess.makeErr(&.{
                str("name"),    str("Error"),
                str("message"), RtHelpers.makeStr(job.spawn_err_msg),
                str("code"),    str(code),
            });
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
        const ev = [2]V{
            if (cp.exit_code) |c| num(@floatFromInt(c)) else .nil,
            if (cp.signal_code) |s| str(s) else .nil,
        };
        inline for (.{ 0, 1 }) |idx| if (pending == null) cp.listeners[idx].emit(&ev);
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
                if (jobs.items[i].has_chunks.swap(false, .acq_rel)) {
                    chunk_jobs.append(allocator, jobs.items[i]) catch @panic("out of memory");
                }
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
            if (job.done.load(.acquire)) {
                finishJob(job, false);
            } else if (!job.refed) {
                const cp = job.cp_col.data.child_process.?;
                detachJob(cp);
                cp.clearListeners();
                job.cp_col.drop();
                if (job.thread) |t| t.detach();
                job.thread = null;
                if (job.orphan_state.swap(2, .acq_rel) == 1) job.freeWorkMemory();
            } else {
                if (job.cp_col.data.child_process.?.stdioCol(0)) |c| {
                    c.data.child_stream.?.closeStdin();
                }
                job.terminate();
                finishJob(job, false);
            }
        }
        active.deinit(allocator);
        while (all_procs.items.len > 0) all_procs.pop().?.clearListeners();
        all_procs.deinit(allocator);
        all_procs = .empty;
    }
};
