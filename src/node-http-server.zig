// Native node:http server runtime: HttpServer, HttpIncoming, HttpServerRes, and worker bridge.
const HttpHeaderPair = struct { name: []u8, value: []u8 };

const PendingExchange = struct {
    const work_alloc = std.heap.smp_allocator;
    method: []u8 = &.{},
    url: []u8 = &.{},
    http_version: []u8 = &.{},
    req_headers: std.ArrayList(HttpHeaderPair) = .empty,
    req_body: []u8 = &.{},
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    res_ready: bool = false,
    aborted: bool = false,
    worker_done: std.atomic.Value(bool) = .init(false),
    refs: std.atomic.Value(u8) = .init(1),
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    res_headers: std.ArrayList(HttpHeaderPair) = .empty,
    res_body: []u8 = &.{},

    fn release(self: *PendingExchange) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        inline for (.{ self.method, self.url, self.http_version, self.req_body, self.status_message, self.res_body }) |s| RtHelpers.freeBytes(work_alloc, s);
        NodeHttpClient.freePairs(work_alloc, &self.req_headers);
        NodeHttpClient.freePairs(work_alloc, &self.res_headers);
        work_alloc.destroy(self);
    }
    fn abort(self: *PendingExchange) void {
        self.mutex.lockUncancelable(global_io);
        self.aborted = true;
        self.cond.signal(global_io);
        self.mutex.unlock(global_io);
    }
};

const HttpIncoming = struct {
    method: []u8 = &.{},
    url: []u8 = &.{},
    http_version: []u8 = &.{},
    status_code: ?u16 = null,
    status_message: ?[]u8 = null,
    headers_obj: V = .undef,
    body: []u8 = &.{},
    delivered: bool = false,
    data_listeners: std.ArrayList(V) = .empty,
    end_listeners: std.ArrayList(V) = .empty,

    fn clearListeners(self: *HttpIncoming) void {
        RtHelpers.clearVLists(.{ &self.data_listeners, &self.end_listeners });
    }
    fn deinit(self: *HttpIncoming) void {
        self.clearListeners();
        inline for (.{ self.method, self.url, self.http_version, self.body }) |s| RtHelpers.freeBytes(allocator, s);
        if (self.status_message) |sm| RtHelpers.freeBytes(allocator, sm);
        self.headers_obj.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpIncoming, target: *Collection) bool {
        if (self.headers_obj.storage()) |n| if (n.reaches(target)) return true;
        return RtHelpers.reachesLists(.{ self.data_listeners.items, self.end_listeners.items }, target);
    }
    fn flushStreamEvents(self: *HttpIncoming) void {
        if (self.delivered) return;
        self.delivered = true;
        var data_cbs = self.data_listeners;
        self.data_listeners = .empty;
        defer RtHelpers.dropList(&data_cbs);
        if (self.body.len > 0) for (data_cbs.items) |cb| {
            if (pending != null) break;
            cb.callable.call(&.{BufferBuiltin.makeFromRaw(allocator.dupe(u8, self.body) catch @panic("out of memory"), true)}).drop();
            if (pending == null) Microtasks.drainTick();
        };
        var end_cbs = self.end_listeners;
        self.end_listeners = .empty;
        defer RtHelpers.dropList(&end_cbs);
        if (pending == null) RtHelpers.callListeners(end_cbs.items, &.{});
        self.clearListeners();
    }
};

const HttpServerRes = struct {
    const work_alloc = std.heap.smp_allocator;
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: std.ArrayList(u8) = .empty,
    headers_sent: bool = false,
    writable_ended: bool = false,
    exchange: ?*PendingExchange = null,

    fn deinit(self: *HttpServerRes) void {
        if (self.exchange) |ex| {
            if (!self.writable_ended) ex.abort();
            self.exchange = null;
            ex.release();
        }
        RtHelpers.freeBytes(allocator, self.status_message);
        NodeHttpClient.freePairs(allocator, &self.headers);
        self.body.deinit(allocator);
        allocator.destroy(self);
    }
    fn finish(self: *HttpServerRes) void {
        const ex = self.exchange orelse return;
        const U = NodeHttpClient;
        ex.mutex.lockUncancelable(global_io);
        ex.status_code = self.status_code;
        ex.status_message = U.dupeBytes(work_alloc, self.status_message);
        for (self.headers.items) |h| ex.res_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        ex.res_body = U.dupeBytes(work_alloc, self.body.items);
        ex.res_ready = true;
        ex.cond.signal(global_io);
        ex.mutex.unlock(global_io);
        self.exchange = null;
        ex.release();
    }
};

