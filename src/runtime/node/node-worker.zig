// Native node:worker_threads Worker runtime (self-re-exec OS pipes + worker lifecycle).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const entry = _zls.entry;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Frame = _zls.Frame;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WorkerInProc = _zls.WorkerInProc;
const WorkerPortBridge = _zls.WorkerPortBridge;
const WorkerRuntime = _zls.WorkerRuntime;
var global_io: std.Io = undefined;
// @jex-zls:end

// @jex-rt:begin
pub const WorkerBuiltin = struct {
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const has_posix_pid = !is_windows and builtin.os.tag != .wasi;
    const max_frame_len: u32 = 32 * 1024 * 1024;
    const PipeHandle = if (is_windows) std.os.windows.HANDLE else std.posix.fd_t;
    const ev_names = [_][]const u8{ "online", "message", "messageerror", "error", "exit" };

    const FrameKind = enum(u8) {
        bootstrap = 1,
        ready = 2,
        msg = 3,
        port_close = 4,
        err = 5,
        eof = 6,
    };

    const RawFrame = struct { kind: FrameKind, port_id: u32, data: []u8 = &.{} };

    const WorkerAct = enum {
        post_message,
        terminate,
        ref,
        unref,
        on,
        once,
        off,
        remove_all,
        listener_count,
    };
    const PortBridge = WorkerPortBridge.PortBridge;

    const WorkerState = struct {
        id: u64,
        tid: u64,
        active: bool = true,
        referenced: bool = true,
        exit_code: i64 = 0,
        core: ?*ParentCore = null,
        inproc_port: ?*WorkerInProc.InProcPort = null,
        inproc_thread: ?std.Thread = null,
        inproc_online_emitted: bool = false,
        stdout_col: ?*Collection = null,
        stderr_col: ?*Collection = null,
        listeners: [ev_names.len]NetEventList = @splat(.{}),
        term_promises: std.ArrayList(*Collection) = .empty,
        bridges: std.ArrayList(*PortBridge) = .empty,
    };

    const WorkerLocals =
        struct {
            next_id: u64 = 1,
            next_tid: u64 = 1,
            next_port_id: u32 = 1,
            is_main: bool = true,
            cur_tid: u64 = 0,
            inited: bool = false,
            eof: bool = false,
            error_sent: bool = false,
            parent_port: ?*Collection = null,
            worker_data: V = .nil,
            limits: V = .undef,
            name: []u8 = &.{},
            entry: []u8 = &.{},
        };

    const WinApi = if (is_windows) struct {
        const SA = extern struct {
            nLength: u32,
            lpSecurityDescriptor: ?*anyopaque,
            bInheritHandle: i32,
        };
        extern "kernel32" fn CreatePipe(
            hRead: *PipeHandle,
            hWrite: *PipeHandle,
            lpSA: ?*SA,
            nSize: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn SetHandleInformation(
            hObj: PipeHandle,
            dwMask: u32,
            dwFlags: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn PeekNamedPipe(
            hPipe: PipeHandle,
            lpBuf: ?*anyopaque,
            nSize: u32,
            lpRead: ?*u32,
            lpAvail: ?*u32,
            lpLeft: ?*u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn ReadFile(
            hFile: PipeHandle,
            lpBuf: [*]u8,
            nLen: u32,
            lpRead: *u32,
            lpOvl: ?*anyopaque,
        ) callconv(.winapi) i32;
        extern "kernel32" fn WriteFile(
            hFile: PipeHandle,
            lpBuf: [*]const u8,
            nLen: u32,
            lpWritten: *u32,
            lpOvl: ?*anyopaque,
        ) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObj: PipeHandle) callconv(.winapi) i32;
        extern "kernel32" fn TerminateProcess(hProc: PipeHandle, uExitCode: u32) callconv(.winapi) i32;
        extern "kernel32" fn DuplicateHandle(
            sP: PipeHandle,
            sH: PipeHandle,
            tP: PipeHandle,
            tH: *PipeHandle,
            acc: u32,
            inh: i32,
            opt: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn Sleep(dwMs: u32) callconv(.winapi) void;
    } else struct {};

    const WorkerPipe = struct {
        in_h: ?PipeHandle = null,
        out_h: ?PipeHandle = null,
        w_mtx: std.Io.Mutex = .init,
        ev_mtx: std.Io.Mutex = .init,
        frames: std.ArrayList(RawFrame) = .empty,
        ready: std.atomic.Value(bool) = .init(false),
        stopping: std.atomic.Value(bool) = .init(false),
        thread: ?std.Thread = null,

        fn pushFrame(self: *WorkerPipe, fr: RawFrame) void {
            self.ev_mtx.lockUncancelable(global_io);
            defer self.ev_mtx.unlock(global_io);
            self.frames.append(work_alloc, fr) catch @panic("out of memory");
            self.ready.store(true, .release);
            wakeLoop();
        }

        fn writeFrame(self: *WorkerPipe, kind: FrameKind, port_id: u32, payload: []const u8) bool {
            self.w_mtx.lockUncancelable(global_io);
            defer self.w_mtx.unlock(global_io);
            if (self.out_h) |h| {
                return writeRawFrame(h, kind, port_id, payload);
            } else {
                return false;
            }
        }

        fn readLoop(self: *WorkerPipe, close_in_after: bool) void {
            const rh = self.in_h orelse return;
            var hdr: [9]u8 = undefined;
            while (!self.stopping.load(.acquire) and readExact(rh, &hdr, &self.stopping)) {
                if (hdr[0] < 1 or hdr[0] > 6) break;
                const kind: FrameKind = @enumFromInt(hdr[0]);
                const pid = std.mem.readInt(u32, hdr[1..5], .little);
                const n = std.mem.readInt(u32, hdr[5..9], .little);
                if (n > max_frame_len) break;
                var buf: []u8 = &.{};
                if (n > 0) {
                    buf = work_alloc.alloc(u8, n) catch @panic("out of memory");
                    if (!readExact(rh, buf, &self.stopping)) {
                        work_alloc.free(buf);
                        break;
                    }
                }
                self.pushFrame(.{ .kind = kind, .port_id = pid, .data = buf });
            }
            if (close_in_after) closeOpt(&self.in_h);
            if (!self.stopping.load(.acquire)) self.pushFrame(.{ .kind = .eof, .port_id = 0 });
        }

        fn closeOut(self: *WorkerPipe) void {
            self.w_mtx.lockUncancelable(global_io);
            defer self.w_mtx.unlock(global_io);
            closeOpt(&self.out_h);
        }

        fn stopAll(self: *WorkerPipe, free_frames: bool) void {
            self.stopping.store(true, .release);
            if (self.thread) |t| {
                self.thread = null;
                t.join();
            }
            closeOpt(&self.in_h);
            self.closeOut();
            if (!free_frames) return;
            for (self.frames.items) |fr| RtHelpers.freeBytes(work_alloc, fr.data);
            self.frames.deinit(work_alloc);
            self.frames = .empty;
        }
    };

    const ParentCore = struct {
        pipe: WorkerPipe = .{},
        done: std.atomic.Value(bool) = .init(false),
        killed_by_us: std.atomic.Value(bool) = .init(false),
        has_stdio: std.atomic.Value(bool) = .init(false),
        child: ?std.process.Child = null,
        kill_handle: (if (is_windows) ?PipeHandle else void) =
            if (is_windows) null else {},
        posix_pid: (if (has_posix_pid) ?std.posix.pid_t else void) =
            if (has_posix_pid) null else {},
        exit_code: ?i64 = null,
        stdio_mtx: std.Io.Mutex = .init,
        stdio_chunks: [2]std.ArrayList([]u8) = .{ .empty, .empty },
        spawn_err_msg: []u8 = &.{},

        fn terminate(self: *ParentCore) void {
            self.pipe.closeOut();
            if (self.done.load(.acquire)) return;
            self.killed_by_us.store(true, .release);
            if (comptime is_windows) {
                if (self.kill_handle) |h| _ = WinApi.TerminateProcess(h, 1);
            } else if (comptime has_posix_pid and std.posix.SIG != void) {
                if (self.posix_pid) |pid| {
                    std.posix.kill(pid, .KILL) catch {};
                }
            }
        }

        fn readStdioPipe(self: *ParentCore, file: std.Io.File, idx: usize) void {
            defer file.close(global_io);
            var buf: [4096]u8 = undefined;
            while (!self.pipe.stopping.load(.acquire)) {
                const n = file.readStreaming(global_io, &.{&buf}) catch break;
                if (n == 0) break;
                const copy = work_alloc.dupe(u8, buf[0..n]) catch @panic("out of memory");
                self.stdio_mtx.lockUncancelable(global_io);
                self.stdio_chunks[idx].append(work_alloc, copy) catch @panic("out of memory");
                self.stdio_mtx.unlock(global_io);
                self.has_stdio.store(true, .release);
                wakeLoop();
            }
        }

        fn workerMain(self: *ParentCore, out_f: ?std.Io.File, err_f: ?std.Io.File) void {
            defer {
                self.done.store(true, .release);
                wakeLoop();
            }
            const out_t: ?std.Thread =
                if (out_f) |f|
                    std.Thread.spawn(.{}, readStdioPipe, .{ self, f, @as(usize, 0) }) catch null
                else
                    null;
            const err_t: ?std.Thread =
                if (err_f) |f|
                    std.Thread.spawn(.{}, readStdioPipe, .{ self, f, @as(usize, 1) }) catch null
                else
                    null;
            self.pipe.readLoop(true);
            if (out_t) |t| {
                t.join();
            } else if (out_f) |f| self.readStdioPipe(f, 0);
            if (err_t) |t| {
                t.join();
            } else if (err_f) |f| self.readStdioPipe(f, 1);
            if (self.child) |*ch| {
                const term = ch.wait(global_io) catch std.process.Child.Term{ .unknown = 1 };
                self.exit_code = if (term == .exited) @intCast(term.exited) else 1;
            }
        }

        fn destroy(self: *ParentCore, kill_first: bool) void {
            if (kill_first) self.pipe.stopping.store(true, .release);
            if (kill_first) self.terminate();
            self.pipe.stopAll(true);
            if (comptime is_windows) closeOpt(&self.kill_handle);
            for (&self.stdio_chunks) |*list| {
                for (list.items) |ch| work_alloc.free(ch);
                list.deinit(work_alloc);
            }
            RtHelpers.freeBytes(work_alloc, self.spawn_err_msg);
            work_alloc.destroy(self);
        }
    };

    var workers: std.ArrayList(*WorkerState) = .empty;
    var worker_pipe: WorkerPipe = .{};
    var worker_bridges: std.ArrayList(*PortBridge) = .empty;
    var wl: WorkerLocals = .{};

    fn wakeLoop() void {
        if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
    }

    fn meth(code: *const fn (Frame) V, arity: u16, id: u32) V {
        return Callable.make(code, arity, id, &.{});
    }

    fn closePipe(h: PipeHandle) void {
        _ =
            if (comptime is_windows)
                WinApi.CloseHandle(h)
            else
                std.posix.system.close(h);
    }

    fn closeOpt(slot: *?PipeHandle) void {
        if (slot.*) |h| {
            slot.* = null;
            closePipe(h);
        }
    }

    fn clearInherit(h: PipeHandle) void {
        _ =
            if (comptime is_windows)
                WinApi.SetHandleInformation(h, 1, 0)
            else
                std.posix.system.fcntl(h, std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
    }

    fn createPipePair(child_is_read: bool) ?[2]PipeHandle {
        var fds: [2]PipeHandle = undefined;
        if (comptime is_windows) {
            var sa = WinApi.SA{
                .nLength = @sizeOf(WinApi.SA),
                .lpSecurityDescriptor = null,
                .bInheritHandle = 0,
            };
            if (WinApi.CreatePipe(&fds[0], &fds[1], &sa, 65536) == 0) return null;
            const fd_idx: usize = if (child_is_read) 0 else 1;
            if (WinApi.SetHandleInformation(fds[fd_idx], 1, 1) != 0) {
                return fds;
            }
            inline for (fds) |h| closePipe(h);
            return null;
        }
        if (std.posix.errno(std.posix.system.pipe(&fds)) != .SUCCESS) return null;
        clearInherit(fds[if (child_is_read) 1 else 0]);
        return fds;
    }

    fn parseHandle(raw: []const u8) ?PipeHandle {
        const val = std.fmt.parseInt(usize, raw, 10) catch return null;
        if (val == 0) {
            return null;
        }
        if (comptime is_windows) {
            return @ptrFromInt(val);
        }
        if (val <= std.math.maxInt(i32)) {
            return @intCast(val);
        }
        return null;
    }

    fn writeRawFrame(h: PipeHandle, kind: FrameKind, port_id: u32, payload: []const u8) bool {
        var hdr: [9]u8 = undefined;
        hdr[0] = @intFromEnum(kind);
        std.mem.writeInt(u32, hdr[1..5], port_id, .little);
        std.mem.writeInt(u32, hdr[5..9], @intCast(payload.len), .little);
        for ([2][]const u8{ &hdr, payload }) |part| {
            var off: usize = 0;
            while (off < part.len) {
                if (comptime is_windows) {
                    var written: u32 = 0;
                    if (WinApi.WriteFile(
                        h,
                        part[off..].ptr,
                        @intCast(@min(part.len - off, @as(usize, 0x7fff_0000))),
                        &written,
                        null,
                    ) == 0 or
                        written == 0)
                    {
                        return false;
                    }
                    off += written;
                } else {
                    const rc = std.posix.system.write(h, part[off..].ptr, part.len - off);
                    if (std.posix.errno(rc) == .INTR) continue;
                    if (std.posix.errno(rc) != .SUCCESS or rc == 0) return false;
                    off += @intCast(rc);
                }
            }
        }
        return true;
    }

    fn readExact(h: PipeHandle, dst: []u8, stopping: *const std.atomic.Value(bool)) bool {
        var got: usize = 0;
        while (got < dst.len) {
            if (comptime is_windows) {
                var avail: u32 = 0;
                if (WinApi.PeekNamedPipe(h, null, 0, null, &avail, null) == 0) return false;
                if (avail == 0) {
                    if (stopping.load(.acquire)) return false;
                    WinApi.Sleep(1);
                    continue;
                }
                var n: u32 = 0;
                if (WinApi.ReadFile(
                    h,
                    dst[got..].ptr,
                    @intCast(@min(dst.len - got, @as(usize, avail))),
                    &n,
                    null,
                ) == 0 or
                    n == 0)
                {
                    return false;
                }
                got += n;
            } else {
                var pfd = [1]std.posix.pollfd{.{ .fd = h, .events = std.posix.POLL.IN, .revents = 0 }};
                if ((std.posix.poll(&pfd, 2) catch return false) == 0) {
                    if (stopping.load(.acquire)) return false;
                    continue;
                }
                const n =
                    if ((pfd[0].revents & std.posix.POLL.IN) != 0)
                        std.posix.read(h, dst[got..]) catch 0
                    else
                        0;
                if (n == 0) return false;
                got += n;
            }
        }
        return true;
    }

    fn allocPortId() u32 {
        const id = wl.next_port_id;
        wl.next_port_id +%= 2;
        if (wl.next_port_id == 0) {
            wl.next_port_id = if (wl.is_main) 1 else 2;
        }
        return id;
    }

    const WorkerOp = WorkerRuntime.WorkerOp;
    const makeWorkerObj = WorkerRuntime.makeWorkerObj;
    const isWorker = WorkerRuntime.isWorker;
    const newWorker = WorkerRuntime.newWorker;
    const initWorkerSide = WorkerRuntime.initWorkerSide;
    const isMainThread = WorkerRuntime.isMainThread;
    const threadId = WorkerRuntime.threadId;
    const onUncaughtError = WorkerRuntime.onUncaughtError;
    const poll = WorkerRuntime.poll;
    const hasActive = WorkerRuntime.hasActive;
    const cleanup = WorkerRuntime.cleanup;
};
// @jex-rt:end
