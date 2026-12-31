// Native node:tls server, connection pooling, and socket methods (NodeTlsServer).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const MbedTlsBio = _zls.MbedTlsBio;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTlsServer = struct {
    const Bio = MbedTlsBio;
    const srv_ev_names = [_][]const u8{ "listening", "secureConnection", "close", "error", "tlsClientError", "connection" };
    const sock_ev_names = [_][]const u8{ "data", "end", "close", "error" };

    const SockOp = enum {
        on,
        once,
        off,
        remove_all,
        write,
        end,
        destroy,
        set_enc,
        proto,
        addr,
    };
    const sock_specs = [_]struct {
        []const u8,
        SockOp,
        usize,
    }{ .{ "on", .on, 2 }, .{ "once", .once, 2 }, .{ "addListener", .on, 2 }, .{ "off", .off, 2 }, .{ "removeListener", .off, 2 }, .{ "removeAllListeners", .remove_all, 1 }, .{ "write", .write, 3 }, .{ "end", .end, 3 }, .{ "destroy", .destroy, 1 }, .{ "setEncoding", .set_enc, 1 }, .{ "getProtocol", .proto, 0 }, .{ "address", .addr, 0 } };

    const TlsConn = struct {
        const MainFlags = packed struct {
            emitted: bool = false,
            write_ended: bool = false,
            destroyed: bool = false,
            end_emitted: bool = false,
        };
        id: u64,
        srv: *TlsServer,
        bio: MbedTlsBio = .{},
        remote_addr: std.Io.net.IpAddress,
        thread: ?std.Thread = null,
        tx_queue: std.ArrayList(u8) = .empty,
        in_buf: std.ArrayList(u8) = .empty,
        alpn: []u8 = &.{},
        protocol: []u8 = &.{},
        listeners: [4]NetEventList = @splat(.{}),
        encoding: if (feat.binary) ?BufferEncoding else void = if (feat.binary) null else {},
        pending_err: V = .undef,
        f: MainFlags = .{},

        fn clearAndFree(self: *TlsConn) void {
            NetEventList.clearAll(&self.listeners);
            self.pending_err.replace(.undef);
            inline for (.{ self.alpn, self.protocol }) |s| RtHelpers.freeBytes(Bio.work_alloc, s);
            self.tx_queue.clearAndFree(Bio.work_alloc);
            self.in_buf.clearAndFree(Bio.work_alloc);
            Bio.work_alloc.destroy(self);
        }

        fn flushData(self: *TlsConn) bool {
            if (pending != null or self.f.destroyed or self.listeners[0].items.items.len == 0) {
                return false;
            }
            self.bio.mutex.lockUncancelable(global_io);
            var raw = self.in_buf;
            self.in_buf = .empty;
            self.bio.mutex.unlock(global_io);
            defer raw.deinit(Bio.work_alloc);
            if (raw.items.len == 0) return false;
            const val = if (comptime feat.binary) (if (self.encoding) |enc| BufferBuiltin.decodeBytes(raw.items, enc) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw.items) catch @panic("out of memory"), true)) else RtHelpers.makeStr(raw.items);
            defer val.drop();
            self.listeners[0].emit(&.{val});

            return true;
        }

        fn connWorker(self: *TlsConn) void {
            defer self.bio.setF("done");
            defer self.bio.finish();
            if (self.bio.stopping.load(.acquire)) return;
            self.bio.reader_thread = std.Thread.spawn(.{}, Bio.rxWorker, .{&self.bio}) catch return;

            const ssl = Bio.jex_tls_conn_new(self.srv.cfg, null, Bio.sendCb, Bio.recvCb, &self.bio) orelse return;
            defer Bio.jex_tls_conn_free(ssl);
            if (Bio.jex_tls_conn_handshake(ssl) != 0) return self.bio.setF("had_err");
            if (Bio.jex_tls_conn_alpn(ssl)) |p| {
                self.alpn = RtHelpers.dupeBytes(Bio.work_alloc, std.mem.span(p));
            }

            if (Bio.jex_tls_conn_protocol(ssl)) |p| {
                self.protocol = RtHelpers.dupeBytes(Bio.work_alloc, std.mem.span(p));
            }
            self.bio.mutex.lockUncancelable(global_io);
            self.bio.f.blocking = false;
            self.bio.f.hs_ok = true;
            self.bio.mutex.unlock(global_io);
            var rbuf: [8192]u8 = undefined;
            var st: packed struct { eof: bool = false, closed: bool = false } = .{};

            while (!self.bio.stopping.load(.acquire)) {
                self.bio.mutex.lockUncancelable(global_io);
                var out = self.tx_queue;
                self.tx_queue = .empty;
                const do_end = self.bio.f.want_end and !st.closed;
                const has_rx = !st.eof and (self.bio.rx_buf.items.len > 0 or self.bio.f.rx_eof or self.bio.f.rx_err or Bio.jex_tls_conn_pending(ssl) > 0);
                if (out.items.len == 0 and !do_end and !has_rx) {
                    if (st.eof and st.closed) return self.bio.mutex.unlock(global_io);
                    self.bio.cond.waitUncancelable(global_io, &self.bio.mutex);
                    self.bio.mutex.unlock(global_io);
                    continue;
                }
                self.bio.mutex.unlock(global_io);
                defer out.deinit(Bio.work_alloc);
                if (out.items.len > 0 and !Bio.writeAll(ssl, out.items)) {
                    return self.bio.setF("had_err");
                }
                if (do_end) {
                    Bio.jex_tls_conn_close(ssl);
                    self.bio.stream.?.shutdown(global_io, .send) catch {};
                    st.closed = true;
                }
                if (st.eof and st.closed) break;
                if (!has_rx) continue;
                const rc = Bio.jex_tls_conn_read_once(ssl, &rbuf, rbuf.len);
                if (rc == -2) continue;
                if (rc < 0) return self.bio.setF("had_err");
                self.bio.mutex.lockUncancelable(global_io);
                if (rc > 0) self.in_buf.appendSlice(Bio.work_alloc, rbuf[0..@intCast(rc)]) catch @panic("out of memory") else {
                    st.eof = true;
                    self.bio.f.had_eof = true;
                }
                self.bio.mutex.unlock(global_io);
            }
        }
    };

    const TlsServer = struct {
        id: u64,
        cfg: *anyopaque,
        listeners: [6]NetEventList = @splat(.{}),
        f: Bio.SrvFlags = .{},
        bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
        net_server: ?std.Io.net.Server = null,
        accept_thread: ?std.Thread = null,
        stopping: std.atomic.Value(bool) = .init(false),
        queue_mutex: std.Io.Mutex = .init,
        conns: std.ArrayList(*TlsConn) = .empty,
    };
    var servers: std.ArrayList(*TlsServer) = .empty;
    var next_srv_id: u64 = 1;
    var next_conn_id: std.atomic.Value(u64) = .init(1);

    fn acceptWorker(srv: *TlsServer) void {
        while (!srv.stopping.load(.acquire)) {
            const st = srv.net_server.?.accept(global_io) catch continue;
            if (srv.stopping.load(.acquire)) return st.close(global_io);

            const conn = Bio.work_alloc.create(TlsConn) catch @panic("out of memory");
            conn.* = .{
                .id = next_conn_id.fetchAdd(1, .monotonic),
                .srv = srv,
                .bio = .{ .stream = st },
                .remote_addr = st.socket.address,
            };
            srv.queue_mutex.lockUncancelable(global_io);

            if (!srv.stopping.load(.acquire)) if (std.Thread.spawn(.{}, TlsConn.connWorker, .{conn}) catch null) |t| {
                conn.thread = t;
                srv.conns.append(Bio.work_alloc, conn) catch @panic("out of memory");
                srv.queue_mutex.unlock(global_io);
                continue;
            };
            srv.queue_mutex.unlock(global_io);
            Bio.work_alloc.destroy(conn);
            st.close(global_io);
        }
    }

    fn findServer(frame: Frame) ?*TlsServer {
        const id = Bio.receiverId(frame, "TlsServer") orelse return Bio.failNull(*TlsServer, Flow.throwError("TypeError", "Illegal invocation"));
        for (servers.items) |srv| {
            if (srv.id == id) return srv;
        }

        return Bio.failNull(*TlsServer, Flow.throwError("Error", "TLS server is closed"));
    }

    fn findConn(frame: Frame) ?*TlsConn {
        const id = Bio.receiverId(frame, "TlsServerSocket") orelse return null;
        for (servers.items) |srv| {
            srv.queue_mutex.lockUncancelable(global_io);
            defer srv.queue_mutex.unlock(global_io);
            for (srv.conns.items) |c| {
                if (c.id == id and c.f.emitted) return c;
            }
        }

        return null;
    }

    fn sockWriteEnd(co: ?*TlsConn, receiver: V, args: []const V, comptime is_end: bool) V {
        if (co == null or co.?.f.write_ended or co.?.f.destroyed) return if (is_end) receiver.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        const c = co.?;
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (comptime feat.binary) {
            if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        } else if (w.chunk.isStr()) buf.appendSlice(allocator, w.chunk.asStr().bytes) catch @panic("out of memory");

        if (is_end) c.f.write_ended = true;
        c.bio.mutex.lockUncancelable(global_io);
        if (buf.items.len > 0) {
            c.tx_queue.appendSlice(Bio.work_alloc, buf.items) catch @panic("out of memory");
        }

        if (is_end) c.bio.f.want_end = true;
        c.bio.cond.signal(global_io);
        c.bio.mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);

        return if (is_end) receiver.read() else boolean(true);
    }

    fn SockFn(comptime op: SockOp) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const co = findConn(frame);
                if (comptime op == .write or op == .end) {
                    return sockWriteEnd(co, frame.receiver, frame.args, comptime op == .end);
                }
                if (comptime op == .proto) return if (co) |c| (if (!c.f.destroyed and c.protocol.len > 0) RtHelpers.makeStr(c.protocol) else .nil) else .nil;
                if (comptime op == .addr) return if (co) |c| Bio.addrObj(c.srv.bound_addr) else Collection.make(false, &.{});
                const c = co orelse return frame.receiver.read();
                if (comptime op == .destroy) {
                    if (!c.f.destroyed) {
                        c.f = .{
                            .emitted = c.f.emitted,
                            .write_ended = true,
                            .destroyed = true,
                            .end_emitted = c.f.end_emitted,
                        };
                        if (!Builtins.arg(frame.args, 0).isUndef() and !Builtins.arg(frame.args, 0).isNil()) {
                            c.pending_err.replace(frame.args[0].read());
                        }
                        c.bio.requestStop();
                    }
                } else if (comptime op == .set_enc) {
                    if (comptime feat.binary) c.encoding = if (Builtins.arg(frame.args, 0).isUndef() or Builtins.arg(frame.args, 0).isNil()) null else BufferBuiltin.parseEncoding(frame.args[0]) orelse return Flow.throwError("TypeError", "Unknown encoding");
                } else {
                    const out = Bio.applyEvOp(comptime @field(Bio.SrvOp, @tagName(op)), frame.receiver, frame.args, &sock_ev_names, &c.listeners);
                    if (pending == null and (comptime op == .on or op == .once) and Bio.eq(u8, frame.args[0].asStr().bytes, "data") and c.flushData()) {}
                    return out;
                }
                return frame.receiver.read();
            }
        };
    }

    fn makeSocketObject(conn: *TlsConn) V {
        var rbuf: [64]u8 = undefined;
        var pairs: [38]V = undefined;
        pairs[0..14].* = .{
            str("\x00tag"),
            str("TlsServerSocket"),
            str("\x00id"),
            num(@floatFromInt(conn.id)),
            str("encrypted"),
            boolean(true),
            str("authorized"),
            boolean(false),
            str("alpnProtocol"),
            if (conn.alpn.len > 0) RtHelpers.makeStr(conn.alpn) else boolean(false),
            str("remoteAddress"),
            RtHelpers.makeStr(Bio.fmtIp(conn.remote_addr, &rbuf)),
            str("remotePort"),
            num(@floatFromInt(conn.remote_addr.getPort())),
        };
        inline for (sock_specs, 0..) |sp, i| pairs[14 + i * 2 ..][0..2].* = .{ str(sp[0]), Callable.make(SockFn(sp[1]).call, sp[2], 0x5453_0020 + i, &.{}) };
        return Collection.make(false, &pairs);
    }

    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:tls requires ARC");
        defer Builtins.release(args);
        const cfg = Bio.parseServerTlsCfg(Builtins.arg(args, 0), null) orelse return .undef;
        const srv = Bio.work_alloc.create(TlsServer) catch @panic("out of memory");
        srv.* = .{ .id = next_srv_id, .cfg = cfg };
        next_srv_id += 1;
        if (Builtins.arg(args, 1).isCall()) srv.listeners[1].add(args[1], false);
        servers.append(allocator, srv) catch @panic("out of memory");
        return Bio.makeServerObj(NodeTlsServer, "TlsServer", 0x5453_0000, srv.id);
    }

    fn destroyConn(conn: *TlsConn) void {
        conn.srv.queue_mutex.lockUncancelable(global_io);
        if (std.mem.indexOfScalar(*TlsConn, conn.srv.conns.items, conn)) |i| {
            _ = conn.srv.conns.swapRemove(i);
        }
        conn.srv.queue_mutex.unlock(global_io);
        if (conn.thread) |t| t.join();
        conn.clearAndFree();
    }

    fn pollActiveConn(conn: *TlsConn) bool {
        var did = conn.flushData();
        conn.bio.mutex.lockUncancelable(global_io);
        const wf = conn.bio.f;
        conn.bio.mutex.unlock(global_io);
        if (wf.had_eof and pending == null and !conn.f.destroyed and !conn.f.end_emitted) {
            conn.f.end_emitted = true;
            _ = conn.flushData();
            if (pending == null) conn.listeners[1].emit(&.{});
            did = true;
            if (!wf.done and pending == null and !conn.f.write_ended and !conn.f.destroyed) {
                conn.f.write_ended = true;
                conn.bio.setF("want_end");
            }
        }
        if (!wf.done) return did;
        const had_err = wf.had_err or !conn.pending_err.isUndef();
        if (!conn.pending_err.isUndef()) {
            const ev = conn.pending_err;
            conn.pending_err = .undef;
            if (pending != null) ev.drop() else if (conn.listeners[3].items.items.len == 0) pending = ev else {
                defer ev.drop();
                conn.listeners[3].emit(&.{ev});
            }
        }
        if (pending == null) conn.listeners[2].emit(&.{boolean(had_err)});
        destroyConn(conn);
        return true;
    }

    fn pump() bool {
        if (pending != null) return false;
        var did = false;
        const srv_snap = allocator.dupe(*TlsServer, servers.items) catch @panic("out of memory");
        defer allocator.free(srv_snap);
        for (srv_snap) |srv| {
            if (pending != null) break;
            if (srv.f.emit_listening) {
                srv.f.emit_listening = false;
                srv.listeners[0].emit(&.{});
                did = true;
                if (pending != null) break;
            }
            srv.queue_mutex.lockUncancelable(global_io);
            const snap = allocator.dupe(*TlsConn, srv.conns.items) catch @panic("out of memory");
            srv.queue_mutex.unlock(global_io);
            defer allocator.free(snap);
            for (snap) |conn| {
                if (pending != null) break;
                if (!conn.f.emitted) {
                    conn.bio.mutex.lockUncancelable(global_io);
                    const wf = conn.bio.f;
                    conn.bio.mutex.unlock(global_io);
                    if (!wf.hs_ok and !wf.done) continue;
                    did = true;
                    if (!wf.hs_ok or srv.f.closed) {
                        if (wf.hs_ok) conn.bio.requestStop();
                        destroyConn(conn);
                        if (!wf.hs_ok and srv.listeners[4].items.items.len > 0) {
                            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("TLS handshake failed") });
                            ev.asCol().is_error = true;
                            defer ev.drop();
                            srv.listeners[4].emit(&.{ev});
                        }
                        continue;
                    }
                    conn.f.emitted = true;
                    const sock_v = makeSocketObject(conn);
                    defer sock_v.drop();
                    srv.listeners[1].emit(&.{sock_v});
                    if (pending != null) break;
                }
                if (pollActiveConn(conn)) did = true;
            }
            if (pending == null and srv.f.closed and !srv.f.close_emitted and srv.conns.items.len == 0) {
                srv.f.close_emitted = true;
                srv.listeners[2].emit(&.{});
                NetEventList.clearAll(&srv.listeners);
                did = true;
            }
        }
        return did;
    }

    fn hasPending() bool {
        for (servers.items) |srv| {
            if ((srv.f.listening and srv.f.refed) or srv.f.emit_listening or (srv.f.closed and !srv.f.close_emitted)) {
                return true;
            }
            srv.queue_mutex.lockUncancelable(global_io);
            const busy = srv.conns.items.len > 0;
            srv.queue_mutex.unlock(global_io);
            if (busy) return true;
        }
        return false;
    }

    fn cleanup() void {
        var saved = servers;
        servers = .empty;
        defer saved.deinit(allocator);
        for (saved.items) |srv| {
            Bio.stopAccept(srv);
            for (srv.conns.items) |conn| {
                conn.bio.requestStop();
                if (conn.thread) |t| t.join();
                conn.clearAndFree();
            }
            srv.conns.deinit(Bio.work_alloc);
            NetEventList.clearAll(&srv.listeners);
            Bio.jex_tls_cfg_free(srv.cfg);
            Bio.work_alloc.destroy(srv);
        }
        next_srv_id = 1;
        next_conn_id.store(1, .release);
    }
};
// @jex-rt:end
