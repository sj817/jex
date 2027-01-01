// Native node:tls runtime: reusable TlsStream (Zig std.crypto.tls.Client), TlsSocketObj,
// and rootCertificates.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Collection = _zls.Collection;
const NetEventList = _zls.NetEventList;
const NodeCrypto = _zls.NodeCrypto;
const RtHelpers = _zls.RtHelpers;
const TlsRuntime = _zls.TlsRuntime;
const V = _zls.V;
const mapNetErr = _zls.mapNetErr;
const resolveHostIp = _zls.resolveHostIp;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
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
    has_custom_ca: bool,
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
            const e_rel = std.mem.indexOf(u8, pem[body_start..], end_tag) orelse
                return error.InvalidCertificate;
            const encoded = std.mem.trim(u8, pem[body_start .. body_start + e_rel], " \t\r\n");
            pos = body_start + e_rel + end_tag.len;
            if (encoded.len == 0) return error.InvalidCertificate;
            try bundle.bytes.ensureUnusedCapacity(work_alloc, dec.calcSizeUpperBound(encoded.len) + 3);
            const start: u32 = @intCast(bundle.bytes.items.len);
            const written = dec.decode(bundle.bytes.allocatedSlice()[start..], encoded) catch
                return error.InvalidCertificate;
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

    fn connect(
        host: []const u8,
        port: u16,
        servername: []const u8,
        reject_unauthorized: bool,
        ca_pem: ?[]const u8,
    ) !*TlsStream {
        const addr = try resolveHostIp(host, port, null);
        const tcp = try addr.connect(global_io, .{ .mode = .stream, .protocol = .tcp });
        errdefer tcp.close(global_io);
        const self = try work_alloc.create(TlsStream);
        errdefer work_alloc.destroy(self);
        const raw = try work_alloc.alloc(u8, io_buf_len * 3 + write_buf_len);
        errdefer work_alloc.free(raw);
        self.* = .{
            .tcp = tcp,
            .in_buf = raw[0..io_buf_len],
            .out_buf = raw[io_buf_len .. io_buf_len * 2],
            .tls_read_buf = raw[io_buf_len * 2 .. io_buf_len * 3],
            .tls_write_buf = raw[io_buf_len * 3 ..],
            .stream_reader = tcp.reader(global_io, raw[0..io_buf_len]),
            .stream_writer = tcp.writer(global_io, raw[io_buf_len .. io_buf_len * 2]),
            .ca_bundle = .empty,
            .ca_lock = .init,
            .has_custom_ca = false,
            .client = undefined,
            .remote_addr = addr,
            .authorized = reject_unauthorized,
        };
        errdefer if (self.has_custom_ca) self.ca_bundle.deinit(work_alloc);
        const now = std.Io.Clock.real.now(global_io);
        if (reject_unauthorized) {
            if (ca_pem) |pem| {
                try addPemToBundle(&self.ca_bundle, pem, now.toSeconds());
                self.has_custom_ca = true;
            } else {
                TlsRuntime.ensureRootBundle();
            }
        }

        var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = undefined;
        NodeCrypto.fillRandom(&entropy);

        const verify_host = if (servername.len > 0) servername else host;
        const is_ip_lit = blk: {
            const trimmed = if (verify_host.len >= 2 and verify_host[0] == '[' and
                verify_host[verify_host.len - 1] == ']')
                verify_host[1 .. verify_host.len - 1]
            else
                verify_host;
            if (std.Io.net.IpAddress.parseIp4(trimmed, 0)) |_| {
                break :blk true;
            } else |_| {}
            if (std.Io.net.IpAddress.parseIp6(trimmed, 0)) |_| {
                break :blk true;
            } else |_| {}
            break :blk false;
        };
        const host_cfg: @FieldType(std.crypto.tls.Client.Options, "host") =
            if (reject_unauthorized and !is_ip_lit)
                .{ .explicit = verify_host }
            else
                .no_verification;
        const ca_cfg: @FieldType(std.crypto.tls.Client.Options, "ca") = if (reject_unauthorized)
            if (self.has_custom_ca)
                .{ .bundle = .{
                    .gpa = work_alloc,
                    .io = global_io,
                    .lock = &self.ca_lock,
                    .bundle = &self.ca_bundle,
                } }
            else
                .{ .bundle = .{
                    .gpa = work_alloc,
                    .io = global_io,
                    .lock = &TlsRuntime.cached_bundle_lock,
                    .bundle = &TlsRuntime.cached_bundle,
                } }
        else
            .no_verification;

        const rdr = &self.stream_reader.interface;
        const wr = &self.stream_writer.interface;

        self.client = std.crypto.tls.Client.init(rdr, wr, .{
            .host = host_cfg,
            .ca = ca_cfg,
            .read_buffer = self.tls_read_buf,
            .write_buffer = self.tls_write_buf,
            .entropy = &entropy,
            .realtime_now = now,
            .allow_truncation_attacks = false,
        }) catch |err| switch (err) {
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
        self.client.writer.writeAll(data) catch return self.stream_writer.err orelse
            error.ConnectionResetByPeer;
        self.client.writer.flush() catch return self.stream_writer.err orelse error.ConnectionResetByPeer;
        self.stream_writer.interface.flush() catch return self.stream_writer.err orelse
            error.ConnectionResetByPeer;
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
        if (self.has_custom_ca) self.ca_bundle.deinit(work_alloc);
        const slab: []u8 = self.in_buf.ptr[0 .. io_buf_len * 3 + write_buf_len];
        work_alloc.free(slab);
        work_alloc.destroy(self);
    }

    fn protocolName(self: *const TlsStream) []const u8 {
        const v = self.client.tls_version;
        if (v == .tls_1_3) {
            return "TLSv1.3";
        } else if (v == .tls_1_2) {
            return "TLSv1.2";
        } else if (v == .tls_1_1) {
            return "TLSv1.1";
        } else if (v == .tls_1_0) {
            return "TLSv1";
        } else {
            return "TLSv1.3";
        }
    }
};

