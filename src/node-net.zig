// Native node:net runtime: IP helpers, TCP & Unix Domain Socket Server/Socket objects, background workers, and event bridge.
fn isIPv4Str(s: []const u8) bool {
    return if (std.Io.net.Ip4Address.parse(s, 0)) |_| true else |_| false;
}
fn isIPv6Str(s: []const u8) bool {
    if (s.len < 2 or s.len > 45 or std.mem.indexOfScalar(u8, s, ':') == null) return false;
    for (s) |c| if (c == '[' or c == ']' or c == '%') return false;
    if (std.mem.indexOf(u8, s, "::")) |pos| {
        const l = s[0..pos];
        const r = s[pos + 2 ..];
        if (std.mem.indexOf(u8, r, "::") != null or (l.len > 0 and (l[0] == ':' or l[l.len - 1] == ':')) or (r.len > 0 and (r[0] == ':' or r[r.len - 1] == ':'))) return false;
        return (if (l.len == 0) @as(u8, 0) else countIp6Groups(l, false) orelse return false) + (if (r.len == 0) @as(u8, 0) else countIp6Groups(r, true) orelse return false) < 8;
    }
    return s[0] != ':' and s[s.len - 1] != ':' and (countIp6Groups(s, true) orelse return false) == 8;
}
fn formatIp(addr: std.Io.net.IpAddress, buf: *[64]u8) []const u8 {
    return switch (addr) {
        .ip4 => |a| std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ a.bytes[0], a.bytes[1], a.bytes[2], a.bytes[3] }) catch unreachable,
        .ip6 => |a| std.fmt.bufPrint(buf, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = a.bytes, .interface_name = null }}) catch unreachable,
    };
}
fn addrFamily(addr: std.Io.net.IpAddress) []const u8 {
    return if (addr == .ip4) "IPv4" else "IPv6";
}
fn addrPort(addr: std.Io.net.IpAddress) u16 {
    return addr.getPort();
}
fn netWakeLoop() void {
    if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
}

const NetServerObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "listening", "connection", "close", "error" };
    const Flags = packed struct { half_open: bool = false, listening: bool = false, closed: bool = false, emit_listening: bool = false };

    listeners: [4]NetEventList = @splat(.{}),
    f: Flags = .{},
    pending_err: V = .undef,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    unix_path: []u8 = &.{},
    unix_fs_path: []u8 = &.{},
    net_server: ?std.Io.net.Server = null,
    accept_thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    accepted: std.ArrayList(std.Io.net.Stream) = .empty,

    fn clearListeners(self: *NetServerObj) void {
        NetEventList.clearAll(&self.listeners);
        self.pending_err.replace(.undef);
    }
    fn reaches(self: *const NetServerObj, target: *Collection) bool {
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or NetEventList.reachesAll(&self.listeners, target);
    }
    fn stop(self: *NetServerObj, drain: bool) void {
        self.stopping.store(true, .release);
        if (self.accept_thread) |t| {
            const dummy = if (self.unix_fs_path.len > 0) NetUnix.wakeUnixServer(self.unix_fs_path) else wakeLoopbackAddr(self.bound_addr).connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
            t.join();
            if (dummy) |d| d.close(global_io);
        }
        self.accept_thread = null;
        if (self.net_server) |*ns| ns.deinit(global_io);
        self.net_server = null;
        if (self.unix_fs_path.len > 0) {
            NetUnix.unlinkSocket(self.unix_fs_path);
            work_alloc.free(self.unix_fs_path);
            self.unix_fs_path = &.{};
        }
        if (!drain) return;
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.accepted;
        self.accepted = .empty;
        self.queue_mutex.unlock(global_io);
        for (queued.items) |s| s.close(global_io);
        queued.deinit(work_alloc);
    }
    fn deinit(self: *NetServerObj) void {
        if (std.mem.indexOfScalar(*NetServerObj, NetRuntime.all_servers.items, self)) |i| _ = NetRuntime.all_servers.swapRemove(i);
        self.stop(true);
        RtHelpers.freeBytes(allocator, self.unix_path);
        self.unix_path = &.{};
        self.clearListeners();
        allocator.destroy(self);
    }
    fn acceptWorker(srv: *NetServerObj) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            srv.queue_mutex.lockUncancelable(global_io);
            const ok = !srv.stopping.load(.acquire) and (srv.accepted.append(work_alloc, stream) catch null) != null;
            srv.queue_mutex.unlock(global_io);
            if (ok) netWakeLoop() else stream.close(global_io);
        }
    }
};

const NetSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "connect", "data", "end", "close", "error" };
    const Flags = packed struct { half_open: bool = false, has_conn: bool = false, connecting: bool = false, readable: bool = false, writable: bool = false, write_ended: bool = false, destroyed: bool = false, end_emitted: bool = false, had_err: bool = false, is_unix: bool = false };

    listeners: [5]NetEventList = @splat(.{}),
    f: Flags = .{},
    pending_err: V = .undef,
    encoding: ?BufferEncoding = null,
    remote_addr: ?std.Io.net.IpAddress = null,
    local_addr: ?std.Io.net.IpAddress = null,
    bytes_read: usize = 0,
    bytes_written: usize = 0,
    buffered_in: std.ArrayList([]u8) = .empty,
    worker_thread: ?std.Thread = null,
    target_host: []u8 = &.{},
    target_unix_path: []u8 = &.{},
    target_port: u16 = 0,
    io_mutex: std.Io.Mutex = .init,
    stream: ?std.Io.net.Stream = null,
    connected: bool = false,
    pending_end: bool = false,
    out_queue: std.ArrayList(u8) = .empty,
    ev_mutex: std.Io.Mutex = .init,
    in_chunks: std.ArrayList([]u8) = .empty,
    connect_ok: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    reader_done: std.atomic.Value(bool) = .init(false),
    eof: bool = false,
    err_code: ?[]const u8 = null,
    err_syscall: []const u8 = "read",
    err_msg: []u8 = &.{},

    fn clearListeners(self: *NetSocketObj) void {
        NetEventList.clearAll(&self.listeners);
        self.pending_err.replace(.undef);
    }
    fn reaches(self: *const NetSocketObj, target: *Collection) bool {
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or NetEventList.reachesAll(&self.listeners, target);
    }
    fn readyStateStr(self: *const NetSocketObj) []const u8 {
        return if (self.f.connecting) "opening" else if (self.f.readable and self.f.writable) "open" else if (self.f.readable) "readOnly" else if (self.f.writable) "writeOnly" else "closed";
    }
    fn markClosed(self: *NetSocketObj) void {
        self.f = .{ .half_open = self.f.half_open, .has_conn = self.f.has_conn, .write_ended = true, .destroyed = true, .end_emitted = self.f.end_emitted, .had_err = self.f.had_err, .is_unix = self.f.is_unix };
    }
    fn setErrCode(self: *NetSocketObj, syscall: []const u8, code: []const u8) bool {
        self.ev_mutex.lockUncancelable(global_io);
        defer self.ev_mutex.unlock(global_io);
        if (self.err_code == null) {
            self.err_code = code;
            self.err_syscall = syscall;
            self.err_msg = std.fmt.allocPrint(work_alloc, "{s} {s}", .{ syscall, code }) catch @panic("out of memory");
        }
        return false;
    }
    fn setError(self: *NetSocketObj, syscall: []const u8, err: anyerror) bool {
        return self.setErrCode(syscall, mapNetErr(err));
    }
    fn requestStop(self: *NetSocketObj) void {
        self.stopping.store(true, .release);
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.stream) |s| s.shutdown(global_io, .both) catch {};
    }
    fn stop(self: *NetSocketObj, _: bool) void {
        self.requestStop();
        if (self.worker_thread) |t| t.join();
        if (self.stream) |s| s.close(global_io);
        self.worker_thread = null;
        self.stream = null;
        self.f.has_conn = false;
        self.connected = false;
        inline for (.{ &self.target_host, &self.target_unix_path, &self.err_msg }) |p| {
            RtHelpers.freeBytes(work_alloc, p.*);
            p.* = &.{};
        }
        self.out_queue.clearAndFree(work_alloc);
        for (self.in_chunks.items) |c| work_alloc.free(c);
        self.in_chunks.clearAndFree(work_alloc);
    }
    fn deinit(self: *NetSocketObj) void {
        if (std.mem.indexOfScalar(*NetSocketObj, NetRuntime.all_sockets.items, self)) |i| _ = NetRuntime.all_sockets.swapRemove(i);
        self.stop(true);
        self.clearListeners();
        for (self.buffered_in.items) |c| allocator.free(c);
        self.buffered_in.deinit(allocator);
        allocator.destroy(self);
    }
    fn flushBuffered(self: *NetSocketObj) void {
        while (self.buffered_in.items.len > 0 and pending == null and self.listeners[1].items.items.len > 0) {
            const raw = self.buffered_in.orderedRemove(0);
            const v = if (self.encoding) |e| BufferBuiltin.decodeBytes(raw, e) else BufferBuiltin.makeFromRaw(raw, true);
            if (self.encoding != null) allocator.free(raw);
            defer v.drop();
            self.listeners[1].emit(&.{v});
        }
    }
    fn connectPhase(self: *NetSocketObj) bool {
        var remote_ip: ?std.Io.net.IpAddress = null;
        const stream = if (self.f.is_unix) NetUnix.connectUnix(self.target_unix_path) catch |err| return self.setErrCode("connect", NetUnix.mapConnectErr(err)) else blk: {
            remote_ip = resolveHostIp(self.target_host, self.target_port, null) catch |err| return self.setError("getaddrinfo", err);
            break :blk remote_ip.?.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch |err| return self.setError("connect", err);
        };
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.stopping.load(.acquire)) {
            stream.close(global_io);
            return false;
        }
        self.stream = stream;
        self.connected = true;
        self.remote_addr = remote_ip;
        self.local_addr = if (remote_ip) |addr| effectiveLocalAddr(stream.socket.address, addr) else null;
        self.connect_ok.store(true, .release);
        netWakeLoop();
        if (self.out_queue.items.len > 0) writeTcpStream(stream, self.out_queue.items) catch |err| {
            _ = self.setError("write", err);
        };
        self.out_queue.clearAndFree(work_alloc);
        if (self.pending_end) {
            self.pending_end = false;
            stream.shutdown(global_io, .send) catch {};
        }
        return true;
    }
    fn socketWorker(sock: *NetSocketObj) void {
        defer {
            sock.reader_done.store(true, .release);
            netWakeLoop();
        }
        if ((sock.target_host.len > 0 or sock.target_unix_path.len > 0) and !sock.connectPhase()) return;
        const s = sock.stream orelse return;
        var rbuf: [8192]u8 = undefined;
        if (comptime @import("builtin").os.tag == .windows) {
            if (sock.f.is_unix or comptime feat.cp_ipc) return readUnixStreamWindows(sock, s, &rbuf);
        }
        var sr = s.reader(global_io, &rbuf);
        while (!sock.stopping.load(.acquire)) {
            const chunk = sr.interface.peekGreedy(1) catch |err| {
                if (err == error.EndOfStream) sock.eof = true else if (!sock.stopping.load(.acquire)) _ = sock.setError("read", sr.err orelse error.ConnectionResetByPeer);
                break;
            };
            const copy = work_alloc.dupe(u8, chunk) catch @panic("out of memory");
            sr.interface.toss(chunk.len);
            sock.ev_mutex.lockUncancelable(global_io);
            sock.in_chunks.append(work_alloc, copy) catch @panic("out of memory");
            sock.ev_mutex.unlock(global_io);
            netWakeLoop();
        }
    }
};

const NetRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    var active_servers: std.ArrayList(*Collection) = .empty;
    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_servers: std.ArrayList(*NetServerObj) = .empty;
    var all_sockets: std.ArrayList(*NetSocketObj) = .empty;

    fn hasActive() bool {
        return active_servers.items.len > 0 or active_sockets.items.len > 0;
    }
    fn addActive(list: *std.ArrayList(*Collection), col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, list.items, col) == null) list.append(allocator, col.read().collection) catch @panic("out of memory");
    }
    fn acceptStream(srv: *NetServerObj, stream: std.Io.net.Stream) void {
        const u = srv.unix_path.len > 0;
        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{ .f = .{ .half_open = srv.f.half_open, .has_conn = true, .readable = true, .writable = true, .is_unix = u }, .remote_addr = if (u) null else stream.socket.address, .local_addr = if (u) null else effectiveLocalAddr(srv.bound_addr, stream.socket.address), .stream = stream, .connected = true };
        all_sockets.append(allocator, sock) catch @panic("out of memory");
        const sock_v = Collection.makeNetSocket(sock);
        defer sock_v.drop();
        addActive(&active_sockets, sock_v.collection);
        srv.listeners[1].emit(&.{sock_v});
        if (pending != null or sock.f.destroyed) sock.reader_done.store(true, .release) else sock.worker_thread = std.Thread.spawn(.{}, NetSocketObj.socketWorker, .{sock}) catch @panic("thread spawn failed");
    }
    fn deliverPendingErr(err_slot: *V, list: *NetEventList) void {
        const ev = err_slot.*;
        err_slot.* = .undef;
        if (pending != null) ev.drop() else if (list.items.items.len == 0) pending = ev else {
            defer ev.drop();
            list.emit(&.{ev});
        }
    }
    fn pollServer(srv_col: *Collection) bool {
        const srv = srv_col.data.net_server.?;
        if (srv.pending_err != .undef) {
            deliverPendingErr(&srv.pending_err, &srv.listeners[3]);
            if (!srv.f.listening) {
                srv.clearListeners();
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |i| active_servers.orderedRemove(i).drop();
            }
            return true;
        }
        var did = srv.f.emit_listening;
        if (srv.f.emit_listening) {
            srv.f.emit_listening = false;
            srv.listeners[0].emit(&.{});
        }
        srv.queue_mutex.lockUncancelable(global_io);
        var batch = srv.accepted;
        srv.accepted = .empty;
        srv.queue_mutex.unlock(global_io);
        defer batch.deinit(work_alloc);
        if (batch.items.len > 0) did = true;
        for (batch.items) |stream| if (pending != null or srv.f.closed) stream.close(global_io) else acceptStream(srv, stream);
        if (pending == null and srv.f.closed) {
            srv.listeners[2].emit(&.{});
            srv.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |i| active_servers.orderedRemove(i).drop();
            return true;
        }
        return did;
    }
    fn finishSocketClose(sock_col: *Collection, sock: *NetSocketObj) void {
        sock.stop(true);
        sock.markClosed();
        if (sock.pending_err != .undef) {
            sock.f.had_err = true;
            deliverPendingErr(&sock.pending_err, &sock.listeners[4]);
        }
        if (pending == null) sock.listeners[3].emit(&.{boolean(sock.f.had_err)});
        sock.clearListeners();
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, sock_col)) |i| active_sockets.orderedRemove(i).drop();
    }
    fn pollSocket(sock_col: *Collection) bool {
        const sock = sock_col.data.net_socket.?;
        if (!sock.f.has_conn) {
            if (sock.f.destroyed) finishSocketClose(sock_col, sock);
            return sock.f.destroyed;
        }
        var did = false;
        if (sock.connect_ok.swap(false, .acq_rel) and !sock.f.destroyed) {
            sock.f.connecting = false;
            sock.f.readable = true;
            sock.f.writable = !sock.f.write_ended;
            sock.listeners[0].emit(&.{});
            did = true;
        }
        while (true) {
            const done = sock.reader_done.load(.acquire);
            sock.ev_mutex.lockUncancelable(global_io);
            var chunks = sock.in_chunks;
            sock.in_chunks = .empty;
            sock.ev_mutex.unlock(global_io);
            defer chunks.deinit(work_alloc);
            if (chunks.items.len == 0) {
                if (!done) return did;
                break;
            }
            for (chunks.items) |c| {
                defer work_alloc.free(c);
                if (pending == null and !sock.f.destroyed) {
                    sock.bytes_read += c.len;
                    sock.buffered_in.append(allocator, allocator.dupe(u8, c) catch @panic("out of memory")) catch @panic("out of memory");
                    sock.flushBuffered();
                    did = true;
                }
            }
        }
        if (sock.err_code) |code| {
            if (pending == null and sock.pending_err == .undef) sock.pending_err = makeNetErr(code, sock.err_syscall, sock.err_msg);
        } else {
            if (sock.eof and !sock.f.end_emitted and !sock.f.destroyed) {
                sock.f.readable = false;
                sock.f.end_emitted = true;
                if (pending == null) sock.flushBuffered();
                if (pending == null) sock.listeners[2].emit(&.{});
                did = true;
            }
            if (sock.f.half_open and sock.f.writable and !sock.f.destroyed) {
                if (sock.worker_thread) |t| t.join();
                sock.worker_thread = null;
                return did;
            }
            if (sock.stream) |s| if (!sock.f.write_ended) s.shutdown(global_io, .send) catch {};
        }
        finishSocketClose(sock_col, sock);
        return true;
    }
    fn poll() bool {
        var did = false;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        inline for (.{ .{ &active_servers, pollServer }, .{ &active_sockets, pollSocket } }) |p| {
            snap.clearRetainingCapacity();
            for (p[0].items) |c| snap.append(allocator, c.read().collection) catch @panic("out of memory");
            for (snap.items) |c| {
                defer c.drop();
                if (pending == null and p[1](c)) did = true;
            }
        }
        return did;
    }
    fn cleanup() void {
        inline for (.{ .{ &active_servers, &all_servers, "net_server" }, .{ &active_sockets, &all_sockets, "net_socket" } }) |p| {
            var list = p[0].*;
            p[0].* = .empty;
            for (list.items) |c| {
                @field(c.data, p[2]).?.stop(true);
                @field(c.data, p[2]).?.clearListeners();
                c.drop();
            }
            list.deinit(allocator);
            while (p[1].items.len > 0) p[1].pop().?.clearListeners();
            p[1].clearAndFree(allocator);
        }
    }
};

