// Native node:child_process IPC child channel and event pump (NodeCpIpcPump).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const JsonBuiltin = _zls.JsonBuiltin;
const NetEventList = _zls.NetEventList;
const NodeCpHandle = _zls.NodeCpHandle;
const NodeCpIpc = _zls.NodeCpIpc;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCpIpcPump = struct {
    const eq = std.mem.eql;
    const is_windows = NodeCpIpc.is_windows;
    const work_alloc = NodeCpIpc.work_alloc;
    const ParentCore = NodeCpIpc.ParentCore;
    const ForkState = NodeCpIpc.ForkState;
    const IpcPipe = NodeCpIpc.IpcPipe;
    const StateFlags = NodeCpIpc.StateFlags;
    const clearInherit = NodeCpIpc.clearInherit;
    const emitProcessEv = NodeCpIpc.emitProcessEv;
    const makeCodeErr = NodeCpIpc.makeCodeErr;
    const parseHandle = NodeCpIpc.parseHandle;
    const sendViaPipe = NodeCpIpc.sendViaPipe;

    pub fn processHasChannel() bool {
        if (NodeCpIpc.child_f.checked) return NodeCpIpc.child_f.has_channel;
        const in_raw = ProcessBuiltin.envMap().get("JEX_IPC_IN") orelse return false;
        const out_raw = ProcessBuiltin.envMap().get("JEX_IPC_OUT") orelse return false;
        return parseHandle(in_raw) != null and parseHandle(out_raw) != null;
    }

    pub fn ensureChildIpc() void {
        if (NodeCpIpc.child_f.checked) return;
        NodeCpIpc.child_f.checked = true;
        const in_raw = ProcessBuiltin.envMap().get("JEX_IPC_IN") orelse return;
        const in_h = parseHandle(in_raw) orelse return;
        const out_raw = ProcessBuiltin.envMap().get("JEX_IPC_OUT") orelse return;
        const out_h = parseHandle(out_raw) orelse return;
        if (!use_arc) fail("process IPC requires ARC");
        NodeCpIpc.child_f = .{ .checked = true, .has_channel = true, .connected = true };
        NodeCpIpc.child_pipe = .{ .in_h = in_h, .out_h = out_h };
        inline for (.{ in_h, out_h }) |h| clearInherit(h);
        _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_IN");
        _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_OUT");
        if (ProcessBuiltin.envMap().get("JEX_IPC_PPID")) |raw_ppid| {
            NodeCpIpc.child_ppid = std.fmt.parseInt(u32, raw_ppid, 10) catch 0;
            _ = ProcessBuiltin.envMap().orderedRemove("JEX_IPC_PPID");
        }
        NodeCpIpc.child_pipe.thread = std.Thread.spawn(
            .{},
            IpcPipe.readLoop,
            .{ &NodeCpIpc.child_pipe, false },
        ) catch @panic("thread spawn failed");
    }

    pub fn processConnected(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        if (NodeCpIpc.child_f.has_channel) return boolean(NodeCpIpc.child_f.connected);
        return .undef;
    }

    pub fn processSend(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        if (!NodeCpIpc.child_f.has_channel) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_IPC_CHANNEL_CLOSED",
                "process.send is not a function",
            );
        }

        const th = if (comptime is_windows) null else {};
        return sendViaPipe(args, &NodeCpIpc.child_f, &NodeCpIpc.child_pipe, NodeCpIpc.child_ppid, th);
    }

    pub fn processDisconnect(args: []const V) V {
        defer Builtins.release(args);
        ensureChildIpc();
        if (NodeCpIpc.child_f.has_channel and NodeCpIpc.child_f.connected) {
            NodeCpIpc.child_f.connected = false;
            NodeCpIpc.child_pipe.stopAll(false);
            if (!NodeCpIpc.child_f.disc_emitted) NodeCpIpc.child_f.pending_disc = true;
        }

        return .undef;
    }

    pub fn flushDisconnect(f: *StateFlags, parent_opt: ?*ForkState) bool {
        if (pending != null or !f.pending_disc or f.disc_emitted) return false;
        f.pending_disc = false;
        f.disc_emitted = true;
        f.connected = false;
        if (parent_opt) |st| {
            st.listeners[1].emit(&.{});
        } else {
            emitProcessEv("disconnect", &.{});
        }

        return true;
    }

    pub fn emitMsg(parent_opt: ?*ForkState, ev_args: []const V) void {
        if (parent_opt) |st| {
            st.listeners[0].emit(ev_args);
        } else {
            emitProcessEv("message", ev_args);
        }
    }

    pub fn drainPipeEvs(pipe: *IpcPipe, f: *StateFlags, parent_opt: ?*ForkState) bool {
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
                if (parent_opt == null) NodeCpIpc.child_pipe.stopAll(false);
                if (!f.disc_emitted) f.pending_disc = true;
            }
        }

        return batch.items.len > 0;
    }

    pub fn finishParentChild(st: *ForkState, core: *ParentCore) void {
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
        const ev_args = [2]V{
            if (st.exit_code) |c| num(@floatFromInt(c)) else .nil,
            if (st.signal_code) |s| str(s) else .nil,
        };

        inline for (.{ 2, 3 }) |idx| if (pending == null) st.listeners[idx].emit(&ev_args);
    }

    pub fn pump() bool {
        var did = false;
        var i: usize = 0;
        while (i < NodeCpIpc.children.items.len) : (i += 1) {
            const st = NodeCpIpc.children.items[i];
            if (pending == null and st.f.active)
                if (st.core) |core| {
                    if (core.pipe.ready.load(.acquire) and drainPipeEvs(&core.pipe, &st.f, st)) {
                        did = true;
                    }
                    if (flushDisconnect(&st.f, st)) did = true;
                    if (core.done.load(.acquire)) {
                        finishParentChild(st, core);
                        did = true;
                    }
                };
        }

        if (pending == null and
            NodeCpIpc.child_pipe.ready.load(.acquire) and
            drainPipeEvs(&NodeCpIpc.child_pipe, &NodeCpIpc.child_f, null))
        {
            did = true;
        }

        return flushDisconnect(&NodeCpIpc.child_f, null) or did;
    }

    pub fn hasPending() bool {
        for (NodeCpIpc.children.items) |st| {
            if (st.f.active and st.f.referenced) return true;
        }

        if (NodeCpIpc.child_f.pending_disc or NodeCpIpc.child_pipe.ready.load(.acquire)) {
            return true;
        }

        if (NodeCpIpc.child_f.connected) {
            if (comptime feat.events) {
                for (ProcessEvents.list.items) |item| {
                    if (eq(u8, item.event, "message")) return true;
                }
            }
        }

        return false;
    }

    pub fn cleanup() void {
        for (NodeCpIpc.children.items) |st| {
            if (st.core) |c| c.destroy(true);
            NetEventList.clearAll(&st.listeners);
            allocator.destroy(st);
        }
        NodeCpIpc.children.deinit(allocator);
        NodeCpIpc.children = .empty;
        NodeCpIpc.next_id = 1;
        NodeCpIpc.child_f = .{};
        NodeCpIpc.child_ppid = 0;
        NodeCpIpc.child_pipe.stopAll(true);
        NodeCpIpc.child_pipe = .{};
    }
};
