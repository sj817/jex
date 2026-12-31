// Native node:tls server runtime backed by Mbed-TLS (c-shim-mbedtls.c) and shared MbedTlsBio.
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
pub const MbedTlsBio = struct {
    const work_alloc = std.heap.smp_allocator;
    const eq = std.mem.eql;
    const SendFn = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
    const RecvFn = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) c_int;
    const SrvOp = enum { listening, listen, address, close, ref, unref, on, once, off, remove_all };
    const SrvFlags = packed struct { listening: bool = false, ever_started: bool = false, closed: bool = false, close_emitted: bool = false, emit_listening: bool = false, refed: bool = true };
    const BioFlags = packed struct { rx_eof: bool = false, rx_err: bool = false, blocking: bool = true, want_end: bool = false, had_eof: bool = false, had_err: bool = false, hs_ok: bool = false, done: bool = false };
    const srv_specs = [_]struct { []const u8, SrvOp, usize }{ .{ "\x00g:listening", .listening, 0 }, .{ "listen", .listen, 1 }, .{ "address", .address, 0 }, .{ "close", .close, 1 }, .{ "on", .on, 2 }, .{ "once", .once, 2 }, .{ "addListener", .on, 2 }, .{ "off", .off, 2 }, .{ "removeListener", .off, 2 }, .{ "removeAllListeners", .remove_all, 1 }, .{ "ref", .ref, 0 }, .{ "unref", .unref, 0 } };
    extern "c" fn jex_tls_srv_cfg_new(cert_pem: [*]const u8, cert_len: usize, key_pem: [*]const u8, key_len: usize, alpn_csv: ?[*:0]const u8) ?*anyopaque;
    extern "c" fn jex_tls_cfg_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_new(cfg_ptr: *anyopaque, sni_host: ?[*:0]const u8, send_fn: SendFn, recv_fn: RecvFn, io_ctx: ?*anyopaque) ?*anyopaque;
    extern "c" fn jex_tls_conn_handshake(ptr: *anyopaque) c_int;
    extern "c" fn jex_tls_conn_read_once(ptr: *anyopaque, buf: [*]u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_pending(ptr: ?*anyopaque) usize;
    extern "c" fn jex_tls_conn_write(ptr: *anyopaque, buf: [*]const u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_close(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_alpn(ptr: ?*anyopaque) ?[*:0]const u8;
    extern "c" fn jex_tls_conn_protocol(ptr: ?*anyopaque) ?[*:0]const u8;
    extern "c" fn jex_tls_conn_free(ptr: ?*anyopaque) void;
    stream: ?std.Io.net.Stream = null,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    rx_buf: std.ArrayList(u8) = .empty,
    f: BioFlags = .{},
    stopping: std.atomic.Value(bool) = .init(false),
    reader_thread: ?std.Thread = null,
    fn failNull(comptime T: type, _: V) ?T {
        return null;
    }
    fn sendStream(st: std.Io.net.Stream, buf: [*]const u8, len: usize) c_int {
        var wbuf: [4096]u8 = undefined;
        var sw = st.writer(global_io, &wbuf);
        const n = @min(len, 65536);
        sw.interface.writeAll(buf[0..n]) catch return -1;
        sw.interface.flush() catch return -1;
        return @intCast(n);
    }
    fn writeAll(ssl: *anyopaque, data: []const u8) bool {
        var off: usize = 0;
        while (off < data.len) {
            const rc = jex_tls_conn_write(ssl, data[off..].ptr, @min(data.len - off, 65536));
            if (rc <= 0) return false;
            off += @intCast(rc);
        }
        return true;
    }
    fn setF(self: *MbedTlsBio, comptime field: []const u8) void {
        self.mutex.lockUncancelable(global_io);
        @field(self.f, field) = true;
        self.cond.signal(global_io);
        self.mutex.unlock(global_io);
    }
    fn rxWorker(self: *MbedTlsBio) void {
        var rbuf: [8192]u8 = undefined;
        var sr = self.stream.?.reader(global_io, &rbuf);
        while (!self.stopping.load(.acquire)) {
            const chunk = sr.interface.peekGreedy(1) catch |err| return if (err == error.EndOfStream) self.setF("rx_eof") else self.setF("rx_err");
            self.mutex.lockUncancelable(global_io);
            self.rx_buf.appendSlice(work_alloc, chunk) catch @panic("out of memory");
            self.cond.signal(global_io);
            self.mutex.unlock(global_io);
            sr.interface.toss(chunk.len);
        }
    }
    fn sendCb(ctx: ?*anyopaque, buf: [*]const u8, len: usize) callconv(.c) c_int {
        const self: *MbedTlsBio = @ptrCast(@alignCast(ctx orelse return -1));
        return if (self.stopping.load(.acquire)) -1 else sendStream(self.stream orelse return -1, buf, len);
    }
    fn recvCb(ctx: ?*anyopaque, buf: [*]u8, len: usize) callconv(.c) c_int {
        const self: *MbedTlsBio = @ptrCast(@alignCast(ctx orelse return -1));
        if (len == 0) return 0;
        self.mutex.lockUncancelable(global_io);
        defer self.mutex.unlock(global_io);
        while (self.rx_buf.items.len == 0) {
            if (self.f.rx_eof) return 0;
            if (self.f.rx_err or self.stopping.load(.acquire)) return -1;
            if (!self.f.blocking) return -2;
            self.cond.waitUncancelable(global_io, &self.mutex);
        }
        const take = @min(@min(self.rx_buf.items.len, len), 65536);
        @memcpy(buf[0..take], self.rx_buf.items[0..take]);
        std.mem.copyForwards(u8, self.rx_buf.items[0 .. self.rx_buf.items.len - take], self.rx_buf.items[take..]);
        self.rx_buf.items.len -= take;
        return @intCast(take);
    }
    fn requestStop(self: *MbedTlsBio) void {
        self.stopping.store(true, .release);
        self.mutex.lockUncancelable(global_io);
        if (self.stream) |st| st.shutdown(global_io, .both) catch {};
        self.cond.signal(global_io);
        self.mutex.unlock(global_io);
    }
    fn finish(self: *MbedTlsBio) void {
        self.requestStop();
        if (self.reader_thread) |t| t.join();
        self.mutex.lockUncancelable(global_io);
        const st = self.stream;
        self.stream = null;
        self.rx_buf.clearAndFree(work_alloc);
        self.mutex.unlock(global_io);
        if (st) |s| s.close(global_io);
    }
    fn fmtIp(addr: std.Io.net.IpAddress, buf: *[64]u8) []const u8 {
        return if (addr == .ip4) std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ addr.ip4.bytes[0], addr.ip4.bytes[1], addr.ip4.bytes[2], addr.ip4.bytes[3] }) catch unreachable else std.fmt.bufPrint(buf, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = addr.ip6.bytes, .interface_name = null }}) catch unreachable;
    }
    fn addrObj(addr: std.Io.net.IpAddress) V {
        var buf: [64]u8 = undefined;
        return Collection.make(false, &.{ str("address"), RtHelpers.makeStr(fmtIp(addr, &buf)), str("family"), str(if (addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(addr.getPort())) });
    }
    fn receiverId(frame: Frame, expected_tag: []const u8) ?u64 {
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) return null;
        const tag = frame.receiver.asCol().lookup("\x00tag") orelse return null;
        const id_sl = frame.receiver.asCol().lookup("\x00id") orelse return null;
        return if (tag.*.isStr() and eq(u8, tag.asStr().bytes, expected_tag) and id_sl.*.isNum()) @intFromFloat(id_sl.asNum()) else null;
    }
    fn extractJoined(obj: *Collection, field: []const u8, sep: u8, req: bool) ?[]u8 {
        const sl = obj.lookup(field) orelse return null;
        if (sl.*.isUndef() or sl.*.isNil()) return null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const items: []const V = if (sl.*.isCol() and sl.asCol().kind == .array) sl.asCol().items else (&sl.*)[0..1];
        for (items) |it| {
            const raw_opt: ?[]const u8 = if (it.isStr()) it.asStr().bytes else if (comptime feat.binary) BinaryViews.extractBytes(it) else null;
            const raw = raw_opt orelse if (!req) continue else return null;
            if (out.items.len > 0 and raw.len > 0 and (sep != '\n' or out.items[out.items.len - 1] != '\n')) out.append(allocator, sep) catch @panic("out of memory");
            out.appendSlice(allocator, raw) catch @panic("out of memory");
        }
        return if (out.items.len > 0) out.toOwnedSlice(allocator) catch @panic("out of memory") else null;
    }
    fn parseServerTlsCfg(opts_v: V, default_alpn: ?[]const u8) ?*anyopaque {
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return failNull(*anyopaque, RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object"));
        const cert = extractJoined(opts_v.asCol(), "cert", '\n', true) orelse return failNull(*anyopaque, Flow.throwError("Error", "Missing or invalid TLS cert option"));
        defer allocator.free(cert);
        const key = extractJoined(opts_v.asCol(), "key", '\n', true) orelse return failNull(*anyopaque, Flow.throwError("Error", "Missing or invalid TLS key option"));
        defer allocator.free(key);
        const alpn_raw = extractJoined(opts_v.asCol(), "ALPNProtocols", ',', false);
        defer if (alpn_raw) |ar| allocator.free(ar);
        const alpn_z: ?[:0]u8 = if (alpn_raw orelse default_alpn) |s| allocator.dupeZ(u8, s) catch @panic("out of memory") else null;
        defer if (alpn_z) |az| allocator.free(az);
        return jex_tls_srv_cfg_new(cert.ptr, cert.len, key.ptr, key.len, if (alpn_z) |az| az.ptr else null) orelse failNull(*anyopaque, Flow.throwError("Error", "Failed to initialize TLS server context"));
    }
    fn stopAccept(srv: anytype) void {
        srv.stopping.store(true, .release);
        if (srv.accept_thread) |t| {
            const wake: std.Io.net.IpAddress = if (srv.bound_addr == .ip4 and eq(u8, &srv.bound_addr.ip4.bytes, &.{ 0, 0, 0, 0 })) .{ .ip4 = .loopback(srv.bound_addr.ip4.port) } else if (srv.bound_addr == .ip6 and eq(u8, &srv.bound_addr.ip6.bytes, &([1]u8{0} ** 16))) .{ .ip6 = .loopback(srv.bound_addr.ip6.port) } else srv.bound_addr;
            const dummy = wake.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
            t.join();
            srv.accept_thread = null;
            if (dummy) |d| d.close(global_io);
        }
        if (srv.net_server) |*ns| ns.deinit(global_io);
        srv.net_server = null;
    }
    fn listenCommon(srv: anytype, receiver: V, args: []const V, comptime worker_fn: anytype) V {
        if (srv.f.listening) return RtHelpers.throwCodeError("Error", "ERR_SERVER_ALREADY_LISTEN", "Server is already listening");
        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;
        const addr: std.Io.net.IpAddress = if (std.ascii.eqlIgnoreCase(spec.host, "localhost")) .{ .ip4 = .loopback(spec.port) } else std.Io.net.IpAddress.parse(spec.host, spec.port) catch return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (srv.listeners[3].items.items.len == 0) return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("Failed to listen on address"), str("code"), str(code) });
            ev.asCol().is_error = true;
            defer ev.drop();
            for (srv.listeners[3].items.items) |it| RtHelpers.scheduleCallback(it.cb, ev);
            return receiver.read();
        };
        srv.net_server = net_srv;
        srv.bound_addr = net_srv.socket.address;
        srv.stopping.store(false, .release);
        srv.f = .{ .listening = true, .ever_started = true, .emit_listening = true, .refed = srv.f.refed };
        if (spec.cb) |cb| srv.listeners[0].add(cb, true);
        srv.accept_thread = std.Thread.spawn(.{}, worker_fn, .{srv}) catch @panic("thread spawn failed");
        return receiver.read();
    }
    fn closeCommon(srv: anytype, receiver: V, args: []const V) V {
        srv.f = .{ .ever_started = srv.f.ever_started, .closed = true, .close_emitted = srv.f.close_emitted, .refed = srv.f.refed };
        stopAccept(srv);
        const cb = Builtins.arg(args, 0);
        if (!srv.f.ever_started or srv.f.close_emitted) {
            srv.f.close_emitted = true;
            if (cb.isCall()) RtHelpers.scheduleCallback(cb, null);
            NetEventList.clearAll(&srv.listeners);
        } else if (cb.isCall()) srv.listeners[2].add(cb, true);
        return receiver.read();
    }
    fn applyEvOp(comptime op: SrvOp, receiver: V, args: []const V, names: []const []const u8, lists: []NetEventList) V {
        if (comptime op != .remove_all) return NetEventList.applyMethod(comptime @tagName(op), receiver, args, names, lists);
        const a0 = Builtins.arg(args, 0);
        if (a0.isUndef() or a0.isNil()) NetEventList.clearAll(lists) else if (a0.isStr()) for (names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) lists[i].clear();
        return receiver.read();
    }
    fn SrvFn(comptime Owner: type, comptime op: SrvOp) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const srv = Owner.findServer(frame) orelse return .undef;
                if (comptime op == .ref or op == .unref) srv.f.refed = (op == .ref);
                return switch (op) {
                    .listening => boolean(srv.f.listening),
                    .listen => listenCommon(srv, frame.receiver, frame.args, Owner.acceptWorker),
                    .address => if (!srv.f.listening) .nil else addrObj(srv.bound_addr),
                    .close => closeCommon(srv, frame.receiver, frame.args),
                    .ref, .unref => frame.receiver.read(),
                    .on, .once, .off, .remove_all => applyEvOp(op, frame.receiver, frame.args, &Owner.srv_ev_names, &srv.listeners),
                };
            }
        };
    }
    fn makeServerObj(comptime Owner: type, comptime tag: []const u8, comptime base_id: usize, id: u64) V {
        var pairs: [28]V = undefined;
        pairs[0..4].* = .{ str("\x00tag"), str(tag), str("\x00id"), num(@floatFromInt(id)) };
        inline for (srv_specs, 0..) |sp, i| pairs[4 + i * 2 ..][0..2].* = .{ str(sp[0]), Callable.make(SrvFn(Owner, sp[1]).call, sp[2], base_id + 1 + i, &.{}) };
        return Collection.make(false, &pairs);
    }
};