const NodeNet = struct {
    const eq = std.mem.eql;

    fn isIP(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (a0 != .str) return num(0);
        return if (isIPv4Str(a0.str.bytes)) num(4) else if (isIPv6Str(a0.str.bytes)) num(6) else num(0);
    }
    fn isIPv4(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0) == .str and isIPv4Str(args[0].str.bytes));
    }
    fn isIPv6(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0) == .str and isIPv6Str(args[0].str.bytes));
    }
    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const srv = allocator.create(NetServerObj) catch @panic("out of memory");
        const a0 = Builtins.arg(args, 0);
        const half = a0 == .collection and a0.collection.kind == .object and if (a0.collection.lookup("allowHalfOpen")) |s| (s.* == .boolean and s.boolean) else false;
        srv.* = .{ .f = .{ .half_open = half } };
        NetRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const cb = if (a0 == .callable) a0 else Builtins.arg(args, 1);
        if (cb == .callable) srv.listeners[1].add(cb, false);
        return Collection.makeNetServer(srv);
    }
    fn socketNew(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        const half = a0 == .collection and a0.collection.kind == .object and if (a0.collection.lookup("allowHalfOpen")) |s| (s.* == .boolean and s.boolean) else false;
        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{ .f = .{ .half_open = half } };
        NetRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        return Collection.makeNetSocket(sock);
    }
    fn startConnect(base: V, args: []const V) V {
        const sock = base.collection.data.net_socket.?;
        const target = NetUnix.parseConnectTarget(args) orelse return .undef;
        if (sock.f.has_conn or sock.f.destroyed) return base.read();
        sock.f.has_conn = true;
        sock.f.connecting = true;
        sock.f.is_unix = (target == .unix);
        if (target == .tcp) {
            if (target.tcp.cb) |f| sock.listeners[0].add(f, true);
            sock.target_host = RtHelpers.dupeBytes(NetSocketObj.work_alloc, target.tcp.host);
            sock.target_port = target.tcp.port;
        } else {
            if (target.unix.cb) |f| sock.listeners[0].add(f, true);
            sock.target_unix_path = NetUnix.resolveFsPath(NetSocketObj.work_alloc, target.unix.path);
        }
        NetRuntime.addActive(&NetRuntime.active_sockets, base.collection);
        sock.worker_thread = std.Thread.spawn(.{}, NetSocketObj.socketWorker, .{sock}) catch @panic("thread spawn failed");
        return base.read();
    }
    fn connect(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const sock_v = socketNew(&.{});
        startConnect(sock_v, args).drop();
        if (pending == null) return sock_v;
        sock_v.drop();
        return .undef;
    }
    fn serverGetProperty(srv: *const NetServerObj, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(srv.f.listening);
        for ([_][]const u8{ "listen", "address", "close", "on", "once", "off", "removeListener" }) |m| if (eq(u8, name, m)) fail("net.Server methods require direct calls");
        return .undef;
    }
    fn queueListenErr(srv: *NetServerObj, base: V, code: []const u8) V {
        srv.pending_err.replace(makeNetErr(code, "listen", "Failed to listen on address"));
        NetRuntime.addActive(&NetRuntime.active_servers, base.collection);
        netWakeLoop();
        return base.read();
    }
    fn serverListen(base: V, args: []const V) V {
        const srv = base.collection.data.net_server.?;
        if (srv.f.listening) return RtHelpers.throwCodeError("Error", "ERR_SERVER_ALREADY_LISTEN", "Server is already listening");
        const target = NetUnix.parseListenTarget(args) orelse return .undef;
        const cb: ?V = if (target == .tcp) target.tcp.cb else target.unix.cb;
        if (target == .tcp) {
            const addr = resolveHostIp(target.tcp.host, target.tcp.port, null) catch return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
            srv.net_server = addr.listen(global_io, .{ .reuse_address = true }) catch |err| return queueListenErr(srv, base, if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL");
            RtHelpers.replaceStr(&srv.unix_path, "");
            srv.bound_addr = srv.net_server.?.socket.address;
        } else {
            const fs_path = NetUnix.resolveFsPath(NetServerObj.work_alloc, target.unix.path);
            srv.net_server = NetUnix.listenUnix(fs_path, target.unix.readable_all, target.unix.writable_all) catch |err| {
                RtHelpers.freeBytes(NetServerObj.work_alloc, fs_path);
                return queueListenErr(srv, base, NetUnix.mapListenErr(err));
            };
            RtHelpers.replaceStr(&srv.unix_path, target.unix.path);
            srv.unix_fs_path = fs_path;
        }
        srv.stopping.store(false, .release);
        srv.f = .{ .half_open = srv.f.half_open, .listening = true, .emit_listening = true };
        srv.accept_thread = std.Thread.spawn(.{}, NetServerObj.acceptWorker, .{srv}) catch @panic("thread spawn failed");
        NetRuntime.addActive(&NetRuntime.active_servers, base.collection);
        if (cb) |f| srv.listeners[0].add(f, true);
        netWakeLoop();
        return base.read();
    }
    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.collection.data.net_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(u8, name, "address")) return if (!srv.f.listening) .nil else if (srv.unix_path.len > 0) RtHelpers.makeStr(srv.unix_path) else makeAddrObj(srv.bound_addr);
        if (comptime eq(u8, name, "close")) {
            srv.f = .{ .half_open = srv.f.half_open, .closed = true };
            srv.stop(false);
            netWakeLoop();
            const active = std.mem.indexOfScalar(*Collection, NetRuntime.active_servers.items, base.collection) != null;
            if (Builtins.arg(args, 0) == .callable) if (active) srv.listeners[2].add(args[0], true) else RtHelpers.scheduleCallback(args[0], null);
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) return NetEventList.applyMethod(name, base, args, &NetServerObj.ev_names, &srv.listeners);
        fail("unsupported net.Server method");
    }
    fn socketGetProperty(sock: *const NetSocketObj, name: []const u8) V {
        var buf: [64]u8 = undefined;
        const ok = !sock.f.connecting;
        if (eq(u8, name, "remoteAddress")) return if (ok and sock.remote_addr != null) RtHelpers.makeStr(formatIp(sock.remote_addr.?, &buf)) else .undef;
        if (eq(u8, name, "remotePort")) return if (ok and sock.remote_addr != null) num(@floatFromInt(addrPort(sock.remote_addr.?))) else .undef;
        if (eq(u8, name, "remoteFamily")) return if (ok and sock.remote_addr != null) str(addrFamily(sock.remote_addr.?)) else .undef;
        if (eq(u8, name, "localAddress")) return if (ok and sock.local_addr != null) RtHelpers.makeStr(formatIp(sock.local_addr.?, &buf)) else .undef;
        if (eq(u8, name, "localPort")) return if (ok and sock.local_addr != null) num(@floatFromInt(addrPort(sock.local_addr.?))) else .undef;
        if (eq(u8, name, "bytesRead")) return num(@floatFromInt(sock.bytes_read));
        if (eq(u8, name, "bytesWritten")) return num(@floatFromInt(sock.bytes_written));
        if (eq(u8, name, "destroyed")) return boolean(sock.f.destroyed);
        if (eq(u8, name, "readyState")) return str(sock.readyStateStr());
        for ([_][]const u8{ "connect", "write", "end", "destroy", "setEncoding", "on", "once", "off", "removeListener" }) |m| if (eq(u8, name, m)) fail("net.Socket methods require direct calls");
        return .undef;
    }
    fn socketWriteEnd(base: V, args: []const V, comptime is_end: bool) V {
        const sock = base.collection.data.net_socket.?;
        if (sock.f.write_ended or sock.f.destroyed) return if (is_end) base.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        if (!sock.f.has_conn) return RtHelpers.throwCodeError("Error", "ERR_SOCKET_CLOSED", "Socket is closed");
        sock.bytes_written += buf.items.len;
        if (is_end) {
            sock.f.write_ended = true;
            sock.f.writable = false;
        }
        sock.io_mutex.lockUncancelable(global_io);
        if (!sock.connected) {
            if (buf.items.len > 0) sock.out_queue.appendSlice(NetSocketObj.work_alloc, buf.items) catch @panic("out of memory");
            if (is_end) sock.pending_end = true;
        } else if (sock.stream) |s| if (!sock.stopping.load(.acquire)) {
            if (buf.items.len > 0) writeTcpStream(s, buf.items) catch |err| {
                _ = sock.setError("write", err);
                sock.stopping.store(true, .release);
                s.shutdown(global_io, .both) catch {};
            };
            if (is_end) s.shutdown(global_io, .send) catch {};
        };
        sock.io_mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        return if (is_end) base.read() else boolean(true);
    }
    fn socketMethod(comptime name: []const u8, base: V, args: []const V) V {
        const sock = base.collection.data.net_socket.?;
        if (comptime eq(u8, name, "connect")) return startConnect(base, args);
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) return socketWriteEnd(base, args, comptime eq(u8, name, "end"));
        if (comptime eq(u8, name, "destroy")) {
            if (sock.f.destroyed) return base.read();
            sock.markClosed();
            const ea = Builtins.arg(args, 0);
            if (ea != .undef and ea != .nil) sock.pending_err.replace(ea.read());
            if (sock.f.has_conn) sock.requestStop();
            NetRuntime.addActive(&NetRuntime.active_sockets, base.collection);
            netWakeLoop();
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const a0 = Builtins.arg(args, 0);
            sock.encoding = if (a0 == .undef or a0 == .nil) null else BufferBuiltin.parseEncoding(a0) orelse return Flow.throwError("TypeError", "Unknown encoding");
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const out = NetEventList.applyMethod(name, base, args, &NetSocketObj.ev_names, &sock.listeners);
            if (pending == null and (comptime eq(u8, name, "on") or eq(u8, name, "once")) and eq(u8, args[0].str.bytes, "data")) sock.flushBuffered();
            return out;
        }
        fail("unsupported net.Socket method");
    }
};
