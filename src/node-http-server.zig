// Native node:http server runtime: HttpHeaderPair, PendingExchange, ExchangePool, HttpServer, HttpServerRuntime, NodeHttpServer.
// SWAR 64-bit case-folding header matcher, stride-4 head-end scanner, and pre-baked status line table.
const HttpSwar = struct {
    inline fn foldMask(comptime s: []const u8) u64 {
        comptime var m: u64 = 0;
        inline for (s, 0..) |c, i| {
            if (c >= 'a' and c <= 'z') m |= (@as(u64, 0x20) << @intCast(i * 8));
        }
        return m;
    }
    inline fn eq8(p: []const u8, off: usize, comptime lit: *const [8]u8) bool {
        const w = std.mem.readInt(u64, p[off..][0..8], .little);
        return (w | comptime foldMask(lit)) == comptime std.mem.readInt(u64, lit, .little);
    }
    inline fn eq4(p: []const u8, off: usize, comptime lit: *const [4]u8) bool {
        const w = std.mem.readInt(u32, p[off..][0..4], .little);
        return (w | comptime @as(u32, @truncate(foldMask(lit)))) == comptime std.mem.readInt(u32, lit, .little);
    }
    inline fn eq2(p: []const u8, off: usize, comptime lit: *const [2]u8) bool {
        const w = std.mem.readInt(u16, p[off..][0..2], .little);
        return (w | comptime @as(u16, @truncate(foldMask(lit)))) == comptime std.mem.readInt(u16, lit, .little);
    }
    inline fn eqTail(p: []const u8, comptime lit: []const u8) bool {
        if (comptime lit.len >= 8) {
            return eq8(p, 0, lit[0..8]) and eqTail(p[8..], lit[8..]);
        } else if (comptime lit.len >= 4) {
            return eq4(p, 0, lit[0..4]) and eqTail(p[4..], lit[4..]);
        } else if (comptime lit.len >= 2) {
            return eq2(p, 0, lit[0..2]) and eqTail(p[2..], lit[2..]);
        } else if (comptime lit.len == 1) {
            const c = lit[0];
            return if (c >= 'a' and c <= 'z') (p[0] | 0x20) == c else p[0] == c;
        }
        return true;
    }
    inline fn eqlLower(name: []const u8, comptime lower: []const u8) bool {
        if (name.len != lower.len) return false;
        return eqTail(name, lower);
    }
    inline fn matchStaticLower(name: []const u8) ?[]const u8 {
        return switch (name.len) {
            4 => if (eq4(name, 0, "host")) "host" else if (eq4(name, 0, "etag")) "etag" else if (eq4(name, 0, "date")) "date" else if (eq4(name, 0, "vary")) "vary" else null,
            6 => if (eqTail(name, "accept")) "accept" else if (eqTail(name, "origin")) "origin" else if (eqTail(name, "cookie")) "cookie" else if (eqTail(name, "expect")) "expect" else null,
            7 => if (eqTail(name, "referer")) "referer" else null,
            8 => if (eq8(name, 0, "location")) "location" else null,
            10 => if (eqTail(name, "connection")) "connection" else if (eqTail(name, "user-agent")) "user-agent" else if (eqTail(name, "keep-alive")) "keep-alive" else if (eqTail(name, "set-cookie")) "set-cookie" else null,
            12 => if (eqTail(name, "content-type")) "content-type" else if (eqTail(name, "x-powered-by")) "x-powered-by" else null,
            13 => if (eqTail(name, "authorization")) "authorization" else if (eqTail(name, "if-none-match")) "if-none-match" else if (eqTail(name, "cache-control")) "cache-control" else null,
            14 => if (eqTail(name, "content-length")) "content-length" else if (eqTail(name, "sec-fetch-mode")) "sec-fetch-mode" else if (eqTail(name, "sec-fetch-site")) "sec-fetch-site" else if (eqTail(name, "sec-fetch-dest")) "sec-fetch-dest" else null,
            15 => if (eqTail(name, "accept-encoding")) "accept-encoding" else if (eqTail(name, "accept-language")) "accept-language" else if (eqTail(name, "x-forwarded-for")) "x-forwarded-for" else null,
            16 => if (eqTail(name, "content-encoding")) "content-encoding" else if (eqTail(name, "x-requested-with")) "x-requested-with" else null,
            17 => if (eqTail(name, "transfer-encoding")) "transfer-encoding" else null,
            else => null,
        };
    }
    inline fn findHeaderEnd(buf: []const u8) ?usize {
        if (buf.len < 4) return null;
        const target: u32 = comptime std.mem.readInt(u32, "\r\n\r\n", .little);
        var i: usize = 0;
        while (i + 4 <= buf.len) {
            if (std.mem.readInt(u32, buf[i..][0..4], .little) == target) return i;
            const b = buf[i + 3];
            i += if (b == '\r' or b == '\n') 1 else 4;
        }
        return null;
    }
    inline fn statusLine(code: u16) ?[]const u8 {
        return switch (code) {
            200 => "HTTP/1.1 200 OK\r\n",
            201 => "HTTP/1.1 201 Created\r\n",
            204 => "HTTP/1.1 204 No Content\r\n",
            301 => "HTTP/1.1 301 Moved Permanently\r\n",
            302 => "HTTP/1.1 302 Found\r\n",
            304 => "HTTP/1.1 304 Not Modified\r\n",
            400 => "HTTP/1.1 400 Bad Request\r\n",
            401 => "HTTP/1.1 401 Unauthorized\r\n",
            403 => "HTTP/1.1 403 Forbidden\r\n",
            404 => "HTTP/1.1 404 Not Found\r\n",
            422 => "HTTP/1.1 422 Unprocessable Content\r\n",
            500 => "HTTP/1.1 500 Internal Server Error\r\n",
            else => null,
        };
    }
};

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
    request_listeners: std.ArrayList(V) = .empty,
    listening_listeners: std.ArrayList(V) = .empty,
    close_listeners: std.ArrayList(V) = .empty,
    error_listeners: std.ArrayList(V) = .empty,
    listening: bool = false,
    closed: bool = false,
    stopping: bool = false,
    has_ready_pipeline: bool = false,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    bound_host: []u8 = &.{},
    bound_port: u16 = 0,
    listen_sock: HttpNbIo.Sock = HttpNbIo.invalid_sock,
    conns: std.ArrayList(*HttpNbConn) = .empty,

    fn clearListeners(self: *HttpServer) void {
        RtHelpers.clearVLists(.{ &self.request_listeners, &self.listening_listeners, &self.close_listeners, &self.error_listeners });
    }
    fn stopListen(self: *HttpServer) void {
        self.stopping = true;
        if (self.listen_sock != HttpNbIo.invalid_sock) {
            HttpNbIo.nbClose(self.listen_sock);
            self.listen_sock = HttpNbIo.invalid_sock;
        }
    }
    fn closeIdleConns(self: *HttpServer) void {
        var i: usize = self.conns.items.len;
        while (i > 0) {
            i -= 1;
            const c = self.conns.items[i];
            if (c.isIdle()) c.drainAndClose();
        }
    }
    fn checkIdle(self: *HttpServer) bool {
        if (self.stopping) self.closeIdleConns();
        return self.conns.items.len == 0;
    }
    fn forceStop(self: *HttpServer) void {
        self.stopListen();
        while (self.conns.items.len > 0) self.conns.items[self.conns.items.len - 1].closeSocket();
        self.has_ready_pipeline = false;
    }
    fn deinit(self: *HttpServer) void {
        if (std.mem.indexOfScalar(*HttpServer, HttpServerRuntime.all_servers.items, self)) |i| _ = HttpServerRuntime.all_servers.swapRemove(i);
        self.forceStop();
        self.conns.deinit(allocator);
        self.clearListeners();
        RtHelpers.freeBytes(allocator, self.bound_host);
        allocator.destroy(self);
    }
    fn dispatchParsed(srv: *HttpServer, conn: *HttpNbConn, raw_head: []const u8, method: []const u8, url_off: u32, url_len: u32, is_http10: bool, body_owned: []u8) void {
        conn.state = .awaiting_res;
        const pair = HttpObjPool.acquireServerPair(conn, raw_head, method, url_off, url_len, is_http10, conn.hdr_spans.items, body_owned);
        const inc_v, const res_v = .{ Collection.makeHttpIncoming(pair.inc), Collection.makeHttpServerRes(pair.res) };
        defer inc_v.drop();
        defer res_v.drop();
        pair.inc.in_dispatch, conn.in_dispatch = .{ true, true };
        RtHelpers.callVList(srv.request_listeners.items, &.{ inc_v, res_v });
        conn.in_dispatch, pair.inc.in_dispatch = .{ false, false };
        if (pending != null) pair.inc.clearListeners() else if (pair.inc.hasFlowTrigger() and !pair.inc.paused) NodeHttpAgent.flushIncoming(pair.inc, inc_v);
        if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
    }
    fn reaches(self: *const HttpServer, target: *Collection) bool {
        return RtHelpers.reachesLists(.{ self.request_listeners.items, self.listening_listeners.items, self.close_listeners.items, self.error_listeners.items }, target);
    }
};

