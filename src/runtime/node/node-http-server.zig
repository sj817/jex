// Native node:http server runtime: HttpSwar, PendingExchange, ExchangePool, HttpServer, HttpServerRuntime, NodeHttpServer, WsServerHub.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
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
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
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
        if (list.capacity > 0 and !pushPool(std.ArrayList(HttpHeaderPair), &hb_q, &hb_n, list.*)) list.deinit(work_alloc);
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
        if (std.mem.indexOfScalar(*HttpServer, HttpServerRuntime.all_servers.items, self)) |i| _ = HttpServerRuntime.all_servers.swapRemove(i);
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
        if (srv.upgrade_listeners.items.len > 0 and body_owned.len == 0) if (WsServerConn.findKey(raw_head, conn.hdr_spans.items)) |k| return WsServerHub.upgrade(srv, conn, k, raw_head, method, url_off, url_len, is_http10);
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
        const fds = if (use_heap) fds_heap.items else fds_stack[0..fd_count];
        const entries = if (use_heap) entries_heap.items else entries_stack[0..fd_count];
        defer for (entries) |e| if (e.conn) |c| c.release();
        if (fds.len > 0) _ = HttpNbIo.nbPoll(fds, if (any_pipe) 0 else timeout_ms);
        for (entries) |e| {
            if (pending != null) break;
            const rev = fds[e.fd_idx].revents;
            if (e.conn) |c| {
                if (e.srv.findWs(c)) |w| {
                    if ((rev != 0 or w.recv_buf.items.len > w.recv_pos) and WsServerHub.handlePoll(w, rev)) did_work = true;
                } else if ((rev != 0 or (c.state == .read_head and c.read_pos < c.read_len)) and handleConnEvents(c, rev)) did_work = true;
            } else if (rev & HttpNbIo.ev_in != 0 and acceptLoop(e.srv)) did_work = true;
        }
        const now = EventLoop.monotonicNs();
        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;
            var ci: usize = srv.conns.items.len;
            while (ci > 0) : (ci -= 1) {
                const c = srv.conns.items[ci - 1];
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
        WsServerHub.cleanup();
        ExchangePool.cleanup();
        HttpNbIo.cleanup();
    }
};
pub const NodeHttpServer = struct {
    const eq = std.mem.eql;
    const static_methods = std.StaticStringMap(void).initComptime(.{ .{"GET"}, .{"POST"}, .{"PUT"}, .{"DELETE"}, .{"PATCH"}, .{"HEAD"}, .{"OPTIONS"}, .{"CONNECT"}, .{"TRACE"} });
    fn internStaticMethod(s: []const u8) ?[]const u8 {
        return if (static_methods.getIndex(s)) |idx| static_methods.keys()[idx] else null;
    }
    fn statusPhrase(code: u16) []const u8 {
        if (code == 300) return "Multiple Choices";
        if (code == 418) return "I'm a Teapot";
        return if (code <= 1023) (@as(std.http.Status, @enumFromInt(@as(u10, @intCast(code)))).phrase() orelse "unknown") else "unknown";
    }
    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);
        const srv = allocator.create(HttpServer) catch @panic("out of memory");
        srv.* = .{};
        HttpServerRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const cb = if (Builtins.arg(args, 0).isCall()) Builtins.arg(args, 0) else Builtins.arg(args, 1);
        if (cb.isCall()) srv.request_listeners.append(allocator, cb.read()) catch @panic("out of memory");
        return Collection.makeHttpServer(srv);
    }
    fn serverGetProperty(s: *const HttpServer, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(s.listening);
        if (eq(u8, name, "listen") or eq(u8, name, "close") or eq(u8, name, "address") or eq(u8, name, "on")) fail("http.Server methods require direct calls");
        return .undef;
    }
    fn serverListen(base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;
        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;
        const addr = if (std.ascii.eqlIgnoreCase(spec.host, "localhost")) std.Io.net.IpAddress{ .ip4 = .loopback(spec.port) } else std.Io.net.IpAddress.parse(spec.host, spec.port) catch return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        const bound = HttpNbIo.nbListen(addr) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (srv.error_listeners.items.len == 0) return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("Failed to listen on address"), str("code"), str(code) });
            ev.asCol().is_error = true;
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
        if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.asCol()) == null) HttpServerRuntime.active_servers.append(allocator, base.read().asCol()) catch @panic("out of memory");
        if (spec.cb) |f| RtHelpers.scheduleCallback(f, null);
        for (srv.listening_listeners.items) |f| RtHelpers.scheduleCallback(f, null);
        RtHelpers.dropList(&srv.listening_listeners);
        return base.read();
    }
    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(u8, name, "close")) {
            srv.listening, srv.closed = .{ false, true };
            srv.stopListen();
            _ = srv.checkIdle();
            if (Builtins.arg(args, 0).isCall()) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.asCol()) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
            return base.read();
        }
        if (comptime eq(u8, name, "address")) return if (!srv.listening) .nil else Collection.make(false, &.{ str("address"), RtHelpers.makeStr(srv.bound_host), str("family"), str(if (srv.bound_addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(srv.bound_port)) });
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener")) {
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) return Flow.throwError("TypeError", "Server.on requires event name and callback");
            inline for (.{ .{ "request", &srv.request_listeners }, .{ "listening", &srv.listening_listeners }, .{ "close", &srv.close_listeners }, .{ "error", &srv.error_listeners }, .{ "upgrade", &srv.upgrade_listeners } }) |p| if (eq(u8, args[0].asStr().bytes, p[0])) p[1].append(allocator, args[1].read()) catch @panic("out of memory");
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
pub const WsServerHub = struct {
    var next_id: u32 = 1;
    var map: std.AutoHashMapUnmanaged(u32, *WsServerConn) = .empty;
    fn lookup(f: Frame) ?*WsServerConn {
        return if (f.env.len > 0 and f.env[0].isNum()) map.get(@intFromFloat(f.env[0].asNum())) else null;
    }
    fn remove(w: *WsServerConn) void {
        _ = map.remove(w.id);
        if (std.mem.indexOfScalar(*WsServerConn, w.srv.ws_conns.items, w)) |i| _ = w.srv.ws_conns.swapRemove(i);
        w.clearListeners();
        inline for (.{ &w.recv_buf, &w.frag_buf }) |b| b.deinit(allocator);
        w.conn.release();
        allocator.destroy(w);
    }
    fn cleanup() void {
        map.deinit(allocator);
        map = .empty;
    }
    fn sendOrPing(comptime is_ping: bool, f: Frame) V {
        defer Builtins.release(f.args);
        const w = lookup(f) orelse return .undef;
        if (!is_ping and (f.args.len == 0 or w.ready_state != 1)) return .undef;
        const bin: ?[]const u8 = if (f.args.len == 0) &.{} else BinaryViews.extractBytes(f.args[0]) orelse if (f.args[0].isCol() and f.args[0].asCol().kind == .blob) f.args[0].asCol().data.blob.?.data else null;
        var owned: ?[]u8 = null;
        defer if (owned) |t| allocator.free(t);
        const p = bin orelse if (f.args[0].isStr()) f.args[0].asStr().bytes else if (is_ping) &.{} else blk: {
            owned = RtHelpers.toWebString(f.args[0]);
            break :blk owned.?;
        };
        w.sendFrame(if (is_ping) 0x9 else if (bin != null) 0x2 else 0x1, p);
        return .undef;
    }
    fn closeFn(f: Frame) V {
        defer Builtins.release(f.args);
        const w = lookup(f) orelse return .undef;
        if (w.ready_state >= 2) return .undef;
        const code: u16 = if (f.args.len > 0 and f.args[0].isNum()) @intFromFloat(@trunc(f.args[0].asNum())) else 1000;
        const ro: ?[]u8 = if (f.args.len > 1 and !f.args[1].isUndef()) RtHelpers.toWebString(f.args[1]) else null;
        defer if (ro) |r| allocator.free(r);
        var buf: [125]u8 = undefined;
        std.mem.writeInt(u16, buf[0..2], code, .big);
        const r: []const u8, const n = .{ ro orelse "", if (ro) |x| @min(x.len, 123) else 0 };
        @memcpy(buf[2 .. 2 + n], r[0..n]);
        w.sendClose(buf[0 .. 2 + n]);
        return .undef;
    }
    fn reg(comptime m: u8) *const fn (Frame) V {
        return struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);
                const w = lookup(fr) orelse return .undef;
                if (Builtins.arg(fr.args, 0).isStr() and Builtins.arg(fr.args, 1).isCall()) inline for (.{ "message", "close", "pong", "error" }, 0..) |e, i| if (std.mem.eql(u8, fr.args[0].asStr().bytes, e)) if (m == 2) w.listeners[i].remove(fr.args[1]) else w.listeners[i].add(fr.args[1], m == 1);
                return if (w.js_obj) |o| o.read() else .undef;
            }
        }.f;
    }
    fn act(comptime is_ping: bool) *const fn (Frame) V {
        return (struct {
            fn f(fr: Frame) V {
                return sendOrPing(is_ping, fr);
            }
        }).f;
    }
    fn drainFrames(w: *WsServerConn) bool {
        var did = false;
        while (w.ready_state < 3 and pending == null) {
            const avail = w.recv_buf.items[w.recv_pos..];
            if (avail.len < 2) break;
            if ((avail[0] & 0x70) != 0) {
                w.failProto();
                return did;
            }
            const fin, const op, const masked = .{ (avail[0] & 0x80) != 0, avail[0] & 0x0F, (avail[1] & 0x80) != 0 };
            var plen: u64, var off: usize = .{ avail[1] & 0x7F, 2 };
            if (plen == 126) {
                if (avail.len < 4) break;
                plen, off = .{ std.mem.readInt(u16, avail[2..4], .big), 4 };
            } else if (plen == 127) {
                if (avail.len < 10) break;
                if ((avail[2] & 0x80) != 0) {
                    w.failProto();
                    break;
                }
                plen, off = .{ std.mem.readInt(u64, avail[2..10], .big), 10 };
            }
            if ((op >= 8 and (!fin or plen > 125)) or plen > WsServerConn.max_msg) {
                w.failProto();
                break;
            }
            const moff = off;
            if (masked) off += 4;
            const len: usize = @intCast(plen);
            if (avail.len < off + len) break;
            const payload = allocator.alloc(u8, len) catch @panic("out of memory");
            defer allocator.free(payload);
            if (len > 0) @memcpy(payload, avail[off .. off + len]);
            if (masked) for (payload, 0..) |*b, i| {
                b.* ^= avail[moff + (i & 3)];
            };
            w.recv_pos, did = .{ w.recv_pos + off + len, true };
            if (!w.dispatchFrame(fin, op, payload)) break;
        }
        if (w.ready_state < 3 and w.recv_pos >= w.recv_buf.items.len) {
            w.recv_pos = 0;
            w.recv_buf.clearRetainingCapacity();
        } else if (w.ready_state < 3 and w.recv_pos > 4096) {
            const rem = w.recv_buf.items.len - w.recv_pos;
            std.mem.copyForwards(u8, w.recv_buf.items[0..rem], w.recv_buf.items[w.recv_pos..]);
            w.recv_buf.items.len, w.recv_pos = .{ rem, 0 };
        }
        return did;
    }
    fn handlePoll(w: *WsServerConn, rev: i16) bool {
        var did, const c = .{ false, w.conn };
        if (rev & HttpNbIo.ev_out != 0 and c.outLen() > 0) {
            c.flushOut();
            did = true;
        }
        if (!c.closed and (rev & HttpNbIo.ev_in != 0)) {
            var tmp: [16384]u8 = undefined;
            while (!c.closed and w.ready_state < 3) {
                const r = HttpNbIo.nbRecv(c.sock, &tmp);
                if (r.status == .ok and r.n > 0) {
                    w.recv_buf.appendSlice(allocator, tmp[0..r.n]) catch @panic("out of memory");
                    did = true;
                    continue;
                }
                if (r.status == .err or (r.status == .ok and r.n == 0)) {
                    _ = drainFrames(w);
                    if (w.ready_state < 3) w.finalize(1006, "", false);
                    return true;
                }
                break;
            }
        }
        if (w.ready_state < 3 and drainFrames(w)) did = true;
        if (w.ready_state < 3 and (rev & HttpNbIo.ev_err_hup != 0) and c.outLen() == 0) {
            w.finalize(1006, "", false);
            did = true;
        }
        return did;
    }
    fn upgrade(srv: *HttpServer, conn: *HttpNbConn, key: []const u8, raw_head: []const u8, method: []const u8, url_off: u32, url_len: u32, is_http10: bool) void {
        var digest: [20]u8, var accept: [28]u8, var resp: [160]u8, var h = .{ undefined, undefined, undefined, std.crypto.hash.Sha1.init(.{}) };
        for ([_][]const u8{ key, WsServerConn.guid }) |s| h.update(s);
        h.final(&digest);
        _ = std.base64.standard.Encoder.encode(&accept, &digest);
        conn.enqueueOut(std.fmt.bufPrint(&resp, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{accept}) catch return conn.closeSocket());
        const w, const id = .{ allocator.create(WsServerConn) catch @panic("out of memory"), next_id };
        next_id, w.* = .{ id + 1, .{ .id = id, .srv = srv, .conn = conn } };
        conn.retain();
        if (conn.read_pos < conn.read_len) w.recv_buf.appendSlice(allocator, conn.read_buf.items[conn.read_pos..conn.read_len]) catch @panic("out of memory");
        conn.read_pos, conn.read_len = .{ 0, 0 };
        const iv = num(@floatFromInt(id));
        const ws_v = Collection.make(false, &.{ str("readyState"), num(1), str("send"), Callable.make(act(false), 1, 0, &.{iv}), str("ping"), Callable.make(act(true), 1, 0, &.{iv}), str("close"), Callable.make(closeFn, 2, 0, &.{iv}), str("on"), Callable.make(reg(0), 2, 0, &.{iv}), str("once"), Callable.make(reg(1), 2, 0, &.{iv}), str("addListener"), Callable.make(reg(0), 2, 0, &.{iv}), str("addEventListener"), Callable.make(reg(0), 2, 0, &.{iv}), str("off"), Callable.make(reg(2), 2, 0, &.{iv}), str("removeListener"), Callable.make(reg(2), 2, 0, &.{iv}), str("removeEventListener"), Callable.make(reg(2), 2, 0, &.{iv}), str("CONNECTING"), num(0), str("OPEN"), num(1), str("CLOSING"), num(2), str("CLOSED"), num(3) });
        w.js_obj, _ = .{ ws_v.read().asCol(), map.put(allocator, id, w) catch @panic("out of memory") };
        srv.ws_conns.append(allocator, w) catch @panic("out of memory");
        const pair = HttpObjPool.acquireServerPair(conn, raw_head, method, url_off, url_len, is_http10, conn.hdr_spans.items, &.{});
        const inc_v, const head_v = .{ Collection.makeHttpIncoming(pair.inc), BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true) };
        pair.res.writable_ended = true;
        defer inline for (.{ inc_v, ws_v, head_v, Collection.makeHttpServerRes(pair.res) }) |v| v.drop();
        const ul = allocator.dupe(V, srv.upgrade_listeners.items) catch @panic("out of memory");
        defer allocator.free(ul);
        defer for (ul) |cb| cb.drop();
        for (ul) |cb| _ = cb.read();
        for (ul) |cb| {
            if (pending != null) break;
            var owned: [3]V = .{ inc_v.read(), ws_v.read(), head_v.read() };
            cb.asCall().call(&owned).drop();
            if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
        }
        if (w.ready_state < 3 and w.recv_buf.items.len > w.recv_pos) _ = drainFrames(w);
    }
};
