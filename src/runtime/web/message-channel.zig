// Native WHATWG/Node MessageChannel, MessagePort, and worker_threads basic helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeEvents = _zls.NodeEvents;
const NodeWorkerWire = _zls.NodeWorkerWire;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const WorkerBuiltin = _zls.WorkerBuiltin;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const MessagePortObj = struct {
    const ev_names = [_][]const u8{ "message", "messageerror", "close" };
    const QueuedMsg = struct {
        data: V,
        ports: V = .undef,
        fn drop(self: QueuedMsg) void {
            self.data.drop();
            self.ports.drop();
        }
    };

    peer: ?*MessagePortObj = null,
    self_col: ?*Collection = null,
    ipc_bridge: ?*anyopaque = null,
    closed: bool = false,
    started: bool = false,
    refed: bool = true,
    queue: std.ArrayList(QueuedMsg) = .empty,
    onmessage: V = .nil,
    onmessageerror: V = .nil,
    listeners: [3]NetEventList = @splat(.{}),
    ee_listeners: [3]NetEventList = @splat(.{}),

    fn create() *MessagePortObj {
        const self = allocator.create(MessagePortObj) catch @panic("out of memory");
        self.* = .{};
        MessageChannelRuntime.all_ports.append(allocator, self) catch @panic("out of memory");
        return self;
    }
    fn hasMessageListener(self: *const MessagePortObj) bool {
        return self.onmessage == .callable or self.listeners[0].items.items.len > 0 or self.ee_listeners[0].items.items.len > 0;
    }
    fn clearListeners(self: *MessagePortObj) void {
        const on_msg = self.onmessage;
        const on_err = self.onmessageerror;
        var saved_q = self.queue;
        var saved_l = self.listeners;
        var saved_ee = self.ee_listeners;
        self.onmessage = .nil;
        self.onmessageerror = .nil;
        self.queue = .empty;
        self.listeners = @splat(.{});
        self.ee_listeners = @splat(.{});
        on_msg.drop();
        on_err.drop();
        NetEventList.clearAll(&saved_l);
        NetEventList.clearAll(&saved_ee);
        for (saved_q.items) |item| item.drop();
        saved_q.deinit(allocator);
    }
    fn deinit(self: *MessagePortObj) void {
        self.self_col = null;
        if (self.ipc_bridge) |br| {
            self.ipc_bridge = null;
            WorkerPortBridge.onLocalPortDeinit(br);
        }
        if (self.peer) |p| {
            if (p.peer == self) p.peer = null;
            self.peer = null;
        }
        if (std.mem.indexOfScalar(*MessagePortObj, MessageChannelRuntime.all_ports.items, self)) |i| {
            _ = MessageChannelRuntime.all_ports.swapRemove(i);
        }
        self.clearListeners();
        allocator.destroy(self);
    }
    fn reaches(self: *const MessagePortObj, target: *Collection) bool {
        if (self.onmessage.storage()) |n| if (n.reaches(target)) return true;
        if (self.onmessageerror.storage()) |n| if (n.reaches(target)) return true;
        if (NetEventList.reachesAll(&self.listeners, target)) return true;
        if (NetEventList.reachesAll(&self.ee_listeners, target)) return true;
        for (self.queue.items) |item| {
            if (item.data.storage()) |n| if (n.reaches(target)) return true;
            if (item.ports.storage()) |n| if (n.reaches(target)) return true;
        }
        return false;
    }
};

pub const MessageChannelObj = struct {
    port1: *Collection,
    port2: *Collection,

    fn deinit(self: *MessageChannelObj) void {
        self.port1.drop();
        self.port2.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const MessageChannelObj, target: *Collection) bool {
        return self.port1.reaches(target) or self.port2.reaches(target);
    }
};

