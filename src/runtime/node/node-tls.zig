// Native node:tls runtime: reusable TlsStream (Zig std.crypto.tls.Client), TlsSocketObj, and rootCertificates.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NetEventList = _zls.NetEventList;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const addrPort = _zls.addrPort;
const boolean = _zls.boolean;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
const isIPv4Str = _zls.isIPv4Str;
const isIPv6Str = _zls.isIPv6Str;
const makeNetErr = _zls.makeNetErr;
const mapNetErr = _zls.mapNetErr;
const num = _zls.num;
const resolveHostIp = _zls.resolveHostIp;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const TlsStream = struct {
    const work_alloc = std.heap.smp_allocator;
    const io_buf_len: usize = std.crypto.tls.Client.min_buffer_len + 4096;
    const write_buf_len: usize = 4096;

    tcp: std.Io.net.Stream,
    in_buf: []u8,
    out_buf: []u8,
    tls_read_buf: []u8,
    tls_write_buf: []u8,
    stream_reader: std.Io.net.Stream.Reader,
    stream_writer: std.Io.net.Stream.Writer,
    ca_bundle: std.crypto.Certificate.Bundle,
    ca_lock: std.Io.RwLock,
    client: std.crypto.tls.Client,
    remote_addr: std.Io.net.IpAddress,
    authorized: bool,

    fn addPemToBundle(bundle: *std.crypto.Certificate.Bundle, pem: []const u8, now_sec: i64) !void {
        const begin_tag = "-----BEGIN CERTIFICATE-----";
        const end_tag = "-----END CERTIFICATE-----";
        const dec = std.base64.standard.decoderWithIgnore(" \t\r\n");
        var pos: usize = 0;
        var count: usize = 0;
        while (std.mem.indexOf(u8, pem[pos..], begin_tag)) |b_rel| {
            const body_start = pos + b_rel + begin_tag.len;
            const e_rel = std.mem.indexOf(u8, pem[body_start..], end_tag) orelse return error.InvalidCertificate;
            const encoded = std.mem.trim(u8, pem[body_start .. body_start + e_rel], " \t\r\n");
            pos = body_start + e_rel + end_tag.len;
            if (encoded.len == 0) return error.InvalidCertificate;
            try bundle.bytes.ensureUnusedCapacity(work_alloc, dec.calcSizeUpperBound(encoded.len) + 3);
            const start: u32 = @intCast(bundle.bytes.items.len);
            const written = dec.decode(bundle.bytes.allocatedSlice()[start..], encoded) catch return error.InvalidCertificate;
            if (written < 2) return error.InvalidCertificate;
            bundle.bytes.items.len += written;
            bundle.parseCert(work_alloc, start, now_sec) catch |err| {
                bundle.bytes.items.len = start;
                return err;
            };
            count += 1;
        }
        if (count == 0) return error.InvalidCertificate;
    }
    fn connect(host: []const u8, port: u16, servername: []const u8, reject_unauthorized: bool, ca_pem: ?[]const u8) !*TlsStream {
        const addr = try resolveHostIp(host, port, null);
        const tcp = try addr.connect(global_io, .{ .mode = .stream, .protocol = .tcp });
        errdefer tcp.close(global_io);
        const self = try work_alloc.create(TlsStream);
        errdefer work_alloc.destroy(self);
        const raw = try work_alloc.alloc(u8, io_buf_len * 3 + write_buf_len);
        errdefer work_alloc.free(raw);
        self.* = .{ .tcp = tcp, .in_buf = raw[0..io_buf_len], .out_buf = raw[io_buf_len .. io_buf_len * 2], .tls_read_buf = raw[io_buf_len * 2 .. io_buf_len * 3], .tls_write_buf = raw[io_buf_len * 3 ..], .stream_reader = tcp.reader(global_io, raw[0..io_buf_len]), .stream_writer = tcp.writer(global_io, raw[io_buf_len .. io_buf_len * 2]), .ca_bundle = .empty, .ca_lock = .init, .client = undefined, .remote_addr = addr, .authorized = reject_unauthorized };
        errdefer self.ca_bundle.deinit(work_alloc);
        const now = std.Io.Clock.real.now(global_io);
        if (reject_unauthorized) {
            if (ca_pem) |pem| try addPemToBundle(&self.ca_bundle, pem, now.toSeconds()) else try self.ca_bundle.rescan(work_alloc, global_io, now);
        }
        var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = undefined;
        NodeCrypto.fillRandom(&entropy);
        self.client = std.crypto.tls.Client.init(&self.stream_reader.interface, &self.stream_writer.interface, .{ .host = if (reject_unauthorized and servername.len > 0) .{ .explicit = servername } else .no_verification, .ca = if (reject_unauthorized) .{ .bundle = .{ .gpa = work_alloc, .io = global_io, .lock = &self.ca_lock, .bundle = &self.ca_bundle } } else .no_verification, .read_buffer = self.tls_read_buf, .write_buffer = self.tls_write_buf, .entropy = &entropy, .realtime_now = now, .allow_truncation_attacks = true }) catch |err| switch (err) {
            error.WriteFailed => return self.stream_writer.err orelse error.ConnectionResetByPeer,
            error.ReadFailed => return self.stream_reader.err orelse error.ConnectionResetByPeer,
            else => |e| return e,
        };
        return self;
    }
    fn readSome(self: *TlsStream, dst: []u8) !usize {
        if (dst.len == 0) return 0;
        const src = self.client.reader.peekGreedy(1) catch |err| {
            if (err == error.EndOfStream) return 0;
            if (self.client.read_err) |e| return e;
            return self.stream_reader.err orelse error.ConnectionResetByPeer;
        };
        const take = @min(src.len, dst.len);
        @memcpy(dst[0..take], src[0..take]);
        self.client.reader.toss(take);
        return take;
    }
    fn writeAll(self: *TlsStream, data: []const u8) !void {
        if (data.len == 0) return;
        self.client.writer.writeAll(data) catch return self.stream_writer.err orelse error.ConnectionResetByPeer;
        self.client.writer.flush() catch return self.stream_writer.err orelse error.ConnectionResetByPeer;
        self.stream_writer.interface.flush() catch return self.stream_writer.err orelse error.ConnectionResetByPeer;
    }
    fn endWrite(self: *TlsStream) void {
        self.client.end() catch {};
        self.stream_writer.interface.flush() catch {};
        self.tcp.shutdown(global_io, .send) catch {};
    }
    fn shutdownSocket(self: *TlsStream) void {
        self.tcp.shutdown(global_io, .both) catch {};
    }
    fn closeAndDeinit(self: *TlsStream) void {
        self.tcp.close(global_io);
        self.ca_bundle.deinit(work_alloc);
        const slab: []u8 = self.in_buf.ptr[0 .. io_buf_len * 3 + write_buf_len];
        work_alloc.free(slab);
        work_alloc.destroy(self);
    }
    fn protocolName(self: *const TlsStream) []const u8 {
        const v = self.client.tls_version;
        return if (v == .tls_1_3) "TLSv1.3" else if (v == .tls_1_2) "TLSv1.2" else if (v == .tls_1_1) "TLSv1.1" else if (v == .tls_1_0) "TLSv1" else "TLSv1.3";
    }
};

