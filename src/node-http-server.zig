// Native node:http server runtime: HttpServer, HttpIncoming, HttpServerRes, and worker bridge.
const HttpHeaderPair = struct { name: []u8, value: []u8 };

const PendingExchange = struct {
    const work_alloc = std.heap.smp_allocator;
    method: []const u8 = &.{},
    url: []u8 = &.{},
    http_version: []const u8 = &.{},
    method_owned: bool = true,
    http_ver_owned: bool = true,
    req_headers: std.ArrayList(HttpHeaderPair) = .empty,
    req_body: []u8 = &.{},
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    res_ready: bool = false,
    aborted: bool = false,
    fast_wait: bool = false,
    wait_state: std.atomic.Value(u8) = .init(0),
    worker_done: std.atomic.Value(bool) = .init(false),
    refs: std.atomic.Value(u8) = .init(1),
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    res_headers: std.ArrayList(HttpHeaderPair) = .empty,
    res_body: []u8 = &.{},

    fn release(self: *PendingExchange) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.method_owned) RtHelpers.freeConstBytes(work_alloc, self.method);
        if (self.http_ver_owned) RtHelpers.freeConstBytes(work_alloc, self.http_version);
        inline for (.{ self.url, self.req_body, self.status_message, self.res_body }) |s| RtHelpers.freeBytes(work_alloc, s);
        NodeHttpClient.freePairs(work_alloc, &self.req_headers);
        NodeHttpClient.freePairs(work_alloc, &self.res_headers);
        work_alloc.destroy(self);
    }
    fn signalFast(self: *PendingExchange, target: u8) void {
        var cur = self.wait_state.load(.acquire);
        while (cur < 2) {
            cur = self.wait_state.cmpxchgWeak(cur, target, .acq_rel, .acquire) orelse {
                if (cur == 1) {
                    self.mutex.lockUncancelable(global_io);
                    if (target == 2) self.res_ready = true else self.aborted = true;
                    self.cond.signal(global_io);
                    self.mutex.unlock(global_io);
                }
                return;
            };
        }
    }
    fn abort(self: *PendingExchange) void {
        if (self.fast_wait) return self.signalFast(3);
        self.mutex.lockUncancelable(global_io);
        self.aborted = true;
        self.cond.signal(global_io);
        self.mutex.unlock(global_io);
    }
};

const HttpIncoming = struct {
    const work_alloc = std.heap.smp_allocator;
    // 0=data, 1=end, 2=close, 3=error, 4=aborted
    method: []const u8 = &.{},
    url: []u8 = &.{},
    http_version: []const u8 = &.{},
    method_owned: bool = true,
    http_ver_owned: bool = true,
    slices_on_work_alloc: bool = false,
    status_code: ?u16 = null,
    status_message: ?[]u8 = null,
    url_v: V = .undef,
    headers_obj: V = .undef,
    body: []u8 = &.{},
    delivered: bool = false,
    destroyed: bool = false,
    paused: bool = false,
    resumed: bool = false,
    in_dispatch: bool = false,
    flush_scheduled: bool = false,
    encoding: ?BufferEncoding = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn sliceAlloc(self: *const HttpIncoming) std.mem.Allocator {
        return if (self.slices_on_work_alloc) work_alloc else allocator;
    }
    fn clearListeners(self: *HttpIncoming) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn deinit(self: *HttpIncoming) void {
        self.clearListeners();
        const sa = self.sliceAlloc();
        if (self.method_owned) RtHelpers.freeConstBytes(sa, self.method);
        if (self.http_ver_owned) RtHelpers.freeConstBytes(sa, self.http_version);
        inline for (.{ self.url, self.body }) |s| RtHelpers.freeBytes(sa, s);
        if (self.status_message) |sm| RtHelpers.freeBytes(sa, sm);
        self.url_v.drop();
        self.headers_obj.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpIncoming, target: *Collection) bool {
        if (self.headers_obj.storage()) |n| if (n.reaches(target)) return true;
        return NetEventList.reachesAll(&self.listeners, target);
    }
    fn hasFlowTrigger(self: *const HttpIncoming) bool {
        return self.resumed or self.listeners[0].items.items.len > 0 or self.listeners[1].items.items.len > 0;
    }
    fn flushStreamEvents(self: *HttpIncoming) void {
        if (self.hasFlowTrigger() and !self.paused) NodeHttpAgent.flushIncoming(self, .undef);
    }
};

