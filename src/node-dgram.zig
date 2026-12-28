// Native node:dgram runtime: shared NetEventList, UDP4/UDP6 sockets, recv worker, and event bridge.
const NetEventList = struct {
    const Item = struct { cb: V, once: bool };
    items: std.ArrayList(Item) = .empty,

    fn add(self: *NetEventList, cb: V, once_flag: bool) void {
        self.items.append(allocator, .{ .cb = cb.read(), .once = once_flag }) catch @panic("out of memory");
    }
    fn remove(self: *NetEventList, cb: V) void {
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            if (V.same(self.items.items[i].cb, cb)) {
                self.items.orderedRemove(i).cb.drop();
                return;
            }
        }
    }
    fn clear(self: *NetEventList) void {
        var saved = self.items;
        self.items = .empty;
        for (saved.items) |it| it.cb.drop();
        saved.deinit(allocator);
    }
    fn reaches(self: *const NetEventList, target: *Collection) bool {
        for (self.items.items) |it| if (it.cb.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
    fn emit(self: *NetEventList, borrowed: []const V) void {
        if (self.items.items.len == 0) return;
        var snap: std.ArrayList(V) = .empty;
        defer NodeHttpClient.dropList(&snap);
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = self.items.items[i];
            snap.append(allocator, it.cb.read()) catch @panic("out of memory");
            if (it.once) self.items.orderedRemove(i).cb.drop() else {
                i += 1;
            }
        }
        NodeHttpClient.callListeners(snap.items, borrowed);
    }
    fn clearAll(lists: []NetEventList) void {
        for (lists) |*l| l.clear();
    }
    fn reachesAll(lists: []const NetEventList, target: *Collection) bool {
        for (lists) |*l| if (l.reaches(target)) return true;
        return false;
    }
    fn applyMethod(comptime op: []const u8, base: V, args: []const V, names: []const []const u8, lists: []NetEventList) V {
        const ev = Builtins.arg(args, 0);
        const cb = Builtins.arg(args, 1);
        if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Event listener requires event name and callback");
        for (names, 0..) |nm, i| if (std.mem.eql(u8, ev.str.bytes, nm)) {
            if (comptime std.mem.eql(u8, op, "on")) lists[i].add(cb, false) else if (comptime std.mem.eql(u8, op, "once")) lists[i].add(cb, true) else lists[i].remove(cb);
        };
        return base.read();
    }
};

const DgramPacket = struct { data: []u8, from: std.Io.net.IpAddress };

const DgramSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "listening", "message", "close", "error" };

    family: std.Io.net.IpAddress.Family,
    bound: bool = false,
    closed: bool = false,
    emit_listening: bool = false,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    socket: ?std.Io.net.Socket = null,
    recv_thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    has_packets: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    incoming: std.ArrayList(DgramPacket) = .empty,
    listeners: [4]NetEventList = @splat(.{}),

    fn clearListeners(self: *DgramSocketObj) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn reaches(self: *const DgramSocketObj, target: *Collection) bool {
        return NetEventList.reachesAll(&self.listeners, target);
    }
    fn sendWake(self: *DgramSocketObj) void {
        const wake = wakeLoopbackAddr(self.bound_addr);
        if (self.socket) |*s| s.send(global_io, &wake, &.{0}) catch {
            const tmp_addr: std.Io.net.IpAddress = if (self.family == .ip4) .{ .ip4 = .loopback(0) } else .{ .ip6 = .loopback(0) };
            if (tmp_addr.bind(global_io, .{ .mode = .dgram, .protocol = .udp })) |tmp| {
                tmp.send(global_io, &wake, &.{0}) catch {};
                tmp.close(global_io);
            } else |_| {}
        };
    }
    fn stopRecv(self: *DgramSocketObj) void {
        self.stopping.store(true, .release);
        if (self.recv_thread) |t| {
            self.sendWake();
            t.join();
            self.recv_thread = null;
        }
        if (self.socket) |*s| {
            s.close(global_io);
            self.socket = null;
        }
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.incoming;
        self.incoming = .empty;
        self.queue_mutex.unlock(global_io);
        for (queued.items) |pkt| NodeHttpClient.freeBytes(work_alloc, pkt.data);
        queued.deinit(work_alloc);
    }
    fn deinit(self: *DgramSocketObj) void {
        if (std.mem.indexOfScalar(*DgramSocketObj, DgramRuntime.all_sockets.items, self)) |i| _ = DgramRuntime.all_sockets.swapRemove(i);
        self.stopRecv();
        self.clearListeners();
        allocator.destroy(self);
    }
    fn recvWorker(ds: *DgramSocketObj) void {
        const buf = work_alloc.alloc(u8, 65536) catch return;
        defer work_alloc.free(buf);
        while (!ds.stopping.load(.acquire)) {
            const msg = ds.socket.?.receive(global_io, buf) catch |err| {
                if (ds.stopping.load(.acquire)) break;
                if (err != error.PortUnreachable and err != error.ConnectionResetByPeer) global_io.sleep(.{ .nanoseconds = 1 * std.time.ns_per_ms }, .awake) catch {};
                continue;
            };
            if (ds.stopping.load(.acquire)) break;
            const copy = NodeHttpClient.dupeBytes(work_alloc, msg.data);
            ds.queue_mutex.lockUncancelable(global_io);
            if (!ds.stopping.load(.acquire)) {
                ds.incoming.append(work_alloc, .{ .data = copy, .from = msg.from }) catch @panic("out of memory");
                ds.has_packets.store(true, .release);
            } else NodeHttpClient.freeBytes(work_alloc, copy);
            ds.queue_mutex.unlock(global_io);
        }
    }
};

const DgramRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    const PendingCall = struct { cb: V, arg0: ?V = null, arg1: ?V = null, argc: u2 = 0 };

    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_sockets: std.ArrayList(*DgramSocketObj) = .empty;
    var pending_callbacks: std.ArrayList(PendingCall) = .empty;

    fn schedule(cb: V, a0: ?V, a1: ?V, argc: u2) void {
        pending_callbacks.append(allocator, .{ .cb = cb.read(), .arg0 = if (a0) |x| x.read() else null, .arg1 = if (a1) |x| x.read() else null, .argc = argc }) catch @panic("out of memory");
    }
    fn hasActive() bool {
        return active_sockets.items.len > 0 or pending_callbacks.items.len > 0;
    }
    fn drainCallbacks() bool {
        const count = pending_callbacks.items.len;
        for (0..count) |_| {
            if (pending_callbacks.items.len == 0 or pending != null) break;
            const item = pending_callbacks.orderedRemove(0);
            defer item.cb.drop();
            switch (item.argc) {
                0 => item.cb.callable.call(&.{}).drop(),
                1 => item.cb.callable.call(&.{item.arg0.?}).drop(),
                else => item.cb.callable.call(&.{ item.arg0.?, item.arg1.? }).drop(),
            }
            if (pending == null) Microtasks.drainTick();
        }
        return count > 0;
    }
    fn pollSocket(ds_col: *Collection) bool {
        const ds = ds_col.dgram_socket.?;
        var did = false;
        if (ds.emit_listening) {
            ds.emit_listening = false;
            ds.listeners[0].emit(&.{});
            did = true;
        }
        if (pending == null and ds.has_packets.swap(false, .acq_rel)) {
            ds.queue_mutex.lockUncancelable(global_io);
            var batch = ds.incoming;
            ds.incoming = .empty;
            ds.queue_mutex.unlock(global_io);
            defer batch.deinit(work_alloc);
            for (batch.items) |pkt| {
                defer NodeHttpClient.freeBytes(work_alloc, pkt.data);
                if (pending != null or ds.closed) continue;
                var ip_buf: [64]u8 = undefined;
                const msg_v = BufferBuiltin.makeFromRaw(allocator.dupe(u8, pkt.data) catch @panic("out of memory"), true);
                const rinfo_v = Collection.make(false, &.{ str("address"), NodeHttpClient.makeStr(formatIp(pkt.from, &ip_buf)), str("family"), str(addrFamily(pkt.from)), str("port"), num(@floatFromInt(addrPort(pkt.from))), str("size"), num(@floatFromInt(pkt.data.len)) });
                defer msg_v.drop();
                defer rinfo_v.drop();
                ds.listeners[1].emit(&.{ msg_v, rinfo_v });
                did = true;
            }
        }
        if (pending == null and ds.closed) {
            ds.listeners[2].emit(&.{});
            ds.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_sockets.items, ds_col)) |idx| active_sockets.orderedRemove(idx).drop();
            did = true;
        }
        return did;
    }
    fn poll() bool {
        var did = drainCallbacks();
        if (pending != null) return did;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        defer for (snap.items) |c| c.drop();
        for (active_sockets.items) |c| snap.append(allocator, c.read().collection) catch @panic("out of memory");
        for (snap.items) |c| if (pending == null and pollSocket(c)) {
            did = true;
        };
        if (pending == null and pending_callbacks.items.len > 0 and drainCallbacks()) did = true;
        return did;
    }
    fn cleanup() void {
        for (pending_callbacks.items) |item| {
            item.cb.drop();
            if (item.arg0) |a| a.drop();
            if (item.arg1) |a| a.drop();
        }
        pending_callbacks.deinit(allocator);
        pending_callbacks = .empty;
        var socks = active_sockets;
        active_sockets = .empty;
        for (socks.items) |c| {
            c.dgram_socket.?.stopRecv();
            c.dgram_socket.?.clearListeners();
            c.drop();
        }
        socks.deinit(allocator);
        while (all_sockets.items.len > 0) all_sockets.pop().?.clearListeners();
        all_sockets.deinit(allocator);
        all_sockets = .empty;
    }
};