pub const TlsSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "secureConnect", "data", "end", "close", "error", "connect" };
    const Flags = packed struct { reject_unauth: bool = true, has_ca: bool = false, connecting: bool = false, readable: bool = false, writable: bool = false, write_ended: bool = false, destroyed: bool = false, end_emitted: bool = false, had_err: bool = false, authorized: bool = false };

    listeners: [6]NetEventList = @splat(.{}),
    f: Flags = .{},
    pending_err: V = .undef,
    encoding: ?BufferEncoding = null,
    remote_addr: ?std.Io.net.IpAddress = null,
    protocol_name: ?[]const u8 = null,
    auth_err: []u8 = &.{},
    bytes_read: usize = 0,
    bytes_written: usize = 0,
    buffered_in: std.ArrayList([]u8) = .empty,
    worker_thread: ?std.Thread = null,
    target_host: []u8 = &.{},
    target_port: u16 = 0,
    servername: []u8 = &.{},
    ca_pem: []u8 = &.{},
    io_mutex: std.Io.Mutex = .init,
    tls: ?*TlsStream = null,
    connected: bool = false,
    handshake_authorized: bool = false,
    pending_end: bool = false,
    out_queue: std.ArrayList(u8) = .empty,
    ev_mutex: std.Io.Mutex = .init,
    in_chunks: std.ArrayList([]u8) = .empty,
    connect_ok: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    reader_done: std.atomic.Value(bool) = .init(false),
    eof: bool = false,
    err_code: ?[]const u8 = null,
    err_syscall: []const u8 = "tls",
    err_msg: []u8 = &.{},
    err_is_auth: bool = false,

    fn clearListeners(self: *TlsSocketObj) void {
        NetEventList.clearAll(&self.listeners);
        self.pending_err.replace(.undef);
    }
    fn reaches(self: *const TlsSocketObj, target: *Collection) bool {
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or NetEventList.reachesAll(&self.listeners, target);
    }
    fn readyStateStr(self: *const TlsSocketObj) []const u8 {
        return if (self.f.connecting) "opening" else if (!self.f.destroyed and (self.f.readable or self.f.writable)) "open" else "closed";
    }
    fn markClosed(self: *TlsSocketObj) void {
        self.f = .{ .reject_unauth = self.f.reject_unauth, .has_ca = self.f.has_ca, .write_ended = true, .destroyed = true, .end_emitted = self.f.end_emitted, .had_err = self.f.had_err, .authorized = self.f.authorized };
    }
    fn mapTlsErr(err: anyerror) struct { code: []const u8, is_auth: bool } {
        return switch (err) {
            error.CertificateHostMismatch => .{ .code = "ERR_TLS_CERT_ALTNAME_INVALID", .is_auth = true },
            error.CertificateExpired => .{ .code = "CERT_HAS_EXPIRED", .is_auth = true },
            error.CertificateNotYetValid => .{ .code = "CERT_NOT_YET_VALID", .is_auth = true },
            error.CertificateIssuerMismatch, error.CertificateIssuerNotFound, error.TlsCertificateNotVerified, error.CertificateSignatureInvalid, error.InvalidCertificate => .{ .code = "UNABLE_TO_VERIFY_LEAF_SIGNATURE", .is_auth = true },
            error.TlsAlert, error.TlsUnexpectedMessage, error.TlsIllegalParameter, error.TlsBadRecordMac, error.TlsDecodeError, error.TlsDecryptError, error.TlsDecryptFailure, error.TlsRecordOverflow, error.TlsConnectionTruncated => .{ .code = "ERR_SSL_TLS_ERROR", .is_auth = false },
            else => .{ .code = mapNetErr(err), .is_auth = false },
        };
    }
    fn setError(self: *TlsSocketObj, syscall: []const u8, err: anyerror) void {
        self.ev_mutex.lockUncancelable(global_io);
        defer self.ev_mutex.unlock(global_io);
        if (self.err_code != null) return;
        const m = mapTlsErr(err);
        self.err_code = m.code;
        self.err_syscall = syscall;
        self.err_is_auth = m.is_auth;
        self.err_msg = std.fmt.allocPrint(work_alloc, "{s} {s} ({s})", .{ syscall, m.code, @errorName(err) }) catch @panic("out of memory");
    }
    fn requestStop(self: *TlsSocketObj) void {
        self.stopping.store(true, .release);
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.tls) |ts| ts.shutdownSocket();
    }
    fn stop(self: *TlsSocketObj) void {
        self.requestStop();
        if (self.worker_thread) |t| t.join();
        self.worker_thread = null;
        if (self.tls) |ts| ts.closeAndDeinit();
        self.tls = null;
        self.connected = false;
        inline for (.{ &self.target_host, &self.servername, &self.ca_pem, &self.err_msg }) |p| {
            RtHelpers.freeBytes(work_alloc, p.*);
            p.* = &.{};
        }
        self.out_queue.clearAndFree(work_alloc);
        for (self.in_chunks.items) |c| work_alloc.free(c);
        self.in_chunks.clearAndFree(work_alloc);
    }
    fn deinit(self: *TlsSocketObj) void {
        if (std.mem.indexOfScalar(*TlsSocketObj, TlsRuntime.all_sockets.items, self)) |i| _ = TlsRuntime.all_sockets.swapRemove(i);
        self.stop();
        self.clearListeners();
        RtHelpers.freeBytes(allocator, self.auth_err);
        for (self.buffered_in.items) |c| allocator.free(c);
        self.buffered_in.deinit(allocator);
        allocator.destroy(self);
    }
    fn flushBuffered(self: *TlsSocketObj) void {
        while (self.buffered_in.items.len > 0 and pending == null and self.listeners[1].items.items.len > 0) {
            const raw = self.buffered_in.orderedRemove(0);
            const v = if (self.encoding) |e| BufferBuiltin.decodeBytes(raw, e) else BufferBuiltin.makeFromRaw(raw, true);
            if (self.encoding != null) allocator.free(raw);
            defer v.drop();
            self.listeners[1].emit(&.{v});
        }
    }
    fn workerRun(sock: *TlsSocketObj) void {
        defer sock.reader_done.store(true, .release);
        const ts = TlsStream.connect(sock.target_host, sock.target_port, sock.servername, sock.f.reject_unauth, if (sock.f.has_ca) sock.ca_pem else null) catch |err| {
            if (!sock.stopping.load(.acquire)) sock.setError("connect", err);
            return;
        };
        sock.io_mutex.lockUncancelable(global_io);
        if (sock.stopping.load(.acquire)) {
            sock.io_mutex.unlock(global_io);
            return ts.closeAndDeinit();
        }
        sock.tls = ts;
        sock.connected = true;
        sock.remote_addr = ts.remote_addr;
        sock.protocol_name = ts.protocolName();
        sock.handshake_authorized = ts.authorized;
        if (sock.out_queue.items.len > 0) ts.writeAll(sock.out_queue.items) catch |err| {
            sock.setError("write", err);
            sock.io_mutex.unlock(global_io);
            return;
        };
        sock.out_queue.clearAndFree(work_alloc);
        if (sock.pending_end) {
            sock.pending_end = false;
            ts.endWrite();
        }
        sock.connect_ok.store(true, .release);
        sock.io_mutex.unlock(global_io);
        var rbuf: [8192]u8 = undefined;
        while (!sock.stopping.load(.acquire)) {
            const n = ts.readSome(&rbuf) catch |err| {
                if (!sock.stopping.load(.acquire)) sock.setError("read", err);
                break;
            };
            if (n == 0) {
                sock.eof = true;
                break;
            }
            const copy = work_alloc.dupe(u8, rbuf[0..n]) catch @panic("out of memory");
            sock.ev_mutex.lockUncancelable(global_io);
            sock.in_chunks.append(work_alloc, copy) catch @panic("out of memory");
            sock.ev_mutex.unlock(global_io);
        }
    }
};

