// Native node:http server runtime: HttpHeaderPair, PendingExchange, ExchangePool, HttpServer, and worker bridge.
const HttpHeaderPair = struct { name: []const u8, value: []const u8, name_owned: bool = true, value_owned: bool = true };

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
        NodeHttpClient.resetPairs(work_alloc, &self.req_headers, 32);
        NodeHttpClient.resetPairs(work_alloc, &self.res_headers, 32);
        self.* = .{ .req_headers = self.req_headers, .res_headers = self.res_headers };
        ExchangePool.recycle(self);
    }
    fn signalFast(self: *PendingExchange, target: u8) void {
        var cur = self.wait_state.load(.acquire);
        while (cur < 2) cur = self.wait_state.cmpxchgWeak(cur, target, .acq_rel, .acquire) orelse {
            if (cur == 1) {
                self.mutex.lockUncancelable(global_io);
                if (target == 2) self.res_ready = true else self.aborted = true;
                self.cond.signal(global_io);
                self.mutex.unlock(global_io);
            }
            return;
        };
    }
    fn abort(self: *PendingExchange) void {
        if (self.fast_wait) return self.signalFast(3);
        self.mutex.lockUncancelable(global_io);
        self.aborted = true;
        self.cond.signal(global_io);
        self.mutex.unlock(global_io);
    }
    fn abortAndRelease(self: *PendingExchange) void {
        self.abort();
        self.release();
    }
};

const ExchangePool = struct {
    const work_alloc = std.heap.smp_allocator;
    const cap = 64;
    var mu: std.Io.Mutex = .init;
    var closed: bool = false;
    var ex_n: usize = 0;
    var ex_q: [cap]*PendingExchange = undefined;
    var hb_n: usize = 0;
    var hb_q: [cap]std.ArrayList(HttpHeaderPair) = undefined;

    fn popPool(comptime T: type, q: *[cap]T, n: *usize) ?T {
        if (n.* == 0) return null;
        n.* -= 1;
        return q[n.*];
    }
    fn pushPool(comptime T: type, q: *[cap]T, n: *usize, v: T) bool {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        if (closed or n.* >= cap) return false;
        q[n.*] = v;
        n.* += 1;
        return true;
    }
    fn destroyEx(ex: *PendingExchange) void {
        ex.req_headers.deinit(work_alloc);
        ex.res_headers.deinit(work_alloc);
        work_alloc.destroy(ex);
    }
    fn acquire(fast_wait: bool) *PendingExchange {
        mu.lockUncancelable(global_io);
        closed = false;
        const ex = popPool(*PendingExchange, &ex_q, &ex_n);
        const hb: std.ArrayList(HttpHeaderPair) = if (ex == null or ex.?.req_headers.capacity == 0) (popPool(std.ArrayList(HttpHeaderPair), &hb_q, &hb_n) orelse .empty) else .empty;
        mu.unlock(global_io);
        const out = ex orelse work_alloc.create(PendingExchange) catch @panic("out of memory");
        if (ex == null) out.* = .{};
        out.fast_wait = fast_wait;
        if (out.req_headers.capacity == 0) out.req_headers = hb;
        return out;
    }
    fn recycle(ex: *PendingExchange) void {
        if (!pushPool(*PendingExchange, &ex_q, &ex_n, ex)) destroyEx(ex);
    }
    fn recycleHdrBuf(list: *std.ArrayList(HttpHeaderPair)) void {
        NodeHttpClient.resetPairs(work_alloc, list, 32);
        if (list.capacity > 0 and !pushPool(std.ArrayList(HttpHeaderPair), &hb_q, &hb_n, list.*)) list.deinit(work_alloc);
        list.* = .empty;
    }
    fn cleanup() void {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        closed = true;
        while (popPool(*PendingExchange, &ex_q, &ex_n)) |ex| destroyEx(ex);
        for (hb_q[0..hb_n]) |*h| h.deinit(work_alloc);
        hb_n = 0;
    }
};

