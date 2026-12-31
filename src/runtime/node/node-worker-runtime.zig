// Native worker_threads lifecycle, Worker API, polling, and cleanup (WorkerRuntime).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const entry = _zls.entry;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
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
const WorkerBuiltin = _zls.WorkerBuiltin;
const WorkerPortBridge = _zls.WorkerPortBridge;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const WorkerRuntime = struct {
    const eq = WorkerBuiltin.eq;
    const work_alloc = WorkerBuiltin.work_alloc;
    const is_windows = WorkerBuiltin.is_windows;
    const has_posix_pid = WorkerBuiltin.has_posix_pid;
    const max_frame_len = WorkerBuiltin.max_frame_len;
    const PipeHandle = WorkerBuiltin.PipeHandle;
    const ev_names = WorkerBuiltin.ev_names;
    const FrameKind = WorkerBuiltin.FrameKind;
    const RawFrame = WorkerBuiltin.RawFrame;
    const WorkerAct = WorkerBuiltin.WorkerAct;
    const PortBridge = WorkerBuiltin.PortBridge;
    const WorkerState = WorkerBuiltin.WorkerState;
    const WorkerLocals = WorkerBuiltin.WorkerLocals;
    const WorkerPipe = WorkerBuiltin.WorkerPipe;
    const ParentCore = WorkerBuiltin.ParentCore;
    const wakeLoop = WorkerBuiltin.wakeLoop;
    const meth = WorkerBuiltin.meth;
    const closePipe = WorkerBuiltin.closePipe;
    const closeOpt = WorkerBuiltin.closeOpt;
    const clearInherit = WorkerBuiltin.clearInherit;
    const createPipePair = WorkerBuiltin.createPipePair;
    const parseHandle = WorkerBuiltin.parseHandle;
    const writeRawFrame = WorkerBuiltin.writeRawFrame;
    const readExact = WorkerBuiltin.readExact;
    const allocPortId = WorkerBuiltin.allocPortId;

    fn WorkerOp(comptime act: WorkerAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const st: *WorkerState = blk: {
                    if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) if (frame.receiver.asCol().lookup("\x00tag")) |t| if (t.*.isStr() and eq(u8, t.asStr().bytes, "Worker")) if (frame.receiver.asCol().lookup("\x00id")) |sl| if (sl.*.isNum()) {
                        for (WorkerBuiltin.workers.items) |it| {
                            if (it.id == @as(u64, @intFromFloat(sl.asNum()))) break :blk it;
                        }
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
                        if (a0.isStr()) {
                            for (ev_names, 0..) |nm, i| {
                                if (eq(u8, a0.asStr().bytes, nm)) return Builtins.size(st.listeners[i].items.items.len);
                            }
                        }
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
        if (v.asCol().lookup("\x00tag")) |t| {
            return t.*.isStr() and eq(u8, t.asStr().bytes, "Worker");
        }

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
        if (!NodeWorkerWire.encodeMessage(spec.worker_data, spec.transfer_list, &wd_buf, &tx_ports)) {
            return .undef;
        }
        const p2w = createPipePair(true) orelse return Flow.throwError("Error", "Failed to create worker pipe");

        const w2p = createPipePair(false) orelse {
            inline for (p2w) |h| closePipe(h);
            return Flow.throwError("Error", "Failed to create worker pipe");
        };
        var env_map = if (spec.custom_env) |m| m else ProcessBuiltin.envMap().clone(allocator) catch @panic("out of memory");
        spec.custom_env = null;
        defer env_map.deinit();
        const tid = WorkerBuiltin.wl.next_tid;
        WorkerBuiltin.wl.next_tid += 1;
        WorkerArgs.putWorkerEnv(&env_map, if (comptime is_windows) @intFromPtr(p2w[0]) else @intCast(p2w[0]), if (comptime is_windows) @intFromPtr(w2p[1]) else @intCast(w2p[1]), tid, &spec);

        const core = work_alloc.create(ParentCore) catch @panic("out of memory");
        core.* = .{};
        const st = allocator.create(WorkerState) catch @panic("out of memory");
        st.* = .{ .id = WorkerBuiltin.wl.next_id, .tid = tid, .core = core };
        WorkerBuiltin.wl.next_id += 1;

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
        const spawned = std.process.spawn(global_io, .{
            .argv = spec.argv.items,
            .environ_map = &env_map,
            .stdin = .ignore,
            .stdout = if (spec.cap_stdout) .pipe else .inherit,
            .stderr = if (spec.cap_stderr) .pipe else .inherit,
            .create_no_window = true,
        });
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
                if (WorkerBuiltin.WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), ch.id.?, std.os.windows.GetCurrentProcess(), &dup, 0, 0, 2) != 0) {
                    core.kill_handle = dup;
                }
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
        WorkerBuiltin.workers.append(allocator, st) catch @panic("out of memory");

        const lim = spec.limits_v;
        spec.limits_v = .undef;
        return makeWorkerObj(st, lim);
    }

    fn initWorkerSide() void {
        if (WorkerBuiltin.wl.inited) return;
        WorkerBuiltin.wl.inited = true;
        const in_h = parseHandle(ProcessBuiltin.envMap().get("JEX_WORKER_IN") orelse return) orelse return;

        const out_h = parseHandle(ProcessBuiltin.envMap().get("JEX_WORKER_OUT") orelse return) orelse return;
        const tid = std.fmt.parseInt(u64, ProcessBuiltin.envMap().get("JEX_WORKER_TID") orelse "1", 10) catch 1;
        inline for (.{ in_h, out_h }) |h| clearInherit(h);
        inline for (.{
            "JEX_WORKER_IN",
            "JEX_WORKER_OUT",
            "JEX_WORKER_TID",
            "JEX_WORKER_NAME",
            "JEX_WORKER_ENTRY",
        }) |k| _ = ProcessBuiltin.envMap().orderedRemove(k);

        if (!use_arc) fail("worker_threads.Worker requires ARC");
        WorkerBuiltin.wl.is_main = false;
        WorkerBuiltin.wl.cur_tid = tid;
        WorkerBuiltin.wl.next_tid = tid * 1000 + 1;
        WorkerBuiltin.wl.next_port_id = 2;
        WorkerBuiltin.worker_pipe = .{ .in_h = in_h, .out_h = out_h };
        WorkerBuiltin.wl.parent_port = WorkerPortBridge.createBridgePort(&WorkerBuiltin.worker_bridges, &WorkerBuiltin.worker_pipe, 0);
        var hdr: [9]u8 = undefined;

        if (readExact(in_h, &hdr, &WorkerBuiltin.worker_pipe.stopping) and hdr[0] == @intFromEnum(FrameKind.bootstrap)) {
            const n = std.mem.readInt(u32, hdr[5..9], .little);
            if (n <= max_frame_len) {
                const buf = allocator.alloc(u8, n) catch @panic("out of memory");
                defer allocator.free(buf);
                if (readExact(in_h, buf, &WorkerBuiltin.worker_pipe.stopping)) {
                    WorkerArgs.decodeBootstrapBuf(buf, &WorkerBuiltin.worker_bridges, &WorkerBuiltin.worker_pipe, &WorkerBuiltin.wl.worker_data, &WorkerBuiltin.wl.limits, &WorkerBuiltin.wl.name, &WorkerBuiltin.wl.entry);
                }
            }
        }
        _ = WorkerBuiltin.worker_pipe.writeFrame(.ready, 0, &.{});
        WorkerBuiltin.worker_pipe.thread = std.Thread.spawn(.{}, WorkerPipe.readLoop, .{ &WorkerBuiltin.worker_pipe, false }) catch @panic("thread spawn failed");
    }

    fn isMainThread() bool {
        initWorkerSide();
        return WorkerBuiltin.wl.is_main;
    }

    fn threadId() u64 {
        initWorkerSide();
        return WorkerBuiltin.wl.cur_tid;
    }

    fn onUncaughtError(err: V) void {
        if (WorkerBuiltin.wl.is_main or WorkerBuiltin.wl.error_sent) return;
        WorkerBuiltin.wl.error_sent = true;
        const saved = pending;
        pending = null;
        defer pending = saved;
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        WorkerArgs.encodeError(err, &buf);
        _ = WorkerBuiltin.worker_pipe.writeFrame(.err, 0, buf.items);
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
                if (comptime feat.streams) {
                    if (pending == null) {
                        if (col_opt) |col| {
                            if (!col.data.node_stream.?.push_eof and !col.data.node_stream.?.destroyed) {
                                const bv = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
                                defer bv.drop();
                                NodeStream.pushInternal(col, bv, .undef).drop();
                            }
                        }
                    }
                }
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
                    WorkerBuiltin.wl.eof = true;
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
        for (WorkerBuiltin.workers.items) |st| {
            if (pending == null and st.active) {
                if (st.core) |core| {
                    if (drainStdio(st, core)) did = true;
                    if (core.pipe.ready.load(.acquire) and drainFrames(&st.bridges, &core.pipe, st)) {
                        did = true;
                    }
                    if (pending == null and core.done.load(.acquire)) {
                        finishWorker(st, core);
                        did = true;
                    }
                }
            }
        }
        if (!WorkerBuiltin.wl.is_main and pending == null and WorkerBuiltin.worker_pipe.ready.load(.acquire) and drainFrames(&WorkerBuiltin.worker_bridges, &WorkerBuiltin.worker_pipe, null)) {
            did = true;
        }
        return did;
    }

    fn hasActive() bool {
        for (WorkerBuiltin.workers.items) |st| {
            if (st.active and (st.referenced or WorkerPortBridge.hasActiveBridge(&st.bridges))) {
                return true;
            }
        }
        return !WorkerBuiltin.wl.is_main and (WorkerBuiltin.worker_pipe.ready.load(.acquire) or (!WorkerBuiltin.wl.eof and WorkerPortBridge.hasActiveBridge(&WorkerBuiltin.worker_bridges)));
    }

    fn cleanup() void {
        if (!WorkerBuiltin.wl.is_main and pending != null and !WorkerBuiltin.wl.error_sent) onUncaughtError(pending.?);
        for (WorkerBuiltin.workers.items) |st| {
            WorkerPortBridge.destroyBridges(&st.bridges);
            if (st.core) |c| c.destroy(true);
            NetEventList.clearAll(&st.listeners);
            for (st.term_promises.items) |p| p.drop();
            st.term_promises.deinit(allocator);
            if (st.stdout_col) |c| c.drop();
            if (st.stderr_col) |c| c.drop();
            allocator.destroy(st);
        }
        WorkerBuiltin.workers.deinit(allocator);
        WorkerBuiltin.workers = .empty;
        WorkerPortBridge.destroyBridges(&WorkerBuiltin.worker_bridges);
        WorkerBuiltin.worker_pipe.stopAll(true);
        WorkerBuiltin.worker_pipe = .{};
        if (WorkerBuiltin.wl.parent_port) |c| c.drop();
        WorkerBuiltin.wl.worker_data.drop();
        WorkerBuiltin.wl.limits.drop();
        RtHelpers.freeBytes(allocator, WorkerBuiltin.wl.name);
        RtHelpers.freeBytes(allocator, WorkerBuiltin.wl.entry);
        const was_main = WorkerBuiltin.wl.is_main;
        WorkerBuiltin.wl = .{ .inited = true, .is_main = was_main };
    }
};
// @jex-rt:end