const HttpServer = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const ConnSlot = struct {
        thread: std.Thread = undefined,
        done: std.atomic.Value(bool) = .init(false),
        active_ex: ?*PendingExchange = null,
    };

    request_listeners: std.ArrayList(V) = .empty,
    listening_listeners: std.ArrayList(V) = .empty,
    close_listeners: std.ArrayList(V) = .empty,
    error_listeners: std.ArrayList(V) = .empty,
    listening: bool = false,
    closed: bool = false,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    bound_host: []u8 = &.{},
    bound_port: u16 = 0,
    net_server: ?std.Io.net.Server = null,
    accept_thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    incoming_queue: std.ArrayList(*PendingExchange) = .empty,
    conn_slots: std.ArrayList(*ConnSlot) = .empty,

    fn clearListeners(self: *HttpServer) void {
        RtHelpers.clearVLists(.{ &self.request_listeners, &self.listening_listeners, &self.close_listeners, &self.error_listeners });
    }
    fn stopAccept(self: *HttpServer) void {
        self.stopping.store(true, .release);
        if (self.accept_thread) |t| {
            const wake: std.Io.net.IpAddress = switch (self.bound_addr) {
                .ip4 => |ip4| if (std.mem.eql(u8, &ip4.bytes, &.{ 0, 0, 0, 0 })) .{ .ip4 = .loopback(ip4.port) } else self.bound_addr,
                .ip6 => |ip6| if (std.mem.eql(u8, &ip6.bytes, &([1]u8{0} ** 16))) .{ .ip6 = .loopback(ip6.port) } else self.bound_addr,
            };
            const dummy = wake.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
            t.join();
            self.accept_thread = null;
            if (dummy) |d| d.close(global_io);
        }
        if (self.net_server) |*ns| {
            ns.deinit(global_io);
            self.net_server = null;
        }
    }
    fn reapConns(self: *HttpServer, force: bool) bool {
        var slots: std.ArrayList(*ConnSlot) = .empty;
        defer slots.deinit(work_alloc);
        self.queue_mutex.lockUncancelable(global_io);
        var i: usize = 0;
        while (i < self.conn_slots.items.len) {
            if (force or self.conn_slots.items[i].done.load(.acquire)) {
                const slot = self.conn_slots.swapRemove(i);
                if (force) if (slot.active_ex) |ex| ex.abort();
                slots.append(work_alloc, slot) catch @panic("out of memory");
            } else {
                i += 1;
            }
        }
        const idle = self.conn_slots.items.len == 0 and self.incoming_queue.items.len == 0;
        self.queue_mutex.unlock(global_io);
        for (slots.items) |slot| {
            slot.thread.join();
            work_alloc.destroy(slot);
        }
        return idle;
    }
    fn forceStop(self: *HttpServer) void {
        self.stopAccept();
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.incoming_queue;
        self.incoming_queue = .empty;
        self.queue_mutex.unlock(global_io);
        for (queued.items) |ex| {
            ex.abort();
            ex.release();
        }
        queued.deinit(work_alloc);
        _ = self.reapConns(true);
    }
    fn deinit(self: *HttpServer) void {
        if (std.mem.indexOfScalar(*HttpServer, HttpServerRuntime.all_servers.items, self)) |i| _ = HttpServerRuntime.all_servers.swapRemove(i);
        self.forceStop();
        self.clearListeners();
        RtHelpers.freeBytes(allocator, self.bound_host);
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpServer, target: *Collection) bool {
        return RtHelpers.reachesLists(.{ self.request_listeners.items, self.listening_listeners.items, self.close_listeners.items, self.error_listeners.items }, target);
    }
    fn acceptWorker(srv: *HttpServer) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            if (srv.stopping.load(.acquire)) {
                stream.close(global_io);
                break;
            }
            const slot = work_alloc.create(ConnSlot) catch {
                stream.close(global_io);
                continue;
            };
            slot.* = .{};
            srv.queue_mutex.lockUncancelable(global_io);
            const spawned = if (!srv.stopping.load(.acquire)) std.Thread.spawn(.{}, connWorker, .{ srv, slot, stream }) catch null else null;
            if (spawned) |t| {
                slot.thread = t;
                srv.conn_slots.append(work_alloc, slot) catch @panic("out of memory");
            } else {
                work_alloc.destroy(slot);
                stream.close(global_io);
            }
            srv.queue_mutex.unlock(global_io);
        }
    }
    fn writeResponse(w: *std.Io.Writer, ex: *const PendingExchange, is_head: bool) void {
        const phrase = if (ex.status_message.len > 0) ex.status_message else NodeHttpServer.statusPhrase(ex.status_code);
        w.print("HTTP/1.1 {d} {s}\r\n", .{ ex.status_code, phrase }) catch return;
        var flags: [3]bool = .{ false, false, false };
        for (ex.res_headers.items) |h| {
            inline for (.{ "content-length", "transfer-encoding", "connection" }, 0..) |nm, k| flags[k] = flags[k] or std.ascii.eqlIgnoreCase(h.name, nm);
            var vecs: [4][]const u8 = .{ h.name, ": ", h.value, "\r\n" };
            w.writeVecAll(&vecs) catch return;
        }
        const no_body = (ex.status_code >= 100 and ex.status_code < 200) or ex.status_code == 204 or ex.status_code == 304;
        if (!flags[0] and !flags[1] and !no_body) w.print("Content-Length: {d}\r\n", .{ex.res_body.len}) catch return;
        if (!flags[2]) w.writeAll("Connection: close\r\n") catch return;
        w.writeAll("\r\n") catch return;
        if (!is_head and !no_body and ex.res_body.len > 0) w.writeAll(ex.res_body) catch return;
        w.flush() catch return;
    }
    fn connWorker(srv: *HttpServer, slot: *ConnSlot, stream: std.Io.net.Stream) void {
        defer slot.done.store(true, .release);
        defer stream.close(global_io);
        var read_buf: [16384]u8 = undefined;
        var write_buf: [8192]u8 = undefined;
        var sr = stream.reader(global_io, &read_buf);
        var sw = stream.writer(global_io, &write_buf);
        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
        var req = http_srv.receiveHead() catch return;
        const ex = work_alloc.create(PendingExchange) catch @panic("out of memory");
        ex.* = .{};
        defer ex.release();
        defer ex.worker_done.store(true, .release);
        const U = NodeHttpClient;
        ex.method = U.dupeBytes(work_alloc, @tagName(req.head.method));
        ex.url = U.dupeBytes(work_alloc, req.head.target);
        ex.http_version = U.dupeBytes(work_alloc, if (req.head.version == .@"HTTP/1.0") "1.0" else "1.1");
        var hit = req.iterateHeaders();
        while (hit.next()) |h| ex.req_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        const is_head = req.head.method == .HEAD;
        if (req.head.expect != null) {
            req.writeExpectContinue() catch return;
            sw.interface.flush() catch return;
        }
        if (req.head.transfer_encoding == .chunked or (req.head.content_length orelse 0) > 0) {
            var body_buf: [4096]u8 = undefined;
            ex.req_body = http_srv.reader.bodyReader(&body_buf, req.head.transfer_encoding, req.head.content_length).allocRemaining(work_alloc, .limited(max_body_bytes)) catch return;
        }
        srv.queue_mutex.lockUncancelable(global_io);
        if (srv.stopping.load(.acquire)) {
            srv.queue_mutex.unlock(global_io);
            return;
        }
        slot.active_ex = ex;
        ex.refs.store(2, .release);
        srv.incoming_queue.append(work_alloc, ex) catch @panic("out of memory");
        srv.queue_mutex.unlock(global_io);
        defer {
            srv.queue_mutex.lockUncancelable(global_io);
            slot.active_ex = null;
            srv.queue_mutex.unlock(global_io);
        }
        ex.mutex.lockUncancelable(global_io);
        while (!ex.res_ready and !ex.aborted) ex.cond.waitUncancelable(global_io, &ex.mutex);
        const ready = ex.res_ready and !ex.aborted;
        ex.mutex.unlock(global_io);
        if (ready) writeResponse(&sw.interface, ex, is_head);
    }
};

const HttpServerRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    var active_servers: std.ArrayList(*Collection) = .empty;
    var all_servers: std.ArrayList(*HttpServer) = .empty;

    const scheduleCallback = RtHelpers.scheduleCallback;
    fn hasActive() bool {
        return active_servers.items.len > 0;
    }
    fn dispatchExchange(srv: *HttpServer, ex: *PendingExchange) void {
        const U = NodeHttpClient;
        const inc = allocator.create(HttpIncoming) catch @panic("out of memory");
        inc.* = .{ .method = U.dupeBytes(allocator, ex.method), .url = U.dupeBytes(allocator, ex.url), .http_version = U.dupeBytes(allocator, ex.http_version), .headers_obj = U.buildHeadersObj(ex.req_headers.items), .body = U.dupeBytes(allocator, ex.req_body) };
        const res = allocator.create(HttpServerRes) catch @panic("out of memory");
        res.* = .{ .exchange = ex };
        const inc_v = Collection.makeHttpIncoming(inc);
        const res_v = Collection.makeHttpServerRes(res);
        defer inc_v.drop();
        defer res_v.drop();
        var snap: std.ArrayList(V) = .empty;
        defer U.dropList(&snap);
        for (srv.request_listeners.items) |cb| snap.append(allocator, cb.read()) catch @panic("out of memory");
        U.callListeners(snap.items, &.{ inc_v, res_v });
        if (pending == null) inc.flushStreamEvents() else inc.clearListeners();
    }
    fn poll() bool {
        var did_work = false;
        if (pending != null) return did_work;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        defer for (snap.items) |c| c.drop();
        for (active_servers.items) |c| snap.append(allocator, c.read().collection) catch @panic("out of memory");
        for (snap.items) |srv_col| {
            if (pending != null) break;
            const srv = srv_col.http_server.?;
            _ = srv.reapConns(false);
            srv.queue_mutex.lockUncancelable(global_io);
            var batch = srv.incoming_queue;
            srv.incoming_queue = .empty;
            srv.queue_mutex.unlock(global_io);
            defer batch.deinit(work_alloc);
            if (batch.items.len > 0) did_work = true;
            for (batch.items) |ex| if (pending != null) {
                ex.abort();
                ex.release();
            } else dispatchExchange(srv, ex);
            if (srv.reapConns(false) and srv.closed and pending == null) {
                for (srv.close_listeners.items) |cb| scheduleCallback(cb, null);
                srv.clearListeners();
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |idx| active_servers.orderedRemove(idx).drop();
                did_work = true;
            }
        }
        return did_work;
    }
    fn cleanup() void {
        var servers = active_servers;
        active_servers = .empty;
        for (servers.items) |c| {
            c.http_server.?.forceStop();
            c.http_server.?.clearListeners();
            c.drop();
        }
        servers.deinit(allocator);
        while (all_servers.items.len > 0) all_servers.pop().?.clearListeners();
        all_servers.deinit(allocator);
        all_servers = .empty;
    }
};