const HttpServer = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const max_idle_workers: usize = 16;
    const ConnSlot = struct {
        stream: std.Io.net.Stream = undefined,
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
    const WorkerSlot = struct { thread: std.Thread = undefined, exited: std.atomic.Value(bool) = .init(false) };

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
    has_exited_worker: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    incoming_queue: std.ArrayList(*PendingExchange) = .empty,
    conn_slots: std.ArrayList(*ConnSlot) = .empty,
    pool_mutex: std.Io.Mutex = .init,
    pool_cond: std.Io.Condition = .init,
    pool_shutdown: bool = false,
    idle_workers: usize = 0,
    pending_conns: std.ArrayList(*ConnSlot) = .empty,
    workers: std.ArrayList(*WorkerSlot) = .empty,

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
        if (self.net_server) |*ns| ns.deinit(global_io);
        self.net_server = null;
        self.pool_mutex.lockUncancelable(global_io);
        self.pool_cond.broadcast(global_io);
        self.pool_mutex.unlock(global_io);
    }
    fn checkIdle(self: *HttpServer) bool {
        self.queue_mutex.lockUncancelable(global_io);
        defer self.queue_mutex.unlock(global_io);
        if (self.stopping.load(.acquire)) for (self.conn_slots.items) |slot| if (slot.active_ex == null) slot.shutdownStream();
        return self.conn_slots.items.len == 0 and self.incoming_queue.items.len == 0;
    }
    fn reapWorkers(self: *HttpServer, join_all: bool) void {
        var done_w: std.ArrayList(*WorkerSlot) = .empty;
        defer done_w.deinit(work_alloc);
        self.pool_mutex.lockUncancelable(global_io);
        if (join_all) self.pool_shutdown = true;
        if (join_all) self.pool_cond.broadcast(global_io);
        self.has_exited_worker.store(false, .release);
        var i: usize = self.workers.items.len;
        while (i > 0) {
            i -= 1;
            if (join_all or self.workers.items[i].exited.load(.acquire)) done_w.append(work_alloc, self.workers.swapRemove(i)) catch @panic("out of memory");
        }
        self.pool_mutex.unlock(global_io);
        for (done_w.items) |w| {
            w.thread.join();
            work_alloc.destroy(w);
        }
    }
    fn finishConnSlot(self: *HttpServer, slot: *ConnSlot) void {
        _ = self.active_conns.fetchSub(1, .monotonic);
        self.queue_mutex.lockUncancelable(global_io);
        slot.closeStreamOnce();
        if (std.mem.indexOfScalar(*ConnSlot, self.conn_slots.items, slot)) |i| _ = self.conn_slots.swapRemove(i);
        const notify = self.stopping.load(.acquire) and self.conn_slots.items.len == 0;
        self.queue_mutex.unlock(global_io);
        work_alloc.destroy(slot);
        if (notify) if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
    }
    fn forceStop(self: *HttpServer) void {
        self.stopAccept();
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.incoming_queue;
        self.incoming_queue = .empty;
        for (self.conn_slots.items) |slot| {
            if (slot.active_ex) |ex| ex.abort();
            slot.shutdownStream();
        }
        self.queue_mutex.unlock(global_io);
        for (queued.items) |ex| ex.abortAndRelease();
        queued.deinit(work_alloc);
        self.reapWorkers(true);
    }
    fn deinit(self: *HttpServer) void {
        if (std.mem.indexOfScalar(*HttpServer, HttpServerRuntime.all_servers.items, self)) |i| _ = HttpServerRuntime.all_servers.swapRemove(i);
        self.forceStop();
        inline for (.{ &self.conn_slots, &self.incoming_queue, &self.pending_conns, &self.workers }) |l| l.deinit(work_alloc);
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
        } else if (comptime os_tag != .wasi) std.posix.setsockopt(stream.socket.handle, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&one)) catch {};
    }
    fn waitForResponse(ex: *PendingExchange, spin_us: u64) bool {
        if (ex.wait_state.load(.acquire) >= 2) return ex.wait_state.load(.monotonic) == 2;
        if (spin_us > 0) {
            const now = std.Io.Clock.awake.now(global_io).nanoseconds;
            const deadline = now + @as(@TypeOf(now), spin_us) * std.time.ns_per_us;
            while (std.Io.Clock.awake.now(global_io).nanoseconds < deadline) for (0..64) |_| {
                const st = ex.wait_state.load(.acquire);
                if (st >= 2) return st == 2;
                std.atomic.spinLoopHint();
            };
        }
        ex.mutex.lockUncancelable(global_io);
        defer ex.mutex.unlock(global_io);
        if (ex.wait_state.cmpxchgStrong(0, 1, .acq_rel, .acquire)) |st| return st == 2;
        while (!ex.res_ready and !ex.aborted) ex.cond.waitUncancelable(global_io, &ex.mutex);
        return ex.res_ready and !ex.aborted;
    }
    fn dispatchConn(self: *HttpServer, slot: *ConnSlot) bool {
        self.pool_mutex.lockUncancelable(global_io);
        defer self.pool_mutex.unlock(global_io);
        if (self.pool_shutdown or self.stopping.load(.acquire)) return false;
        if (self.idle_workers > self.pending_conns.items.len) {
            self.pending_conns.append(work_alloc, slot) catch @panic("out of memory");
            self.pool_cond.signal(global_io);
            return true;
        }
        const w = work_alloc.create(WorkerSlot) catch return false;
        w.* = .{};
        w.thread = std.Thread.spawn(.{}, poolWorker, .{ self, w, slot }) catch {
            work_alloc.destroy(w);
            return false;
        };
        self.workers.append(work_alloc, w) catch @panic("out of memory");
        return true;
    }
    fn acceptWorker(srv: *HttpServer) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            if (srv.stopping.load(.acquire)) return stream.close(global_io);
            setTcpNoDelay(stream);
            const slot = work_alloc.create(ConnSlot) catch {
                stream.close(global_io);
                continue;
            };
            slot.* = .{ .stream = stream };
            srv.queue_mutex.lockUncancelable(global_io);
            if (srv.stopping.load(.acquire)) {
                srv.queue_mutex.unlock(global_io);
                slot.closeStreamOnce();
                return work_alloc.destroy(slot);
            }
            _ = srv.active_conns.fetchAdd(1, .monotonic);
            srv.conn_slots.append(work_alloc, slot) catch @panic("out of memory");
            srv.queue_mutex.unlock(global_io);
            if (!srv.dispatchConn(slot)) srv.finishConnSlot(slot);
        }
    }
    fn poolWorker(srv: *HttpServer, w: *WorkerSlot, first: *ConnSlot) void {
        defer {
            w.exited.store(true, .release);
            srv.has_exited_worker.store(true, .release);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }
        var cur: ?*ConnSlot = first;
        while (cur) |slot| {
            connWorker(srv, slot);
            srv.finishConnSlot(slot);
            srv.pool_mutex.lockUncancelable(global_io);
            cur = while (true) {
                if (srv.pending_conns.items.len > 0) break srv.pending_conns.orderedRemove(0);
                if (srv.pool_shutdown or srv.stopping.load(.acquire) or srv.idle_workers >= max_idle_workers) break null;
                srv.idle_workers += 1;
                srv.pool_cond.waitUncancelable(global_io, &srv.pool_mutex);
                srv.idle_workers -= 1;
            };
            srv.pool_mutex.unlock(global_io);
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
        const fast_line: ?[]const u8 = if (ex.status_message.len > 0) null else switch (ex.status_code) {
            200 => "HTTP/1.1 200 OK\r\n",
            201 => "HTTP/1.1 201 Created\r\n",
            404 => "HTTP/1.1 404 Not Found\r\n",
            else => null,
        };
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
        var read_buf: [16384]u8 = undefined;
        var write_buf: [8192]u8 = undefined;
        var sr = slot.stream.reader(global_io, &read_buf);
        var sw = slot.stream.writer(global_io, &write_buf);
        var http_srv = std.http.Server.init(&sr.interface, &sw.interface);
        const U = NodeHttpClient;
        while (!srv.stopping.load(.acquire)) {
            var req = http_srv.receiveHead() catch break;
            const ex = ExchangePool.acquire(true);
            defer ex.release();
            defer ex.worker_done.store(true, .release);
            if (ex.req_headers.capacity < 12) ex.req_headers.ensureTotalCapacity(work_alloc, 12) catch @panic("out of memory");
            const sm = NodeHttpServer.internStaticMethod(@tagName(req.head.method));
            ex.method, ex.method_owned, ex.url, ex.http_version, ex.http_ver_owned = .{ sm orelse U.dupeBytes(work_alloc, @tagName(req.head.method)), sm == null, U.dupeBytes(work_alloc, req.head.target), if (req.head.version == .@"HTTP/1.0") "1.0" else "1.1", false };
            var saw_close, var saw_keep = .{ false, false };
            var hit = req.iterateHeaders();
            while (hit.next()) |h| {
                if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
                    saw_close = saw_close or hasConnToken(h.value, "close");
                    saw_keep = saw_keep or hasConnToken(h.value, "keep-alive");
                }
                ex.req_headers.append(work_alloc, U.makePair(work_alloc, h.name, h.value)) catch @panic("out of memory");
            }
            const client_keep = if (saw_close) false else if (req.head.version == .@"HTTP/1.0") saw_keep else req.head.keep_alive;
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
            const c = srv.active_conns.load(.monotonic);
            if (!waitForResponse(ex, if (c <= 2) 150 else if (c <= 32) 45 else 0)) break;
            const keep_alive = client_keep and !srv.stopping.load(.acquire) and !responseSetsConnectionClose(ex.res_headers.items);
            if (!writeResponse(&sw.interface, ex, req.head.method == .HEAD, keep_alive) or !keep_alive) break;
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
        inc.* = .{ .method = ex.method, .url = ex.url, .http_version = ex.http_version, .method_owned = ex.method_owned, .http_ver_owned = ex.http_ver_owned, .slices_on_work_alloc = true, .raw_headers = ex.req_headers, .body = ex.req_body };
        const res = allocator.create(HttpServerRes) catch @panic("out of memory");
        res.* = .{ .exchange = ex, .headers = ex.res_headers };
        ex.method, ex.url, ex.http_version, ex.req_body = .{ &.{}, &.{}, &.{}, &.{} };
        ex.req_headers, ex.res_headers, ex.method_owned, ex.http_ver_owned = .{ .empty, .empty, false, false };
        const inc_v = Collection.makeHttpIncoming(inc);
        const res_v = Collection.makeHttpServerRes(res);
        defer inc_v.drop();
        defer res_v.drop();
        inc.in_dispatch = true;
        RtHelpers.callVList(srv.request_listeners.items, &.{ inc_v, res_v });
        inc.in_dispatch = false;
        if (pending != null) inc.clearListeners() else if (inc.hasFlowTrigger() and !inc.paused) NodeHttpAgent.flushIncoming(inc, inc_v);
        if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
    }
    fn poll() bool {
        var did_work = false;
        const n_srv = active_servers.items.len;
        if (pending != null or n_srv == 0) return false;
        var stack_snap: [8]*Collection = undefined;
        const heap_snap: []*Collection = if (n_srv > 8) allocator.alloc(*Collection, n_srv) catch @panic("out of memory") else &.{};
        defer if (heap_snap.len > 0) allocator.free(heap_snap);
        const snap = if (n_srv <= 8) stack_snap[0..n_srv] else heap_snap;
        for (active_servers.items, 0..) |c, i| snap[i] = c.read().collection;
        defer for (snap) |c| c.drop();
        for (snap) |srv_col| {
            if (pending != null) break;
            const srv = srv_col.data.http_server.?;
            if (srv.has_exited_worker.load(.acquire)) srv.reapWorkers(false);
            if (srv.has_queued.swap(false, .acq_rel)) {
                srv.queue_mutex.lockUncancelable(global_io);
                var batch = srv.incoming_queue;
                srv.incoming_queue = .empty;
                srv.queue_mutex.unlock(global_io);
                defer batch.deinit(work_alloc);
                if (batch.items.len > 0) did_work = true;
                for (batch.items) |ex| if (pending != null) ex.abortAndRelease() else dispatchExchange(srv, ex);
            }
            if (srv.closed and pending == null and srv.checkIdle()) {
                srv.reapWorkers(true);
                for (srv.close_listeners.items) |cb| scheduleCallback(cb, null);
                RtHelpers.dropList(&srv.close_listeners);
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |idx| active_servers.orderedRemove(idx).drop();
                did_work = true;
            }
        }
        return did_work;
    }
    fn cleanup() void {
        for (active_servers.items) |c| {
            c.data.http_server.?.forceStop();
            c.data.http_server.?.clearListeners();
            c.drop();
        }
        active_servers.deinit(allocator);
        while (all_servers.items.len > 0) all_servers.pop().?.clearListeners();
        all_servers.deinit(allocator);
        active_servers, all_servers = .{ .empty, .empty };
        ExchangePool.cleanup();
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
        srv.net_server, srv.bound_addr, srv.bound_port = .{ net_srv, net_srv.socket.address, net_srv.socket.address.getPort() };
        RtHelpers.adoptStr(&srv.bound_host, switch (srv.bound_addr) {
            .ip4 => |ip4| std.fmt.allocPrint(allocator, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch @panic("out of memory"),
            .ip6 => |ip6| std.fmt.allocPrint(allocator, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = ip6.bytes, .interface_name = null }}) catch @panic("out of memory"),
        });
        srv.stopping.store(false, .release);
        srv.pool_mutex.lockUncancelable(global_io);
        srv.pool_shutdown = false;
        srv.pool_mutex.unlock(global_io);
        srv.listening, srv.closed = .{ true, false };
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
            srv.listening, srv.closed = .{ false, true };
            srv.stopAccept();
            _ = srv.checkIdle();
            if (Builtins.arg(args, 0) == .callable) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.collection) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
            return base.read();
        }
        if (comptime eq(u8, name, "address")) return if (!srv.listening) .nil else Collection.make(false, &.{ str("address"), RtHelpers.makeStr(srv.bound_host), str("family"), str(if (srv.bound_addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(srv.bound_port)) });
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener")) {
            if (Builtins.arg(args, 0) != .str or Builtins.arg(args, 1) != .callable) return Flow.throwError("TypeError", "Server.on requires event name and callback");
            inline for (.{ .{ "request", &srv.request_listeners }, .{ "listening", &srv.listening_listeners }, .{ "close", &srv.close_listeners }, .{ "error", &srv.error_listeners } }) |p| if (eq(u8, args[0].str.bytes, p[0])) p[1].append(allocator, args[1].read()) catch @panic("out of memory");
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