const NodeDgram = struct {
    const eq = std.mem.eql;

    fn parseType(arg: V) ?std.Io.net.IpAddress.Family {
        const t_v: V = if (arg == .str) arg else if (arg == .collection and arg.collection.kind == .object) (if (arg.collection.lookup("type")) |s| s.* else .undef) else .undef;
        if (t_v == .str) {
            if (eq(u8, t_v.str.bytes, "udp4")) return .ip4;
            if (eq(u8, t_v.str.bytes, "udp6")) return .ip6;
        }
        _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_SOCKET_BAD_TYPE", "Bad socket type specified. Valid types are: udp4, udp6");
        return null;
    }
    fn createSocket(args: []const V) V {
        if (!use_arc) fail("node:dgram requires ARC");
        defer Builtins.release(args);
        const fam = parseType(Builtins.arg(args, 0)) orelse return .undef;
        const ds = allocator.create(DgramSocketObj) catch @panic("out of memory");
        ds.* = .{ .family = fam };
        DgramRuntime.all_sockets.append(allocator, ds) catch @panic("out of memory");
        if (Builtins.arg(args, 1) == .callable) ds.listeners[1].add(args[1], false);
        return Collection.makeDgramSocket(ds);
    }
    fn getProperty(ds: *const DgramSocketObj, name: []const u8) V {
        _ = ds;
        for ([_][]const u8{ "bind", "address", "send", "close", "on", "once", "off", "removeListener" }) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        return .undef;
    }
    fn bindSocket(base: V, port: u16, host_opt: ?[]const u8, cb: ?V) bool {
        const ds = base.collection.dgram_socket.?;
        const host = host_opt orelse if (ds.family == .ip4) "0.0.0.0" else "::";
        const addr = resolveHostIp(host, port, ds.family) catch {
            _ = UrlParamsBuiltin.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid bind address");
            return false;
        };
        const sock = addr.bind(global_io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (ds.listeners[3].items.items.len == 0) {
                _ = UrlParamsBuiltin.throwCodeError("Error", code, "Failed to bind UDP socket");
                return false;
            }
            const ev = makeNetErr(code, "bind", "Failed to bind UDP socket");
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return false;
        };
        ds.socket = sock;
        ds.bound_addr = sock.address;
        ds.bound = true;
        ds.closed = false;
        ds.emit_listening = true;
        ds.stopping.store(false, .release);
        ds.recv_thread = std.Thread.spawn(.{}, DgramSocketObj.recvWorker, .{ds}) catch @panic("thread spawn failed");
        if (std.mem.indexOfScalar(*Collection, DgramRuntime.active_sockets.items, base.collection) == null) DgramRuntime.active_sockets.append(allocator, base.read().collection) catch @panic("out of memory");
        if (cb) |f| ds.listeners[0].add(f, true);
        return true;
    }
    fn handleBind(base: V, args: []const V) V {
        const ds = base.collection.dgram_socket.?;
        if (ds.bound) return UrlParamsBuiltin.throwCodeError("Error", "ERR_SOCKET_ALREADY_BOUND", "Socket is already bound");
        var port: u16 = 0;
        var host: ?[]const u8 = null;
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0 == .callable) cb = a0 else if (a0 == .collection and a0.collection.kind == .object) {
            if (a0.collection.lookup("port")) |ps| port = NodeHttpClient.parsePortOrThrow(ps.*) orelse return .undef;
            if (a0.collection.lookup("address")) |as| if (as.* == .str and as.str.bytes.len > 0) {
                host = as.str.bytes;
            };
            if (a1 == .callable) cb = a1;
        } else {
            if (a0 != .undef and a0 != .nil) port = NodeHttpClient.parsePortOrThrow(a0) orelse return .undef;
            if (a1 == .callable) cb = a1 else {
                if (a1 == .str and a1.str.bytes.len > 0) host = a1.str.bytes;
                if (Builtins.arg(args, 2) == .callable) cb = args[2];
            }
        }
        return if (bindSocket(base, port, host, cb) or pending == null) base.read() else .undef;
    }
    fn failSend(ds: *DgramSocketObj, cb: ?V, code: []const u8, msg: []const u8) V {
        const ev = makeNetErr(code, "send", msg);
        if (cb) |f| {
            defer ev.drop();
            DgramRuntime.schedule(f, ev, null, 1);
            return .undef;
        }
        if (ds.listeners[3].items.items.len > 0) {
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return .undef;
        }
        pending = ev;
        return .undef;
    }
    fn handleSend(base: V, args: []const V) V {
        const ds = base.collection.dgram_socket.?;
        if (ds.closed) return UrlParamsBuiltin.throwCodeError("Error", "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
        const msg_v = Builtins.arg(args, 0);
        const raw: []const u8 = if (msg_v == .str) msg_v.str.bytes else BinaryViews.extractBytes(msg_v) orelse return Flow.throwError("TypeError", "First argument must be a Buffer, TypedArray, DataView, or string");
        var slice = raw;
        var port_v: V = Builtins.arg(args, 1);
        var addr_arg: V = Builtins.arg(args, 2);
        var cb_arg: V = Builtins.arg(args, 3);
        if (args.len >= 4 and args[2] == .num) {
            const off = BinaryViews.parseNonNegInt(args[1], raw.len, "Offset is out of range") orelse return .undef;
            const len = BinaryViews.parseNonNegInt(args[2], raw.len - off, "Length is out of range") orelse return .undef;
            slice = raw[off .. off + len];
            port_v = args[3];
            addr_arg = Builtins.arg(args, 4);
            cb_arg = Builtins.arg(args, 5);
        }
        const port = NodeHttpClient.parsePortOrThrow(port_v) orelse return .undef;
        if (port == 0) return UrlParamsBuiltin.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be > 0 and < 65536");
        var host: []const u8 = if (ds.family == .ip4) "127.0.0.1" else "::1";
        var cb: ?V = null;
        if (addr_arg == .callable) cb = addr_arg else {
            if (addr_arg == .str and addr_arg.str.bytes.len > 0) host = addr_arg.str.bytes;
            if (cb_arg == .callable) cb = cb_arg;
        }
        if (!ds.bound and !bindSocket(base, 0, null, null)) return .undef;
        const dest = resolveHostIp(host, port, ds.family) catch return failSend(ds, cb, "ENOTFOUND", "Failed to resolve destination host");
        ds.socket.?.send(global_io, &dest, slice) catch |err| return failSend(ds, cb, if (err == error.MessageOversize) "EMSGSIZE" else "EHOSTUNREACH", "Failed to send datagram");
        if (cb) |f| DgramRuntime.schedule(f, .nil, num(@floatFromInt(slice.len)), 2);
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const ds = base.collection.dgram_socket.?;
        if (comptime eq(u8, name, "bind")) return handleBind(base, args);
        if (comptime eq(u8, name, "address")) return if (!ds.bound or ds.closed) UrlParamsBuiltin.throwCodeError("Error", "EBADF", "getsockname EBADF") else makeAddrObj(ds.bound_addr);
        if (comptime eq(u8, name, "send")) return handleSend(base, args);
        if (comptime eq(u8, name, "close")) {
            if (!ds.closed) {
                ds.closed = true;
                ds.bound = false;
                ds.stopRecv();
                const active = std.mem.indexOfScalar(*Collection, DgramRuntime.active_sockets.items, base.collection) != null;
                if (Builtins.arg(args, 0) == .callable) if (active) ds.listeners[2].add(args[0], true) else DgramRuntime.schedule(args[0], null, null, 0);
                if (!active) {
                    for (ds.listeners[2].items.items) |it| DgramRuntime.schedule(it.cb, null, null, 0);
                    ds.clearListeners();
                }
            }
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) return NetEventList.applyMethod(name, base, args, &DgramSocketObj.ev_names, &ds.listeners);
        fail("unsupported dgram.Socket method");
    }
};
