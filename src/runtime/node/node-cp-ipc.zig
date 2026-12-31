// Native child_process.fork and cross-process anonymous-pipe IPC runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const NetEventList = _zls.NetEventList;
const NodeCpHandle = _zls.NodeCpHandle;
const Objects = _zls.Objects;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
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
pub const NodeCpIpc = struct {
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const is_windows = @import("builtin").os.tag == .windows;
    const has_posix_pid = !is_windows and @import("builtin").os.tag != .wasi;
    pub const max_frame_len: u32 = 16 * 1024 * 1024;
    const PipeHandle = if (is_windows) std.os.windows.HANDLE else std.posix.fd_t;
    const cp_ev_names = [_][]const u8{ "message", "disconnect", "exit", "close", "error" };
    const sig_rows = .{ .{ "SIGHUP", 1.0, .HUP }, .{ "SIGINT", 2.0, .INT }, .{ "SIGQUIT", 3.0, .QUIT }, .{ "SIGABRT", 6.0, .ABRT }, .{ "SIGKILL", 9.0, .KILL } };
    const RawEv = struct { kind: enum { message, disconnect }, has_handle: bool = false, data: []u8 = &.{} };
    const ChildAct = enum { connected, killed, exit_code, signal_code, send, disconnect, kill, ref, unref, on, once, off, remove_all, listener_count };
    pub const StateFlags = packed struct { active: bool = true, referenced: bool = true, connected: bool = false, disc_emitted: bool = false, pending_disc: bool = false, killed: bool = false, checked: bool = false, has_channel: bool = false };
    const ForkState = struct { id: u64, pid: i64 = 0, f: StateFlags = .{}, exit_code: ?i64 = null, signal_code: ?[]const u8 = null, core: ?*ParentCore = null, listeners: [cp_ev_names.len]NetEventList = @splat(.{}) };
    const ForkSpec = struct { argv: std.ArrayList([]const u8) = .empty, owned: std.ArrayList([]u8) = .empty, cwd: std.process.Child.Cwd = .inherit, custom_env: ?std.process.Environ.Map = null, silent: bool = false };
    const WinApi = if (is_windows) struct {
        const SA = extern struct { nLength: u32, lpSecurityDescriptor: ?*anyopaque, bInheritHandle: i32 };
        extern "kernel32" fn CreatePipe(hRead: *PipeHandle, hWrite: *PipeHandle, lpSA: ?*SA, nSize: u32) callconv(.winapi) i32;
        extern "kernel32" fn SetHandleInformation(hObj: PipeHandle, dwMask: u32, dwFlags: u32) callconv(.winapi) i32;
        extern "kernel32" fn PeekNamedPipe(hPipe: PipeHandle, lpBuf: ?*anyopaque, nSize: u32, lpRead: ?*u32, lpAvail: ?*u32, lpLeft: ?*u32) callconv(.winapi) i32;
        extern "kernel32" fn ReadFile(hFile: PipeHandle, lpBuf: [*]u8, nLen: u32, lpRead: *u32, lpOvl: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn WriteFile(hFile: PipeHandle, lpBuf: [*]const u8, nLen: u32, lpWritten: *u32, lpOvl: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObj: PipeHandle) callconv(.winapi) i32;
        extern "kernel32" fn GetProcessId(hProc: PipeHandle) callconv(.winapi) u32;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn TerminateProcess(hProc: PipeHandle, uExitCode: u32) callconv(.winapi) i32;
        extern "kernel32" fn DuplicateHandle(sP: PipeHandle, sH: PipeHandle, tP: PipeHandle, tH: *PipeHandle, acc: u32, inh: i32, opt: u32) callconv(.winapi) i32;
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
        kill_handle: if (is_windows) ?PipeHandle else void = if (is_windows) null else {},
        posix_pid: if (has_posix_pid) ?std.posix.pid_t else void = if (has_posix_pid) null else {},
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
            } else if (comptime has_posix_pid and std.posix.SIG != void) if (self.posix_pid) |pid| {
                inline for (sig_rows) |r| if (eq(u8, sig_name, r[0])) return std.posix.kill(pid, r[2]) catch {};
                std.posix.kill(pid, .TERM) catch {};
            };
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
                } else if (comptime has_posix_pid and std.posix.SIG != void) if (term == .signal) {
                    self.signal_code = "SIGTERM";
                    inline for (sig_rows) |r| {
                        if (term.signal == r[2]) self.signal_code = r[0];
                    }
                };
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
    pub fn writeFrame(h: PipeHandle, prefix: []const u8, payload: []const u8, has_handle: bool) bool {
        var hdr: [4]u8 = undefined;
        const total: u32 = @intCast(prefix.len + payload.len);
        std.mem.writeInt(u32, &hdr, if (has_handle) (total | 0x8000_0000) else total, .little);
        for ([3][]const u8{ &hdr, prefix, payload }) |part| {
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
    pub fn makeCodeErr(code: []const u8, msg: []const u8) V {
        const err_v = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code) });
        err_v.asCol().is_error = true;
        return err_v;
    }
    fn emitProcessEv(ev_name: []const u8, ev_args: []const V) void {
        _ = if (comptime feat.events) ProcessEvents.emitSlice(ev_name, ev_args) else .{ ev_name, ev_args };
    }
    pub fn finishSend(ok: bool, f: *StateFlags, cb: ?V) V {
        if (!ok) {
            f.connected = false;
            const fn_v = cb orelse return RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Channel closed");
            const err_v = makeCodeErr("ERR_IPC_CHANNEL_CLOSED", "Channel closed");
            defer err_v.drop();
            RtHelpers.scheduleCallback(fn_v, err_v);
            return boolean(false);
        }
        if (cb) |fn_v| RtHelpers.scheduleCallback(fn_v, V.nil);
        return boolean(true);
    }
    fn sendViaPipe(args: []const V, f: *StateFlags, pipe: *IpcPipe, target_pid: u32, target_proc: if (is_windows) ?PipeHandle else void) V {
        if (!f.connected) return RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Channel closed");
        if (args.len == 0 or args[0].isUndef()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"message\" argument must be specified");
        const opts = NodeCpHandle.parseSendArgs(args[1..]) orelse return .undef;
        if (comptime !feat.json) fail("child_process IPC requires JSON runtime");
        const json_v = JsonBuiltin.stringify(&.{args[0].read()});
        defer json_v.drop();
        if (pending != null) return .undef;
        if (!json_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"message\" argument cannot be serialized");
        if (opts.handle != null) return NodeCpHandle.sendHandle(pipe, f, json_v.asStr().bytes, opts, target_pid, target_proc);
        if (json_v.asStr().bytes.len > max_frame_len) return Flow.throwError("RangeError", "IPC message exceeds maximum frame size");
        pipe.w_mtx.lockUncancelable(global_io);
        const ok = if (pipe.out_h) |h| writeFrame(h, &.{}, json_v.asStr().bytes, false) else false;
        pipe.w_mtx.unlock(global_io);
        return finishSend(ok, f, opts.cb);
    }
    fn ChildOp(comptime act: ChildAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const st: *ForkState = blk: {
                    if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) if (frame.receiver.asCol().lookup("\x00tag")) |t| if (t.*.isStr() and eq(u8, t.asStr().bytes, "ForkChildProcess")) if (frame.receiver.asCol().lookup("\x00id")) |sl| if (sl.*.isNum()) {
                        for (children.items) |it| if (it.id == @as(u64, @intFromFloat(sl.asNum()))) break :blk it;
                    };
                    return Flow.throwError("TypeError", "Illegal invocation");
                };
                switch (comptime act) {
                    .connected => return boolean(st.f.connected),
                    .killed => return boolean(st.f.killed),
                    .exit_code => return if (st.exit_code) |c| num(@floatFromInt(c)) else .nil,
                    .signal_code => return if (st.signal_code) |s| str(s) else .nil,
                    .on, .once, .off => return NetEventList.applyMethod(@tagName(act), frame.receiver, frame.args, &cp_ev_names, &st.listeners),
                    .ref, .unref => {
                        st.f.referenced = (act == .ref);
                        return frame.receiver.read();
                    },
                    .disconnect => if (st.f.connected) {
                        st.f.connected = false;
                        if (st.core) |c| c.pipe.closeOut();
                        if (!st.f.disc_emitted) st.f.pending_disc = true;
                    },
                    .kill => {
                        if (!st.f.active) return boolean(false);
                        st.f.killed = true;
                        const a0 = Builtins.arg(frame.args, 0);
                        var sn: []const u8 = "SIGTERM";
                        inline for (sig_rows) |r| {
                            if ((a0.isStr() and eq(u8, a0.asStr().bytes, r[0])) or (a0.isNum() and a0.asNum() == r[1])) sn = r[0];
                        }
                        if (st.core) |c| c.terminate(sn);
                        return boolean(true);
                    },
                    .send => return if (st.core) |c| sendViaPipe(frame.args, &st.f, &c.pipe, if (st.pid > 0) @intCast(st.pid) else 0, if (comptime is_windows) c.kill_handle else {}) else RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Channel closed"),
                    .remove_all => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isUndef() or a0.isNil()) NetEventList.clearAll(&st.listeners) else if (a0.isStr()) for (cp_ev_names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) st.listeners[i].clear();
                        return frame.receiver.read();
                    },
                    .listener_count => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isStr()) for (cp_ev_names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) return num(@floatFromInt(st.listeners[i].items.items.len));
                        return num(0);
                    },
                }
                return .undef;
            }
        }.call;
    }
    fn makeChildObj(id: u64, pid: i64) V {
        return Collection.make(false, &.{
            str("\x00tag"),       str("ForkChildProcess"),                        str("\x00id"),         num(@floatFromInt(id)),                    str("pid"),              num(@floatFromInt(pid)),                     str("stdin"),       .nil,                                 str("stdout"),     .nil,                                       str("stderr"),         .nil,                                 str("\x00g:connected"),    meth(ChildOp(.connected), 0, 0x464b_0001),
            str("\x00g:killed"),  meth(ChildOp(.killed), 0, 0x464b_0002),         str("\x00g:exitCode"), meth(ChildOp(.exit_code), 0, 0x464b_0003), str("\x00g:signalCode"), meth(ChildOp(.signal_code), 0, 0x464b_0004), str("send"),        meth(ChildOp(.send), 2, 0x464b_0005), str("disconnect"), meth(ChildOp(.disconnect), 0, 0x464b_0006), str("kill"),           meth(ChildOp(.kill), 1, 0x464b_0007), str("ref"),                meth(ChildOp(.ref), 0, 0x464b_0008),
            str("unref"),         meth(ChildOp(.unref), 0, 0x464b_0009),          str("on"),             meth(ChildOp(.on), 2, 0x464b_000a),        str("once"),             meth(ChildOp(.once), 2, 0x464b_000b),        str("addListener"), meth(ChildOp(.on), 2, 0x464b_000c),   str("off"),        meth(ChildOp(.off), 2, 0x464b_000d),        str("removeListener"), meth(ChildOp(.off), 2, 0x464b_000e),  str("removeAllListeners"), meth(ChildOp(.remove_all), 1, 0x464b_000f),
            str("listenerCount"), meth(ChildOp(.listener_count), 1, 0x464b_0010),
        });
    }
    fn appendStrArr(spec: *ForkSpec, arr: *Collection) void {
        var buf: [64]u8 = undefined;
        for (arr.items) |item| if (item.isStr()) spec.argv.append(allocator, item.asStr().bytes) catch @panic("out of memory") else {
            const dup = allocator.dupe(u8, Builtins.asText(item, &buf)) catch @panic("out of memory");
            spec.owned.append(allocator, dup) catch @panic("out of memory");
            spec.argv.append(allocator, dup) catch @panic("out of memory");
        };
    }
    fn optVal(opts: *Collection, k: []const u8) ?V {
        const s = opts.lookup(k) orelse return null;
        return if (s.*.isUndef() or s.*.isNil()) null else s.*;
    }
    fn parseForkArgs(spec: *ForkSpec, args: []const V) bool {
        const a0 = Builtins.arg(args, 0);
        if (!a0.isStr()) return badType("The \"modulePath\" argument must be of type string");
        const a1 = Builtins.arg(args, 1);
        const a1_arr = a1.isCol() and a1.asCol().kind == .array;
        const a1_obj = a1.isCol() and a1.asCol().kind == .object;
        if (!a1_arr and !a1_obj and !a1.isUndef() and !a1.isNil()) return badType("The \"args\" argument must be an array");
        const opts_v = if (a1_obj) a1 else Builtins.arg(args, 2);
        var exec_path: ?[]const u8 = null;
        var cwd_path: ?[]const u8 = null;
        var exec_argv_col: ?*Collection = null;
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) return badType("The \"options\" argument must be of type object");
            const opts = opts_v.asCol();
            inline for (.{ .{ "cwd", &cwd_path }, .{ "execPath", &exec_path } }) |p| if (optVal(opts, p[0])) |v| {
                if (!v.isStr()) return badType("Expected string option");
                if (v.asStr().bytes.len > 0) p[1].* = v.asStr().bytes;
            };
            if (cwd_path) |p| spec.cwd = .{ .path = p };
            if (optVal(opts, "execArgv")) |v| {
                if (!v.isCol() or v.asCol().kind != .array) return badType("The \"options.execArgv\" property must be an array");
                exec_argv_col = v.asCol();
            }
            if (optVal(opts, "silent")) |v| spec.silent = v.truthy();
            if (optVal(opts, "env")) |v| {
                if (!v.isCol() or v.asCol().kind != .object) return badType("The \"options.env\" property must be an object");
                spec.custom_env = std.process.Environ.Map.init(allocator);
                const ec = v.asCol();
                var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
                const pairs: []const V = if (ec.isDense()) blk: {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(ec.shape_id, kbuf[0..ec.items.len]);
                    for (0..n) |j| {
                        pbuf[j * 2] = kbuf[j];
                        pbuf[j * 2 + 1] = ec.items[j];
                    }
                    break :blk pbuf[0 .. n * 2];
                } else ec.items;
                const order = Objects.ownIndices(pairs);
                defer allocator.free(order);
                var buf: [64]u8 = undefined;
                for (order) |pos| if (!pairs[pos + 1].isUndef() and !pairs[pos + 1].isCol() and !pairs[pos + 1].isCall() and std.process.Environ.Map.validateKeyForPut(pairs[pos].asStr().bytes)) spec.custom_env.?.put(pairs[pos].asStr().bytes, Builtins.asText(pairs[pos + 1], &buf)) catch @panic("out of memory");
            }
        }
        const mod_path = a0.asStr().bytes;
        if (exec_path) |ep| {
            spec.argv.append(allocator, ep) catch @panic("out of memory");
            if (exec_argv_col) |ea| appendStrArr(spec, ea);
        }
        var is_self = exec_path == null and ((argv.len > 0 and eq(u8, mod_path, argv[0])) or (argv.len > 1 and eq(u8, mod_path, argv[1])));
        if (exec_path == null) {
            inline for (.{ ".ts", ".mts", ".js", ".mjs" }) |ext| {
                if (std.ascii.endsWithIgnoreCase(mod_path, ext)) is_self = true;
            }
        }
        spec.argv.append(allocator, if (is_self and argv.len > 0) argv[0] else mod_path) catch @panic("out of memory");
        if (a1_arr) appendStrArr(spec, a1.asCol());
        return true;
    }
    pub fn fork(args: []const V) V {
        if (!use_arc) fail("child_process.fork requires ARC");
        defer Builtins.release(args);
        var spec: ForkSpec = .{};
        defer {
            spec.argv.deinit(allocator);
            for (spec.owned.items) |s| allocator.free(s);
            spec.owned.deinit(allocator);
            if (spec.custom_env) |*m| m.deinit();
        }
        if (!parseForkArgs(&spec, args)) return .undef;
        const p2c = createPipePair(true) orelse return Flow.throwError("Error", "Failed to create IPC pipe");
        const c2p = createPipePair(false) orelse {
            inline for (p2c) |h| closePipe(h);
            return Flow.throwError("Error", "Failed to create IPC pipe");
        };
        var env_map = if (spec.custom_env) |m| m else ProcessBuiltin.envMap().clone(allocator) catch @panic("out of memory");
        spec.custom_env = null;
        defer env_map.deinit();
        var bufs: [2][32]u8 = undefined;
        inline for (.{ .{ "JEX_IPC_IN", p2c[0], 0 }, .{ "JEX_IPC_OUT", c2p[1], 1 } }) |p| env_map.put(p[0], std.fmt.bufPrint(&bufs[p[2]], "{d}", .{if (comptime is_windows) @intFromPtr(p[1]) else p[1]}) catch unreachable) catch @panic("out of memory");
        if (comptime is_windows) {
            var ppid_buf: [32]u8 = undefined;
            env_map.put("JEX_IPC_PPID", std.fmt.bufPrint(&ppid_buf, "{d}", .{WinApi.GetCurrentProcessId()}) catch unreachable) catch @panic("out of memory");
        }
        const stdio: std.process.SpawnOptions.StdIo = if (spec.silent) .ignore else .inherit;
        const core = work_alloc.create(ParentCore) catch @panic("out of memory");
        core.* = .{};
        const st = allocator.create(ForkState) catch @panic("out of memory");
        st.* = .{ .id = next_id, .core = core };
        next_id += 1;
        const spawned = std.process.spawn(global_io, .{ .argv = spec.argv.items, .cwd = spec.cwd, .environ_map = &env_map, .stdin = stdio, .stdout = stdio, .stderr = stdio, .create_no_window = true });
        inline for (.{ p2c[0], c2p[1] }) |h| closePipe(h);
        if (spawned) |ch| {
            st.pid = if (comptime is_windows) @intCast(WinApi.GetProcessId(ch.id.?)) else if (comptime has_posix_pid) @intCast(ch.id.?) else 0;
            st.f.connected = true;
            core.pipe = .{ .in_h = c2p[0], .out_h = p2c[1] };
            core.child = ch;
            if (comptime is_windows) {
                var dup: PipeHandle = undefined;
                if (WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), ch.id.?, std.os.windows.GetCurrentProcess(), &dup, 0, 0, 2) != 0) core.kill_handle = dup;
            } else if (comptime has_posix_pid) core.posix_pid = ch.id.?;
            core.pipe.thread = std.Thread.spawn(.{}, ParentCore.workerMain, .{core}) catch @panic("thread spawn failed");
        } else |err| {
            inline for (.{ p2c[1], c2p[0] }) |h| closePipe(h);
            core.spawn_err_code = if (err == error.FileNotFound or err == error.NotDir or err == error.InvalidName) "ENOENT" else if (err == error.AccessDenied or err == error.PermissionDenied or err == error.InvalidExe or err == error.IsDir) "EACCES" else if (err == error.SystemResources or err == error.OutOfMemory) "ENOMEM" else if (err == error.ProcessFdQuotaExceeded or err == error.SystemFdQuotaExceeded) "EMFILE" else if (err == error.SymLinkLoop) "ELOOP" else "EINVAL";
            core.spawn_err_msg = std.fmt.allocPrint(work_alloc, "spawn {s} {s}", .{ spec.argv.items[0], core.spawn_err_code.? }) catch @panic("out of memory");
            core.done.store(true, .release);
        }
        children.append(allocator, st) catch @panic("out of memory");
        return makeChildObj(st.id, st.pid);
    }
    pub fn processHasChannel() bool {
        if (child_f.checked) return child_f.has_channel;
        return parseHandle(ProcessBuiltin.envMap().get("JEX_IPC_IN") orelse return false) != null and parseHandle(ProcessBuiltin.envMap().get("JEX_IPC_OUT") orelse return false) != null;
    }
    pub fn ensureChildIpc() void {
        if (child_f.checked) return;
        child_f.checked = true;
        const in_h = parseHandle(ProcessBuiltin.envMap().get("JEX_IPC_IN") orelse return) orelse return;
        const out_h = parseHandle(ProcessBuiltin.envMap().get("JEX_IPC_OUT") orelse return) orelse return;
        if (!use_arc) fail("process IPC requires ARC");
        child_f = .{ .checked = true, .has_channel = true, .connected = true };
        child_pipe = .{ .in_h = in_h, .out_h = out_h };
        inline for (.{ in_h, out_h }) |h| clearInherit(h);
        _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_IN");
        _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_OUT");
        if (ProcessBuiltin.envMap().get("JEX_IPC_PPID")) |raw_ppid| {
            child_ppid = std.fmt.parseInt(u32, raw_ppid, 10) catch 0;
            _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_PPID");
        }
        child_pipe.thread = std.Thread.spawn(.{}, IpcPipe.readLoop, .{ &child_pipe, false }) catch @panic("thread spawn failed");
    }
    pub fn processConnected(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        return if (child_f.has_channel) boolean(child_f.connected) else .undef;
    }
    pub fn processSend(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        return if (!child_f.has_channel) RtHelpers.throwCodeError("TypeError", "ERR_IPC_CHANNEL_CLOSED", "process.send is not a function") else sendViaPipe(args, &child_f, &child_pipe, child_ppid, if (comptime is_windows) null else {});
    }
    pub fn processDisconnect(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        if (child_f.has_channel and child_f.connected) {
            child_f.connected = false;
            child_pipe.stopAll(false);
            if (!child_f.disc_emitted) child_f.pending_disc = true;
        }
        return .undef;
    }
    fn flushDisconnect(f: *StateFlags, parent_opt: ?*ForkState) bool {
        if (pending != null or !f.pending_disc or f.disc_emitted) return false;
        f.pending_disc = false;
        f.disc_emitted = true;
        f.connected = false;
        if (parent_opt) |st| st.listeners[1].emit(&.{}) else emitProcessEv("disconnect", &.{});
        return true;
    }
    fn emitMsg(parent_opt: ?*ForkState, ev_args: []const V) void {
        if (parent_opt) |st| st.listeners[0].emit(ev_args) else emitProcessEv("message", ev_args);
    }
    fn drainPipeEvs(pipe: *IpcPipe, f: *StateFlags, parent_opt: ?*ForkState) bool {
        pipe.ev_mtx.lockUncancelable(global_io);
        var batch = pipe.evs;
        pipe.evs = .empty;
        pipe.ready.store(false, .release);
        pipe.ev_mtx.unlock(global_io);
        defer batch.deinit(work_alloc);
        for (batch.items) |ev| {
            defer RtHelpers.freeBytes(work_alloc, ev.data);
            if (pending != null) {
                if (ev.has_handle) NodeCpHandle.discardRawHandle(ev.data);
                continue;
            }
            if (ev.kind == .message) {
                if (comptime !feat.json) fail("child_process IPC requires JSON runtime");
                if (ev.has_handle) {
                    if (NodeCpHandle.decodeAndAdopt(ev.data)) |ad| {
                        defer ad.msg.drop();
                        defer ad.handle.drop();
                        if (pending == null) emitMsg(parent_opt, &.{ ad.msg, ad.handle });
                        NodeCpHandle.startAdopted(ad.handle);
                    }
                } else {
                    const msg_v = JsonBuiltin.parse(&.{RtHelpers.makeStr(ev.data)});
                    defer msg_v.drop();
                    if (pending == null) emitMsg(parent_opt, &.{msg_v});
                }
            } else {
                f.connected = false;
                if (parent_opt == null) child_pipe.stopAll(false);
                if (!f.disc_emitted) f.pending_disc = true;
            }
        }
        return batch.items.len > 0;
    }
    fn finishParentChild(st: *ForkState, core: *ParentCore) void {
        core.pipe.stopAll(false);
        _ = drainPipeEvs(&core.pipe, &st.f, st);
        defer {
            st.f.active = false;
            NetEventList.clearAll(&st.listeners);
            core.destroy(false);
            st.core = null;
        }
        if (core.spawn_err_code) |code| {
            if (pending != null) return;
            const err_v = makeCodeErr(code, core.spawn_err_msg);
            if (st.listeners[4].items.items.len == 0) pending = err_v else {
                defer err_v.drop();
                st.listeners[4].emit(&.{err_v});
            }
            return;
        }
        st.f.pending_disc = true;
        _ = flushDisconnect(&st.f, st);
        const win_killed = (comptime is_windows) and core.killed_by_us.load(.acquire);
        st.exit_code = if (win_killed) null else core.exit_code;
        st.signal_code = if (win_killed) core.kill_sig else core.signal_code;
        const ev_args = [2]V{ if (st.exit_code) |c| num(@floatFromInt(c)) else .nil, if (st.signal_code) |s| str(s) else .nil };
        inline for (.{ 2, 3 }) |idx| if (pending == null) st.listeners[idx].emit(&ev_args);
    }
    pub fn pump() bool {
        var did = false;
        var i: usize = 0;
        while (i < children.items.len) : (i += 1) {
            const st = children.items[i];
            if (pending == null and st.f.active) if (st.core) |core| {
                if (core.pipe.ready.load(.acquire) and drainPipeEvs(&core.pipe, &st.f, st)) did = true;
                if (flushDisconnect(&st.f, st)) did = true;
                if (core.done.load(.acquire)) {
                    finishParentChild(st, core);
                    did = true;
                }
            };
        }
        if (pending == null and child_pipe.ready.load(.acquire) and drainPipeEvs(&child_pipe, &child_f, null)) did = true;
        return flushDisconnect(&child_f, null) or did;
    }
    pub fn hasPending() bool {
        for (children.items) |st| if (st.f.active and st.f.referenced) return true;
        if (child_f.pending_disc or child_pipe.ready.load(.acquire)) return true;
        if (child_f.connected) if (comptime feat.events) for (ProcessEvents.list.items) |item| if (eq(u8, item.event, "message")) return true;
        return false;
    }
    pub fn cleanup() void {
        for (children.items) |st| {
            if (st.core) |c| c.destroy(true);
            NetEventList.clearAll(&st.listeners);
            allocator.destroy(st);
        }
        children.deinit(allocator);
        children = .empty;
        next_id = 1;
        child_f = .{};
        child_ppid = 0;
        child_pipe.stopAll(true);
        child_pipe = .{};
    }
};