const HttpServerRuntime = struct {
    const PollEntry = struct { srv: *HttpServer, conn: ?*HttpNbConn, fd_idx: usize };
    var active_servers: std.ArrayList(*Collection) = .empty;
    var all_servers: std.ArrayList(*HttpServer) = .empty;
    const scheduleCallback = RtHelpers.scheduleCallback;

    fn hasActive() bool {
        return active_servers.items.len > 0;
    }
    fn hasPendingPipeline() bool {
        for (active_servers.items) |c| if (c.data.http_server.?.has_ready_pipeline) return true;
        return false;
    }
    fn acceptLoop(srv: *HttpServer) bool {
        var did = false;
        var n: usize = 0;
        while (!srv.stopping and srv.listen_sock != HttpNbIo.invalid_sock and n < HttpNbIo.max_accept_batch) : (n += 1) {
            const s = HttpNbIo.nbAccept(srv.listen_sock) orelse break;
            const c = allocator.create(HttpNbConn) catch {
                HttpNbIo.nbClose(s);
                break;
            };
            c.* = .{ .srv = srv, .sock = s };
            srv.conns.append(allocator, c) catch @panic("out of memory");
            did = true;
            c.retain();
            if (pending == null and !c.closed) _ = c.pumpRead();
            c.release();
            if (pending != null) break;
        }
        return did;
    }
    fn handleConnEvents(c: *HttpNbConn, rev: i16) bool {
        c.retain();
        defer c.release();
        var did = false;
        if (rev & HttpNbIo.ev_out != 0 and c.outLen() > 0) {
            c.flushOut();
            did = true;
        }
        if (!c.closed and c.sent_fin and (rev & (HttpNbIo.ev_in | HttpNbIo.ev_err_hup) != 0)) {
            var drain_buf: [512]u8 = undefined;
            const dr = HttpNbIo.nbRecv(c.sock, &drain_buf);
            if (dr.status == .err or (dr.status == .ok and dr.n == 0) or rev & HttpNbIo.ev_err_hup != 0) {
                c.closeSocket();
                return true;
            }
        }
        const can_read = !c.closed and c.state != .awaiting_res and c.state != .closing;
        if (can_read and (rev & HttpNbIo.ev_in != 0 or (c.state == .read_head and c.read_pos < c.read_len))) {
            if (c.pumpRead()) did = true;
        }
        if (!c.closed and rev & HttpNbIo.ev_err_hup != 0 and c.outLen() == 0 and c.read_pos == c.read_len) {
            c.closeSocket();
            did = true;
        }
        return did;
    }
    fn pushPollFd(fds_s: *[64]HttpNbIo.PollFd, ent_s: *[64]PollEntry, fds_h: *std.ArrayList(HttpNbIo.PollFd), ent_h: *std.ArrayList(PollEntry), count: *usize, use_h: *bool, f: HttpNbIo.PollFd, e: PollEntry) void {
        if (!use_h.* and count.* < 64) {
            fds_s[count.*] = f;
            ent_s[count.*] = e;
        } else {
            if (!use_h.*) {
                fds_h.appendSlice(allocator, fds_s[0..count.*]) catch @panic("out of memory");
                ent_h.appendSlice(allocator, ent_s[0..count.*]) catch @panic("out of memory");
                use_h.* = true;
            }
            fds_h.append(allocator, f) catch @panic("out of memory");
            ent_h.append(allocator, e) catch @panic("out of memory");
        }
        count.* += 1;
    }
    fn pollWait(timeout_ms: i32) bool {
        const n_srv = active_servers.items.len;
        if (pending != null or n_srv == 0) return false;
        var snap_stack: [8]*Collection = undefined;
        const snap_heap: []*Collection = if (n_srv > 8) allocator.alloc(*Collection, n_srv) catch @panic("out of memory") else &.{};
        defer if (snap_heap.len > 0) allocator.free(snap_heap);
        const snap = if (n_srv <= 8) snap_stack[0..n_srv] else snap_heap;
        for (active_servers.items, 0..) |c, i| snap[i] = c.read().collection;
        defer for (snap) |c| c.drop();
        var fds_stack: [64]HttpNbIo.PollFd = undefined;
        var entries_stack: [64]PollEntry = undefined;
        var fds_heap: std.ArrayList(HttpNbIo.PollFd) = .empty;
        var entries_heap: std.ArrayList(PollEntry) = .empty;
        defer fds_heap.deinit(allocator);
        defer entries_heap.deinit(allocator);
        var fd_count: usize = 0;
        var use_heap = false;
        var did_work = false;
        var any_pipe = false;
        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;
            if (srv.has_ready_pipeline) {
                any_pipe = true;
                srv.has_ready_pipeline = false;
            }
            if (srv.listen_sock != HttpNbIo.invalid_sock) {
                pushPollFd(&fds_stack, &entries_stack, &fds_heap, &entries_heap, &fd_count, &use_heap, .{ .fd = srv.listen_sock, .events = HttpNbIo.ev_in, .revents = 0 }, .{ .srv = srv, .conn = null, .fd_idx = fd_count });
            }
            for (srv.conns.items) |c| if (!c.closed and c.sock != HttpNbIo.invalid_sock) {
                var ev: i16 = if (c.sent_fin or (c.state != .awaiting_res and c.state != .closing)) HttpNbIo.ev_in else 0;
                if (c.outLen() > 0) ev |= HttpNbIo.ev_out;
                if (ev != 0) {
                    c.retain();
                    pushPollFd(&fds_stack, &entries_stack, &fds_heap, &entries_heap, &fd_count, &use_heap, .{ .fd = c.sock, .events = ev, .revents = 0 }, .{ .srv = srv, .conn = c, .fd_idx = fd_count });
                }
            };
        }
        const fds = if (use_heap) fds_heap.items else fds_stack[0..fd_count];
        const entries = if (use_heap) entries_heap.items else entries_stack[0..fd_count];
        defer for (entries) |e| if (e.conn) |c| c.release();
        if (fds.len > 0) _ = HttpNbIo.nbPoll(fds, if (any_pipe) 0 else timeout_ms);
        for (entries) |e| {
            if (pending != null) break;
            const rev = fds[e.fd_idx].revents;
            if (e.conn) |c| {
                const pipe_ready = c.state == .read_head and c.read_pos < c.read_len;
                if ((rev != 0 or pipe_ready) and handleConnEvents(c, rev)) did_work = true;
            } else if (rev & HttpNbIo.ev_in != 0 and acceptLoop(e.srv)) did_work = true;
        }
        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;
            const now = EventLoop.monotonicNs();
            var ci: usize = srv.conns.items.len;
            while (ci > 0) {
                ci -= 1;
                const c = srv.conns.items[ci];
                if (!c.closed and c.sent_fin and c.outLen() == 0 and now - c.fin_ns > 5000 * std.time.ns_per_ms) c.drainAndClose();
            }
            if (srv.closed and pending == null and srv.checkIdle()) {
                for (srv.close_listeners.items) |cb| scheduleCallback(cb, null);
                RtHelpers.dropList(&srv.close_listeners);
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |idx| active_servers.orderedRemove(idx).drop();
                did_work = true;
            }
        }
        return did_work;
    }
    fn poll() bool {
        return pollWait(0);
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
        HttpNbIo.cleanup();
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
        const bound = HttpNbIo.nbListen(addr) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (srv.error_listeners.items.len == 0) return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("Failed to listen on address"), str("code"), str(code) });
            ev.collection.is_error = true;
            defer ev.drop();
            for (srv.error_listeners.items) |ecb| RtHelpers.scheduleCallback(ecb, ev);
            return base.read();
        };
        srv.listen_sock, srv.bound_addr, srv.bound_port = .{ bound.sock, bound.bound, bound.bound.getPort() };
        RtHelpers.adoptStr(&srv.bound_host, switch (srv.bound_addr) {
            .ip4 => |ip4| std.fmt.allocPrint(allocator, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch @panic("out of memory"),
            .ip6 => |ip6| std.fmt.allocPrint(allocator, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = ip6.bytes, .interface_name = null }}) catch @panic("out of memory"),
        });
        srv.stopping, srv.listening, srv.closed, srv.has_ready_pipeline = .{ false, true, false, false };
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
            srv.stopListen();
            _ = srv.checkIdle();
            if (Builtins.arg(args, 0) == .callable) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.collection) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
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
