// Native node:http server SWAR helpers, ExchangePool, HttpServer, and HttpServerRuntime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const EventLoopPoll = _zls.EventLoopPoll;
const ExchangePool = _zls.ExchangePool;
const HttpNbConn = _zls.HttpNbConn;
const HttpNbIo = _zls.HttpNbIo;
const HttpObjPool = _zls.HttpObjPool;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WsServerConn = _zls.WsServerConn;
const WsServerHub = _zls.WsServerHub;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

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
        RtHelpers.clearVLists(.{
            &self.request_listeners,
            &self.listening_listeners,
            &self.close_listeners,
            &self.error_listeners,
            &self.upgrade_listeners,
        });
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

        while (self.ws_conns.items.len > 0) {
            WsServerHub.remove(self.ws_conns.items[self.ws_conns.items.len - 1]);
        }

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

    fn dispatchParsed(
        srv: *HttpServer,
        conn: *HttpNbConn,
        raw_head: []const u8,
        method: []const u8,
        url_off: u32,
        url_len: u32,
        is_http10: bool,
        body_owned: []u8,
    ) void {
        conn.state = .awaiting_res;

        if (srv.upgrade_listeners.items.len > 0 and body_owned.len == 0) {
            if (WsServerConn.findKey(raw_head, conn.hdr_spans.items)) |k| {
                return WsServerHub.upgrade(srv, conn, k, raw_head, method, url_off, url_len, is_http10);
            }
        }
        const pair = HttpObjPool.acquireServerPairBorrowed(.{
            .conn = conn,
            .head = raw_head,
            .method = method,
            .url_off = url_off,
            .url_len = url_len,
            .is_http10 = is_http10,
            .spans = conn.hdr_spans.items,
            .body = body_owned,
        });
        pair.inc.in_dispatch, conn.in_dispatch = .{ true, true };
        RtHelpers.callVList(srv.request_listeners.items, &.{ pair.inc_v, pair.res_v });
        const early_escaped = if (comptime use_arc)
            pair.inc_v.asCol().refs > 1
        else
            true;
        if (!pair.res.writable_ended or pending != null or early_escaped) {
            pair.inc.materializeToScratch(conn.hdr_spans.items);
        }
        conn.in_dispatch, pair.inc.in_dispatch = .{ false, false };

        if (pending != null) {
            pair.inc.clearListeners();
        } else if (pair.inc.hasFlowTrigger() and !pair.inc.paused) {
            NodeHttpAgent.flushIncoming(pair.inc, pair.inc_v);
        }
        if (comptime feat.async_rt) {
            if (pending == null and Microtasks.hasPending()) Microtasks.drainTick();
        }
        const can_reuse = pair.res.writable_ended and pending == null;
        HttpObjPool.releaseServerPairBorrowed(pair, can_reuse);
    }

    fn reaches(self: *const HttpServer, target: *Collection) bool {
        for (self.ws_conns.items) |w| if (NetEventList.reachesAll(&w.listeners, target)) return true;

        return RtHelpers.reachesLists(
            .{
                self.request_listeners.items,
                self.listening_listeners.items,
                self.close_listeners.items,
                self.error_listeners.items,
                self.upgrade_listeners.items,
            },
            target,
        );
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

        while (!srv.stopping and
            srv.listen_sock != HttpNbIo.invalid_sock and n < HttpNbIo.max_accept_batch) : (n += 1)
        {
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

    fn pushPollFd(
        fds_s: *[64]HttpNbIo.PollFd,
        ent_s: *[64]PollEntry,
        fds_h: *std.ArrayList(HttpNbIo.PollFd),
        ent_h: *std.ArrayList(PollEntry),
        count: *usize,
        use_h: *bool,
        f: HttpNbIo.PollFd,
        e: PollEntry,
    ) void {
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

    fn collectPollFds(
        snap: []const *Collection,
        fds_s: *[64]HttpNbIo.PollFd,
        ent_s: *[64]PollEntry,
        fds_h: *std.ArrayList(HttpNbIo.PollFd),
        ent_h: *std.ArrayList(PollEntry),
        fd_count: *usize,
        use_h: *bool,
    ) bool {
        var any_pipe = false;
        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;

            if (srv.has_ready_pipeline) {
                any_pipe = true;
                srv.has_ready_pipeline = false;
            }
            if (srv.listen_sock != HttpNbIo.invalid_sock) {
                pushPollFd(
                    fds_s,
                    ent_s,
                    fds_h,
                    ent_h,
                    fd_count,
                    use_h,
                    .{ .fd = srv.listen_sock, .events = HttpNbIo.ev_in, .revents = 0 },
                    .{ .srv = srv, .conn = null, .fd_idx = fd_count.* },
                );
            }
            for (srv.conns.items) |c| if (!c.closed and c.sock != HttpNbIo.invalid_sock) {
                var ev: i16 = if (c.sent_fin or
                    srv.findWs(c) != null or (c.state != .awaiting_res and
                    c.state != .closing))
                    HttpNbIo.ev_in
                else
                    0;

                if (c.outLen() > 0) ev |= HttpNbIo.ev_out;

                if (ev != 0) {
                    c.retain();
                    pushPollFd(
                        fds_s,
                        ent_s,
                        fds_h,
                        ent_h,
                        fd_count,
                        use_h,
                        .{ .fd = c.sock, .events = ev, .revents = 0 },
                        .{ .srv = srv, .conn = c, .fd_idx = fd_count.* },
                    );
                }
            };
        }
        return any_pipe;
    }

    fn finalizePoll(snap: []const *Collection) bool {
        var did_work = false;
        const now = EventLoop.monotonicNs();

        for (snap) |srv_col| {
            const srv = srv_col.data.http_server.?;

            var ci: usize = srv.conns.items.len;

            while (ci > 0) : (ci -= 1) {
                const c = srv.conns.items[ci - 1];

                if (!c.closed and
                    c.sent_fin and c.outLen() == 0 and now - c.fin_ns > 5000 * std.time.ns_per_ms)
                {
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

    fn pollWait(timeout_ms: i32) bool {
        const n_srv = active_servers.items.len;

        if (pending != null or n_srv == 0) return false;

        var snap_stack: [8]*Collection = undefined;

        const snap_heap: []*Collection = if (n_srv > 8)
            allocator.alloc(*Collection, n_srv) catch @panic("out of memory")
        else
            &.{};
        defer if (snap_heap.len > 0) allocator.free(snap_heap);

        const snap = if (n_srv <= 8) snap_stack[0..n_srv] else snap_heap;

        for (active_servers.items, 0..) |c, i| snap[i] = c.read().asCol();
        defer for (snap) |c| c.drop();

        var fds_stack: [64]HttpNbIo.PollFd, var entries_stack: [64]PollEntry = .{ undefined, undefined };

        var fds_heap: std.ArrayList(HttpNbIo.PollFd), var entries_heap: std.ArrayList(PollEntry) =
            .{ .empty, .empty };

        defer fds_heap.deinit(allocator);
        defer entries_heap.deinit(allocator);

        var fd_count: usize, var use_heap, var did_work = .{ 0, false, false };
        const any_pipe = collectPollFds(
            snap,
            &fds_stack,
            &entries_stack,
            &fds_heap,
            &entries_heap,
            &fd_count,
            &use_heap,
        );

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

        const entries = if (use_heap)
            entries_heap.items
        else
            entries_stack[0..fd_count];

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
                } else if ((rev != 0 or
                    (c.state == .read_head and
                        c.read_pos < c.read_len)) and handleConnEvents(c, rev))
                {
                    did_work = true;
                }
            } else if (rev & HttpNbIo.ev_in != 0 and acceptLoop(e.srv)) did_work = true;
        }
        if (finalizePoll(snap)) did_work = true;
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
