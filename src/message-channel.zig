// Native WHATWG/Node MessageChannel, MessagePort, and worker_threads basic helpers.
const MessagePortObj = struct {
    const ev_names = [_][]const u8{ "message", "messageerror", "close" };

    peer: ?*MessagePortObj = null,
    self_col: ?*Collection = null,
    closed: bool = false,
    started: bool = false,
    queue: std.ArrayList(V) = .empty,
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
        for (self.queue.items) |item| if (item.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
};

const MessageChannelObj = struct {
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

const MessageChannelRuntime = struct {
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
        const mp = col.message_port.?;
        var did = false;
        while (pending == null and !mp.closed and mp.started and mp.queue.items.len > 0) {
            did = true;
            const msg_v = mp.queue.orderedRemove(0);
            defer msg_v.drop();
            const ev_v = Collection.make(false, &.{
                str("type"),  str("message"),
                str("data"),  msg_v.read(),
                str("ports"), Collection.make(true, &.{}),
            });
            defer ev_v.drop();
            if (mp.onmessage == .callable) {
                const h = mp.onmessage.read();
                defer h.drop();
                NodeEvents.callBorrowed(h.callable, &.{ev_v}).drop();
                if (pending == null) Microtasks.drainTick();
            }
            if (pending == null and !mp.closed) mp.listeners[0].emit(&.{ev_v});
            if (pending == null and !mp.closed) mp.ee_listeners[0].emit(&.{msg_v});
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
            col.message_port.?.clearListeners();
            col.drop();
        }
        list.deinit(allocator);
        while (all_ports.items.len > 0) all_ports.pop().?.clearListeners();
        all_ports.clearAndFree(allocator);
    }
};

const MessageChannelBuiltin = struct {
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
        const methods = [_][]const u8{
            "postMessage",         "start",          "close",              "addEventListener",
            "removeEventListener", "dispatchEvent",  "on",                 "once",
            "off",                 "removeListener", "removeAllListeners",
        };
        for (methods) |m| if (eq(u8, name, m)) fail("MessagePort methods require direct calls");
        return .undef;
    }
    fn portSetProperty(col: *Collection, name: []const u8, val: V) void {
        const mp = col.message_port.?;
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
    fn postMessageOp(mp: *MessagePortObj, args: []const V) V {
        const cloned = WebGlobals.structuredClone(&.{Builtins.arg(args, 0).read()});
        if (pending != null or mp.closed or mp.peer == null or mp.peer.?.closed) {
            cloned.drop();
            return .undef;
        }
        const peer = mp.peer.?;
        peer.queue.append(allocator, cloned) catch @panic("out of memory");
        if (peer.started) MessageChannelRuntime.markPending(peer.self_col);
        return .undef;
    }
    fn closeOp(col: *Collection, mp: *MessagePortObj) V {
        if (mp.closed) return .undef;
        mp.closed = true;
        MessageChannelRuntime.unmarkPending(col);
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
        const ev_type = UrlParamsBuiltin.toWebString(args[0]);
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
        const ev = ev_col.web_event.?;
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
        const ev_name = UrlParamsBuiltin.toWebString(args[0]);
        defer allocator.free(ev_name);
        if (evIndex(ev_name)) |idx| mp.ee_listeners[idx].clear();
        return base.read();
    }
    fn portMethod(comptime name: []const u8, base: V, args: []const V) V {
        const mp = base.collection.message_port.?;
        if (comptime eq(u8, name, "postMessage")) return postMessageOp(mp, args);
        if (comptime eq(u8, name, "start")) {
            mp.started = true;
            if (!mp.closed and mp.queue.items.len > 0) MessageChannelRuntime.markPending(base.collection);
            return .undef;
        }
        if (comptime eq(u8, name, "close")) return closeOp(base.collection, mp);
        if (comptime eq(u8, name, "addEventListener")) return listenerOp(true, mp, args);
        if (comptime eq(u8, name, "removeEventListener")) return listenerOp(false, mp, args);
        if (comptime eq(u8, name, "dispatchEvent")) return dispatchEventOp(base, mp, args);
        if (comptime eq(u8, name, "removeAllListeners")) return removeAllOp(base, mp, args);
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const out = NetEventList.applyMethod(name, base, args, &MessagePortObj.ev_names, &mp.ee_listeners);
            if (pending == null and (comptime eq(u8, name, "on") or eq(u8, name, "once")) and args.len >= 1 and args[0] == .str and eq(u8, args[0].str.bytes, "message")) {
                mp.started = true;
                if (!mp.closed and mp.queue.items.len > 0) MessageChannelRuntime.markPending(base.collection);
            }
            return out;
        }
        fail("unsupported MessagePort method");
    }
    fn wtIsMainThread(args: []const V) V {
        defer Builtins.release(args);
        return boolean(true);
    }
    fn wtThreadId(args: []const V) V {
        defer Builtins.release(args);
        return num(0);
    }
};
