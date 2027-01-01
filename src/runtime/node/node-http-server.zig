// Native node:http server SWAR helpers, ExchangePool, HttpServer, and HttpServerRuntime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const EventLoopPoll = _zls.EventLoopPoll;
const HttpNbConn = _zls.HttpNbConn;
const HttpNbIo = _zls.HttpNbIo;
const HttpObjPool = _zls.HttpObjPool;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WsServerConn = _zls.WsServerConn;
const WsServerHub = _zls.WsServerHub;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const HttpSwar = struct {
    const static_hdrs = std.StaticStringMap(void).initComptime(.{ .{"host"}, .{"etag"}, .{"date"}, .{"vary"}, .{"accept"}, .{"origin"}, .{"cookie"}, .{"expect"}, .{"referer"}, .{"location"}, .{"connection"}, .{"user-agent"}, .{"keep-alive"}, .{"set-cookie"}, .{"content-type"}, .{"x-powered-by"}, .{"authorization"}, .{"if-none-match"}, .{"cache-control"}, .{"content-length"}, .{"sec-fetch-mode"}, .{"sec-fetch-site"}, .{"sec-fetch-dest"}, .{"accept-encoding"}, .{"accept-language"}, .{"x-forwarded-for"}, .{"content-encoding"}, .{"x-requested-with"}, .{"transfer-encoding"} });

    inline fn eqlLower(name: []const u8, comptime lower: []const u8) bool {
        return name.len == lower.len and std.ascii.eqlIgnoreCase(name, lower);
    }

    fn matchStaticLower(name: []const u8) ?[]const u8 {
        if (name.len < 4 or name.len > 17) return null;
        var buf: [17]u8 = undefined;
        for (name, 0..) |c, i| buf[i] = std.ascii.toLower(c);
        return if (static_hdrs.getIndex(buf[0..name.len])) |idx| static_hdrs.keys()[idx] else null;
    }

    inline fn findHeaderEnd(buf: []const u8) ?usize {
        if (buf.len < 4) return null;
        const target: u32 = comptime std.mem.readInt(u32, "\r\n\r\n", .little);
        var i: usize = 0;
        while (i + 4 <= buf.len) {
            if (std.mem.readInt(u32, buf[i..][0..4], .little) == target) return i;
            i += if (buf[i + 3] == '\r' or buf[i + 3] == '\n') 1 else 4;
        }
        return null;
    }

    fn statusLine(code: u16) ?[]const u8 {
        inline for (.{ .{ 200, "200 OK" }, .{ 201, "201 Created" }, .{ 204, "204 No Content" }, .{ 301, "301 Moved Permanently" }, .{ 302, "302 Found" }, .{ 304, "304 Not Modified" }, .{ 400, "400 Bad Request" }, .{ 401, "401 Unauthorized" }, .{ 403, "403 Forbidden" }, .{ 404, "404 Not Found" }, .{ 422, "422 Unprocessable Content" }, .{ 500, "500 Internal Server Error" } }) |p| if (code == p[0]) return "HTTP/1.1 " ++ p[1] ++ "\r\n";
        return null;
    }
};

pub const HttpHeaderPair = struct { name: []const u8, value: []const u8, name_owned: bool = true, value_owned: bool = true };

pub const PendingExchange = struct {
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
        inline for (.{ self.url, self.req_body, self.status_message, self.res_body }) |b| RtHelpers.freeBytes(work_alloc, b);
        inline for (.{ &self.req_headers, &self.res_headers }) |h| NodeHttpClient.resetPairs(work_alloc, h, 32);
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
        defer self.mutex.unlock(global_io);
        self.aborted = true;
        self.cond.signal(global_io);
    }

    fn abortAndRelease(self: *PendingExchange) void {
        self.abort();
        self.release();
    }
};

pub const ExchangePool = struct {
    const work_alloc = std.heap.smp_allocator;
    const cap = 64;
    var mu: std.Io.Mutex = .init;
    var closed: bool = false;
    var ex_n: usize = 0;
    var ex_q: [cap]*PendingExchange = undefined;
    var hb_n: usize = 0;
    var hb_q: [cap]std.ArrayList(HttpHeaderPair) = undefined;

    fn pushPool(comptime T: type, q: *[cap]T, n: *usize, v: T) bool {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        if (closed or n.* >= cap) return false;
        q[n.*], n.* = .{ v, n.* + 1 };
        return true;
    }

    fn recycle(ex: *PendingExchange) void {
        if (!pushPool(*PendingExchange, &ex_q, &ex_n, ex)) destroyEx(ex);
    }

    fn recycleHdrBuf(list: *std.ArrayList(HttpHeaderPair)) void {
        NodeHttpClient.resetPairs(work_alloc, list, 32);
        if (list.capacity > 0 and !pushPool(std.ArrayList(HttpHeaderPair), &hb_q, &hb_n, list.*)) {
            list.deinit(work_alloc);
        }
        list.* = .empty;
    }

    fn destroyEx(ex: *PendingExchange) void {
        inline for (.{ &ex.req_headers, &ex.res_headers }) |h| h.deinit(work_alloc);
        work_alloc.destroy(ex);
    }

    fn cleanup() void {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        closed = true;
        for (ex_q[0..ex_n]) |ex| destroyEx(ex);
        for (hb_q[0..hb_n]) |*h| h.deinit(work_alloc);
        ex_n, hb_n = .{ 0, 0 };
    }
};