pub const TlsRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_sockets: std.ArrayList(*TlsSocketObj) = .empty;
    var cached_roots: std.ArrayList([]u8) = .empty;
    var cached_roots_loaded: bool = false;

    fn hasActive() bool {
        return active_sockets.items.len > 0;
    }
    fn addActive(col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, col) == null) active_sockets.append(allocator, col.read().asCol()) catch @panic("out of memory");
    }
    fn ensureRootCerts() void {
        if (cached_roots_loaded) return;
        cached_roots_loaded = true;
        var bundle: std.crypto.Certificate.Bundle = .empty;
        defer bundle.deinit(work_alloc);
        bundle.rescan(work_alloc, global_io, std.Io.Clock.real.now(global_io)) catch return;
        var it = bundle.map.valueIterator();
        while (it.next()) |idx_ptr| {
            const idx = idx_ptr.*;
            if (idx >= bundle.bytes.items.len) continue;
            const elem = std.crypto.Certificate.der.Element.parse(bundle.bytes.items, idx) catch continue;
            if (elem.slice.end > bundle.bytes.items.len or elem.slice.end <= idx) continue;
            cached_roots.append(allocator, NodeCryptoAsym.encodePem("CERTIFICATE", bundle.bytes.items[idx..elem.slice.end])) catch @panic("out of memory");
        }
    }
    fn finishSocketClose(sock_col: *Collection, sock: *TlsSocketObj) void {
        sock.stop();
        sock.markClosed();
        if (!sock.pending_err.isUndef()) {
            const ev = sock.pending_err;
            sock.pending_err = .undef;
            sock.f.had_err = true;
            if (pending != null) ev.drop() else if (sock.listeners[4].items.items.len == 0) pending = ev else {
                defer ev.drop();
                sock.listeners[4].emit(&.{ev});
            }
        }
        if (pending == null) sock.listeners[3].emit(&.{boolean(sock.f.had_err)});
        sock.clearListeners();
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, sock_col)) |i| active_sockets.orderedRemove(i).drop();
    }
    fn pollSocket(sock_col: *Collection) bool {
        const sock = sock_col.data.tls_socket.?;
        var did = false;
        if (sock.connect_ok.swap(false, .acq_rel) and !sock.f.destroyed) {
            sock.f.connecting = false;
            sock.f.readable = true;
            sock.f.writable = !sock.f.write_ended;
            sock.f.authorized = sock.handshake_authorized;
            sock.listeners[5].emit(&.{});
            if (pending == null and !sock.f.destroyed) sock.listeners[0].emit(&.{});
            did = true;
        }
        sock.ev_mutex.lockUncancelable(global_io);
        var chunks = sock.in_chunks;
        sock.in_chunks = .empty;
        sock.ev_mutex.unlock(global_io);
        defer chunks.deinit(work_alloc);
        for (chunks.items) |c| {
            defer work_alloc.free(c);
            if (pending == null and !sock.f.destroyed) {
                sock.bytes_read += c.len;
                sock.buffered_in.append(allocator, allocator.dupe(u8, c) catch @panic("out of memory")) catch @panic("out of memory");
                sock.flushBuffered();
                did = true;
            }
        }
        if (!sock.reader_done.load(.acquire)) return did;
        if (sock.err_code) |code| {
            if (sock.err_is_auth and sock.auth_err.len == 0) sock.auth_err = RtHelpers.dupeBytes(allocator, code);
            if (pending == null and sock.pending_err.isUndef()) sock.pending_err = makeNetErr(code, sock.err_syscall, sock.err_msg);
        } else {
            if (sock.eof and !sock.f.end_emitted and !sock.f.destroyed) {
                sock.f.readable = false;
                sock.f.end_emitted = true;
                if (pending == null) sock.flushBuffered();
                if (pending == null) sock.listeners[2].emit(&.{});
                did = true;
            }
            if (sock.tls) |ts| if (!sock.f.write_ended) ts.endWrite();
        }
        finishSocketClose(sock_col, sock);
        return true;
    }
    fn poll() bool {
        if (active_sockets.items.len == 0) return false;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        defer for (snap.items) |c| c.drop();
        for (active_sockets.items) |c| snap.append(allocator, c.read().asCol()) catch @panic("out of memory");
        var did = false;
        for (snap.items) |c| if (pending == null and pollSocket(c)) {
            did = true;
        };
        return did;
    }
    fn cleanup() void {
        var list = active_sockets;
        active_sockets = .empty;
        for (list.items) |col| {
            col.data.tls_socket.?.stop();
            col.data.tls_socket.?.clearListeners();
            col.drop();
        }
        list.deinit(allocator);
        while (all_sockets.pop()) |s| s.clearListeners();
        all_sockets.clearAndFree(allocator);
        for (cached_roots.items) |pem| allocator.free(pem);
        cached_roots.clearAndFree(allocator);
        cached_roots_loaded = false;
    }
};

