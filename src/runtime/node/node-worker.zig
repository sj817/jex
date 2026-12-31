// Native node:worker_threads Worker runtime (self-re-exec OS pipes + worker lifecycle).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const entry = _zls.entry;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const MessagePortObj = _zls.MessagePortObj;
const NetEventList = _zls.NetEventList;
const NodeStream = _zls.NodeStream;
const NodeWorkerWire = _zls.NodeWorkerWire;
const ProcessBuiltin = _zls.ProcessBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WorkerArgs = _zls.WorkerArgs;
const WorkerPortBridge = _zls.WorkerPortBridge;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WorkerBuiltin = struct {
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const has_posix_pid = !is_windows and builtin.os.tag != .wasi;
    const max_frame_len: u32 = 32 * 1024 * 1024;
    const PipeHandle = if (is_windows) std.os.windows.HANDLE else std.posix.fd_t;
    const ev_names = [_][]const u8{ "online", "message", "messageerror", "error", "exit" };
    const FrameKind = enum(u8) { bootstrap = 1, ready = 2, msg = 3, port_close = 4, err = 5, eof = 6 };
    const RawFrame = struct { kind: FrameKind, port_id: u32, data: []u8 = &.{} };
    const WorkerAct = enum { post_message, terminate, ref, unref, on, once, off, remove_all, listener_count };
    const PortBridge = WorkerPortBridge.PortBridge;
    const WorkerState = struct { id: u64, tid: u64, active: bool = true, referenced: bool = true, exit_code: i64 = 0, core: ?*ParentCore = null, stdout_col: ?*Collection = null, stderr_col: ?*Collection = null, listeners: [ev_names.len]NetEventList = @splat(.{}), term_promises: std.ArrayList(*Collection) = .empty, bridges: std.ArrayList(*PortBridge) = .empty };
    const WorkerLocals = struct { next_id: u64 = 1, next_tid: u64 = 1, next_port_id: u32 = 1, is_main: bool = true, cur_tid: u64 = 0, inited: bool = false, eof: bool = false, error_sent: bool = false, parent_port: ?*Collection = null, worker_data: V = .nil, limits: V = .undef, name: []u8 = &.{}, entry: []u8 = &.{} };

    const WinApi = if (is_windows) struct {
        const SA = extern struct { nLength: u32, lpSecurityDescriptor: ?*anyopaque, bInheritHandle: i32 };
        extern "kernel32" fn CreatePipe(hRead: *PipeHandle, hWrite: *PipeHandle, lpSA: ?*SA, nSize: u32) callconv(.winapi) i32;
        extern "kernel32" fn SetHandleInformation(hObj: PipeHandle, dwMask: u32, dwFlags: u32) callconv(.winapi) i32;
        extern "kernel32" fn PeekNamedPipe(hPipe: PipeHandle, lpBuf: ?*anyopaque, nSize: u32, lpRead: ?*u32, lpAvail: ?*u32, lpLeft: ?*u32) callconv(.winapi) i32;
        extern "kernel32" fn ReadFile(hFile: PipeHandle, lpBuf: [*]u8, nLen: u32, lpRead: *u32, lpOvl: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn WriteFile(hFile: PipeHandle, lpBuf: [*]const u8, nLen: u32, lpWritten: *u32, lpOvl: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObj: PipeHandle) callconv(.winapi) i32;
        extern "kernel32" fn TerminateProcess(hProc: PipeHandle, uExitCode: u32) callconv(.winapi) i32;
        extern "kernel32" fn DuplicateHandle(sP: PipeHandle, sH: PipeHandle, tP: PipeHandle, tH: *PipeHandle, acc: u32, inh: i32, opt: u32) callconv(.winapi) i32;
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
            return if (self.out_h) |h| writeRawFrame(h, kind, port_id, payload) else false;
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
        kill_handle: if (is_windows) ?PipeHandle else void = if (is_windows) null else {},
        posix_pid: if (has_posix_pid) ?std.posix.pid_t else void = if (has_posix_pid) null else {},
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
            } else if (comptime has_posix_pid and std.posix.SIG != void) if (self.posix_pid) |pid| {
                std.posix.kill(pid, .KILL) catch {};
            };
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
            const out_t: ?std.Thread = if (out_f) |f| std.Thread.spawn(.{}, readStdioPipe, .{ self, f, @as(usize, 0) }) catch null else null;
            const err_t: ?std.Thread = if (err_f) |f| std.Thread.spawn(.{}, readStdioPipe, .{ self, f, @as(usize, 1) }) catch null else null;
            self.pipe.readLoop(true);
            if (out_t) |t| t.join() else if (out_f) |f| self.readStdioPipe(f, 0);
            if (err_t) |t| t.join() else if (err_f) |f| self.readStdioPipe(f, 1);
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
        _ = if (comptime is_windows) WinApi.CloseHandle(h) else std.posix.system.close(h);
    }
    fn closeOpt(slot: *?PipeHandle) void {
        if (slot.*) |h| {
            slot.* = null;
            closePipe(h);
        }
    }
    fn clearInherit(h: PipeHandle) void {
        _ = if (comptime is_windows) WinApi.SetHandleInformation(h, 1, 0) else std.posix.system.fcntl(h, std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
    }
    fn createPipePair(child_is_read: bool) ?[2]PipeHandle {
        var fds: [2]PipeHandle = undefined;
        if (comptime is_windows) {
            var sa = WinApi.SA{ .nLength = @sizeOf(WinApi.SA), .lpSecurityDescriptor = null, .bInheritHandle = 0 };
            if (WinApi.CreatePipe(&fds[0], &fds[1], &sa, 65536) == 0) return null;
            if (WinApi.SetHandleInformation(fds[if (child_is_read) 0 else 1], 1, 1) != 0) return fds;
            inline for (fds) |h| closePipe(h);
            return null;
        }
        if (std.posix.errno(std.posix.system.pipe(&fds)) != .SUCCESS) return null;
        clearInherit(fds[if (child_is_read) 1 else 0]);
        return fds;
    }
    fn parseHandle(raw: []const u8) ?PipeHandle {
        const val = std.fmt.parseInt(usize, raw, 10) catch return null;
        return if (val == 0) null else if (comptime is_windows) @ptrFromInt(val) else if (val <= std.math.maxInt(i32)) @intCast(val) else null;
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
                    if (WinApi.WriteFile(h, part[off..].ptr, @intCast(@min(part.len - off, @as(usize, 0x7fff_0000))), &written, null) == 0 or written == 0) return false;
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
                if (WinApi.ReadFile(h, dst[got..].ptr, @intCast(@min(dst.len - got, @as(usize, avail))), &n, null) == 0 or n == 0) return false;
                got += n;
            } else {
                var pfd = [1]std.posix.pollfd{.{ .fd = h, .events = std.posix.POLL.IN, .revents = 0 }};
                if ((std.posix.poll(&pfd, 2) catch return false) == 0) {
                    if (stopping.load(.acquire)) return false;
                    continue;
                }
                const n = if ((pfd[0].revents & std.posix.POLL.IN) != 0) std.posix.read(h, dst[got..]) catch 0 else 0;
                if (n == 0) return false;
                got += n;
            }
        }
        return true;
    }
    fn allocPortId() u32 {
        const id = wl.next_port_id;
        wl.next_port_id +%= 2;
        if (wl.next_port_id == 0) wl.next_port_id = if (wl.is_main) 1 else 2;
        return id;
    }

    fn WorkerOp(comptime act: WorkerAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const st: *WorkerState = blk: {
                    if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) if (frame.receiver.asCol().lookup("\x00tag")) |t| if (t.*.isStr() and eq(u8, t.asStr().bytes, "Worker")) if (frame.receiver.asCol().lookup("\x00id")) |sl| if (sl.*.isNum()) {
                        for (workers.items) |it| if (it.id == @as(u64, @intFromFloat(sl.asNum()))) break :blk it;
                    };
                    return Flow.throwError("TypeError", "Illegal invocation");
                };
                switch (comptime act) {
                    .post_message => {
                        _ = WorkerPortBridge.sendEncodedMsg(&st.bridges, if (st.active and st.core != null) &st.core.?.pipe else null, 0, Builtins.arg(frame.args, 0), Builtins.arg(frame.args, 1), null);
                        return .undef;
                    },
                    .terminate => {
                        const p = Collection.makePromise();
                        if (!st.active) {
                            PromiseBuiltin.resolvePromise(p.asCol(), num(@floatFromInt(st.exit_code)));
                            return p;
                        }
                        st.term_promises.append(allocator, p.read().asCol()) catch @panic("out of memory");
                        if (st.core) |c| c.terminate();
                        return p;
                    },
                    .ref, .unref => {
                        st.referenced = (act == .ref);
                        if (!st.referenced) wakeLoop();
                        return frame.receiver.read();
                    },
                    .on, .once, .off => return NetEventList.applyMethod(@tagName(act), frame.receiver, frame.args, &ev_names, &st.listeners),
                    .remove_all => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isUndef() or a0.isNil()) NetEventList.clearAll(&st.listeners) else if (a0.isStr()) for (ev_names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) st.listeners[i].clear();
                        return frame.receiver.read();
                    },
                    .listener_count => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isStr()) for (ev_names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) return Builtins.size(st.listeners[i].items.items.len);
                        return num(0);
                    },
                }
            }
        }.call;
    }
    fn makeWorkerObj(st: *WorkerState, limits_v: V) V {
        return Collection.make(false, &.{
            str("\x00tag"),        str("Worker"),                       str("\x00id"),      num(@floatFromInt(st.id)),                   str("threadId"),  num(@floatFromInt(st.tid)),               str("stdin"),          .nil,                               str("stdout"),             if (st.stdout_col) |c| c.read() else .nil, str("stderr"),        if (st.stderr_col) |c| c.read() else .nil,
            str("resourceLimits"), limits_v,                            str("postMessage"), meth(WorkerOp(.post_message), 2, 0x574b_01), str("terminate"), meth(WorkerOp(.terminate), 0, 0x574b_02), str("ref"),            meth(WorkerOp(.ref), 0, 0x574b_03), str("unref"),              meth(WorkerOp(.unref), 0, 0x574b_04),      str("on"),            meth(WorkerOp(.on), 2, 0x574b_05),
            str("once"),           meth(WorkerOp(.once), 2, 0x574b_06), str("addListener"), meth(WorkerOp(.on), 2, 0x574b_07),           str("off"),       meth(WorkerOp(.off), 2, 0x574b_08),       str("removeListener"), meth(WorkerOp(.off), 2, 0x574b_09), str("removeAllListeners"), meth(WorkerOp(.remove_all), 1, 0x574b_0a), str("listenerCount"), meth(WorkerOp(.listener_count), 1, 0x574b_0b),
        });
    }
    fn isWorker(v: V) bool {
        if (!v.isCol() or v.asCol().kind != .object) return false;
        if (v.asCol().lookup("\x00tag")) |t| return t.*.isStr() and eq(u8, t.asStr().bytes, "Worker");
        return false;
    }
    fn newWorker(args: []const V) V {
        if (!use_arc) fail("worker_threads.Worker requires ARC");
        defer Builtins.release(args);
        var spec: WorkerArgs.Spec = .{};
        defer spec.deinit();
        if (!WorkerArgs.parse(&spec, args)) return .undef;
        var env_lim: std.ArrayList(u8) = .empty;
        defer env_lim.deinit(allocator);
        if (!WorkerArgs.encodeEnvAndLimits(spec.limits_v, &env_lim)) return .undef;
        var wd_buf: std.ArrayList(u8) = .empty;
        defer wd_buf.deinit(allocator);
        var tx_ports: std.ArrayList(*MessagePortObj) = .empty;
        defer tx_ports.deinit(allocator);
        if (!NodeWorkerWire.encodeMessage(spec.worker_data, spec.transfer_list, &wd_buf, &tx_ports)) return .undef;
        const p2w = createPipePair(true) orelse return Flow.throwError("Error", "Failed to create worker pipe");
        const w2p = createPipePair(false) orelse {
            inline for (p2w) |h| closePipe(h);
            return Flow.throwError("Error", "Failed to create worker pipe");
        };
        var env_map = if (spec.custom_env) |m| m else ProcessBuiltin.envMap().clone(allocator) catch @panic("out of memory");
        spec.custom_env = null;
        defer env_map.deinit();
        const tid = wl.next_tid;
        wl.next_tid += 1;
        WorkerArgs.putWorkerEnv(&env_map, if (comptime is_windows) @intFromPtr(p2w[0]) else @intCast(p2w[0]), if (comptime is_windows) @intFromPtr(w2p[1]) else @intCast(w2p[1]), tid, &spec);
        const core = work_alloc.create(ParentCore) catch @panic("out of memory");
        core.* = .{};
        const st = allocator.create(WorkerState) catch @panic("out of memory");
        st.* = .{ .id = wl.next_id, .tid = tid, .core = core };
        wl.next_id += 1;
        if (comptime feat.streams) {
            if (spec.cap_stdout) st.stdout_col = NodeStream.create(.readable, &.{}).asCol();
            if (spec.cap_stderr) st.stderr_col = NodeStream.create(.readable, &.{}).asCol();
        }
        var pids: std.ArrayList(u32) = .empty;
        defer pids.deinit(allocator);
        var saved_qs: std.ArrayList(WorkerPortBridge.SavedPortQ) = .empty;
        WorkerPortBridge.attachTransferredPorts(&st.bridges, &core.pipe, tx_ports.items, &pids, &saved_qs);
        const boot = WorkerArgs.packBootstrap(pids.items, wd_buf.items, env_lim.items, spec.worker_name, spec.entry_path);
        defer allocator.free(boot);
        const spawned = std.process.spawn(global_io, .{ .argv = spec.argv.items, .environ_map = &env_map, .stdin = .ignore, .stdout = if (spec.cap_stdout) .pipe else .inherit, .stderr = if (spec.cap_stderr) .pipe else .inherit, .create_no_window = true });
        inline for (.{ p2w[0], w2p[1] }) |h| closePipe(h);
        if (spawned) |ch_val| {
            var ch = ch_val;
            const out_f = ch.stdout;
            const err_f = ch.stderr;
            ch.stdout = null;
            ch.stderr = null;
            core.pipe = .{ .in_h = w2p[0], .out_h = p2w[1] };
            core.child = ch;
            if (comptime is_windows) {
                var dup: PipeHandle = undefined;
                if (WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), ch.id.?, std.os.windows.GetCurrentProcess(), &dup, 0, 0, 2) != 0) core.kill_handle = dup;
            } else if (comptime has_posix_pid) core.posix_pid = ch.id.?;
            _ = core.pipe.writeFrame(.bootstrap, 0, boot);
            WorkerPortBridge.flushSavedQueues(&st.bridges, &core.pipe, &saved_qs);
            core.pipe.thread = std.Thread.spawn(.{}, ParentCore.workerMain, .{ core, out_f, err_f }) catch @panic("thread spawn failed");
        } else |err| {
            WorkerPortBridge.flushSavedQueues(&st.bridges, &core.pipe, &saved_qs);
            inline for (.{ p2w[1], w2p[0] }) |h| closePipe(h);
            core.spawn_err_msg = std.fmt.allocPrint(work_alloc, "Worker spawn failed: {s}", .{@errorName(err)}) catch @panic("out of memory");
            core.done.store(true, .release);
        }
        workers.append(allocator, st) catch @panic("out of memory");
        const lim = spec.limits_v;
        spec.limits_v = .undef;
        return makeWorkerObj(st, lim);
    }

    fn initWorkerSide() void {
        if (wl.inited) return;
        wl.inited = true;
        const in_h = parseHandle(ProcessBuiltin.envMap().get("JEX_WORKER_IN") orelse return) orelse return;
        const out_h = parseHandle(ProcessBuiltin.envMap().get("JEX_WORKER_OUT") orelse return) orelse return;
        const tid = std.fmt.parseInt(u64, ProcessBuiltin.envMap().get("JEX_WORKER_TID") orelse "1", 10) catch 1;
        inline for (.{ in_h, out_h }) |h| clearInherit(h);
        inline for (.{ "JEX_WORKER_IN", "JEX_WORKER_OUT", "JEX_WORKER_TID", "JEX_WORKER_NAME", "JEX_WORKER_ENTRY" }) |k| _ = ProcessBuiltin.envMap().orderedRemove(k);
        if (!use_arc) fail("worker_threads.Worker requires ARC");
        wl.is_main = false;
        wl.cur_tid = tid;
        wl.next_tid = tid * 1000 + 1;
        wl.next_port_id = 2;
        worker_pipe = .{ .in_h = in_h, .out_h = out_h };
        wl.parent_port = WorkerPortBridge.createBridgePort(&worker_bridges, &worker_pipe, 0);
        var hdr: [9]u8 = undefined;
        if (readExact(in_h, &hdr, &worker_pipe.stopping) and hdr[0] == @intFromEnum(FrameKind.bootstrap)) {
            const n = std.mem.readInt(u32, hdr[5..9], .little);
            if (n <= max_frame_len) {
                const buf = allocator.alloc(u8, n) catch @panic("out of memory");
                defer allocator.free(buf);
                if (readExact(in_h, buf, &worker_pipe.stopping)) WorkerArgs.decodeBootstrapBuf(buf, &worker_bridges, &worker_pipe, &wl.worker_data, &wl.limits, &wl.name, &wl.entry);
            }
        }
        _ = worker_pipe.writeFrame(.ready, 0, &.{});
        worker_pipe.thread = std.Thread.spawn(.{}, WorkerPipe.readLoop, .{ &worker_pipe, false }) catch @panic("thread spawn failed");
    }
    fn isMainThread() bool {
        initWorkerSide();
        return wl.is_main;
    }
    fn threadId() u64 {
        initWorkerSide();
        return wl.cur_tid;
    }
    fn onUncaughtError(err: V) void {
        if (wl.is_main or wl.error_sent) return;
        wl.error_sent = true;
        const saved = pending;
        pending = null;
        defer pending = saved;
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        WorkerArgs.encodeError(err, &buf);
        _ = worker_pipe.writeFrame(.err, 0, buf.items);
    }
    fn drainStdio(st: *WorkerState, core: *ParentCore) bool {
        if (!core.has_stdio.swap(false, .acq_rel)) return false;
        core.stdio_mtx.lockUncancelable(global_io);
        var chunks = core.stdio_chunks;
        core.stdio_chunks = .{ .empty, .empty };
        core.stdio_mtx.unlock(global_io);
        var did = false;
        for (&chunks, [2]?*Collection{ st.stdout_col, st.stderr_col }) |*list, col_opt| {
            defer list.deinit(work_alloc);
            for (list.items) |raw| {
                defer work_alloc.free(raw);
                did = true;
                if (comptime feat.streams) if (pending == null) if (col_opt) |col| if (!col.data.node_stream.?.push_eof and !col.data.node_stream.?.destroyed) {
                    const bv = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
                    defer bv.drop();
                    NodeStream.pushInternal(col, bv, .undef).drop();
                };
            }
        }
        return did;
    }
    fn drainFrames(list: *std.ArrayList(*PortBridge), pipe: *WorkerPipe, st_opt: ?*WorkerState) bool {
        pipe.ev_mtx.lockUncancelable(global_io);
        var batch = pipe.frames;
        pipe.frames = .empty;
        pipe.ready.store(false, .release);
        pipe.ev_mtx.unlock(global_io);
        defer batch.deinit(work_alloc);
        for (batch.items) |fr| {
            defer RtHelpers.freeBytes(work_alloc, fr.data);
            if (pending != null) continue;
            switch (fr.kind) {
                .ready => if (st_opt) |st| st.listeners[0].emit(&.{}),
                .msg => WorkerPortBridge.deliverMsgFrame(list, pipe, fr.port_id, fr.data, st_opt),
                .port_close => WorkerPortBridge.handleRemoteClose(list, fr.port_id),
                .err => if (st_opt) |st| {
                    const ev = NodeWorkerWire.decodeMessage(fr.data, &.{});
                    if (pending != null) Flow.caught().drop();
                    if (st.listeners[3].items.items.len == 0) pending = ev else {
                        defer ev.drop();
                        st.listeners[3].emit(&.{ev});
                    }
                },
                .eof => if (st_opt == null) {
                    wl.eof = true;
                },
                .bootstrap => {},
            }
        }
        return batch.items.len > 0;
    }
    fn finishWorker(st: *WorkerState, core: *ParentCore) void {
        core.pipe.stopAll(false);
        _ = drainStdio(st, core);
        _ = drainFrames(&st.bridges, &core.pipe, st);
        if (comptime feat.streams) inline for (.{ &st.stdout_col, &st.stderr_col }) |slot| if (slot.*) |col| {
            if (pending == null) NodeStream.pushInternal(col, .nil, .undef).drop();
            col.drop();
            slot.* = null;
        };
        const spawn_err = core.spawn_err_msg.len > 0;
        st.exit_code = if (spawn_err or core.killed_by_us.load(.acquire)) 1 else (core.exit_code orelse 1);
        st.active = false;
        if (spawn_err and pending == null) {
            const ev = Flow.makeNamedError("Error", RtHelpers.makeStr(core.spawn_err_msg));
            if (st.listeners[3].items.items.len == 0) pending = ev else {
                defer ev.drop();
                st.listeners[3].emit(&.{ev});
            }
        }
        if (pending == null) st.listeners[4].emit(&.{num(@floatFromInt(st.exit_code))});
        var proms = st.term_promises;
        st.term_promises = .empty;
        for (proms.items) |pcol| {
            PromiseBuiltin.resolvePromise(pcol, num(@floatFromInt(st.exit_code)));
            pcol.drop();
        }
        proms.deinit(allocator);
        WorkerPortBridge.destroyBridges(&st.bridges);
        NetEventList.clearAll(&st.listeners);
        core.destroy(false);
        st.core = null;
    }
    fn poll() bool {
        var did = false;
        for (workers.items) |st| if (pending == null and st.active) if (st.core) |core| {
            if (drainStdio(st, core)) did = true;
            if (core.pipe.ready.load(.acquire) and drainFrames(&st.bridges, &core.pipe, st)) did = true;
            if (pending == null and core.done.load(.acquire)) {
                finishWorker(st, core);
                did = true;
            }
        };
        if (!wl.is_main and pending == null and worker_pipe.ready.load(.acquire) and drainFrames(&worker_bridges, &worker_pipe, null)) did = true;
        return did;
    }
    fn hasActive() bool {
        for (workers.items) |st| if (st.active and (st.referenced or WorkerPortBridge.hasActiveBridge(&st.bridges))) return true;
        return !wl.is_main and (worker_pipe.ready.load(.acquire) or (!wl.eof and WorkerPortBridge.hasActiveBridge(&worker_bridges)));
    }
    fn cleanup() void {
        if (!wl.is_main and pending != null and !wl.error_sent) onUncaughtError(pending.?);
        for (workers.items) |st| {
            WorkerPortBridge.destroyBridges(&st.bridges);
            if (st.core) |c| c.destroy(true);
            NetEventList.clearAll(&st.listeners);
            for (st.term_promises.items) |p| p.drop();
            st.term_promises.deinit(allocator);
            if (st.stdout_col) |c| c.drop();
            if (st.stderr_col) |c| c.drop();
            allocator.destroy(st);
        }
        workers.deinit(allocator);
        workers = .empty;
        WorkerPortBridge.destroyBridges(&worker_bridges);
        worker_pipe.stopAll(true);
        worker_pipe = .{};
        if (wl.parent_port) |c| c.drop();
        wl.worker_data.drop();
        wl.limits.drop();
        RtHelpers.freeBytes(allocator, wl.name);
        RtHelpers.freeBytes(allocator, wl.entry);
        const was_main = wl.is_main;
        wl = .{ .inited = true, .is_main = was_main };
    }
};