const HttpServerRes = struct {
    // 0=finish, 1=close, 2=drain, 3=pipe, 4=error
    const work_alloc = std.heap.smp_allocator;
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: std.ArrayList(u8) = .empty,
    headers_sent: bool = false,
    writable_ended: bool = false,
    writable_finished: bool = false,
    destroyed: bool = false,
    exchange: ?*PendingExchange = null,
    finished_ex: ?*PendingExchange = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn clearListeners(self: *HttpServerRes) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn deinit(self: *HttpServerRes) void {
        self.clearListeners();
        if (self.exchange) |ex| {
            if (!self.writable_ended) ex.abort();
            ex.release();
        }
        if (self.finished_ex) |ex| ex.release();
        RtHelpers.freeBytes(work_alloc, self.status_message);
        NodeHttpClient.freePairs(work_alloc, &self.headers);
        self.body.deinit(work_alloc);
        allocator.destroy(self);
    }
};

const HttpServer = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const ConnSlot = struct {
        thread: std.Thread = undefined,
        stream: std.Io.net.Stream = undefined,
        done: std.atomic.Value(bool) = .init(false),
        stream_closed: std.atomic.Value(bool) = .init(false),
        shutdown_sent: bool = false,
        active_ex: ?*PendingExchange = null,

        fn shutdownStream(self: *ConnSlot) void {
            if (self.shutdown_sent or self.stream_closed.load(.acquire)) return;
            self.shutdown_sent = true;
            self.stream.shutdown(global_io, .both) catch {};
        }
        fn closeStreamOnce(self: *ConnSlot) void {
            if (!self.stream_closed.swap(true, .acq_rel)) self.stream.close(global_io);
        }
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
    active_conns: std.atomic.Value(u32) = .init(0),
    has_queued: std.atomic.Value(bool) = .init(false),
    has_dead_conn: std.atomic.Value(bool) = .init(false),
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
    fn closeIdleKeepAlive(self: *HttpServer) void {
        self.queue_mutex.lockUncancelable(global_io);
        for (self.conn_slots.items) |slot| if (slot.active_ex == null) slot.shutdownStream();
        self.queue_mutex.unlock(global_io);
    }
    fn reapConns(self: *HttpServer, force: bool) bool {
        var slots: std.ArrayList(*ConnSlot) = .empty;
        defer slots.deinit(work_alloc);
        self.queue_mutex.lockUncancelable(global_io);
        self.has_dead_conn.store(false, .release);
        const stopping = self.stopping.load(.acquire);
        var i: usize = 0;
        while (i < self.conn_slots.items.len) {
            const slot = self.conn_slots.items[i];
            if (force or slot.done.load(.acquire)) {
                _ = self.conn_slots.swapRemove(i);
                if (force) {
                    if (slot.active_ex) |ex| ex.abort();
                    slot.shutdownStream();
                }
                slots.append(work_alloc, slot) catch @panic("out of memory");
            } else {
                if (stopping and slot.active_ex == null) slot.shutdownStream();
                i += 1;
            }
        }
        const idle = self.conn_slots.items.len == 0 and self.incoming_queue.items.len == 0;
        self.queue_mutex.unlock(global_io);
        for (slots.items) |slot| {
            slot.thread.join();
            slot.closeStreamOnce();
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
    fn setTcpNoDelay(stream: std.Io.net.Stream) void {
        const os_tag = @import("builtin").os.tag;
        var one: u32 = 1;
        if (comptime os_tag == .windows) {
            const w = std.os.windows;
            const info: w.AFD.SOCKOPT_INFO = .{ .mode = .set, .level = w.ws2_32.IPPROTO.TCP, .optname = w.ws2_32.TCP.NODELAY, .optval = &one, .optlen = @sizeOf(u32) };
            _ = global_io.operate(.{ .device_io_control = .{ .file = .{ .handle = stream.socket.handle, .flags = .{ .nonblocking = true } }, .code = w.IOCTL.AFD.SOCKOPT, .in = std.mem.asBytes(&info) } }) catch {};
        } else if (comptime os_tag != .wasi) {
            std.posix.setsockopt(stream.socket.handle, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&one)) catch {};
        }
    }
    fn waitForResponse(ex: *PendingExchange, allow_spin: bool) bool {
        if (allow_spin) {
            const deadline = std.Io.Clock.awake.now(global_io).nanoseconds + 150 * std.time.ns_per_us;
            while (true) {
                for (0..64) |_| {
                    const st = ex.wait_state.load(.acquire);
                    if (st >= 2) return st == 2;
                    std.atomic.spinLoopHint();
                }
                if (std.Io.Clock.awake.now(global_io).nanoseconds >= deadline) break;
            }
        }
        ex.mutex.lockUncancelable(global_io);
        defer ex.mutex.unlock(global_io);
        if (ex.wait_state.cmpxchgStrong(0, 1, .acq_rel, .acquire)) |st| return st == 2;
        while (!ex.res_ready and !ex.aborted) ex.cond.waitUncancelable(global_io, &ex.mutex);
        return ex.res_ready and !ex.aborted;
    }
    fn acceptWorker(srv: *HttpServer) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            if (srv.stopping.load(.acquire)) {
                stream.close(global_io);
                break;
            }
            setTcpNoDelay(stream);
            const slot = work_alloc.create(ConnSlot) catch {
                stream.close(global_io);
                continue;
            };
            slot.* = .{ .stream = stream };
            srv.queue_mutex.lockUncancelable(global_io);
            const spawned = if (!srv.stopping.load(.acquire)) std.Thread.spawn(.{}, connWorker, .{ srv, slot }) catch null else null;
            if (spawned) |t| {
                slot.thread = t;
                _ = srv.active_conns.fetchAdd(1, .monotonic);
                srv.conn_slots.append(work_alloc, slot) catch @panic("out of memory");
            } else {
                work_alloc.destroy(slot);
                stream.close(global_io);
            }
            srv.queue_mutex.unlock(global_io);
        }
    }
    fn hasConnToken(value: []const u8, token: []const u8) bool {
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " \t"), token)) return true;
        return false;
    }
    fn responseSetsConnectionClose(headers: []const HttpHeaderPair) bool {
        for (headers) |h| if (std.ascii.eqlIgnoreCase(h.name, "connection") and hasConnToken(h.value, "close")) return true;
        return false;
    }
    fn writeResponse(w: *std.Io.Writer, ex: *const PendingExchange, is_head: bool, keep_alive: bool) bool {
        const fast_line: ?[]const u8 = if (ex.status_message.len == 0) switch (ex.status_code) {
            200 => "HTTP/1.1 200 OK\r\n",
            201 => "HTTP/1.1 201 Created\r\n",
            204 => "HTTP/1.1 204 No Content\r\n",
            304 => "HTTP/1.1 304 Not Modified\r\n",
            404 => "HTTP/1.1 404 Not Found\r\n",
            else => null,
        } else null;
        if (fast_line) |line| w.writeAll(line) catch return false else w.print("HTTP/1.1 {d} {s}\r\n", .{ ex.status_code, if (ex.status_message.len > 0) ex.status_message else NodeHttpServer.statusPhrase(ex.status_code) }) catch return false;
        var flags: [3]bool = .{ false, false, false };
        for (ex.res_headers.items) |h| {
            inline for (.{ "content-length", "transfer-encoding", "connection" }, 0..) |nm, k| flags[k] = flags[k] or std.ascii.eqlIgnoreCase(h.name, nm);
            var vecs: [4][]const u8 = .{ h.name, ": ", h.value, "\r\n" };
            w.writeVecAll(&vecs) catch return false;
        }
        const no_body = (ex.status_code >= 100 and ex.status_code < 200) or ex.status_code == 204 or ex.status_code == 304;
        if (!flags[0] and !flags[1] and !no_body) w.print("Content-Length: {d}\r\n", .{ex.res_body.len}) catch return false;
        if (!flags[2]) w.writeAll(if (keep_alive) "Connection: keep-alive\r\n" else "Connection: close\r\n") catch return false;
        w.writeAll("\r\n") catch return false;
        if (!is_head and !no_body and ex.res_body.len > 0) w.writeAll(ex.res_body) catch return false;
        w.flush() catch return false;
        return true;
    }
    fn connWorker(srv: *HttpServer, slot: *ConnSlot) void {
        defer {
            _ = srv.active_conns.fetchSub(1, .monotonic);
            srv.queue_mutex.lockUncancelable(global_io);
            slot.closeStreamOnce();
            slot.done.store(true, .release);
            srv.has_dead_conn.store(true, .release);
            srv.queue_mutex.unlock(global_io);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }
        var read_buf: [16384]u8 = undefined;
        var write_buf: [8192]u8 = undefined;
        var sr = slot.stream.reader(global_io, &read_buf);
        var sw = slot.stream.writer(global_io, &write_buf);
        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
        const U = NodeHttpClient;
        while (!srv.stopping.load(.acquire)) {
            var req = http_srv.receiveHead() catch break;
            const ex = work_alloc.create(PendingExchange) catch @panic("out of memory");
            ex.* = .{ .fast_wait = true };
            defer ex.release();
            defer ex.worker_done.store(true, .release);
            ex.req_headers.ensureTotalCapacity(work_alloc, 12) catch @panic("out of memory");
            const raw_method = @tagName(req.head.method);
            if (NodeHttpServer.internStaticMethod(raw_method)) |sm| {
                ex.method = sm;
                ex.method_owned = false;
            } else ex.method = U.dupeBytes(work_alloc, raw_method);
            ex.url = U.dupeBytes(work_alloc, req.head.target);
            ex.http_version = if (req.head.version == .@"HTTP/1.0") "1.0" else "1.1";
            ex.http_ver_owned = false;
            var saw_close = false;
            var saw_keep = false;
            var hit = req.iterateHeaders();
            while (hit.next()) |h| {
                if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
                    if (hasConnToken(h.value, "close")) saw_close = true;
                    if (hasConnToken(h.value, "keep-alive")) saw_keep = true;
                }
                ex.req_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
            }
            const client_keep = if (saw_close) false else if (req.head.version == .@"HTTP/1.0") saw_keep else req.head.keep_alive;
            const is_head = req.head.method == .HEAD;
            if (req.head.expect != null) {
                req.writeExpectContinue() catch break;
                sw.interface.flush() catch break;
            }
            if (req.head.transfer_encoding == .chunked or (req.head.content_length orelse 0) > 0) {
                var body_buf: [4096]u8 = undefined;
                ex.req_body = http_srv.reader.bodyReader(&body_buf, req.head.transfer_encoding, req.head.content_length).allocRemaining(work_alloc, .limited(max_body_bytes)) catch break;
            } else http_srv.reader.state = .ready;
            srv.queue_mutex.lockUncancelable(global_io);
            if (srv.stopping.load(.acquire)) {
                srv.queue_mutex.unlock(global_io);
                break;
            }
            slot.active_ex = ex;
            ex.refs.store(2, .release);
            srv.incoming_queue.append(work_alloc, ex) catch @panic("out of memory");
            srv.has_queued.store(true, .release);
            srv.queue_mutex.unlock(global_io);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
            defer {
                srv.queue_mutex.lockUncancelable(global_io);
                slot.active_ex = null;
                srv.queue_mutex.unlock(global_io);
            }
            if (!waitForResponse(ex, srv.active_conns.load(.monotonic) <= 2)) break;
            const keep_alive = client_keep and !srv.stopping.load(.acquire) and !responseSetsConnectionClose(ex.res_headers.items);
            if (!writeResponse(&sw.interface, ex, is_head, keep_alive) or !keep_alive) break;
        }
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
        const inc = allocator.create(HttpIncoming) catch @panic("out of memory");
        inc.* = .{ .method = ex.method, .url = ex.url, .http_version = ex.http_version, .method_owned = ex.method_owned, .http_ver_owned = ex.http_ver_owned, .slices_on_work_alloc = true, .headers_obj = NodeHttpClient.buildHeadersObj(ex.req_headers.items), .body = ex.req_body };
        ex.method = &.{};
        ex.url = &.{};
        ex.http_version = &.{};
        ex.req_body = &.{};
        ex.method_owned = false;
        ex.http_ver_owned = false;
        const res = allocator.create(HttpServerRes) catch @panic("out of memory");
        res.* = .{ .exchange = ex };
        const inc_v = Collection.makeHttpIncoming(inc);
        const res_v = Collection.makeHttpServerRes(res);
        defer inc_v.drop();
        defer res_v.drop();
        inc.in_dispatch = true;
        RtHelpers.callVList(srv.request_listeners.items, &.{ inc_v, res_v });
        inc.in_dispatch = false;
        if (pending != null) inc.clearListeners() else if (inc.hasFlowTrigger() and !inc.paused) NodeHttpAgent.flushIncoming(inc, inc_v);
    }
    fn poll() bool {
        var did_work = false;
        if (pending != null) return did_work;
        const n_srv = active_servers.items.len;
        if (n_srv == 0) return false;
        var stack_snap: [8]*Collection = undefined;
        var heap_snap: std.ArrayList(*Collection) = .empty;
        defer heap_snap.deinit(allocator);
        const snap = if (n_srv <= 8) blk: {
            for (active_servers.items, 0..) |c, i| stack_snap[i] = c.read().collection;
            break :blk stack_snap[0..n_srv];
        } else blk: {
            heap_snap.ensureTotalCapacity(allocator, n_srv) catch @panic("out of memory");
            for (active_servers.items) |c| heap_snap.appendAssumeCapacity(c.read().collection);
            break :blk heap_snap.items;
        };
        defer for (snap) |c| c.drop();
        for (snap) |srv_col| {
            if (pending != null) break;
            const srv = srv_col.data.http_server.?;
            if (srv.has_dead_conn.load(.acquire)) _ = srv.reapConns(false);
            if (srv.has_queued.swap(false, .acq_rel)) {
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
            }
            if (srv.closed and pending == null and srv.reapConns(false)) {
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
            c.data.http_server.?.forceStop();
            c.data.http_server.?.clearListeners();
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
    const static_methods = std.StaticStringMap(void).initComptime(.{ .{"GET"}, .{"POST"}, .{"PUT"}, .{"DELETE"}, .{"PATCH"}, .{"HEAD"}, .{"OPTIONS"}, .{"CONNECT"}, .{"TRACE"} });
    fn internStaticMethod(s: []const u8) ?[]const u8 {
        return if (static_methods.getIndex(s)) |idx| static_methods.keys()[idx] else null;
    }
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
        const srv = base.collection.data.http_server.?;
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
        const srv = base.collection.data.http_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(u8, name, "close")) {
            srv.listening = false;
            srv.closed = true;
            srv.stopAccept();
            srv.closeIdleKeepAlive();
            if (Builtins.arg(args, 0) == .callable) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.collection) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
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
    const incomingGetProperty = NodeHttpAgent.incomingGetProperty;
    const incomingMethod = NodeHttpAgent.incomingMethod;
    const incomingSetProperty = NodeHttpAgent.incomingSetProperty;
    const emitResEvent = NodeHttpAgent.emitResEvent;
    const resGetProperty = NodeHttpAgent.resGetProperty;
    const resSetProperty = NodeHttpAgent.resSetProperty;
    const resMethod = NodeHttpAgent.resMethod;
    fn isResEnded(res_col: *const Collection) bool {
        return res_col.data.http_server_res.?.writable_ended or res_col.data.http_server_res.?.destroyed;
    }
};
