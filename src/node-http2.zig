// Native node:http2 runtime: Http2Server, Http2Session, Http2Stream, and event loop pump.
const NodeHttp2 = struct {
    const eq = std.mem.eql;
    const H2Io = NodeHttp2Io;
    const H2Help = NodeHttp2Helpers;
    const Codec = NodeHttp2Codec;
    const work_alloc = std.heap.smp_allocator;
    const srv_ev_names = [_][]const u8{ "listening", "stream", "session", "request", "close", "error", "sessionError" };
    const sess_ev_names = [_][]const u8{ "connect", "stream", "close", "error", "goaway", "frameError" };
    const st_ev_names = [_][]const u8{ "response", "data", "end", "close", "error", "aborted", "trailers", "finish" };
    const SrvAct = enum { listen, address, close, ref, unref };
    const SessAct = enum { alpn, request, close, destroy, goaway, ref, unref };
    const StAct = enum { session, respond, write, end, close, set_enc, write_head };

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
        const Flags = packed struct { is_server: bool = false, is_tls: bool = false, connected: bool = false, closing: bool = false, closed: bool = false, destroyed: bool = false, active: bool = false, referenced: bool = true };
        id: u64,
        server_id: ?u64 = null,
        f: Flags = .{},
        authority: []u8 = &.{},
        alpn: []u8 = &.{},
        core: ?*H2Io.ConnCore = null,
        next_client_sid: i32 = 1,
        pending_err: V = .undef,
        obj: V = .undef,
        listeners: [sess_ev_names.len]NetEventList = @splat(.{}),
    };
    const StreamState = struct {
        const Flags = packed struct { is_server: bool = false, headers_sent: bool = false, headers_received: bool = false, write_ended: bool = false, remote_ended: bool = false, end_emitted: bool = false, end_after_headers: bool = false, closed: bool = false, destroyed: bool = false, local_rst: bool = false };
        id: u64,
        sess_id: u64,
        stream_id: i32,
        f: Flags = .{},
        rst_code: u32 = 0,
        encoding: ?BufferEncoding = null,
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
    fn meth(code: *const fn (Frame) V, arity: usize, id: usize) V {
        return Callable.make(code, arity, id, &.{});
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
        st.obj.replace(.undef);
    }
    fn requireTarget(comptime T: type, frame: Frame) ?*T {
        const tag = if (comptime T == ServerState) "Http2Server" else if (comptime T == SessionState) "Http2Session" else "Http2Stream";
        if (frame.receiver == .collection and frame.receiver.collection.kind == .object) {
            const c = frame.receiver.collection;
            if (c.lookup("\x00tag")) |t| if (t.* == .str and eq(u8, t.str.bytes, tag)) if (c.lookup("\x00id")) |sl| if (sl.* == .num) {
                const list = if (comptime T == ServerState) servers.items else if (comptime T == SessionState) sessions.items else streams.items;
                return findById(T, list, @intFromFloat(sl.num));
            };
        }
        _ = Flow.throwError("TypeError", "Illegal invocation");
        return null;
    }
    fn addEvMethods(comptime T: type, obj: V, comptime base: usize) V {
        const ops = .{ .{ "on", "on" }, .{ "once", "once" }, .{ "addListener", "on" }, .{ "off", "off" }, .{ "removeListener", "off" } };
        inline for (ops, 0..) |pair, i| obj.collection.assignProp(str(pair[0]), meth(EvOp(T, pair[1]), 2, base + i));
        return obj;
    }
    fn FieldGet(comptime T: type, comptime field: []const u8) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const obj = requireTarget(T, frame) orelse return .undef;
                if (comptime T == SessionState and eq(u8, field, "connecting")) return boolean(!obj.f.connected and !obj.f.closed and !obj.f.destroyed);
                return if (comptime @hasField(T, field)) num(@floatFromInt(@field(obj, field))) else boolean(@field(obj.f, field));
            }
        }.call;
    }
    fn EvOp(comptime T: type, comptime op: []const u8) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ev = Builtins.arg(frame.args, 0);
                if (ev != .str or Builtins.arg(frame.args, 1) != .callable) return Flow.throwError("TypeError", "Event listener requires event name and callback");
                const names = if (comptime T == ServerState) &srv_ev_names else if (comptime T == SessionState) &sess_ev_names else &st_ev_names;
                const obj = requireTarget(T, frame) orelse return .undef;
                const out = NetEventList.applyMethod(op, frame.receiver, frame.args, names, &obj.listeners);
                if (comptime T == StreamState) if (pending == null and (comptime eq(u8, op, "on") or eq(u8, op, "once")) and eq(u8, ev.str.bytes, "data")) flushStreamBuffered(obj);
                return out;
            }
        }.call;
    }
    fn flushStreamBuffered(st: *StreamState) void {
        while (st.buffered.items.len > 0 and pending == null and st.listeners[1].items.items.len > 0) {
            const raw = st.buffered.orderedRemove(0);
            const chunk_v = if (st.encoding) |enc| blk: {
                defer allocator.free(raw);
                break :blk BufferBuiltin.decodeBytes(raw, enc);
            } else BufferBuiltin.makeFromRaw(raw, true);
            defer chunk_v.drop();
            H2Help.emitEv(&st.listeners[1], &.{chunk_v});
        }
        if (pending == null and st.f.remote_ended and !st.f.end_emitted and st.buffered.items.len == 0) {
            st.f.end_emitted = true;
            H2Help.emitEv(&st.listeners[2], &.{});
        }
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
                        if (srv.f.listening) return RtHelpers.throwCodeError("Error", "ERR_SERVER_ALREADY_LISTEN", "Server is already listening");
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
            str("\x00tag"), str("Http2Server"),                   str("\x00id"),  num(@floatFromInt(id)),                str("\x00g:listening"), meth(FieldGet(ServerState, "listening"), 0, 0x4832_0001),
            str("listen"),  meth(SrvOp(.listen), 2, 0x4832_0002), str("address"), meth(SrvOp(.address), 0, 0x4832_0003), str("close"),           meth(SrvOp(.close), 1, 0x4832_0004),
            str("ref"),     meth(SrvOp(.ref), 0, 0x4832_000a),    str("unref"),   meth(SrvOp(.unref), 0, 0x4832_000b),
        }), 0x4832_0005);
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
                        if (sess.f.is_server or sess.f.closed or sess.f.destroyed or sess.core == null) return RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_SESSION", "The session has been destroyed");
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
                        if (e == .collection and e.collection.is_error) sess.pending_err.replace(e.read());
                        if (sess.core) |c| c.stopping.store(true, .release);
                    },
                    .goaway => if (sess.core) |c| c.pushCmd(.{ .kind = .goaway, .code = H2Help.parseU32Arg(Builtins.arg(frame.args, 0)) }),
                }
                return .undef;
            }
        }.call;
    }
    fn makeSessionObj(id: u64, is_server: bool) V {
        return addEvMethods(SessionState, Collection.make(false, &.{
            str("\x00tag"),         str("Http2Session"),                                    str("\x00id"),           num(@floatFromInt(id)),                                     str("type"),               num(if (is_server) 0 else 1),
            str("\x00g:closed"),    meth(FieldGet(SessionState, "closed"), 0, 0x4832_0020), str("\x00g:destroyed"),  meth(FieldGet(SessionState, "destroyed"), 0, 0x4832_0021),  str("\x00g:alpnProtocol"), meth(SessOp(.alpn), 0, 0x4832_0022),
            str("\x00g:encrypted"), meth(FieldGet(SessionState, "is_tls"), 0, 0x4832_0023), str("\x00g:connecting"), meth(FieldGet(SessionState, "connecting"), 0, 0x4832_0024), str("request"),            meth(SessOp(.request), 2, 0x4832_0025),
            str("close"),           meth(SessOp(.close), 1, 0x4832_0026),                   str("destroy"),          meth(SessOp(.destroy), 2, 0x4832_0027),                     str("goaway"),             meth(SessOp(.goaway), 2, 0x4832_0028),
            str("ref"),             meth(SessOp(.ref), 0, 0x4832_002e),                     str("unref"),            meth(SessOp(.unref), 0, 0x4832_002f),
        }), 0x4832_0029);
    }
    fn StOp(comptime act: StAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const st = requireTarget(StreamState, frame) orelse return .undef;
                switch (comptime act) {
                    .session => {
                        const sess = findById(SessionState, sessions.items, st.sess_id) orelse return .undef;
                        return if (sess.obj != .undef) sess.obj.read() else makeSessionObj(sess.id, sess.f.is_server);
                    },
                    .respond, .write_head => {
                        if (st.f.headers_sent) return if (comptime act == .respond) RtHelpers.throwCodeError("Error", "ERR_HTTP2_HEADERS_SENT", "Response has already been initiated") else frame.receiver.read();
                        if (st.f.closed or st.f.destroyed) return if (comptime act == .respond) RtHelpers.throwCodeError("Error", "ERR_HTTP2_INVALID_STREAM", "The stream has been destroyed") else frame.receiver.read();
                        if (sessionCore(st.sess_id)) |core| {
                            const pairs = Codec.buildH2Headers(Builtins.arg(frame.args, if (comptime act == .respond) 0 else 1), false, "", "", null, null);
                            if (comptime act == .write_head) Codec.overrideStatus(pairs, Builtins.arg(frame.args, 0));
                            const es = if (comptime act == .respond) H2Help.optEndStream(Builtins.arg(frame.args, 1), false) else false;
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
                            if (comptime !is_end) return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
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
                        H2Help.addCloseCb(&st.listeners[3], if (a0 == .callable) a0 else Builtins.arg(frame.args, 1), st.f.closed);
                        if (!st.f.closed) {
                            st.rst_code = code;
                            st.f.write_ended = true;
                            st.f.local_rst = true;
                            if (sessionCore(st.sess_id)) |c| c.pushCmd(.{ .kind = .rst, .local_id = st.stream_id, .code = code });
                        }
                    },
                    .set_enc => {
                        const a0 = Builtins.arg(frame.args, 0);
                        st.encoding = if (a0 == .undef or a0 == .nil) null else BufferBuiltin.parseEncoding(a0) orelse return Flow.throwError("TypeError", "Unknown encoding");
                        return frame.receiver.read();
                    },
                }
                return .undef;
            }
        }.call;
    }
    fn makeStreamObj(id: u64) V {
        return addEvMethods(StreamState, Collection.make(false, &.{
            str("\x00tag"),       str("Http2Stream"),                                      str("\x00id"),                num(@floatFromInt(id)),                                           str("\x00g:id"),            meth(FieldGet(StreamState, "stream_id"), 0, 0x4832_0040),
            str("\x00g:closed"),  meth(FieldGet(StreamState, "closed"), 0, 0x4832_0041),   str("\x00g:destroyed"),       meth(FieldGet(StreamState, "destroyed"), 0, 0x4832_0042),         str("\x00g:headersSent"),   meth(FieldGet(StreamState, "headers_sent"), 0, 0x4832_0043),
            str("\x00g:rstCode"), meth(FieldGet(StreamState, "rst_code"), 0, 0x4832_0044), str("\x00g:endAfterHeaders"), meth(FieldGet(StreamState, "end_after_headers"), 0, 0x4832_0045), str("\x00g:writableEnded"), meth(FieldGet(StreamState, "write_ended"), 0, 0x4832_0046),
            str("\x00g:session"), meth(StOp(.session), 0, 0x4832_0051),                    str("respond"),               meth(StOp(.respond), 2, 0x4832_0047),                             str("write"),               meth(StOp(.write), 3, 0x4832_0048),
            str("end"),           meth(StOp(.end), 3, 0x4832_0049),                        str("close"),                 meth(StOp(.close), 2, 0x4832_004a),                               str("setEncoding"),         meth(StOp(.set_enc), 1, 0x4832_004b),
        }), 0x4832_004c);
    }
    fn createStreamState(sess_id: u64, sid: i32, is_server: bool, headers_sent: bool, write_ended: bool) *StreamState {
        const st = allocator.create(StreamState) catch @panic("out of memory");
        st.* = .{ .id = allocId(), .sess_id = sess_id, .stream_id = sid, .f = .{ .is_server = is_server, .headers_sent = headers_sent, .write_ended = write_ended } };
        streams.append(allocator, st) catch @panic("out of memory");
        st.obj = makeStreamObj(st.id);
        return st;
    }
    fn emitCompatRequest(srv: *ServerState, st: *StreamState, headers_v: V) void {
        if (srv.listeners[3].items.items.len == 0 or pending != null) return;
        const req_v = addEvMethods(StreamState, Collection.make(false, &.{
            str("\x00tag"), str("Http2Stream"),                                                         str("\x00id"),      num(@floatFromInt(st.id)),                                              str("httpVersion"), str("2.0"),
            str("method"),  if (headers_v.collection.lookup(":method")) |sl| sl.read() else str("GET"), str("url"),         if (headers_v.collection.lookup(":path")) |sl| sl.read() else str("/"), str("headers"),     headers_v.read(),
            str("stream"),  st.obj.read(),                                                              str("setEncoding"), meth(StOp(.set_enc), 1, 0x4832_004b),
        }), 0x4832_004c);
        defer req_v.drop();
        const res_v = Collection.make(false, &.{
            str("\x00tag"),   str("Http2Stream"),                      str("\x00id"), num(@floatFromInt(st.id)),          str("stream"), st.obj.read(),
            str("writeHead"), meth(StOp(.write_head), 2, 0x4832_0060), str("write"),  meth(StOp(.write), 3, 0x4832_0048), str("end"),    meth(StOp(.end), 3, 0x4832_0049),
        });
        defer res_v.drop();
        H2Help.emitEv(&srv.listeners[3], &.{ req_v, res_v });
    }
    fn startSession(srv_id: ?u64, is_srv: bool, is_tls: bool, referenced: bool, auth: []const u8, core: *H2Io.ConnCore, on_connect: ?V) *SessionState {
        const sess = allocator.create(SessionState) catch @panic("out of memory");
        sess.* = .{ .id = allocId(), .server_id = srv_id, .f = .{ .is_server = is_srv, .is_tls = is_tls, .active = true, .referenced = referenced }, .authority = RtHelpers.dupeBytes(allocator, auth), .core = core };
        sess.obj = makeSessionObj(sess.id, is_srv);
        if (on_connect) |cb| sess.listeners[0].add(cb, true);
        sessions.append(allocator, sess) catch @panic("out of memory");
        core.thread = std.Thread.spawn(.{}, H2Io.ConnCore.workerMain, .{core}) catch @panic("thread spawn failed");
        return sess;
    }

    fn handleHeadersEvent(sess: *SessionState, ev: *const H2Io.Ev) void {
        const headers_v = Codec.buildJsHeaders(ev.headers);
        defer headers_v.drop();
        const flags_v = num(if (ev.end_stream) 5 else 4);
        if (sess.f.is_server) {
            if (findStreamBySid(sess.id, ev.stream_id)) |ex| return H2Help.emitEv(&ex.listeners[6], &.{ headers_v, flags_v });
            const st = createStreamState(sess.id, ev.stream_id, true, false, false);
            st.f.headers_received = true;
            st.f.end_after_headers = ev.end_stream;
            H2Help.emitEv(&sess.listeners[1], &.{ st.obj, headers_v, flags_v });
            if (pending == null) if (sess.server_id) |sid| if (findById(ServerState, servers.items, sid)) |srv| {
                H2Help.emitEv(&srv.listeners[1], &.{ st.obj, headers_v, flags_v });
                emitCompatRequest(srv, st, headers_v);
            };
        } else if (findStreamBySid(sess.id, ev.stream_id)) |st| {
            const first = !st.f.headers_received;
            st.f.headers_received = true;
            if (first) st.f.end_after_headers = ev.end_stream;
            H2Help.emitEv(&st.listeners[if (first) 0 else 6], &.{ headers_v, flags_v });
        }
    }
    fn handleSessionEvent(sess: *SessionState, ev: *H2Io.Ev) void {
        switch (ev.kind) {
            .connected => {
                sess.f.connected = true;
                RtHelpers.replaceStr(&sess.alpn, ev.data);
                if (!sess.f.is_server) H2Help.emitEv(&sess.listeners[0], &.{ sess.obj, .undef }) else if (sess.server_id) |sid| if (findById(ServerState, servers.items, sid)) |srv| H2Help.emitEv(&srv.listeners[2], &.{sess.obj});
            },
            .headers => handleHeadersEvent(sess, ev),
            .data, .end_stream => if (findStreamBySid(sess.id, ev.stream_id)) |st| if (!st.f.closed and !st.f.destroyed) {
                if (ev.kind == .data) st.buffered.append(allocator, RtHelpers.dupeBytes(allocator, ev.data)) catch @panic("out of memory") else st.f.remote_ended = true;
                flushStreamBuffered(st);
            },
            .stream_close => if (findStreamBySid(sess.id, ev.stream_id)) |st| finishStreamClose(st, ev.code),
            .goaway => {
                const opq = BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
                defer opq.drop();
                H2Help.emitEv(&sess.listeners[4], &.{ num(@floatFromInt(ev.code)), num(@floatFromInt(ev.last_sid)), opq });
            },
            .err => if (sess.pending_err == .undef) {
                sess.pending_err = H2Help.makeErrObj("ERR_HTTP2_ERROR", if (ev.data.len > 0) ev.data else "HTTP/2 session error");
            },
            .sess_close => {},
        }
    }
    fn finishStreamClose(st: *StreamState, code: u32) void {
        if (st.f.closed) return;
        st.f.closed = true;
        st.f.destroyed = true;
        st.f.write_ended = true;
        st.rst_code = code;
        if (pending == null and st.buffered.items.len > 0) flushStreamBuffered(st);
        if (pending == null and !st.f.remote_ended and code != 0) H2Help.emitEv(&st.listeners[5], &.{});
        if (pending == null and code != 0 and !st.f.local_rst and st.listeners[4].items.items.len > 0) {
            const ev = H2Help.makeErrObj("ERR_HTTP2_STREAM_ERROR", "Stream closed with error code");
            defer ev.drop();
            H2Help.emitEv(&st.listeners[4], &.{ev});
        }
        if (pending == null) H2Help.emitEv(&st.listeners[3], &.{});
        clearStream(st);
    }
    fn finishSessionClose(sess: *SessionState) bool {
        if (sess.core) |c| {
            c.stopAndDestroy();
            sess.core = null;
        }
        for (streams.items) |st| if (st.sess_id == sess.id and !st.f.closed) finishStreamClose(st, 0);
        sess.f.closed = true;
        sess.f.destroyed = true;
        sess.f.active = false;
        if (sess.pending_err != .undef) {
            const err_v = sess.pending_err;
            sess.pending_err = .undef;
            if (pending == null and sess.listeners[3].items.items.len == 0 and sess.server_id == null) pending = err_v else {
                defer err_v.drop();
                if (pending == null) {
                    if (sess.listeners[3].items.items.len > 0) H2Help.emitEv(&sess.listeners[3], &.{err_v}) else if (findById(ServerState, servers.items, sess.server_id.?)) |srv| {
                        if (srv.listeners[6].items.items.len > 0) H2Help.emitEv(&srv.listeners[6], &.{ err_v, sess.obj }) else H2Help.emitEv(&srv.listeners[5], &.{err_v});
                    }
                }
            }
        }
        if (pending == null) H2Help.emitEv(&sess.listeners[2], &.{});
        NetEventList.clearAll(&sess.listeners);
        sess.obj.replace(.undef);
        return true;
    }
    fn hasActiveServerSessions(srv_id: u64) bool {
        for (sessions.items) |sess| if (sess.server_id == srv_id and sess.f.active) return true;
        return false;
    }
    fn pollServer(srv: *ServerState) bool {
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
            for (batch.items) |stream| if (pending != null or srv.f.closing) stream.close(global_io) else {
                const core = work_alloc.create(H2Io.ConnCore) catch @panic("out of memory");
                core.* = .{ .f = .{ .is_server = true, .is_tls = srv.f.is_tls }, .tls_cfg = if (srv.tls_cfg) |cfg| cfg.retain() else null, .accepted_stream = stream };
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
    fn pollSession(sess: *SessionState) bool {
        const core = sess.core orelse return if (sess.f.active) finishSessionClose(sess) else false;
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
    fn pump() bool {
        var did = false;
        for (0..servers.items.len) |i| {
            if (pending == null and servers.items[i].f.active) did = pollServer(servers.items[i]) or did;
        }
        for (0..sessions.items.len) |i| {
            if (pending == null and sessions.items[i].f.active) did = pollSession(sessions.items[i]) or did;
        }
        for (0..servers.items.len) |i| {
            if (pending == null and servers.items[i].f.active and servers.items[i].f.closing and !hasActiveServerSessions(servers.items[i].id)) {
                did = pollServer(servers.items[i]) or did;
            }
        }
        return did;
    }
    fn hasPending() bool {
        for (servers.items) |s| if (s.f.active and s.f.referenced) return true;
        for (sessions.items) |s| if (s.f.active and s.f.referenced) return true;
        return false;
    }
    fn cleanup() void {
        for (servers.items) |s| {
            if (s.accept_core) |ac| ac.stopAndDestroy();
            if (s.tls_cfg) |cfg| cfg.release();
            NetEventList.clearAll(&s.listeners);
            s.obj.replace(.undef);
            allocator.destroy(s);
        }
        for (sessions.items) |s| {
            if (s.core) |c| c.stopAndDestroy();
            NetEventList.clearAll(&s.listeners);
            inline for (.{ &s.pending_err, &s.obj }) |v| v.replace(.undef);
            inline for (.{ s.authority, s.alpn }) |b| RtHelpers.freeBytes(allocator, b);
            allocator.destroy(s);
        }
        for (streams.items) |st| {
            clearStream(st);
            allocator.destroy(st);
        }
        inline for (.{ &servers, &sessions, &streams }) |l| {
            l.deinit(allocator);
            l.* = .empty;
        }
        next_id = 1;
    }
    fn initServer(is_tls: bool, tls_cfg: ?*H2Io.SharedTlsCfg, cb: V) V {
        const srv = allocator.create(ServerState) catch @panic("out of memory");
        srv.* = .{ .id = allocId(), .f = .{ .is_tls = is_tls }, .tls_cfg = tls_cfg };
        servers.append(allocator, srv) catch @panic("out of memory");
        if (cb == .callable) srv.listeners[3].add(cb, false);
        return makeServerObj(srv.id);
    }
    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        return initServer(false, null, if (a0 == .callable) a0 else Builtins.arg(args, 1));
    }
    fn createSecureServer(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);
        return initServer(true, H2Help.openServerTlsCfg(Builtins.arg(args, 0)) orelse return .undef, Builtins.arg(args, 1));
    }
    fn connect(args: []const V) V {
        if (!use_arc) fail("node:http2 requires ARC");
        defer Builtins.release(args);
        var spec = Codec.parseAuthority(Builtins.arg(args, 0)) orelse return .undef;
        defer spec.deinit();
        const a1 = Builtins.arg(args, 1);
        var copts = Codec.parseConnectOpts(a1) orelse return .undef;
        defer copts.deinit();
        const tls_cfg: ?*H2Io.SharedTlsCfg = if (spec.is_tls) (H2Help.openClientTlsCfg(&copts) orelse return .undef) else null;
        const core = work_alloc.create(H2Io.ConnCore) catch @panic("out of memory");
        core.* = .{ .f = .{ .is_tls = spec.is_tls }, .tls_cfg = tls_cfg, .target_host = RtHelpers.dupeBytes(work_alloc, spec.host), .target_port = spec.port, .sni_host = RtHelpers.dupeBytes(work_alloc, copts.servername orelse spec.host) };
        const cb: ?V = if (a1 == .callable) a1 else if (Builtins.arg(args, 2) == .callable) Builtins.arg(args, 2) else null;
        return startSession(null, false, spec.is_tls, true, spec.authority, core, cb).obj.read();
    }
};
