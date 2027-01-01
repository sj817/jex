// Native node:http2 event handling, polling loop, cleanup, and public entries (NodeHttp2Loop).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const NetEventList = _zls.NetEventList;
const NodeHttp2 = _zls.NodeHttp2;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttp2Loop = struct {
    const StOp = NodeHttp2.StOp;

    const EvOp = NodeHttp2.EvOp;

    const clearStream = NodeHttp2.clearStream;

    const makeServerObj = NodeHttp2.makeServerObj;

    const makeSessionObj = NodeHttp2.makeSessionObj;

    const makeStreamObj = NodeHttp2.makeStreamObj;

    const allocId = NodeHttp2.allocId;

    const findById = NodeHttp2.findById;

    const findStreamBySid = NodeHttp2.findStreamBySid;

    const flushStreamBuffered = NodeHttp2.flushStreamBuffered;

    const meth = NodeHttp2.meth;

    const work_alloc = NodeHttp2.work_alloc;

    const Codec = NodeHttp2.Codec;

    const H2Help = NodeHttp2.H2Help;

    const H2Io = NodeHttp2.H2Io;

    const ServerState = NodeHttp2.ServerState;

    const SessionState = NodeHttp2.SessionState;

    const StreamState = NodeHttp2.StreamState;
    pub fn createStreamState(
        sess_id: u64,
        sid: i32,
        is_server: bool,
        headers_sent: bool,
        write_ended: bool,
    ) *StreamState {
        const st = allocator.create(StreamState) catch @panic("out of memory");
        st.* = .{
            .id = allocId(),
            .sess_id = sess_id,
            .stream_id = sid,
            .f = .{ .is_server = is_server, .headers_sent = headers_sent, .write_ended = write_ended },
        };
        NodeHttp2.streams.append(allocator, st) catch @panic("out of memory");
        st.obj = makeStreamObj(st.id, is_server);

        return st;
    }

    pub fn emitCompatRequest(srv: *ServerState, st: *StreamState, headers_v: V) void {
        H2Help.emitCompatReq(
            &srv.listeners[3],
            st.id,
            st.obj,
            headers_v,
            meth(EvOp(StreamState, "on"), 2),
            meth(EvOp(StreamState, "once"), 2),
            meth(EvOp(StreamState, "off"), 2),
            meth(StOp(.set_enc), 1),
            meth(StOp(.write_head), 2),
            meth(StOp(.write), 3),
            meth(StOp(.end), 3),
        );
    }

    pub fn startSession(
        srv_id: ?u64,
        is_srv: bool,
        is_tls: bool,
        referenced: bool,
        auth: []const u8,
        core: *H2Io.ConnCore,
        on_connect: ?V,
    ) *SessionState {
        const sess = allocator.create(SessionState) catch @panic("out of memory");
        sess.* = .{
            .id = allocId(),
            .server_id = srv_id,
            .f = .{ .is_server = is_srv, .is_tls = is_tls, .active = true, .referenced = referenced },
            .authority = RtHelpers.dupeBytes(allocator, auth),
            .core = core,
        };
        sess.obj = makeSessionObj(sess.id, is_srv);

        if (on_connect) |cb| sess.listeners[0].add(cb, true);
        NodeHttp2.sessions.append(allocator, sess) catch @panic("out of memory");
        core.thread = std.Thread.spawn(
            .{},
            H2Io.ConnCore.workerMain,
            .{core},
        ) catch @panic("thread spawn failed");

        return sess;
    }

    pub fn handleHeadersEvent(sess: *SessionState, ev: *const H2Io.Ev) void {
        const headers_v = Codec.buildJsHeaders(ev.headers);
        defer headers_v.drop();

        const flags_v = num(if (ev.end_stream) 5 else 4);

        if (sess.f.is_server) {
            if (findStreamBySid(sess.id, ev.stream_id)) |ex| {
                return H2Help.emitEv(&ex.listeners[6], &.{ headers_v, flags_v });
            }
            const st = createStreamState(sess.id, ev.stream_id, true, false, false);
            st.f.headers_received = true;
            st.f.end_after_headers = ev.end_stream;
            H2Help.saveReqMeta(ev.headers, &st.authority, &st.scheme);
            H2Help.emitEv(&sess.listeners[1], &.{ st.obj, headers_v, flags_v });

            if (pending == null)
                if (sess.server_id) |sid|
                    if (findById(ServerState, NodeHttp2.servers.items, sid)) |srv| {
                        H2Help.emitEv(&srv.listeners[1], &.{ st.obj, headers_v, flags_v });
                        emitCompatRequest(srv, st, headers_v);
                    };
        } else if (findStreamBySid(sess.id, ev.stream_id)) |st| {
            const first = !st.f.headers_received;
            st.f.headers_received = true;

            if (first) st.f.end_after_headers = ev.end_stream;

            const ev_idx: usize = if (first)
                (if (st.f.is_pushed) 8 else 0)
            else
                6;
            H2Help.emitEv(&st.listeners[ev_idx], &.{ headers_v, flags_v });
        }
    }

    pub fn handlePushPromiseEvent(sess: *SessionState, ev: *const H2Io.Ev) void {
        if (sess.f.is_server) return;

        const headers_v = Codec.buildJsHeaders(ev.headers);
        defer headers_v.drop();

        const st = createStreamState(sess.id, ev.stream_id, false, true, true);
        st.f.is_pushed = true;
        H2Help.emitEv(&sess.listeners[1], &.{ st.obj, headers_v, num(4) });
    }

    pub fn handlePushResult(sess: *SessionState, ev: *const H2Io.Ev) void {
        const idx = for (sess.pending_pushes.items, 0..) |p, i| {
            if (p.req_id == ev.last_sid) break i;
        } else return;

        const item = sess.pending_pushes.orderedRemove(idx);
        defer {
            item.cb.drop();
            item.headers_v.drop();
        }
        const ps_obj: ?V = if (ev.stream_id > 0) blk: {
            const ps = createStreamState(sess.id, ev.stream_id, true, false, item.end_stream);
            ps.f.is_pushed = true;
            ps.f.remote_ended = true;
            ps.f.end_emitted = true;
            break :blk ps.obj;
        } else null;
        H2Help.invokePushCb(item.cb, ps_obj, item.headers_v, ev.code);
    }

    pub fn handleSessionEvent(sess: *SessionState, ev: *H2Io.Ev) void {
        switch (ev.kind) {
            .connected => {
                sess.f.connected = true;
                RtHelpers.replaceStr(&sess.alpn, ev.data);

                if (!sess.f.is_server) H2Help.emitEv(
                    &sess.listeners[0],
                    &.{ sess.obj, .undef },
                ) else if (sess.server_id) |sid|
                    if (findById(ServerState, NodeHttp2.servers.items, sid)) |srv|
                        H2Help.emitEv(&srv.listeners[2], &.{sess.obj});
            },
            .headers => handleHeadersEvent(sess, ev),
            .push_promise => handlePushPromiseEvent(sess, ev),
            .push_result => handlePushResult(sess, ev),
            .remote_settings => sess.f.remote_push_enabled = ev.end_stream,
            .data, .end_stream => if (findStreamBySid(sess.id, ev.stream_id)) |st|
                if (!st.f.closed and !st.f.destroyed) {
                    if (ev.kind == .data) {
                        st.buffered.append(allocator, RtHelpers.dupeBytes(allocator, ev.data)) catch
                            @panic("out of memory");
                    } else {
                        st.f.remote_ended = true;
                    }
                    flushStreamBuffered(st);
                },
            .stream_close => if (findStreamBySid(sess.id, ev.stream_id)) |st| {
                finishStreamClose(st, ev.code);
            },
            .goaway => H2Help.emitGoaway(&sess.listeners[4], ev.code, ev.last_sid),
            .err => if (sess.pending_err.isUndef()) {
                sess.pending_err = H2Help.makeErrObj(
                    "ERR_HTTP2_ERROR",
                    if (ev.data.len > 0) ev.data else "HTTP/2 session error",
                );
            },
            .sess_close => {},
        }
    }

    pub fn finishStreamClose(st: *StreamState, code: u32) void {
        if (st.f.closed) return;
        st.f.closed = true;
        st.f.destroyed = true;
        st.f.write_ended = true;
        st.rst_code = code;

        if (pending == null and st.buffered.items.len > 0) flushStreamBuffered(st);
        H2Help.emitStreamCloseEvents(&st.listeners, st.f.remote_ended, st.f.local_rst, code);
        clearStream(st);
    }

    pub fn finishSessionClose(sess: *SessionState) bool {
        if (sess.core) |c| {
            c.stopAndDestroy();
            sess.core = null;
        }
        for (NodeHttp2.streams.items) |st| if (st.sess_id == sess.id and !st.f.closed)
            finishStreamClose(st, 0);
        sess.f.closed = true;
        sess.f.destroyed = true;
        sess.f.active = false;

        if (!sess.pending_err.isUndef()) {
            const err_v = sess.pending_err;
            sess.pending_err = .undef;

            if (pending == null and sess.listeners[3].items.items.len == 0 and sess.server_id == null)
                pending = err_v
            else {
                defer err_v.drop();

                if (pending == null) {
                    if (sess.listeners[3].items.items.len > 0) H2Help.emitEv(
                        &sess.listeners[3],
                        &.{err_v},
                    ) else if (findById(ServerState, NodeHttp2.servers.items, sess.server_id.?)) |srv| {
                        if (srv.listeners[6].items.items.len > 0) {
                            H2Help.emitEv(&srv.listeners[6], &.{ err_v, sess.obj });
                        } else {
                            H2Help.emitEv(&srv.listeners[5], &.{err_v});
                        }
                    }
                }
            }
        }

        if (pending == null) H2Help.emitEv(&sess.listeners[2], &.{});
        H2Help.clearPendingPushes(&sess.pending_pushes);
        NetEventList.clearAll(&sess.listeners);
        sess.obj.replace(.undef);

        return true;
    }

    pub fn hasActiveServerSessions(srv_id: u64) bool {
        for (NodeHttp2.sessions.items) |sess| if (sess.server_id == srv_id and sess.f.active) return true;

        return false;
    }

    pub fn pollServer(srv: *ServerState) bool {
        var did = false;

        if (srv.f.emit_listening) {
            srv.f.emit_listening = false;
            H2Help.emitEv(&srv.listeners[0], &.{});
            did = true;
        }
        if (srv.accept_core) |ac| {
            var batch = H2Io.takeList(std.Io.net.Stream, &ac.queue_mutex, &ac.accepted);
            defer batch.deinit(work_alloc);

            if (batch.items.len > 0) did = true;

            for (batch.items) |stream| if (pending != null or srv.f.closing)
                stream.close(global_io)
            else {
                const core = work_alloc.create(H2Io.ConnCore) catch @panic("out of memory");
                core.* = .{
                    .f = .{ .is_server = true, .is_tls = srv.f.is_tls },
                    .tls_cfg = if (srv.tls_cfg) |cfg| cfg.retain() else null,
                    .accepted_stream = stream,
                };
                _ = startSession(srv.id, true, srv.f.is_tls, srv.f.referenced, "", core, null);
            };
        }
        if (pending == null and srv.f.closing and !hasActiveServerSessions(srv.id)) {
            srv.f.active = false;
            H2Help.emitEv(&srv.listeners[4], &.{});
            NetEventList.clearAll(&srv.listeners);
            srv.obj.replace(.undef);
            did = true;
        }
        return did;
    }

    pub fn pollSession(sess: *SessionState) bool {
        const core = sess.core orelse return if (sess.f.active)
            finishSessionClose(sess)
        else
            false;

        var did = false;

        for (0..2) |pass| {
            var batch = H2Io.takeList(H2Io.Ev, &core.ev_mutex, &core.evs);
            defer batch.deinit(work_alloc);

            if (batch.items.len > 0) did = true;

            for (batch.items) |*ev| {
                defer H2Io.freePayload(ev.headers, ev.data);

                if (pending == null and !sess.f.destroyed) handleSessionEvent(sess, ev);
            }
            if (pass == 0 and !core.done.load(.acquire)) return did;
        }
        return finishSessionClose(sess);
    }

    pub fn pump() bool {
        var did = false;

        for (0..NodeHttp2.servers.items.len) |i| {
            if (pending == null and NodeHttp2.servers.items[i].f.active) {
                did = pollServer(NodeHttp2.servers.items[i]) or did;
            }
        }
        for (0..NodeHttp2.sessions.items.len) |i| {
            if (pending == null and NodeHttp2.sessions.items[i].f.active) {
                did = pollSession(NodeHttp2.sessions.items[i]) or did;
            }
        }
        for (0..NodeHttp2.servers.items.len) |i| {
            if (pending == null and NodeHttp2.servers.items[i].f.active and
                NodeHttp2.servers.items[i].f.closing and
                !hasActiveServerSessions(NodeHttp2.servers.items[i].id))
            {
                did = pollServer(NodeHttp2.servers.items[i]) or did;
            }
        }
        return did;
    }

    pub fn hasPending() bool {
        for (NodeHttp2.servers.items) |s| if (s.f.active and s.f.referenced) return true;

        for (NodeHttp2.sessions.items) |s| if (s.f.active and s.f.referenced) return true;

        return false;
    }

    pub fn cleanup() void {
        for (NodeHttp2.servers.items) |s| {
            if (s.accept_core) |ac| ac.stopAndDestroy();

            if (s.tls_cfg) |cfg| cfg.release();
            NetEventList.clearAll(&s.listeners);
            s.obj.replace(.undef);
            allocator.destroy(s);
        }
        for (NodeHttp2.sessions.items) |s| {
            if (s.core) |c| c.stopAndDestroy();
            H2Help.clearPendingPushes(&s.pending_pushes);
            NetEventList.clearAll(&s.listeners);
            inline for (.{ &s.pending_err, &s.obj }) |v| v.replace(.undef);
            inline for (.{ s.authority, s.alpn }) |b| RtHelpers.freeBytes(allocator, b);
            allocator.destroy(s);
        }
        for (NodeHttp2.streams.items) |st| {
            clearStream(st);
            allocator.destroy(st);
        }
        inline for (.{ &NodeHttp2.servers, &NodeHttp2.sessions, &NodeHttp2.streams }) |l| {
            l.deinit(allocator);
            l.* = .empty;
        }
        NodeHttp2.next_id = 1;
    }

    pub fn initServer(is_tls: bool, tls_cfg: ?*H2Io.SharedTlsCfg, cb: V) V {
        const srv = allocator.create(ServerState) catch @panic("out of memory");
        srv.* = .{ .id = allocId(), .f = .{ .is_tls = is_tls }, .tls_cfg = tls_cfg };
        NodeHttp2.servers.append(allocator, srv) catch @panic("out of memory");

        if (cb.isCall()) srv.listeners[3].add(cb, false);

        return makeServerObj(srv.id);
    }

    pub fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);

        const a0 = Builtins.arg(args, 0);

        return initServer(false, null, if (a0.isCall())
            a0
        else
            Builtins.arg(args, 1));
    }

    pub fn createSecureServer(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);

        return initServer(
            true,
            H2Help.openServerTlsCfg(Builtins.arg(args, 0)) orelse return .undef,
            Builtins.arg(args, 1),
        );
    }

    pub fn connect(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);

        var spec = Codec.parseAuthority(Builtins.arg(args, 0)) orelse return .undef;
        defer spec.deinit();

        const a1 = Builtins.arg(args, 1);

        var copts = Codec.parseConnectOpts(a1) orelse return .undef;
        defer copts.deinit();

        const tls_cfg: ?*H2Io.SharedTlsCfg = if (spec.is_tls)
            (H2Help.openClientTlsCfg(&copts) orelse return .undef)
        else
            null;

        const core = work_alloc.create(H2Io.ConnCore) catch @panic("out of memory");
        core.* = .{ .f = .{
            .is_tls = spec.is_tls,
            .enable_push = copts.enable_push,
        }, .tls_cfg = tls_cfg, .target_host = RtHelpers.dupeBytes(
            work_alloc,
            spec.host,
        ), .target_port = spec.port, .sni_host = RtHelpers.dupeBytes(
            work_alloc,
            copts.servername orelse spec.host,
        ) };

        const cb: ?V = if (a1.isCall())
            a1
        else if (Builtins.arg(args, 2).isCall()) Builtins.arg(args, 2) else null;

        return startSession(null, false, spec.is_tls, true, spec.authority, core, cb).obj.read();
    }
};
