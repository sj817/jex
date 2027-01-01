// Worker stdio/frame draining, polling, and cleanup helpers for node:worker_threads.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const entry = _zls.entry;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NetEventList = _zls.NetEventList;
const NodeStream = _zls.NodeStream;
const NodeWorkerWire = _zls.NodeWorkerWire;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const WorkerBuiltin = _zls.WorkerBuiltin;
const WorkerPortBridge = _zls.WorkerPortBridge;
const num = _zls.num;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const WorkerPoll = struct {
    const WorkerState = WorkerBuiltin.WorkerState;
    const ParentCore = WorkerBuiltin.ParentCore;
    const PortBridge = WorkerPortBridge.PortBridge;
    const WorkerPipe = WorkerBuiltin.WorkerPipe;
    const onUncaughtError = WorkerBuiltin.onUncaughtError;
    const work_alloc = WorkerBuiltin.work_alloc;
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
                                const bv = BufferBuiltin.makeFromRaw(
                                    allocator.dupe(u8, raw) catch @panic("out of memory"),
                                    true,
                                );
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
        if (comptime feat.streams) {
            inline for (.{ &st.stdout_col, &st.stderr_col }) |slot| {
                if (slot.*) |col| {
                    if (pending == null) NodeStream.pushInternal(col, .nil, .undef).drop();
                    col.drop();
                    slot.* = null;
                }
            }
        }
        const spawn_err = core.spawn_err_msg.len > 0;
        st.exit_code =
            if (spawn_err or core.killed_by_us.load(.acquire))
                1
            else
                (core.exit_code orelse 1);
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
        if (!WorkerBuiltin.wl.is_main and
            pending == null and
            WorkerBuiltin.worker_pipe.ready.load(.acquire) and
            drainFrames(&WorkerBuiltin.worker_bridges, &WorkerBuiltin.worker_pipe, null))
        {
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
        return !WorkerBuiltin.wl.is_main and
            (WorkerBuiltin.worker_pipe.ready.load(.acquire) or
                (!WorkerBuiltin.wl.eof and
                    WorkerPortBridge.hasActiveBridge(&WorkerBuiltin.worker_bridges)));
    }

    fn cleanup() void {
        if (!WorkerBuiltin.wl.is_main and pending != null and !WorkerBuiltin.wl.error_sent) {
            onUncaughtError(pending.?);
        }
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
