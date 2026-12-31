// Native node:http2 state, server/session/stream wrappers, and push helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NetEventList = _zls.NetEventList;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2Helpers = _zls.NodeHttp2Helpers;
const NodeHttp2Io = _zls.NodeHttp2Io;
const NodeHttp2Loop = _zls.NodeHttp2Loop;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const makeAddrObj = _zls.makeAddrObj;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttp2 = struct {
    const eq = std.mem.eql;
    const H2Io = NodeHttp2Io;
    const H2Help = NodeHttp2Helpers;
    const Codec = NodeHttp2Codec;
    const work_alloc = std.heap.smp_allocator;
    const srv_ev_names = [_][]const u8{ "listening", "stream", "session", "request", "close", "error", "sessionError" };
    const sess_ev_names = [_][]const u8{ "connect", "stream", "close", "error", "goaway", "frameError" };
    const st_ev_names = [_][]const u8{ "response", "data", "end", "close", "error", "aborted", "trailers", "finish", "push" };

    const SrvAct = enum { listen, address, close, ref, unref };

    const SessAct = enum { alpn, request, close, destroy, goaway, ref, unref };

    const StAct = enum { session, respond, write, end, close, set_enc, write_head, push_allowed, push_stream };

    const ServerState = struct {
        const Flags = packed struct { is_tls: bool = false, listening: bool = false, closing: bool = false, active: bool = false, referenced: bool = true, emit_listening: bool = false };
        id: u64,
        f: Flags = .{},
        tls_cfg: ?*H2Io.SharedTlsCfg = null,
        accept_core: ?*H2Io.AcceptCore = null,
        bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
        obj: V = .undef,
        listeners: [srv_ev_names.len]NetEventList = @splat(.{}),
    };

    const SessionState = struct {
        const Flags = packed struct { is_server: bool = false, is_tls: bool = false, connected: bool = false, closing: bool = false, closed: bool = false, destroyed: bool = false, active: bool = false, referenced: bool = true, remote_push_enabled: bool = true };
        id: u64,
        server_id: ?u64 = null,
        f: Flags = .{},
        authority: []u8 = &.{},
        alpn: []u8 = &.{},
        core: ?*H2Io.ConnCore = null,
        next_client_sid: i32 = 1,
        next_push_req_id: i32 = 1,
        pending_pushes: std.ArrayList(H2Help.PendingPush) = .empty,
        pending_err: V = .undef,
        obj: V = .undef,
        listeners: [sess_ev_names.len]NetEventList = @splat(.{}),
    };

    const StreamState = struct {
        const Flags = packed struct { is_server: bool = false, is_pushed: bool = false, headers_sent: bool = false, headers_received: bool = false, write_ended: bool = false, remote_ended: bool = false, end_emitted: bool = false, end_after_headers: bool = false, closed: bool = false, destroyed: bool = false, local_rst: bool = false };
        id: u64,
        sess_id: u64,
        stream_id: i32,
        f: Flags = .{},
        rst_code: u32 = 0,
        encoding: ?BufferEncoding = null,
        authority: []u8 = &.{},
        scheme: []u8 = &.{},
        buffered: std.ArrayList([]u8) = .empty,
        obj: V = .undef,
        listeners: [st_ev_names.len]NetEventList = @splat(.{}),
    };

    var servers: std.ArrayList(*ServerState) = .empty;
    var sessions: std.ArrayList(*SessionState) = .empty;
    var streams: std.ArrayList(*StreamState) = .empty;
    var next_id: u64 = 1;

    fn allocId() u64 {
        defer next_id += 1;
        return next_id;
    }

    fn meth(code: *const fn (Frame) V, arity: u16) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = 0, .env = null });
    }

    fn findById(comptime T: type, list: []const *T, id: u64) ?*T {
        for (list) |it| if (it.id == id) return it;
        return null;
    }

    fn findStreamBySid(sess_id: u64, sid: i32) ?*StreamState {
        for (streams.items) |st| if (st.sess_id == sess_id and st.stream_id == sid) return st;
        return null;
    }

    fn sessionCore(sess_id: u64) ?*H2Io.ConnCore {
        return if (findById(SessionState, sessions.items, sess_id)) |s| s.core else null;
    }

    fn closeSessionGraceful(sess: *SessionState) void {
        if (sess.f.closing or sess.f.closed) return;
        sess.f.closing = true;
        if (sess.core) |c| c.pushCmd(.{ .kind = .close });
    }

    fn clearStream(st: *StreamState) void {
        NetEventList.clearAll(&st.listeners);
        for (st.buffered.items) |chunk| allocator.free(chunk);
        st.buffered.clearAndFree(allocator);
        inline for (.{ &st.authority, &st.scheme }) |slot| {
            RtHelpers.freeBytes(allocator, slot.*);
            slot.* = &.{};
        }
        st.obj.replace(.undef);
    }

    fn isPushAllowed(st: *const StreamState) bool {
        if (!st.f.is_server or st.f.closed or st.f.destroyed) return false;
        const sess = findById(SessionState, sessions.items, st.sess_id) orelse return false;
        return !sess.f.closed and !sess.f.destroyed and sess.f.remote_push_enabled;
    }

    fn requireTarget(comptime T: type, frame: Frame) ?*T {
        const tag = if (comptime T == ServerState) "Http2Server" else if (comptime T == SessionState) "Http2Session" else "Http2Stream";
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
            const c = frame.receiver.asCol();
            if (c.lookup("\x00tag")) |t| if (t.*.isStr() and eq(u8, t.asStr().bytes, tag)) if (c.lookup("\x00id")) |sl| if (sl.*.isNum()) {
                const list = if (comptime T == ServerState) servers.items else if (comptime T == SessionState) sessions.items else streams.items;
                return findById(T, list, @intFromFloat(sl.asNum()));
            };
        }
        _ = Flow.throwError("TypeError", "Illegal invocation");
        return null;
    }

    fn addEvMethods(comptime T: type, obj: V) V {
        const ops = .{ .{ "on", "on" }, .{ "once", "once" }, .{ "addListener", "on" }, .{ "off", "off" }, .{ "removeListener", "off" } };
        inline for (ops) |pair| obj.asCol().assignProp(str(pair[0]), meth(EvOp(T, pair[1]), 2));
        return obj;
    }

    fn FieldGet(comptime T: type, comptime field: []const u8) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const obj = requireTarget(T, frame) orelse return .undef;
                if (comptime T == SessionState and eq(u8, field, "connecting")) {
                    return boolean(!obj.f.connected and !obj.f.closed and !obj.f.destroyed);
                }
                return if (comptime @hasField(T, field)) num(@floatFromInt(@field(obj, field))) else boolean(@field(obj.f, field));
            }
        }.call;
    }

    fn EvOp(comptime T: type, comptime op: []const u8) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ev = Builtins.arg(frame.args, 0);
                if (!ev.isStr() or !Builtins.arg(frame.args, 1).isCall()) {
                    return Flow.throwError("TypeError", "Event listener requires event name and callback");
                }
                const names = if (comptime T == ServerState) &srv_ev_names else if (comptime T == SessionState) &sess_ev_names else &st_ev_names;
                const obj = requireTarget(T, frame) orelse return .undef;
                const out = NetEventList.applyMethod(op, frame.receiver, frame.args, names, &obj.listeners);
                if (comptime T == StreamState) {
                    if (pending == null and (comptime eq(u8, op, "on") or eq(u8, op, "once")) and eq(u8, ev.asStr().bytes, "data")) {
                        flushStreamBuffered(obj);
                    }
                }
                return out;
            }
        }.call;
    }

    fn flushStreamBuffered(st: *StreamState) void {
        var emitted = st.f.end_emitted;
        H2Help.flushBuffered(&st.buffered, st.encoding, &st.listeners[1], &st.listeners[2], st.f.remote_ended, &emitted);
        st.f.end_emitted = emitted;
    }

    fn SrvOp(comptime act: SrvAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const srv = requireTarget(ServerState, frame) orelse return .undef;
                switch (comptime act) {
                    .ref, .unref => srv.f.referenced = (act == .ref),
                    .address => return if (srv.f.listening) H2Help.makeAddrObj(srv.bound_addr) else .nil,
                    .listen => {
                        if (srv.f.listening) {
                            return RtHelpers.throwCodeError("Error", "ERR_SERVER_ALREADY_LISTEN", "Server is already listening");
                        }
                        const ac = H2Help.startAccept(frame.args, &srv.listeners[5], &srv.listeners[0]) orelse return if (pending != null) .undef else frame.receiver.read();
                        srv.accept_core = ac;
                        srv.bound_addr = ac.bound_addr;
                        srv.f = .{ .is_tls = srv.f.is_tls, .listening = true, .active = true, .referenced = srv.f.referenced, .emit_listening = true };
                        srv.obj.replace(frame.receiver.read());
                    },
                    .close => {
                        H2Help.addCloseCb(&srv.listeners[4], Builtins.arg(frame.args, 0), !srv.f.active);
                        srv.f.listening = false;
                        srv.f.closing = true;
                        if (srv.accept_core) |ac| {
                            ac.stopAndDestroy();
                            srv.accept_core = null;
                        }
                        for (sessions.items) |sess| if (sess.server_id == srv.id and sess.f.active) closeSessionGraceful(sess);
                    },
                }
                return frame.receiver.read();
            }
        }.call;
    }

    fn makeServerObj(id: u64) V {
        return addEvMethods(ServerState, Collection.make(false, &.{
            str("\x00tag"), str("Http2Server"),      str("\x00id"),  num(@floatFromInt(id)),   str("\x00g:listening"), meth(FieldGet(ServerState, "listening"), 0),
            str("listen"),  meth(SrvOp(.listen), 2), str("address"), meth(SrvOp(.address), 0), str("close"),           meth(SrvOp(.close), 1),
            str("ref"),     meth(SrvOp(.ref), 0),    str("unref"),   meth(SrvOp(.unref), 0),
        }));
    }

    fn SessOp(comptime act: SessAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const sess = requireTarget(SessionState, frame) orelse return .undef;
                switch (comptime act) {
                    .alpn => return if (sess.alpn.len > 0) RtHelpers.makeStr(sess.alpn) else .undef,
                    .ref, .unref => {
                        sess.f.referenced = (act == .ref);
                        return frame.receiver.read();
                    },
                    .request => {
                        if (sess.f.is_server or sess.f.closed or sess.f.destroyed or sess.core == null) {
                            return RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_SESSION", "The session has been destroyed");
                        }
                        var mbuf: [16]u8 = undefined;
                        var mlen: usize = 0;
                        const pairs = Codec.buildH2Headers(Builtins.arg(frame.args, 0), true, if (sess.f.is_tls) "https" else "http", sess.authority, &mbuf, &mlen);
                        const es = H2Help.optEndStream(Builtins.arg(frame.args, 1), Codec.defaultEndStream(if (mlen > 0) mbuf[0..mlen] else "GET"));
                        const sid = sess.next_client_sid;
                        sess.next_client_sid += 2;
                        const st = createStreamState(sess.id, sid, false, true, es);
                        sess.core.?.pushCmd(.{ .kind = .req, .local_id = sid, .headers = pairs, .end_stream = es });
                        return st.obj.read();
                    },
                    .close => {
                        H2Help.addCloseCb(&sess.listeners[2], Builtins.arg(frame.args, 0), sess.f.closed);
                        closeSessionGraceful(sess);
                    },
                    .destroy => if (!sess.f.destroyed) {
                        sess.f.destroyed = true;
                        sess.f.closing = true;
                        const e = Builtins.arg(frame.args, 0);
                        if (e.isCol() and e.asCol().is_error) {
                            sess.pending_err.replace(e.read());
                        }
                        if (sess.core) |c| c.stopping.store(true, .release);
                    },
                    .goaway => if (sess.core) |c| {
                        c.pushCmd(.{ .kind = .goaway, .code = H2Help.parseU32Arg(Builtins.arg(frame.args, 0)) });
                    },
                }
                return .undef;
            }
        }.call;
    }

    fn makeSessionObj(id: u64, is_server: bool) V {
        return addEvMethods(SessionState, Collection.make(false, &.{
            str("\x00tag"),         str("Http2Session"),                       str("\x00id"),           num(@floatFromInt(id)),                        str("type"),               num(if (is_server) 0 else 1),
            str("\x00g:closed"),    meth(FieldGet(SessionState, "closed"), 0), str("\x00g:destroyed"),  meth(FieldGet(SessionState, "destroyed"), 0),  str("\x00g:alpnProtocol"), meth(SessOp(.alpn), 0),
            str("\x00g:encrypted"), meth(FieldGet(SessionState, "is_tls"), 0), str("\x00g:connecting"), meth(FieldGet(SessionState, "connecting"), 0), str("request"),            meth(SessOp(.request), 2),
            str("close"),           meth(SessOp(.close), 1),                   str("destroy"),          meth(SessOp(.destroy), 2),                     str("goaway"),             meth(SessOp(.goaway), 2),
            str("ref"),             meth(SessOp(.ref), 0),                     str("unref"),            meth(SessOp(.unref), 0),
        }));
    }

    fn doPushStream(st: *StreamState, args: []const V) V {
        if (!isPushAllowed(st)) {
            return RtHelpers.throwCodeError("Error", "ERR_HTTP2_PUSH_DISABLED", "HTTP/2 client has disabled pushed streams");
        }
        if (@mod(st.stream_id, 2) == 0) {
            return RtHelpers.throwCodeError("Error", "ERR_HTTP2_NESTED_PUSH", "Attempted to initiate a push stream from within a push stream");
        }
        const pa = H2Help.parsePushArgs(args) orelse return .undef;
        const sess = findById(SessionState, sessions.items, st.sess_id) orelse return RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_SESSION", "The session has been destroyed");
        const core = sess.core orelse return RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_SESSION", "The session has been destroyed");
        var mbuf: [16]u8 = undefined;
        var mlen: usize = 0;
        const def_scheme = if (st.scheme.len > 0) st.scheme else if (sess.f.is_tls) "https" else "http";
        const def_auth = if (st.authority.len > 0) st.authority else sess.authority;
        const pairs = Codec.buildH2Headers(pa.hdrs, true, def_scheme, def_auth, &mbuf, &mlen);
        const is_head = mlen > 0 and std.ascii.eqlIgnoreCase(mbuf[0..mlen], "HEAD");
        const es = is_head or H2Help.optEndStream(pa.opts, false);
        const headers_v = Codec.buildJsHeaders(pairs);
        const req_id = sess.next_push_req_id;
        sess.next_push_req_id += 1;
        sess.pending_pushes.append(allocator, .{ .req_id = req_id, .cb = pa.cb.read(), .headers_v = headers_v, .end_stream = es }) catch @panic("out of memory");
        core.pushCmd(.{ .kind = .push_promise, .local_id = st.stream_id, .headers = pairs, .code = @intCast(req_id) });
        return .undef;
    }

    fn StOp(comptime act: StAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const st = requireTarget(StreamState, frame) orelse return .undef;
                switch (comptime act) {
                    .session => {
                        const sess = findById(SessionState, sessions.items, st.sess_id) orelse return .undef;
                        return if (!sess.obj.isUndef()) sess.obj.read() else makeSessionObj(sess.id, sess.f.is_server);
                    },
                    .respond, .write_head => {
                        if (st.f.headers_sent) return if (comptime act == .respond) RtHelpers.throwCodeError("Error", "ERR_HTTP2_HEADERS_SENT", "Response has already been initiated") else frame.receiver.read();
                        if (st.f.closed or st.f.destroyed) return if (comptime act == .respond) RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_STREAM", "The stream has been destroyed") else frame.receiver.read();
                        if (sessionCore(st.sess_id)) |core| {
                            const pairs = Codec.buildH2Headers(Builtins.arg(frame.args, if (comptime act == .respond) 0 else 1), false, "", "", null, null);
                            if (comptime act == .write_head) {
                                Codec.overrideStatus(pairs, Builtins.arg(frame.args, 0));
                            }
                            const es = if (comptime act == .respond) H2Help.optEndStream(Builtins.arg(frame.args, 1), st.f.write_ended) else false;
                            st.f.headers_sent = true;
                            if (es) st.f.write_ended = true;
                            core.pushCmd(.{ .kind = .resp, .local_id = st.stream_id, .headers = pairs, .end_stream = es });
                        }
                        if (comptime act == .write_head) return frame.receiver.read();
                    },
                    .write, .end => {
                        const is_end = comptime act == .end;
                        const w = RtHelpers.parseWriteArgs(frame.args, is_end);
                        if (st.f.write_ended or st.f.closed or st.f.destroyed) {
                            if (comptime !is_end) {
                                return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
                            }
                            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
                            return frame.receiver.read();
                        }
                        var buf: std.ArrayList(u8) = .empty;
                        defer buf.deinit(allocator);
                        if (!H2Help.appendWriteChunk(&buf, w.chunk, w.enc)) return .undef;
                        const core = sessionCore(st.sess_id) orelse return if (is_end) frame.receiver.read() else boolean(false);
                        if (st.f.is_server and !st.f.headers_sent) {
                            st.f.headers_sent = true;
                            core.pushCmd(.{ .kind = .resp, .local_id = st.stream_id, .headers = Codec.buildH2Headers(.undef, false, "", "", null, null), .end_stream = false });
                        }
                        if (is_end) st.f.write_ended = true;
                        core.pushCmd(.{ .kind = .write, .local_id = st.stream_id, .data = RtHelpers.dupeBytes(work_alloc, buf.items), .end_stream = is_end });
                        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
                        return if (is_end) frame.receiver.read() else boolean(true);
                    },
                    .close => {
                        const a0 = Builtins.arg(frame.args, 0);
                        const code = H2Help.parseU32Arg(a0);
                        H2Help.addCloseCb(&st.listeners[3], if (a0.isCall()) a0 else Builtins.arg(frame.args, 1), st.f.closed);
                        if (!st.f.closed) {
                            st.rst_code = code;
                            st.f.write_ended = true;
                            st.f.local_rst = true;
                            if (sessionCore(st.sess_id)) |c| {
                                c.pushCmd(.{ .kind = .rst, .local_id = st.stream_id, .code = code });
                            }
                        }
                    },
                    .set_enc => {
                        const a0 = Builtins.arg(frame.args, 0);
                        st.encoding = if (a0.isUndef() or a0.isNil()) null else BufferBuiltin.parseEncoding(a0) orelse return Flow.throwError("TypeError", "Unknown encoding");
                        return frame.receiver.read();
                    },
                    .push_allowed => return boolean(isPushAllowed(st)),
                    .push_stream => return doPushStream(st, frame.args),
                }
                return .undef;
            }
        }.call;
    }

    fn makeStreamObj(id: u64, is_server: bool) V {
        const obj = addEvMethods(StreamState, Collection.make(false, &.{
            str("\x00tag"),       str("Http2Stream"),                         str("\x00id"),                num(@floatFromInt(id)),                              str("\x00g:id"),            meth(FieldGet(StreamState, "stream_id"), 0),
            str("\x00g:closed"),  meth(FieldGet(StreamState, "closed"), 0),   str("\x00g:destroyed"),       meth(FieldGet(StreamState, "destroyed"), 0),         str("\x00g:headersSent"),   meth(FieldGet(StreamState, "headers_sent"), 0),
            str("\x00g:rstCode"), meth(FieldGet(StreamState, "rst_code"), 0), str("\x00g:endAfterHeaders"), meth(FieldGet(StreamState, "end_after_headers"), 0), str("\x00g:writableEnded"), meth(FieldGet(StreamState, "write_ended"), 0),
            str("\x00g:session"), meth(StOp(.session), 0),                    str("respond"),               meth(StOp(.respond), 2),                             str("write"),               meth(StOp(.write), 3),
            str("end"),           meth(StOp(.end), 3),                        str("close"),                 meth(StOp(.close), 2),                               str("setEncoding"),         meth(StOp(.set_enc), 1),
        }));
        if (is_server) {
            obj.asCol().assignProp(str("\x00g:pushAllowed"), meth(StOp(.push_allowed), 0));
            obj.asCol().assignProp(str("pushStream"), meth(StOp(.push_stream), 3));
        }
        return obj;
    }

    const createStreamState = NodeHttp2Loop.createStreamState;
    const emitCompatRequest = NodeHttp2Loop.emitCompatRequest;
    const startSession = NodeHttp2Loop.startSession;
    const handleHeadersEvent = NodeHttp2Loop.handleHeadersEvent;
    const handlePushPromiseEvent = NodeHttp2Loop.handlePushPromiseEvent;
    const handlePushResult = NodeHttp2Loop.handlePushResult;
    const handleSessionEvent = NodeHttp2Loop.handleSessionEvent;
    const finishStreamClose = NodeHttp2Loop.finishStreamClose;
    const finishSessionClose = NodeHttp2Loop.finishSessionClose;
    const hasActiveServerSessions = NodeHttp2Loop.hasActiveServerSessions;
    const pollServer = NodeHttp2Loop.pollServer;
    const pollSession = NodeHttp2Loop.pollSession;
    const pump = NodeHttp2Loop.pump;
    const hasPending = NodeHttp2Loop.hasPending;
    const cleanup = NodeHttp2Loop.cleanup;
    const initServer = NodeHttp2Loop.initServer;
    const createServer = NodeHttp2Loop.createServer;
    const createSecureServer = NodeHttp2Loop.createSecureServer;
    const connect = NodeHttp2Loop.connect;
};