pub const HttpServer = struct {
    request_listeners: std.ArrayList(V) = .empty,
    listening_listeners: std.ArrayList(V) = .empty,
    close_listeners: std.ArrayList(V) = .empty,
    error_listeners: std.ArrayList(V) = .empty,
    upgrade_listeners: std.ArrayList(V) = .empty,
    ws_conns: std.ArrayList(*WsServerConn) = .empty,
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
        RtHelpers.clearVLists(.{ &self.request_listeners, &self.listening_listeners, &self.close_listeners, &self.error_listeners, &self.upgrade_listeners });
    }

    fn stopListen(self: *HttpServer) void {
        self.stopping = true;
        if (self.listen_sock != HttpNbIo.invalid_sock) HttpNbIo.nbClose(self.listen_sock);
        self.listen_sock = HttpNbIo.invalid_sock;
    }

    fn checkIdle(self: *HttpServer) bool {
        if (self.stopping) {
            var i = self.conns.items.len;
            while (i > 0) {
                i -= 1;
                if (self.conns.items[i].isIdle()) self.conns.items[i].drainAndClose();
            }
        }
        return self.conns.items.len == 0;
    }

    fn forceStop(self: *HttpServer) void {
        self.stopListen();
        while (self.ws_conns.items.len > 0) WsServerHub.remove(self.ws_conns.items[self.ws_conns.items.len - 1]);
        while (self.conns.items.len > 0) self.conns.items[self.conns.items.len - 1].closeSocket();
        self.has_ready_pipeline = false;
    }

    fn deinit(self: *HttpServer) void {
        if (std.mem.indexOfScalar(*HttpServer, HttpServerRuntime.all_servers.items, self)) |i| {
            _ = HttpServerRuntime.all_servers.swapRemove(i);
        }
        self.forceStop();
        self.ws_conns.deinit(allocator);
        self.conns.deinit(allocator);
        self.clearListeners();
        RtHelpers.freeBytes(allocator, self.bound_host);
        allocator.destroy(self);
    }

    fn findWs(self: *HttpServer, conn: *HttpNbConn) ?*WsServerConn {
        for (self.ws_conns.items) |w| if (w.conn == conn) return w;
        return null;
    }

    fn dispatchParsed(srv: *HttpServer, conn: *HttpNbConn, raw_head: []const u8, method: []const u8, url_off: u32, url_len: u32, is_http10: bool, body_owned: []u8) void {
        conn.state = .awaiting_res;
        if (srv.upgrade_listeners.items.len > 0 and body_owned.len == 0) {
            if (WsServerConn.findKey(raw_head, conn.hdr_spans.items)) |k| {
                return WsServerHub.upgrade(srv, conn, k, raw_head, method, url_off, url_len, is_http10);
            }
        }
        const pair = HttpObjPool.acquireServerPair(conn, raw_head, method, url_off, url_len, is_http10, conn.hdr_spans.items, body_owned);
        const inc_v, const res_v = .{ Collection.makeHttpIncoming(pair.inc), Collection.makeHttpServerRes(pair.res) };
        defer inc_v.drop();
        defer res_v.drop();
        pair.inc.in_dispatch, conn.in_dispatch = .{ true, true };
        RtHelpers.callVList(srv.request_listeners.items, &.{ inc_v, res_v });
        conn.in_dispatch, pair.inc.in_dispatch = .{ false, false };
        if (pending != null) pair.inc.clearListeners() else if (pair.inc.hasFlowTrigger() and !pair.inc.paused) NodeHttpAgent.flushIncoming(pair.inc, inc_v);
        if (comptime feat.async_rt) {
            if (pending == null) {
                Microtasks.drainTick();
            }
        }
    }

    fn reaches(self: *const HttpServer, target: *Collection) bool {
        for (self.ws_conns.items) |w| if (NetEventList.reachesAll(&w.listeners, target)) return true;
        return RtHelpers.reachesLists(.{ self.request_listeners.items, self.listening_listeners.items, self.close_listeners.items, self.error_listeners.items, self.upgrade_listeners.items }, target);
    }
};