pub const MessageChannelRuntime = struct {
    var all_ports: std.ArrayList(*MessagePortObj) = .empty;
    var pending_ports: std.ArrayList(*Collection) = .empty;

    fn hasActive() bool {
        return pending_ports.items.len > 0;
    }
    fn markPending(col: ?*Collection) void {
        const c = col orelse return;
        if (std.mem.indexOfScalar(*Collection, pending_ports.items, c) == null) {
            pending_ports.append(allocator, c.read().collection) catch @panic("out of memory");
        }
    }
    fn unmarkPending(col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, pending_ports.items, col)) |i| {
            pending_ports.orderedRemove(i).drop();
        }
    }
    fn deliverPort(col: *Collection) bool {
        const mp = col.data.message_port.?;
        var did = false;
        while (pending == null and !mp.closed and mp.started and mp.queue.items.len > 0) {
            did = true;
            const qmsg = mp.queue.orderedRemove(0);
            defer qmsg.drop();
            const ports_v = if (qmsg.ports == .undef) Collection.make(true, &.{}) else qmsg.ports.read();
            const ev_v = Collection.make(false, &.{
                str("type"),  str("message"),
                str("data"),  qmsg.data.read(),
                str("ports"), ports_v,
            });
            defer ev_v.drop();
            if (mp.onmessage == .callable) {
                const h = mp.onmessage.read();
                defer h.drop();
                NodeEvents.callBorrowed(h.callable, &.{ev_v}).drop();
                if (pending == null) Microtasks.drainTick();
            }
            if (pending == null and !mp.closed) mp.listeners[0].emit(&.{ev_v});
            if (pending == null and !mp.closed) mp.ee_listeners[0].emit(&.{qmsg.data});
        }
        return did;
    }
    fn poll() bool {
        if (pending_ports.items.len == 0) return false;
        var snap = pending_ports;
        pending_ports = .empty;
        defer {
            for (snap.items) |c| c.drop();
            snap.deinit(allocator);
        }
        var did = false;
        for (snap.items) |c| if (pending == null and deliverPort(c)) {
            did = true;
        };
        return did;
    }
    fn cleanup() void {
        var list = pending_ports;
        pending_ports = .empty;
        for (list.items) |col| {
            col.data.message_port.?.clearListeners();
            col.drop();
        }
        list.deinit(allocator);
        while (all_ports.items.len > 0) all_ports.pop().?.clearListeners();
        all_ports.clearAndFree(allocator);
    }
};

