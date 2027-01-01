// Native node:child_process IPC pipe primitives, framing, and send helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const NetEventList = _zls.NetEventList;
const NodeCpHandle = _zls.NodeCpHandle;
const NodeCpIpcOps = _zls.NodeCpIpcOps;
const ProcessEvents = _zls.ProcessEvents;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCpIpc = struct {
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const is_windows = @import("builtin").os.tag == .windows;
    const has_posix_pid = !is_windows and @import("builtin").os.tag != .wasi;
    pub const max_frame_len: u32 = 16 * 1024 * 1024;
    const PipeHandle = if (is_windows) std.os.windows.HANDLE else std.posix.fd_t;
    const cp_ev_names = [_][]const u8{ "message", "disconnect", "exit", "close", "error" };
    const sig_rows = .{
        .{ "SIGHUP", 1.0, .HUP },
        .{ "SIGINT", 2.0, .INT },
        .{ "SIGQUIT", 3.0, .QUIT },
        .{ "SIGABRT", 6.0, .ABRT },
        .{ "SIGKILL", 9.0, .KILL },
    };

    const RawEv = struct { kind: enum { message, disconnect }, has_handle: bool = false, data: []u8 = &.{} };

    const ChildAct = enum {
        connected,
        killed,
        exit_code,
        signal_code,
        send,
        disconnect,
        kill,
        ref,
        unref,
        on,
        once,
        off,
        remove_all,
        listener_count,
    };

    pub const StateFlags = packed struct {
        active: bool = true,
        referenced: bool = true,
        connected: bool = false,
        disc_emitted: bool = false,
        pending_disc: bool = false,
        killed: bool = false,
        checked: bool = false,
        has_channel: bool = false,
    };

    const ForkState = struct {
        id: u64,
        pid: i64 = 0,
        f: StateFlags = .{},
        exit_code: ?i64 = null,
        signal_code: ?[]const u8 = null,
        core: ?*ParentCore = null,
        listeners: [cp_ev_names.len]NetEventList = @splat(.{}),
    };

    const ForkSpec = struct {
        argv: std.ArrayList([]const u8) = .empty,
        owned: std.ArrayList([]u8) = .empty,
        cwd: std.process.Child.Cwd = .inherit,
        custom_env: ?std.process.Environ.Map = null,
        silent: bool = false,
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
        extern "kernel32" fn SetHandleInformation(hObj: PipeHandle, dwMask: u32, dwFlags: u32) callconv(.winapi) i32;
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
        extern "kernel32" fn GetProcessId(hProc: PipeHandle) callconv(.winapi) u32;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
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

    pub const IpcPipe = struct {
        in_h: ?PipeHandle = null,
        out_h: ?PipeHandle = null,
        w_mtx: std.Io.Mutex = .init,
        ev_mtx: std.Io.Mutex = .init,
        evs: std.ArrayList(RawEv) = .empty,
        ready: std.atomic.Value(bool) = .init(false),
        stopping: std.atomic.Value(bool) = .init(false),
        thread: ?std.Thread = null,
        fn pushEv(self: *IpcPipe, ev: RawEv) void {
            self.ev_mtx.lockUncancelable(global_io);
            defer self.ev_mtx.unlock(global_io);
            self.evs.append(work_alloc, ev) catch @panic("out of memory");
            self.ready.store(true, .release);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }

        fn readLoop(self: *IpcPipe, close_in_after: bool) void {
            const rh = self.in_h orelse return;
            var hdr: [4]u8 = undefined;
            while (!self.stopping.load(.acquire) and readExact(rh, &hdr, &self.stopping)) {
                const raw_hdr = std.mem.readInt(u32, &hdr, .little);
                const has_handle = (raw_hdr & 0x8000_0000) != 0;
                const n = raw_hdr & 0x7fff_ffff;
                if (n == 0 or n > max_frame_len) break;
                const buf = work_alloc.alloc(u8, n) catch @panic("out of memory");
                if (!readExact(rh, buf, &self.stopping)) {
                    work_alloc.free(buf);
                    break;
                }
                self.pushEv(.{ .kind = .message, .has_handle = has_handle, .data = buf });
            }
            if (close_in_after) closeOpt(&self.in_h);
            if (!self.stopping.load(.acquire)) self.pushEv(.{ .kind = .disconnect });
        }

        fn closeOut(self: *IpcPipe) void {
            self.w_mtx.lockUncancelable(global_io);
            defer self.w_mtx.unlock(global_io);
            closeOpt(&self.out_h);
        }

        fn stopAll(self: *IpcPipe, free_evs: bool) void {
            self.stopping.store(true, .release);
            if (self.thread) |t| {
                self.thread = null;
                t.join();
            }
            closeOpt(&self.in_h);
            self.closeOut();
            if (!free_evs) return;
            for (self.evs.items) |ev| {
                if (ev.has_handle) NodeCpHandle.discardRawHandle(ev.data);
                RtHelpers.freeBytes(work_alloc, ev.data);
            }
            self.evs.deinit(work_alloc);
        }
    };

    const ParentCore = struct {
        pipe: IpcPipe = .{},
        done: std.atomic.Value(bool) = .init(false),
        killed_by_us: std.atomic.Value(bool) = .init(false),
        kill_sig: []const u8 = "SIGTERM",
        child: ?std.process.Child = null,
        kill_handle: if (is_windows)
            ?PipeHandle
        else
            void = if (is_windows) null else {},
        posix_pid: if (has_posix_pid)
            ?std.posix.pid_t
        else
            void = if (has_posix_pid) null else {},
        exit_code: ?i64 = null,
        signal_code: ?[]const u8 = null,
        spawn_err_code: ?[]const u8 = null,
        spawn_err_msg: []u8 = &.{},
        fn terminate(self: *ParentCore, sig_name: []const u8) void {
            self.pipe.closeOut();
            if (self.done.load(.acquire)) return;
            self.kill_sig = sig_name;
            self.killed_by_us.store(true, .release);
            if (comptime is_windows) {
                _ = if (self.kill_handle) |h| WinApi.TerminateProcess(h, 1) else 0;
            } else if (comptime has_posix_pid and std.posix.SIG != void) {
                if (self.posix_pid) |pid| {
                    inline for (sig_rows) |r| {
                        if (eq(u8, sig_name, r[0])) return std.posix.kill(pid, r[2]) catch {};
                    }
                    std.posix.kill(pid, .TERM) catch {};
                }
            }
        }

        fn workerMain(self: *ParentCore) void {
            defer {
                self.done.store(true, .release);
                if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
            }
            self.pipe.readLoop(true);
            if (self.child) |*ch| {
                const term = ch.wait(global_io) catch std.process.Child.Term{ .unknown = 1 };
                if (term == .exited) {
                    self.exit_code = @intCast(term.exited);
                } else if (comptime has_posix_pid and std.posix.SIG != void) {
                    if (term == .signal) {
                        self.signal_code = "SIGTERM";
                        inline for (sig_rows) |r| {
                            if (term.signal == r[2]) self.signal_code = r[0];
                        }
                    }
                }
            }
        }

        fn destroy(self: *ParentCore, kill_first: bool) void {
            if (kill_first) self.pipe.stopping.store(true, .release);
            if (kill_first) self.terminate("SIGKILL");
            self.pipe.stopAll(true);
            if (comptime is_windows) closeOpt(&self.kill_handle);
            RtHelpers.freeBytes(work_alloc, self.spawn_err_msg);
            work_alloc.destroy(self);
        }
    };

    var children: std.ArrayList(*ForkState) = .empty;
    var next_id: u64 = 1;
    var child_f: StateFlags = .{};
    var child_pipe: IpcPipe = .{};
    var child_ppid: u32 = 0;

    fn meth(code: *const fn (Frame) V, arity: u16, id: u32) V {
        return Callable.make(code, arity, id, &.{});
    }

    fn badType(msg: []const u8) bool {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return false;
    }

    fn closePipe(h: PipeHandle) void {
        if (comptime is_windows) {
            _ = WinApi.CloseHandle(h);
        } else {
            _ = std.posix.system.close(h);
        }
    }

    fn closeOpt(slot: *?PipeHandle) void {
        if (slot.*) |h| {
            slot.* = null;
            closePipe(h);
        }
    }

    fn clearInherit(h: PipeHandle) void {
        if (comptime is_windows) {
            _ = WinApi.SetHandleInformation(h, 1, 0);
        } else {
            _ = std.posix.system.fcntl(h, std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
        }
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
            const ch_idx: usize = if (child_is_read) 0 else 1;
            if (WinApi.SetHandleInformation(fds[ch_idx], 1, 1) != 0) return fds;
            inline for (fds) |h| closePipe(h);
            return null;
        }

        if (std.posix.errno(std.posix.system.pipe(&fds)) != .SUCCESS) return null;
        clearInherit(fds[if (child_is_read) 1 else 0]);
        return fds;
    }

    fn parseHandle(raw: []const u8) ?PipeHandle {
        const val = std.fmt.parseInt(usize, raw, 10) catch return null;
        if (val == 0) return null;
        if (comptime is_windows) return @ptrFromInt(val);
        if (val <= std.math.maxInt(i32)) return @intCast(val);
        return null;
    }

    pub fn writeFrame(h: PipeHandle, prefix: []const u8, payload: []const u8, has_handle: bool) bool {
        var hdr: [4]u8 = undefined;
        const total: u32 = @intCast(prefix.len + payload.len);
        const enc_len = if (has_handle) (total | 0x8000_0000) else total;
        std.mem.writeInt(u32, &hdr, enc_len, .little);
        for ([3][]const u8{ &hdr, prefix, payload }) |part| {
            var off: usize = 0;
            while (off < part.len) {
                if (comptime is_windows) {
                    var written: u32 = 0;
                    const chunk: u32 = @intCast(@min(part.len - off, @as(usize, 0x7fff_0000)));
                    if (WinApi.WriteFile(h, part[off..].ptr, chunk, &written, null) == 0 or written == 0) {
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
                const chunk: u32 = @intCast(@min(dst.len - got, @as(usize, avail)));
                if (WinApi.ReadFile(h, dst[got..].ptr, chunk, &n, null) == 0 or n == 0) {
                    return false;
                }
                got += n;
            } else {
                var pfd = [1]std.posix.pollfd{.{ .fd = h, .events = std.posix.POLL.IN, .revents = 0 }};
                if ((std.posix.poll(&pfd, 2) catch return false) == 0) {
                    if (stopping.load(.acquire)) return false;
                    continue;
                }
                const n = if ((pfd[0].revents & std.posix.POLL.IN) != 0)
                    std.posix.read(h, dst[got..]) catch 0
                else
                    0;
                if (n == 0) return false;
                got += n;
            }
        }

        return true;
    }

    pub fn makeCodeErr(code: []const u8, msg: []const u8) V {
        const err_v = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), RtHelpers.makeStr(msg),
            str("code"),    str(code),
        });
        err_v.asCol().is_error = true;
        return err_v;
    }

    fn emitProcessEv(ev_name: []const u8, ev_args: []const V) void {
        if (comptime feat.events) {
            _ = ProcessEvents.emitSlice(ev_name, ev_args);
        } else {
            _ = .{ ev_name, ev_args };
        }
    }

    pub fn finishSend(ok: bool, f: *StateFlags, cb: ?V) V {
        if (!ok) {
            f.connected = false;
            const fn_v = cb orelse
                return RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Channel closed");
            const err_v = makeCodeErr("ERR_IPC_CHANNEL_CLOSED", "Channel closed");
            defer err_v.drop();
            RtHelpers.scheduleCallback(fn_v, err_v);
            return boolean(false);
        }

        if (cb) |fn_v| RtHelpers.scheduleCallback(fn_v, V.nil);
        return boolean(true);
    }

    fn sendViaPipe(
        args: []const V,
        f: *StateFlags,
        pipe: *IpcPipe,
        target_pid: u32,
        target_proc: if (is_windows) ?PipeHandle else void,
    ) V {
        if (!f.connected) {
            return RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Channel closed");
        }

        if (args.len == 0 or args[0].isUndef()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"message\" argument must be specified",
            );
        }

        const opts = NodeCpHandle.parseSendArgs(args[1..]) orelse return .undef;
        if (comptime !feat.json) fail("child_process IPC requires JSON runtime");
        const json_v = JsonBuiltin.stringify(&.{args[0].read()});
        defer json_v.drop();
        if (pending != null) return .undef;
        if (!json_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"message\" argument cannot be serialized",
            );
        }

        if (opts.handle != null) {
            return NodeCpHandle.sendHandle(pipe, f, json_v.asStr().bytes, opts, target_pid, target_proc);
        }

        if (json_v.asStr().bytes.len > max_frame_len) {
            return Flow.throwError("RangeError", "IPC message exceeds maximum frame size");
        }
        pipe.w_mtx.lockUncancelable(global_io);
        const ok = if (pipe.out_h) |h|
            writeFrame(h, &.{}, json_v.asStr().bytes, false)
        else
            false;
        pipe.w_mtx.unlock(global_io);
        return finishSend(ok, f, opts.cb);
    }

    const ChildOp = NodeCpIpcOps.ChildOp;
    const makeChildObj = NodeCpIpcOps.makeChildObj;
    const appendStrArr = NodeCpIpcOps.appendStrArr;
    const optVal = NodeCpIpcOps.optVal;
    const parseForkArgs = NodeCpIpcOps.parseForkArgs;
    pub const fork = NodeCpIpcOps.fork;
    pub const processHasChannel = NodeCpIpcOps.processHasChannel;
    pub const ensureChildIpc = NodeCpIpcOps.ensureChildIpc;
    pub const processConnected = NodeCpIpcOps.processConnected;
    pub const processSend = NodeCpIpcOps.processSend;
    pub const processDisconnect = NodeCpIpcOps.processDisconnect;
    const flushDisconnect = NodeCpIpcOps.flushDisconnect;
    const emitMsg = NodeCpIpcOps.emitMsg;
    const drainPipeEvs = NodeCpIpcOps.drainPipeEvs;
    const finishParentChild = NodeCpIpcOps.finishParentChild;
    pub const pump = NodeCpIpcOps.pump;
    pub const hasPending = NodeCpIpcOps.hasPending;
    pub const cleanup = NodeCpIpcOps.cleanup;
};