pub const HttpServerRuntime = struct {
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
        var did, var n: usize = .{ false, 0 };
        while (!srv.stopping and srv.listen_sock != HttpNbIo.invalid_sock and n < HttpNbIo.max_accept_batch) : (n += 1) {
            const s = HttpNbIo.nbAccept(srv.listen_sock) orelse break;
            const c = allocator.create(HttpNbConn) catch break;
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
            fds_s[count.*], ent_s[count.*] = .{ f, e };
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
        for (active_servers.items, 0..) |c, i| snap[i] = c.read().asCol();
        defer for (snap) |c| c.drop();
        var fds_stack: [64]HttpNbIo.PollFd, var entries_stack: [64]PollEntry = .{ undefined, undefined };
        var fds_heap: std.ArrayList(HttpNbIo.PollFd), var entries_heap: std.ArrayList(PollEntry) = .{ .empty, .empty };

        defer fds_heap.deinit(allocator);
        defer entries_heap.deinit(allocator);
        var fd_count: usize, var use_heap, var did_work, var any_pipe = .{ 0, false, false, false };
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
                var ev: i16 = if (c.sent_fin or srv.findWs(c) != null or (c.state != .awaiting_res and c.state != .closing)) HttpNbIo.ev_in else 0;
                if (c.outLen() > 0) ev |= HttpNbIo.ev_out;
                if (ev != 0) {
                    c.retain();
                    pushPollFd(&fds_stack, &entries_stack, &fds_heap, &entries_heap, &fd_count, &use_heap, .{ .fd = c.sock, .events = ev, .revents = 0 }, .{ .srv = srv, .conn = c, .fd_idx = fd_count });
                }
            };
        }
        HttpNbIo.ensureWakePair();
        const wake_rx = HttpNbIo.getWakeRx();
        var wake_idx: ?usize = null;
        if (wake_rx != HttpNbIo.invalid_sock) {
            wake_idx = fd_count;
            const wf: HttpNbIo.PollFd = .{ .fd = wake_rx, .events = HttpNbIo.ev_in, .revents = 0 };
            const we: PollEntry = .{ .srv = snap[0].data.http_server.?, .conn = null, .fd_idx = fd_count };
            pushPollFd(&fds_stack, &entries_stack, &fds_heap, &entries_heap, &fd_count, &use_heap, wf, we);
        }
        const fds = if (use_heap) fds_heap.items else fds_stack[0..fd_count];
        const entries = if (use_heap) entries_heap.items else entries_stack[0..fd_count];

        defer for (entries) |e| if (e.conn) |c| c.release();
        var eff_timeout: i32 = if (any_pipe) 0 else timeout_ms;
        const arm_wake = wake_idx != null and eff_timeout > 0;
        if (arm_wake) {
            HttpNbIo.beginPollWait();
            if (EventLoopPoll.wake_state.load(.seq_cst) == 2 or hasPendingPipeline()) eff_timeout = 0;
        }
        if (fds.len > 0) _ = HttpNbIo.nbPoll(fds, eff_timeout);
        if (arm_wake) HttpNbIo.endPollWait();
        if (wake_idx) |wi| {
            if (fds[wi].revents != 0) {
                HttpNbIo.drainWake();
                did_work = true;
            }
        }
        for (entries) |e| {
            if (pending != null) break;
            if (wake_idx) |wi| {
                if (e.fd_idx == wi) continue;
            }
            const rev = fds[e.fd_idx].revents;
            if (e.conn) |c| {
                if (e.srv.findWs(c)) |w| {
                    if ((rev != 0 or w.recv_buf.items.len > w.recv_pos) and WsServerHub.handlePoll(w, rev)) {
                        did_work = true;
                    }
                } else if ((rev != 0 or (c.state == .read_head and c.read_pos < c.read_len)) and handleConnEvents(c, rev)) {
                    did_work = true;
                }
            } else if (rev & HttpNbIo.ev_in != 0 and acceptLoop(e.srv)) did_work = true;
        }
        const now = EventLoop.monotonicNs();

        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;
            var ci: usize = srv.conns.items.len;
            while (ci > 0) : (ci -= 1) {
                const c = srv.conns.items[ci - 1];
                if (!c.closed and c.sent_fin and c.outLen() == 0 and now - c.fin_ns > 5000 * std.time.ns_per_ms) {
                    c.drainAndClose();
                }
            }
            if (srv.closed and pending == null and srv.checkIdle()) {
                for (srv.close_listeners.items) |cb| scheduleCallback(cb, null);
                RtHelpers.dropList(&srv.close_listeners);
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |idx| {
                    active_servers.orderedRemove(idx).drop();
                }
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
        WsServerHub.cleanup();
        ExchangePool.cleanup();
        HttpNbIo.cleanup();
    }
};