pub const NodeTlsServer = struct {
    const Bio = MbedTlsBio;
    const srv_ev_names = [_][]const u8{ "listening", "secureConnection", "close", "error", "tlsClientError", "connection" };
    const sock_ev_names = [_][]const u8{ "data", "end", "close", "error" };
    const SockOp = enum { on, once, off, remove_all, write, end, destroy, set_enc, proto, addr };
    const sock_specs = [_]struct { []const u8, SockOp, usize }{ .{ "on", .on, 2 }, .{ "once", .once, 2 }, .{ "addListener", .on, 2 }, .{ "off", .off, 2 }, .{ "removeListener", .off, 2 }, .{ "removeAllListeners", .remove_all, 1 }, .{ "write", .write, 3 }, .{ "end", .end, 3 }, .{ "destroy", .destroy, 1 }, .{ "setEncoding", .set_enc, 1 }, .{ "getProtocol", .proto, 0 }, .{ "address", .addr, 0 } };
    const TlsConn = struct {
        const MainFlags = packed struct { emitted: bool = false, write_ended: bool = false, destroyed: bool = false, end_emitted: bool = false };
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
            if (pending != null or self.f.destroyed or self.listeners[0].items.items.len == 0) return false;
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
            if (Bio.jex_tls_conn_alpn(ssl)) |p| self.alpn = RtHelpers.dupeBytes(Bio.work_alloc, std.mem.span(p));
            if (Bio.jex_tls_conn_protocol(ssl)) |p| self.protocol = RtHelpers.dupeBytes(Bio.work_alloc, std.mem.span(p));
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
                if (out.items.len > 0 and !Bio.writeAll(ssl, out.items)) return self.bio.setF("had_err");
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
            conn.* = .{ .id = next_conn_id.fetchAdd(1, .monotonic), .srv = srv, .bio = .{ .stream = st }, .remote_addr = st.socket.address };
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
        for (servers.items) |srv| if (srv.id == id) return srv;
        return Bio.failNull(*TlsServer, Flow.throwError("Error", "TLS server is closed"));
    }
    fn findConn(frame: Frame) ?*TlsConn {
        const id = Bio.receiverId(frame, "TlsServerSocket") orelse return null;
        for (servers.items) |srv| {
            srv.queue_mutex.lockUncancelable(global_io);
            defer srv.queue_mutex.unlock(global_io);
            for (srv.conns.items) |c| if (c.id == id and c.f.emitted) return c;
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
        if (buf.items.len > 0) c.tx_queue.appendSlice(Bio.work_alloc, buf.items) catch @panic("out of memory");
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
                if (comptime op == .write or op == .end) return sockWriteEnd(co, frame.receiver, frame.args, comptime op == .end);
                if (comptime op == .proto) return if (co) |c| (if (!c.f.destroyed and c.protocol.len > 0) RtHelpers.makeStr(c.protocol) else .nil) else .nil;
                if (comptime op == .addr) return if (co) |c| Bio.addrObj(c.srv.bound_addr) else Collection.make(false, &.{});
                const c = co orelse return frame.receiver.read();
                if (comptime op == .destroy) {
                    if (!c.f.destroyed) {
                        c.f = .{ .emitted = c.f.emitted, .write_ended = true, .destroyed = true, .end_emitted = c.f.end_emitted };
                        if (!Builtins.arg(frame.args, 0).isUndef() and !Builtins.arg(frame.args, 0).isNil()) c.pending_err.replace(frame.args[0].read());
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
        pairs[0..14].* = .{ str("\x00tag"), str("TlsServerSocket"), str("\x00id"), num(@floatFromInt(conn.id)), str("encrypted"), boolean(true), str("authorized"), boolean(false), str("alpnProtocol"), if (conn.alpn.len > 0) RtHelpers.makeStr(conn.alpn) else boolean(false), str("remoteAddress"), RtHelpers.makeStr(Bio.fmtIp(conn.remote_addr, &rbuf)), str("remotePort"), num(@floatFromInt(conn.remote_addr.getPort())) };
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
            if ((srv.f.listening and srv.f.refed) or srv.f.emit_listening or (srv.f.closed and !srv.f.close_emitted)) return true;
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