pub const TlsSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "secureConnect", "data", "end", "close", "error", "connect" };

    const Flags = packed struct {
        reject_unauth: bool = true,
        has_ca: bool = false,
        connecting: bool = false,
        readable: bool = false,
        writable: bool = false,
        write_ended: bool = false,
        destroyed: bool = false,
        end_emitted: bool = false,
        had_err: bool = false,
        authorized: bool = false,
    };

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
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or
            NetEventList.reachesAll(&self.listeners, target);
    }

    fn readyStateStr(self: *const TlsSocketObj) []const u8 {
        if (self.f.connecting) {
            return "opening";
        } else if (!self.f.destroyed and (self.f.readable or self.f.writable)) {
            return "open";
        } else {
            return "closed";
        }
    }

    fn markClosed(self: *TlsSocketObj) void {
        self.f = .{
            .reject_unauth = self.f.reject_unauth,
            .has_ca = self.f.has_ca,
            .write_ended = true,
            .destroyed = true,
            .end_emitted = self.f.end_emitted,
            .had_err = self.f.had_err,
            .authorized = self.f.authorized,
        };
    }

    fn mapTlsErr(err: anyerror) struct { code: []const u8, is_auth: bool } {
        return switch (err) {
            error.CertificateHostMismatch => .{ .code = "ERR_TLS_CERT_ALTNAME_INVALID", .is_auth = true },
            error.CertificateExpired => .{ .code = "CERT_HAS_EXPIRED", .is_auth = true },
            error.CertificateNotYetValid => .{ .code = "CERT_NOT_YET_VALID", .is_auth = true },
            error.CertificateIssuerMismatch,
            error.CertificateIssuerNotFound,
            error.TlsCertificateNotVerified,
            error.CertificateSignatureInvalid,
            error.InvalidCertificate,
            => .{ .code = "UNABLE_TO_VERIFY_LEAF_SIGNATURE", .is_auth = true },
            error.TlsAlert,
            error.TlsUnexpectedMessage,
            error.TlsIllegalParameter,
            error.TlsBadRecordMac,
            error.TlsDecodeError,
            error.TlsDecryptError,
            error.TlsDecryptFailure,
            error.TlsRecordOverflow,
            error.TlsConnectionTruncated,
            => .{ .code = "ERR_SSL_TLS_ERROR", .is_auth = false },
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
        self.err_msg = std.fmt.allocPrint(
            work_alloc,
            "{s} {s} ({s})",
            .{ syscall, m.code, @errorName(err) },
        ) catch
            @panic("out of memory");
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
        if (std.mem.indexOfScalar(*TlsSocketObj, TlsRuntime.all_sockets.items, self)) |i| {
            _ = TlsRuntime.all_sockets.swapRemove(i);
        }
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
            const v =
                if (self.encoding) |e|
                    BufferBuiltin.decodeBytes(raw, e)
                else
                    BufferBuiltin.makeFromRaw(raw, true);
            if (self.encoding != null) allocator.free(raw);
            defer v.drop();
            self.listeners[1].emit(&.{v});
        }
    }

    fn workerRun(sock: *TlsSocketObj) void {
        defer sock.reader_done.store(true, .release);
        const ts = TlsStream.connect(
            sock.target_host,
            sock.target_port,
            sock.servername,
            sock.f.reject_unauth,
            if (sock.f.has_ca) sock.ca_pem else null,
        ) catch |err|
            {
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
// @jex-rt:end