pub const MessageChannelBuiltin = struct {
    const eq = std.mem.eql;

    fn evIndex(name: []const u8) ?usize {
        for (MessagePortObj.ev_names, 0..) |nm, i| if (eq(u8, name, nm)) return i;
        return null;
    }
    fn createChannel(args: []const V) V {
        if (!use_arc) fail("MessageChannel requires ARC");
        defer Builtins.release(args);
        const p1 = MessagePortObj.create();
        const p2 = MessagePortObj.create();
        p1.peer = p2;
        p2.peer = p1;
        const col1 = Collection.makeMessagePort(p1);
        const col2 = Collection.makeMessagePort(p2);
        p1.self_col = col1.collection;
        p2.self_col = col2.collection;
        const mc = allocator.create(MessageChannelObj) catch @panic("out of memory");
        mc.* = .{ .port1 = col1.collection, .port2 = col2.collection };
        return Collection.makeMessageChannel(mc);
    }
    fn channelGetProperty(mc: *const MessageChannelObj, name: []const u8) V {
        if (eq(u8, name, "port1")) return mc.port1.read();
        if (eq(u8, name, "port2")) return mc.port2.read();
        return .undef;
    }
    fn portGetProperty(mp: *const MessagePortObj, name: []const u8) V {
        if (eq(u8, name, "onmessage")) return mp.onmessage.read();
        if (eq(u8, name, "onmessageerror")) return mp.onmessageerror.read();
        const methods = [_][]const u8{ "postMessage", "start", "close", "addEventListener", "removeEventListener", "dispatchEvent", "on", "addListener", "once", "off", "removeListener", "removeAllListeners", "listenerCount", "ref", "unref" };
        for (methods) |m| if (eq(u8, name, m)) fail("MessagePort methods require direct calls");
        return .undef;
    }
    fn portSetProperty(col: *Collection, name: []const u8, val: V) void {
        const mp = col.data.message_port.?;
        if (eq(u8, name, "onmessage")) {
            const next = if (val == .callable) val.read() else .nil;
            const old = mp.onmessage;
            mp.onmessage = next;
            old.drop();
            if (next == .callable) {
                mp.started = true;
                if (!mp.closed and mp.queue.items.len > 0) MessageChannelRuntime.markPending(col);
            }
            return;
        }
        if (eq(u8, name, "onmessageerror")) {
            const next = if (val == .callable) val.read() else .nil;
            const old = mp.onmessageerror;
            mp.onmessageerror = next;
            old.drop();
        }
    }
    fn enqueueDecoded(col: *Collection, msg_v: V, attached: []*Collection, deliver_now: bool) void {
        const guard = col.read();
        defer guard.drop();
        const mp = col.data.message_port.?;
        var ports_v: V = .undef;
        if (attached.len > 0) {
            const arr = allocator.alloc(V, attached.len) catch @panic("out of memory");
            defer allocator.free(arr);
            for (attached, 0..) |p, i| arr[i] = .{ .collection = p };
            ports_v = Collection.make(true, arr);
        }
        mp.queue.append(allocator, .{ .data = msg_v, .ports = ports_v }) catch @panic("out of memory");
        if (mp.started) {
            if (deliver_now) _ = MessageChannelRuntime.deliverPort(col) else MessageChannelRuntime.markPending(col);
        }
    }
    fn postMessageOp(mp: *MessagePortObj, args: []const V) V {
        if (mp.ipc_bridge != null) return WorkerPortBridge.postBridgeMessage(mp, args);
        var out_ports: std.ArrayList(*Collection) = .empty;
        defer out_ports.deinit(allocator);
        const cloned = NodeWorkerWire.cloneWithTransferForPort(Builtins.arg(args, 0), Builtins.arg(args, 1), mp, &out_ports);
        if (pending != null or mp.closed or mp.peer == null or mp.peer.?.closed) {
            cloned.drop();
            for (out_ports.items) |p| p.drop();
            return .undef;
        }
        const peer = mp.peer.?;
        if (peer.self_col) |pcol| {
            enqueueDecoded(pcol, cloned, out_ports.items, false);
        } else {
            cloned.drop();
            for (out_ports.items) |p| p.drop();
        }
        return .undef;
    }
    fn closeOp(col: *Collection, mp: *MessagePortObj) V {
        if (mp.closed) return .undef;
        mp.closed = true;
        MessageChannelRuntime.unmarkPending(col);
        if (mp.ipc_bridge) |br| {
            mp.ipc_bridge = null;
            WorkerPortBridge.closeBridgePort(br);
        }
        if (pending == null and mp.listeners[2].items.items.len > 0) {
            const ev_v = Collection.make(false, &.{ str("type"), str("close") });
            defer ev_v.drop();
            mp.listeners[2].emit(&.{ev_v});
        }
        if (pending == null and mp.ee_listeners[2].items.items.len > 0) mp.ee_listeners[2].emit(&.{});
        mp.clearListeners();
        return .undef;
    }
    fn listenerOp(comptime is_add: bool, mp: *MessagePortObj, args: []const V) V {
        if (args.len < 2) return Flow.throwError("TypeError", "MessagePort listener method requires at least 2 arguments");
        if (args[1] == .nil or args[1] == .undef) return .undef;
        if (args[1] != .callable) return Flow.throwError("TypeError", "MessagePort listener must be a function");
        const ev_type = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_type);
        const idx = evIndex(ev_type) orelse return .undef;
        if (comptime is_add) {
            const opt = Builtins.arg(args, 2);
            if (WebEventsBuiltin.isOptionSignalAborted(opt)) return .undef;
            for (mp.listeners[idx].items.items) |it| if (V.same(it.cb, args[1])) return .undef;
            mp.listeners[idx].add(args[1], WebEventsBuiltin.parseOnceOption(opt));
        } else {
            mp.listeners[idx].remove(args[1]);
        }
        return .undef;
    }
    fn dispatchEventOp(base: V, mp: *MessagePortObj, args: []const V) V {
        if (args.len < 1 or args[0] != .collection or args[0].collection.kind != .web_event)
            return Flow.throwError("TypeError", "MessagePort.dispatchEvent requires an Event argument");
        const ev_col = args[0].collection;
        const ev = ev_col.data.web_event.?;
        if (ev.dispatching) return Flow.throwError("InvalidStateError", "The event is already being dispatched.");
        ev.beginDispatch(base);
        defer ev.endDispatch(ev_col, base.collection);
        const idx = evIndex(ev.ev_type) orelse return boolean(!ev.default_prevented);
        const handler = if (idx == 0) mp.onmessage else if (idx == 1) mp.onmessageerror else .nil;
        if (pending == null and !ev.stop_imm and handler == .callable) {
            const h = handler.read();
            defer h.drop();
            NodeEvents.callBorrowed(h.callable, &.{args[0]}).drop();
        }
        var snap: std.ArrayList(V) = .empty;
        defer {
            for (snap.items) |cb| cb.drop();
            snap.deinit(allocator);
        }
        var i: usize = 0;
        while (i < mp.listeners[idx].items.items.len) {
            const it = mp.listeners[idx].items.items[i];
            snap.append(allocator, it.cb.read()) catch @panic("out of memory");
            if (it.once) mp.listeners[idx].items.orderedRemove(i).cb.drop() else {
                i += 1;
            }
        }
        for (snap.items) |cb| if (pending == null and !ev.stop_imm) NodeEvents.callBorrowed(cb.callable, &.{args[0]}).drop();
        return boolean(!ev.default_prevented);
    }
    fn removeAllOp(base: V, mp: *MessagePortObj, args: []const V) V {
        if (args.len == 0 or args[0] == .undef) {
            var saved = mp.ee_listeners;
            mp.ee_listeners = @splat(.{});
            NetEventList.clearAll(&saved);
            return base.read();
        }
        const ev_name = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_name);
        if (evIndex(ev_name)) |idx| mp.ee_listeners[idx].clear();
        return base.read();
    }
    fn portMethod(comptime name: []const u8, base: V, args: []const V) V {
        const mp = base.collection.data.message_port.?;
        if (comptime eq(u8, name, "postMessage")) return postMessageOp(mp, args);
        if (comptime eq(u8, name, "start")) {
            mp.started = true;
            if (!mp.closed and mp.queue.items.len > 0) MessageChannelRuntime.markPending(base.collection);
            return .undef;
        }
        if (comptime eq(u8, name, "close")) return closeOp(base.collection, mp);
        if (comptime eq(u8, name, "ref") or eq(u8, name, "unref")) {
            mp.refed = comptime eq(u8, name, "ref");
            return base.read();
        }
        if (comptime eq(u8, name, "addEventListener")) return listenerOp(true, mp, args);
        if (comptime eq(u8, name, "removeEventListener")) return listenerOp(false, mp, args);
        if (comptime eq(u8, name, "dispatchEvent")) return dispatchEventOp(base, mp, args);
        if (comptime eq(u8, name, "removeAllListeners")) return removeAllOp(base, mp, args);
        if (comptime eq(u8, name, "listenerCount")) {
            const ev = Builtins.arg(args, 0);
            if (ev == .str) if (evIndex(ev.str.bytes)) |idx| return Builtins.size(mp.ee_listeners[idx].items.items.len);
            return num(0);
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const op_name = comptime if (eq(u8, name, "addListener")) "on" else name;
            const out = NetEventList.applyMethod(op_name, base, args, &MessagePortObj.ev_names, &mp.ee_listeners);
            if (pending == null and (comptime eq(u8, op_name, "on") or eq(u8, op_name, "once")) and args.len >= 1 and args[0] == .str and eq(u8, args[0].str.bytes, "message")) {
                mp.started = true;
                if (!mp.closed and mp.queue.items.len > 0) MessageChannelRuntime.markPending(base.collection);
            }
            return out;
        }
        fail("unsupported MessagePort method");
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

    fn addBridge(list: *std.ArrayList(*PortBridge), pipe: *WorkerBuiltin.WorkerPipe, pid: u32, col: ?*Collection) *PortBridge {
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
                if (col.data.message_port.?.ipc_bridge == @as(?*anyopaque, @ptrCast(br))) col.data.message_port.?.ipc_bridge = null;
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
    fn attachTransferredPorts(list: *std.ArrayList(*PortBridge), pipe: *WorkerBuiltin.WorkerPipe, tx_ports: []*MessagePortObj, out_pids: *std.ArrayList(u32), out_qs: *std.ArrayList(SavedPortQ)) void {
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
    fn flushSavedQueues(list: *std.ArrayList(*PortBridge), pipe: *WorkerBuiltin.WorkerPipe, saved: *std.ArrayList(SavedPortQ)) void {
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
    fn sendEncodedMsg(list: *std.ArrayList(*PortBridge), pipe: ?*WorkerBuiltin.WorkerPipe, port_id: u32, val: V, transfer_list: V, source_port: ?*MessagePortObj) bool {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        var tx_ports: std.ArrayList(*MessagePortObj) = .empty;
        defer tx_ports.deinit(allocator);
        if (!NodeWorkerWire.encodeMessageForPort(val, transfer_list, source_port, &wire, &tx_ports)) return false;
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
        _ = sendEncodedMsg(br.owner_bridges, if (mp.closed or br.closed) null else br.pipe, br.port_id, Builtins.arg(args, 0), Builtins.arg(args, 1), mp);
        return .undef;
    }
    fn createBridgePort(list: *std.ArrayList(*PortBridge), pipe: *WorkerBuiltin.WorkerPipe, pid: u32) *Collection {
        const mp = MessagePortObj.create();
        const col_v = Collection.makeMessagePort(mp);
        mp.self_col = col_v.collection;
        mp.ipc_bridge = @ptrCast(addBridge(list, pipe, pid, col_v.collection));
        return col_v.collection;
    }
    fn deliverMsgFrame(list: *std.ArrayList(*PortBridge), pipe: *WorkerBuiltin.WorkerPipe, port_id: u32, payload: []const u8, st_opt: ?*WorkerBuiltin.WorkerState) void {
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
        for (0..nports) |i| attached.append(allocator, createBridgePort(list, pipe, std.mem.readInt(u32, payload[4 + i * 4 ..][0..4], .little))) catch @panic("out of memory");
        const msg_v = NodeWorkerWire.decodeMessage(payload[hdr_len..], attached.items);
        if (pending != null) {
            const err_v = Flow.caught();
            defer err_v.drop();
            msg_v.drop();
            for (attached.items) |c| c.drop();
            if (st_opt) |st| if (port_id == 0) st.listeners[2].emit(&.{err_v});
            return;
        }
        if (st_opt) |st| if (port_id == 0) {
            for (attached.items) |c| c.drop();
            defer msg_v.drop();
            st.listeners[1].emit(&.{msg_v});
            return;
        };
        const target_col: ?*Collection = if (port_id == 0) WorkerBuiltin.wl.parent_port else if (findBridge(list, port_id)) |br| br.local_col else null;
        if (target_col) |col| MessageChannelBuiltin.enqueueDecoded(col, msg_v, attached.items, true) else {
            msg_v.drop();
            for (attached.items) |c| c.drop();
        }
    }
    fn hasActiveBridge(list: *const std.ArrayList(*PortBridge)) bool {
        for (list.items) |br| if (!br.closed) if (br.local_col) |c| {
            const mp = c.data.message_port.?;
            if (!mp.closed and mp.refed and mp.started and mp.hasMessageListener()) return true;
        };
        return false;
    }
};
