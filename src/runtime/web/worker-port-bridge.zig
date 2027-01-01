// Cross-worker MessagePort bridge serialization and transfer routing.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const MessageChannelBuiltin = _zls.MessageChannelBuiltin;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const MessagePortObj = _zls.MessagePortObj;
const NodeWorkerWire = _zls.NodeWorkerWire;
const V = _zls.V;
const WorkerBuiltin = _zls.WorkerBuiltin;
const boolean = _zls.boolean;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WorkerPortBridge = struct {
    const PortBridge = struct {
        pipe: *WorkerBuiltin.WorkerPipe,
        owner_bridges: *std.ArrayList(*PortBridge),
        port_id: u32,
        local_col: ?*Collection = null,
        forward_to: ?*PortBridge = null,
        closed: bool = false,
    };

    const SavedPortQ = struct { pid: u32, queue: std.ArrayList(MessagePortObj.QueuedMsg) };

    fn addBridge(
        list: *std.ArrayList(*PortBridge),
        pipe: *WorkerBuiltin.WorkerPipe,
        pid: u32,
        col: ?*Collection,
    ) *PortBridge {
        const br = allocator.create(PortBridge) catch @panic("out of memory");
        br.* = .{ .pipe = pipe, .owner_bridges = list, .port_id = pid, .local_col = col };
        list.append(allocator, br) catch @panic("out of memory");
        return br;
    }

    fn findBridge(list: *const std.ArrayList(*PortBridge), pid: u32) ?*PortBridge {
        for (list.items) |br| if (br.port_id == pid) return br;
        return null;
    }

    fn destroyBridges(list: *std.ArrayList(*PortBridge)) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |br| {
            if (br.forward_to) |dst| {
                dst.forward_to = null;
                br.forward_to = null;
            }

            if (br.local_col) |col| {
                if (col.data.message_port.?.ipc_bridge == @as(?*anyopaque, @ptrCast(br))) {
                    col.data.message_port.?.ipc_bridge = null;
                }

                br.local_col = null;
            }

            allocator.destroy(br);
        }

        saved.deinit(allocator);
    }

    fn rebindBridgePort(raw_br: *anyopaque, new_col: *Collection) void {
        const br: *PortBridge = @ptrCast(@alignCast(raw_br));
        br.local_col = new_col;
    }

    fn onLocalPortDeinit(raw_br: *anyopaque) void {
        const br: *PortBridge = @ptrCast(@alignCast(raw_br));
        br.local_col = null;
        if (br.forward_to == null) br.closed = true;
    }

    fn closeBridgePort(raw_br: *anyopaque) void {
        const br: *PortBridge = @ptrCast(@alignCast(raw_br));
        br.local_col = null;
        if (!br.closed) {
            br.closed = true;
            _ = br.pipe.writeFrame(.port_close, br.port_id, &.{});
        }
    }

    fn handleRemoteClose(list: *std.ArrayList(*PortBridge), port_id: u32) void {
        const br = findBridge(list, port_id) orelse return;
        br.closed = true;
        if (br.forward_to) |dst| {
            dst.forward_to = null;
            br.forward_to = null;
            if (!dst.closed) {
                dst.closed = true;
                _ = dst.pipe.writeFrame(.port_close, dst.port_id, &.{});
            }
        } else if (br.local_col) |col| {
            col.data.message_port.?.ipc_bridge = null;
            br.local_col = null;
            _ = MessageChannelBuiltin.closeOp(col, col.data.message_port.?);
        }
    }

    fn attachTransferredPorts(
        list: *std.ArrayList(*PortBridge),
        pipe: *WorkerBuiltin.WorkerPipe,
        tx_ports: []*MessagePortObj,
        out_pids: *std.ArrayList(u32),
        out_qs: *std.ArrayList(SavedPortQ),
    ) void {
        for (tx_ports) |src_mp| {
            const pid = WorkerBuiltin.allocPortId();
            out_pids.append(allocator, pid) catch @panic("out of memory");
            out_qs.append(allocator, .{ .pid = pid, .queue = src_mp.queue }) catch @panic("out of memory");
            src_mp.queue = .empty;
            if (src_mp.ipc_bridge) |raw| {
                const old_br: *PortBridge = @ptrCast(@alignCast(raw));
                src_mp.ipc_bridge = null;
                const new_br = addBridge(list, pipe, pid, null);
                old_br.local_col = null;
                old_br.forward_to = new_br;
                new_br.forward_to = old_br;
            } else if (src_mp.peer) |peer_mp| {
                peer_mp.peer = null;
                src_mp.peer = null;
                peer_mp.ipc_bridge = @ptrCast(addBridge(list, pipe, pid, peer_mp.self_col));
            }

            src_mp.closed = true;
            src_mp.started = false;
            if (src_mp.self_col) |sc| MessageChannelRuntime.unmarkPending(sc);
            src_mp.clearListeners();
        }
    }

    fn flushSavedQueues(
        list: *std.ArrayList(*PortBridge),
        pipe: *WorkerBuiltin.WorkerPipe,
        saved: *std.ArrayList(SavedPortQ),
    ) void {
        for (saved.items) |*sq| {
            for (sq.queue.items) |qmsg| {
                defer qmsg.drop();
                _ = sendEncodedMsg(list, pipe, sq.pid, qmsg.data, qmsg.ports, null);
                if (pending != null) Flow.caught().drop();
            }

            sq.queue.deinit(allocator);
        }

        saved.deinit(allocator);
    }

    fn sendEncodedMsg(
        list: *std.ArrayList(*PortBridge),
        pipe: ?*WorkerBuiltin.WorkerPipe,
        port_id: u32,
        val: V,
        transfer_list: V,
        source_port: ?*MessagePortObj,
    ) bool {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        var tx_ports: std.ArrayList(*MessagePortObj) = .empty;
        defer tx_ports.deinit(allocator);
        if (!NodeWorkerWire.encodeMessageForPort(val, transfer_list, source_port, &wire, &tx_ports)) {
            return false;
        }

        const p = pipe orelse {
            for (tx_ports.items) |mp| {
                mp.closed = true;
                mp.clearListeners();
            }

            return true;
        };
        var pids: std.ArrayList(u32) = .empty;
        defer pids.deinit(allocator);
        var saved_qs: std.ArrayList(SavedPortQ) = .empty;
        attachTransferredPorts(list, p, tx_ports.items, &pids, &saved_qs);
        var pkt: std.ArrayList(u8) = .empty;
        defer pkt.deinit(allocator);
        NodeWorkerWire.putInt(&pkt, u32, @intCast(pids.items.len));
        for (pids.items) |pid| NodeWorkerWire.putInt(&pkt, u32, pid);
        pkt.appendSlice(allocator, wire.items) catch @panic("out of memory");
        _ = p.writeFrame(.msg, port_id, pkt.items);
        flushSavedQueues(list, p, &saved_qs);
        return true;
    }

    fn postBridgeMessage(mp: *MessagePortObj, args: []const V) V {
        const br: *PortBridge = @ptrCast(@alignCast(mp.ipc_bridge.?));
        _ = sendEncodedMsg(br.owner_bridges, if (mp.closed or br.closed)
            null
        else
            br.pipe, br.port_id, Builtins.arg(args, 0), Builtins.arg(args, 1), mp);
        return .undef;
    }

    fn createBridgePort(
        list: *std.ArrayList(*PortBridge),
        pipe: *WorkerBuiltin.WorkerPipe,
        pid: u32,
    ) *Collection {
        const mp = MessagePortObj.create();
        const col_v = Collection.makeMessagePort(mp);
        mp.self_col = col_v.asCol();
        mp.ipc_bridge = @ptrCast(addBridge(list, pipe, pid, col_v.asCol()));
        return col_v.asCol();
    }

    fn deliverMsgFrame(
        list: *std.ArrayList(*PortBridge),
        pipe: *WorkerBuiltin.WorkerPipe,
        port_id: u32,
        payload: []const u8,
        st_opt: ?*WorkerBuiltin.WorkerState,
    ) void {
        if (port_id > 0) {
            const br = findBridge(list, port_id) orelse return;
            if (br.closed) return;
            if (br.forward_to) |dst| {
                if (!dst.closed) _ = dst.pipe.writeFrame(.msg, dst.port_id, payload);
                return;
            }

            if (br.local_col == null) return;
        }

        if (payload.len < 4) return;
        const nports = std.mem.readInt(u32, payload[0..4], .little);
        const hdr_len = 4 + @as(usize, nports) * 4;
        if (hdr_len > payload.len) return;
        var attached: std.ArrayList(*Collection) = .empty;
        defer attached.deinit(allocator);
        for (0..nports) |i| attached.append(
            allocator,
            createBridgePort(list, pipe, std.mem.readInt(u32, payload[4 + i * 4 ..][0..4], .little)),
        ) catch @panic("out of memory");
        const msg_v = NodeWorkerWire.decodeMessage(payload[hdr_len..], attached.items);
        if (pending != null) {
            const err_v = Flow.caught();
            defer err_v.drop();
            msg_v.drop();
            for (attached.items) |c| c.drop();
            if (st_opt) |st| {
                if (port_id == 0) st.listeners[2].emit(&.{err_v});
            }

            return;
        }

        if (st_opt) |st| {
            if (port_id == 0) {
                for (attached.items) |c| c.drop();
                defer msg_v.drop();
                st.listeners[1].emit(&.{msg_v});
                return;
            }
        }

        const target_col: ?*Collection = if (port_id == 0)
            WorkerBuiltin.wl.parent_port
        else if (findBridge(list, port_id)) |br|
            br.local_col
        else
            null;
        if (target_col) |col|
            MessageChannelBuiltin.enqueueDecoded(col, msg_v, attached.items, true)
        else {
            msg_v.drop();
            for (attached.items) |c| c.drop();
        }
    }

    fn hasActiveBridge(list: *const std.ArrayList(*PortBridge)) bool {
        for (list.items) |br| {
            if (br.closed) continue;
            if (br.local_col) |c| {
                const mp = c.data.message_port.?;
                if (!mp.closed and mp.refed and mp.started and mp.hasMessageListener()) {
                    return true;
                }
            }
        }
        return false;
    }

    fn wtIsMainThread(args: []const V) V {
        defer Builtins.release(args);
        return boolean(WorkerBuiltin.isMainThread());
    }

    fn wtThreadId(args: []const V) V {
        defer Builtins.release(args);
        return num(@floatFromInt(WorkerBuiltin.threadId()));
    }
};
// @jex-rt:end