pub const NodeTls = struct {
    const eq = std.mem.eql;
    const ConnectSpec = struct { port: ?u16 = null, host: []const u8 = "localhost", servername: ?[]const u8 = null, reject_unauth: bool = true, has_ca: bool = false, ca_pem: []u8 = &.{}, cb: ?V = null };

    fn appendCaItem(out: *std.ArrayList(u8), v: V) bool {
        const bytes: []const u8 = if (v.isStr()) v.asStr().bytes else BinaryViews.extractBytes(v) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.ca\" property must be a string, Buffer, TypedArray, or Array");
            return false;
        };
        if (out.items.len > 0) out.append(TlsSocketObj.work_alloc, '\n') catch @panic("out of memory");
        out.appendSlice(TlsSocketObj.work_alloc, bytes) catch @panic("out of memory");
        return true;
    }
    fn parseOptionsObj(spec: *ConnectSpec, obj: *Collection) bool {
        if (obj.lookup("port")) |ps| if (!ps.*.isUndef() and !ps.*.isNil()) {
            spec.port = RtHelpers.parsePortOrThrow(ps.*) orelse return false;
        };
        if (obj.lookup("host")) |hs| if (hs.*.isStr() and hs.asStr().bytes.len > 0) {
            spec.host = hs.asStr().bytes;
        };
        if (obj.lookup("servername")) |ss| if (ss.*.isStr()) {
            spec.servername = ss.asStr().bytes;
        };
        if (obj.lookup("rejectUnauthorized")) |rs| if (!rs.*.isUndef()) {
            spec.reject_unauth = rs.truthy();
        };
        const cs = obj.lookup("ca") orelse return true;
        if (cs.*.isUndef() or cs.*.isNil()) return true;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(TlsSocketObj.work_alloc);
        if (cs.*.isCol() and cs.asCol().kind == .array) {
            for (cs.asCol().items) |it| if (!appendCaItem(&out, it)) return false;
        } else if (!appendCaItem(&out, cs.*)) return false;
        RtHelpers.freeBytes(TlsSocketObj.work_alloc, spec.ca_pem);
        spec.has_ca = true;
        spec.ca_pem = if (out.items.len == 0) &.{} else out.toOwnedSlice(TlsSocketObj.work_alloc) catch @panic("out of memory");
        return true;
    }
    fn parseConnectArgs(args: []const V) ?ConnectSpec {
        var spec = ConnectSpec{};
        var ok = true;
        const a0 = Builtins.arg(args, 0);
        if (a0.isCol() and a0.asCol().kind == .object) {
            ok = parseOptionsObj(&spec, a0.asCol());
            if (ok and Builtins.arg(args, 1).isCall()) spec.cb = args[1];
        } else if (!a0.isUndef() and !a0.isNil() and !a0.isCall()) {
            spec.port = RtHelpers.parsePortOrThrow(a0) orelse return null;
            for (args[1..]) |av| if (av.isCall() and spec.cb == null) {
                spec.cb = av;
            } else if (av.isStr() and av.asStr().bytes.len > 0) {
                spec.host = av.asStr().bytes;
            } else if (av.isCol() and av.asCol().kind == .object and !parseOptionsObj(&spec, av.asCol())) {
                ok = false;
                break;
            };
        }
        if (ok and spec.port != null) return spec;
        RtHelpers.freeBytes(TlsSocketObj.work_alloc, spec.ca_pem);
        if (ok) _ = RtHelpers.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be >= 0 and < 65536");
        return null;
    }
    fn connect(args: []const V) V {
        if (!use_arc) fail("node:tls requires ARC");
        defer Builtins.release(args);
        const spec = parseConnectArgs(args) orelse return .undef;
        const sni = spec.servername orelse if (!isIPv4Str(spec.host) and !isIPv6Str(spec.host)) spec.host else "";
        const sock = allocator.create(TlsSocketObj) catch @panic("out of memory");
        sock.* = .{ .f = .{ .reject_unauth = spec.reject_unauth, .has_ca = spec.has_ca, .connecting = true }, .target_host = RtHelpers.dupeBytes(TlsSocketObj.work_alloc, spec.host), .target_port = spec.port.?, .servername = RtHelpers.dupeBytes(TlsSocketObj.work_alloc, sni), .ca_pem = spec.ca_pem };
        TlsRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        if (spec.cb) |f| sock.listeners[0].add(f, true);
        const sock_v = Collection.makeTlsSocket(sock);
        TlsRuntime.addActive(sock_v.asCol());
        sock.worker_thread = std.Thread.spawn(.{}, TlsSocketObj.workerRun, .{sock}) catch @panic("thread spawn failed");
        return sock_v;
    }
    fn rootCertificates(args: []const V) V {
        defer Builtins.release(args);
        TlsRuntime.ensureRootCerts();
        const items = allocator.alloc(V, TlsRuntime.cached_roots.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        for (TlsRuntime.cached_roots.items, 0..) |pem, i| items[i] = RtHelpers.makeStr(pem);
        return Collection.make(true, items);
    }
    fn defaultMinVersion(args: []const V) V {
        defer Builtins.release(args);
        return str("TLSv1.2");
    }
    fn defaultMaxVersion(args: []const V) V {
        defer Builtins.release(args);
        return str("TLSv1.3");
    }
    fn socketGetProperty(sock: *const TlsSocketObj, name: []const u8) V {
        var buf: [64]u8 = undefined;
        const ok = !sock.f.connecting;
        if (eq(u8, name, "encrypted")) return boolean(true);
        if (eq(u8, name, "authorized")) return boolean(sock.f.authorized);
        if (eq(u8, name, "authorizationError")) return if (sock.auth_err.len > 0) RtHelpers.makeStr(sock.auth_err) else .nil;
        if (eq(u8, name, "readyState")) return str(sock.readyStateStr());
        if (eq(u8, name, "remoteAddress")) return if (ok and sock.remote_addr != null) RtHelpers.makeStr(formatIp(sock.remote_addr.?, &buf)) else .undef;
        if (eq(u8, name, "remotePort")) return if (ok and sock.remote_addr != null) num(@floatFromInt(addrPort(sock.remote_addr.?))) else .undef;
        if (eq(u8, name, "destroyed")) return boolean(sock.f.destroyed);
        if (eq(u8, name, "bytesRead")) return num(@floatFromInt(sock.bytes_read));
        if (eq(u8, name, "bytesWritten")) return num(@floatFromInt(sock.bytes_written));
        for ([_][]const u8{ "write", "end", "destroy", "setEncoding", "getProtocol", "on", "once", "off", "addListener", "removeListener", "removeAllListeners" }) |m| if (eq(u8, name, m)) fail("tls.TLSSocket methods require direct calls");
        return .undef;
    }
    fn socketWriteEnd(base: V, args: []const V, comptime is_end: bool) V {
        const sock = base.asCol().data.tls_socket.?;
        if (sock.f.write_ended or sock.f.destroyed) return if (is_end) base.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        sock.bytes_written += buf.items.len;
        if (is_end) {
            sock.f.write_ended = true;
            sock.f.writable = false;
        }
        sock.io_mutex.lockUncancelable(global_io);
        if (!sock.connected) {
            if (buf.items.len > 0) sock.out_queue.appendSlice(TlsSocketObj.work_alloc, buf.items) catch @panic("out of memory");
            if (is_end) sock.pending_end = true;
        } else if (sock.tls) |ts| if (!sock.stopping.load(.acquire)) {
            if (buf.items.len > 0) ts.writeAll(buf.items) catch |err| {
                sock.setError("write", err);
                sock.stopping.store(true, .release);
                ts.shutdownSocket();
            };
            if (is_end) ts.endWrite();
        };
        sock.io_mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        return if (is_end) base.read() else boolean(true);
    }
    fn socketMethod(comptime name: []const u8, base: V, args: []const V) V {
        const sock = base.asCol().data.tls_socket.?;
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) return socketWriteEnd(base, args, comptime eq(u8, name, "end"));
        if (comptime eq(u8, name, "destroy")) {
            if (sock.f.destroyed) return base.read();
            sock.markClosed();
            const ea = Builtins.arg(args, 0);
            if (!ea.isUndef() and !ea.isNil()) sock.pending_err.replace(ea.read());
            sock.requestStop();
            TlsRuntime.addActive(base.asCol());
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const a0 = Builtins.arg(args, 0);
            sock.encoding = if (a0.isUndef() or a0.isNil()) null else BufferBuiltin.parseEncoding(a0) orelse return Flow.throwError("TypeError", "Unknown encoding");
            return base.read();
        }
        if (comptime eq(u8, name, "getProtocol")) return if (!sock.f.destroyed and sock.protocol_name != null) str(sock.protocol_name.?) else .nil;
        if (comptime eq(u8, name, "removeAllListeners")) {
            const a0 = Builtins.arg(args, 0);
            if (a0.isUndef() or a0.isNil()) NetEventList.clearAll(&sock.listeners) else if (a0.isStr()) for (TlsSocketObj.ev_names, 0..) |nm, i| if (eq(u8, a0.asStr().bytes, nm)) sock.listeners[i].clear();
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const op = comptime if (eq(u8, name, "addListener")) "on" else name;
            const out = NetEventList.applyMethod(op, base, args, &TlsSocketObj.ev_names, &sock.listeners);
            if (pending == null and (comptime eq(u8, op, "on") or eq(u8, op, "once")) and eq(u8, args[0].asStr().bytes, "data")) sock.flushBuffered();
            return out;
        }
        fail("unsupported tls.TLSSocket method");
    }
};
