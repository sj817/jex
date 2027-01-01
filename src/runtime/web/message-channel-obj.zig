// MessagePort and MessageChannel heap object types.
// Native WHATWG/Node MessageChannel, MessagePort, and worker_threads basic helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const NetEventList = _zls.NetEventList;
const V = _zls.V;
const WorkerPortBridge = _zls.WorkerPortBridge;
var allocator: std.mem.Allocator = undefined;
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
        return self.onmessage.isCall() or self.listeners[0].items.items.len > 0 or
            self.ee_listeners[0].items.items.len > 0;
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
        if (self.onmessage.storage()) |n| {
            if (n.reaches(target)) return true;
        }

        if (self.onmessageerror.storage()) |n| {
            if (n.reaches(target)) return true;
        }

        if (NetEventList.reachesAll(&self.listeners, target)) return true;
        if (NetEventList.reachesAll(&self.ee_listeners, target)) return true;
        for (self.queue.items) |item| {
            if (item.data.storage()) |n| {
                if (n.reaches(target)) return true;
            }

            if (item.ports.storage()) |n| {
                if (n.reaches(target)) return true;
            }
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