const NodeHttpServer = struct {
    const eq = std.mem.eql;

    fn statusPhrase(code: u16) []const u8 {
        if (code == 300) return "Multiple Choices";
        if (code == 418) return "I'm a Teapot";
        if (code <= 1023) if (@as(std.http.Status, @enumFromInt(@as(u10, @intCast(code)))).phrase()) |p| return p;
        return "unknown";
    }
    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);
        const srv = allocator.create(HttpServer) catch @panic("out of memory");
        srv.* = .{};
        HttpServerRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const cb = if (Builtins.arg(args, 0) == .callable) Builtins.arg(args, 0) else Builtins.arg(args, 1);
        if (cb == .callable) srv.request_listeners.append(allocator, cb.read()) catch @panic("out of memory");
        return Collection.makeHttpServer(srv);
    }
    fn serverGetProperty(s: *const HttpServer, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(s.listening);
        if (eq(u8, name, "listen") or eq(u8, name, "close") or eq(u8, name, "address") or eq(u8, name, "on")) fail("http.Server methods require direct calls");
        return .undef;
    }
    fn serverListen(base: V, args: []const V) V {
        const srv = base.collection.http_server.?;
        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;
        const addr = if (std.ascii.eqlIgnoreCase(spec.host, "localhost")) std.Io.net.IpAddress{ .ip4 = .loopback(spec.port) } else std.Io.net.IpAddress.parse(spec.host, spec.port) catch return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (srv.error_listeners.items.len == 0) return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("Failed to listen on address"), str("code"), str(code) });
            ev.collection.is_error = true;
            defer ev.drop();
            for (srv.error_listeners.items) |ecb| RtHelpers.scheduleCallback(ecb, ev);
            return base.read();
        };
        srv.net_server = net_srv;
        srv.bound_addr = net_srv.socket.address;
        srv.bound_port = srv.bound_addr.getPort();
        RtHelpers.adoptStr(&srv.bound_host, switch (srv.bound_addr) {
            .ip4 => |ip4| std.fmt.allocPrint(allocator, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch @panic("out of memory"),
            .ip6 => |ip6| std.fmt.allocPrint(allocator, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = ip6.bytes, .interface_name = null }}) catch @panic("out of memory"),
        });
        srv.stopping.store(false, .release);
        srv.listening = true;
        srv.closed = false;
        srv.accept_thread = std.Thread.spawn(.{}, HttpServer.acceptWorker, .{srv}) catch @panic("thread spawn failed");
        if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.collection) == null) HttpServerRuntime.active_servers.append(allocator, base.read().collection) catch @panic("out of memory");
        if (spec.cb) |f| RtHelpers.scheduleCallback(f, null);
        for (srv.listening_listeners.items) |f| RtHelpers.scheduleCallback(f, null);
        RtHelpers.dropList(&srv.listening_listeners);
        return base.read();
    }
    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.collection.http_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(u8, name, "close")) {
            srv.listening = false;
            srv.closed = true;
            srv.stopAccept();
            if (Builtins.arg(args, 0) == .callable) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.collection) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
            return base.read();
        }
        if (comptime eq(u8, name, "address")) return if (!srv.listening) .nil else Collection.make(false, &.{ str("address"), RtHelpers.makeStr(srv.bound_host), str("family"), str(if (srv.bound_addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(srv.bound_port)) });
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Server.on requires event name and callback");
            inline for (.{ .{ "request", &srv.request_listeners }, .{ "listening", &srv.listening_listeners }, .{ "close", &srv.close_listeners }, .{ "error", &srv.error_listeners } }) |p| if (eq(u8, ev.str.bytes, p[0])) p[1].append(allocator, cb.read()) catch @panic("out of memory");
            return base.read();
        }
        if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener")) return base.read();
        fail("unsupported http.Server method");
    }
    fn incomingGetProperty(inc: *const HttpIncoming, name: []const u8) V {
        if (eq(u8, name, "method")) return if (inc.status_code != null) .nil else RtHelpers.makeStr(inc.method);
        if (eq(u8, name, "url")) return if (inc.status_code != null) str("") else RtHelpers.makeStr(inc.url);
        if (eq(u8, name, "httpVersion")) return RtHelpers.makeStr(inc.http_version);
        if (eq(u8, name, "headers")) return inc.headers_obj.read();
        if (eq(u8, name, "statusCode")) return if (inc.status_code) |c| num(@floatFromInt(c)) else .nil;
        if (eq(u8, name, "statusMessage")) return if (inc.status_message) |sm| RtHelpers.makeStr(sm) else .nil;
        if (eq(u8, name, "on")) fail("http.IncomingMessage methods require direct calls");
        return .undef;
    }
    fn incomingMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "resume") or eq(u8, name, "off") or eq(u8, name, "removeListener") or eq(u8, name, "unpipe")) return base.read();
        if (comptime !eq(u8, name, "on") and !eq(u8, name, "once") and !eq(u8, name, "addListener")) fail("unsupported http.IncomingMessage method");
        const inc = base.collection.http_incoming.?;
        const ev = Builtins.arg(args, 0);
        const cb = Builtins.arg(args, 1);
        if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "IncomingMessage.on requires event name and callback");
        if (!inc.delivered) {
            if (eq(u8, ev.str.bytes, "data")) inc.data_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            if (eq(u8, ev.str.bytes, "end")) inc.end_listeners.append(allocator, cb.read()) catch @panic("out of memory");
        }
        return base.read();
    }
    fn incomingSetProperty(inc: *HttpIncoming, name: []const u8, value: V) bool {
        if (eq(u8, name, "url")) {
            RtHelpers.adoptStr(&inc.url, RtHelpers.toWebString(value));
            return true;
        }
        if (eq(u8, name, "method")) {
            RtHelpers.adoptStr(&inc.method, RtHelpers.toWebString(value));
            return true;
        }
        return false;
    }
    fn resGetProperty(res: *const HttpServerRes, name: []const u8) V {
        if (eq(u8, name, "statusCode")) return num(@floatFromInt(res.status_code));
        if (eq(u8, name, "statusMessage")) return if (res.status_message.len > 0) RtHelpers.makeStr(res.status_message) else str(statusPhrase(res.status_code));
        if (eq(u8, name, "headersSent")) return boolean(res.headers_sent);
        if (eq(u8, name, "writableEnded") or eq(u8, name, "finished") or eq(u8, name, "writableFinished")) return boolean(res.writable_ended);
        for ([_][]const u8{ "setHeader", "getHeader", "hasHeader", "removeHeader", "writeHead", "write", "end" }) |m| if (eq(u8, name, m)) fail("http.ServerResponse methods require direct calls");
        return .undef;
    }
    fn resSetProperty(res: *HttpServerRes, name: []const u8, value: V) bool {
        if (eq(u8, name, "statusCode")) {
            const n = NumberBuiltin.toNumber(value);
            if (!std.math.isFinite(n) or n < 100 or n > 999) _ = RtHelpers.throwCodeError("RangeError", "ERR_HTTP_INVALID_STATUS_CODE", "Invalid status code") else res.status_code = @intFromFloat(@trunc(n));
            return true;
        }
        if (eq(u8, name, "statusMessage")) {
            RtHelpers.adoptStr(&res.status_message, RtHelpers.toWebString(value));
            return true;
        }
        return false;
    }
    fn resMethod(comptime name: []const u8, base: V, args: []const V) V {
        const res = base.collection.http_server_res.?;
        const U = NodeHttpClient;
        if (comptime eq(u8, name, "getHeader")) return U.getHeaderFromList(res.headers.items, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getHeaderNames")) {
            const arr = Collection.make(true, &.{});
            arr.collection.items = allocator.alloc(V, res.headers.items.len) catch @panic("out of memory");
            for (res.headers.items, 0..) |h, i| arr.collection.items[i] = RtHelpers.makeStr(h.name);
            return arr;
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener") or eq(u8, name, "off") or eq(u8, name, "removeListener")) return base.read();
        if (comptime eq(u8, name, "hasHeader")) {
            if (Builtins.arg(args, 0) == .str) for (res.headers.items) |h| if (std.ascii.eqlIgnoreCase(h.name, args[0].str.bytes)) return boolean(true);
            return boolean(false);
        }
        if (comptime eq(u8, name, "setHeader") or eq(u8, name, "removeHeader") or eq(u8, name, "writeHead")) {
            if (res.headers_sent) return RtHelpers.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot modify headers after they are sent to the client");
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0) == .str) U.removeHeaderInList(&res.headers, args[0].str.bytes);
                return .undef;
            }
            if (comptime eq(u8, name, "setHeader")) {
                const k = Builtins.arg(args, 0);
                if (k != .str) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string");
                return if (U.setHeaderInList(&res.headers, k.str.bytes, Builtins.arg(args, 1))) base.read() else .undef;
            }
            const n = NumberBuiltin.toNumber(Builtins.arg(args, 0));
            if (!std.math.isFinite(n) or n < 100 or n > 999) return RtHelpers.throwCodeError("RangeError", "ERR_HTTP_INVALID_STATUS_CODE", "Invalid status code");
            res.status_code = @intFromFloat(@trunc(n));
            var hdr_arg = Builtins.arg(args, 1);
            if (hdr_arg == .str) {
                U.replaceStr(&res.status_message, hdr_arg.str.bytes);
                hdr_arg = Builtins.arg(args, 2);
            }
            if (hdr_arg == .collection and hdr_arg.collection.kind == .object and !U.applyHeaderObject(&res.headers, hdr_arg.collection)) return .undef;
            res.headers_sent = true;
            return base.read();
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            const is_end = comptime eq(u8, name, "end");
            if (res.writable_ended) return if (is_end) base.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            const w = U.parseWriteArgs(args, is_end);
            if (!U.appendChunk(&res.body, w.chunk, w.enc)) return .undef;
            res.headers_sent = true;
            if (is_end) {
                res.writable_ended = true;
                res.finish();
            }
            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
            return if (is_end) base.read() else boolean(true);
        }
        fail("unsupported http.ServerResponse method");
    }
};
