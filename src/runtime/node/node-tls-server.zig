// Native node:tls server runtime backed by Mbed-TLS (c-shim-mbedtls.c) and shared MbedTlsBio.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

// @jex-rt:begin
pub const MbedTlsBio = struct {
    const work_alloc = std.heap.smp_allocator;
    const eq = std.mem.eql;
    const SendFn = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
    const RecvFn = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) c_int;

    const SrvOp = enum {
        listening,
        listen,
        address,
        close,
        ref,
        unref,
        on,
        once,
        off,
        remove_all,
    };

    const SrvFlags = packed struct {
        listening: bool = false,
        ever_started: bool = false,
        closed: bool = false,
        close_emitted: bool = false,
        emit_listening: bool = false,
        refed: bool = true,
    };

    const BioFlags = packed struct {
        rx_eof: bool = false,
        rx_err: bool = false,
        blocking: bool = true,
        want_end: bool = false,
        had_eof: bool = false,
        had_err: bool = false,
        hs_ok: bool = false,
        done: bool = false,
    };
    const srv_specs = [_]struct {
        []const u8,
        SrvOp,
        usize,
    }{
        .{ "\x00g:listening", .listening, 0 },
        .{ "listen", .listen, 1 },
        .{ "address", .address, 0 },
        .{ "close", .close, 1 },
        .{ "on", .on, 2 },
        .{ "once", .once, 2 },
        .{ "addListener", .on, 2 },
        .{ "off", .off, 2 },
        .{ "removeListener", .off, 2 },
        .{ "removeAllListeners", .remove_all, 1 },
        .{ "ref", .ref, 0 },
        .{ "unref", .unref, 0 },
    };
    extern "c" fn jex_tls_srv_cfg_new(
        cert_pem: [*]const u8,
        cert_len: usize,
        key_pem: [*]const u8,
        key_len: usize,
        alpn_csv: ?[*:0]const u8,
    ) ?*anyopaque;
    extern "c" fn jex_tls_cfg_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_new(
        cfg_ptr: *anyopaque,
        sni_host: ?[*:0]const u8,
        send_fn: SendFn,
        recv_fn: RecvFn,
        io_ctx: ?*anyopaque,
    ) ?*anyopaque;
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
            const chunk = sr.interface.peekGreedy(1) catch |err| {
                if (err == error.EndOfStream) return self.setF("rx_eof");
                return self.setF("rx_err");
            };
            self.mutex.lockUncancelable(global_io);
            self.rx_buf.appendSlice(work_alloc, chunk) catch @panic("out of memory");
            self.cond.signal(global_io);
            self.mutex.unlock(global_io);
            sr.interface.toss(chunk.len);
        }
    }

    fn sendCb(ctx: ?*anyopaque, buf: [*]const u8, len: usize) callconv(.c) c_int {
        const self: *MbedTlsBio = @ptrCast(@alignCast(ctx orelse return -1));
        if (self.stopping.load(.acquire)) {
            return -1;
        } else {
            return sendStream(self.stream orelse return -1, buf, len);
        }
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
        std.mem.copyForwards(
            u8,
            self.rx_buf.items[0 .. self.rx_buf.items.len - take],
            self.rx_buf.items[take..],
        );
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
        if (addr == .ip4) {
            return std.fmt.bufPrint(
                buf,
                "{d}.{d}.{d}.{d}",
                .{ addr.ip4.bytes[0], addr.ip4.bytes[1], addr.ip4.bytes[2], addr.ip4.bytes[3] },
            ) catch
                unreachable;
        } else {
            return std.fmt.bufPrint(
                buf,
                "{f}",
                .{std.Io.net.Ip6Address.Unresolved{ .bytes = addr.ip6.bytes, .interface_name = null }},
            ) catch
                unreachable;
        }
    }

    fn addrObj(addr: std.Io.net.IpAddress) V {
        var buf: [64]u8 = undefined;
        return Collection.make(false, &.{
            str("address"),
            RtHelpers.makeStr(fmtIp(addr, &buf)),
            str("family"),
            str(if (addr == .ip4) "IPv4" else "IPv6"),
            str("port"),
            num(@floatFromInt(addr.getPort())),
        });
    }

    fn receiverId(frame: Frame, expected_tag: []const u8) ?u64 {
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) return null;
        const tag = frame.receiver.asCol().lookup("\x00tag") orelse return null;
        const id_sl = frame.receiver.asCol().lookup("\x00id") orelse return null;
        if (tag.*.isStr() and eq(u8, tag.asStr().bytes, expected_tag) and id_sl.*.isNum()) {
            return @intFromFloat(id_sl.asNum());
        } else {
            return null;
        }
    }

    fn extractJoined(obj: *Collection, field: []const u8, sep: u8, req: bool) ?[]u8 {
        const sl = obj.lookup(field) orelse return null;
        if (sl.*.isUndef() or sl.*.isNil()) return null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const items: []const V =
            if (sl.*.isCol() and sl.asCol().kind == .array)
                sl.asCol().items
            else
                (&sl.*)[0..1];
        for (items) |it| {
            const raw_opt: ?[]const u8 =
                if (it.isStr())
                    it.asStr().bytes
                else if (comptime feat.binary)
                    BinaryViews.extractBytes(it)
                else
                    null;
            const raw = raw_opt orelse if (!req) continue else return null;
            if (out.items.len > 0 and raw.len > 0 and (sep != '\n' or out.items[out.items.len - 1] != '\n')) {
                out.append(allocator, sep) catch @panic("out of memory");
            }
            out.appendSlice(allocator, raw) catch @panic("out of memory");
        }
        if (out.items.len > 0) {
            return out.toOwnedSlice(allocator) catch @panic("out of memory");
        } else {
            return null;
        }
    }

    fn parseServerTlsCfg(opts_v: V, default_alpn: ?[]const u8) ?*anyopaque {
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return failNull(
                *anyopaque,
                RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                ),
            );
        }
        const cert = extractJoined(opts_v.asCol(), "cert", '\n', true) orelse
            return failNull(*anyopaque, Flow.throwError("Error", "Missing or invalid TLS cert option"));
        defer allocator.free(cert);
        const key = extractJoined(opts_v.asCol(), "key", '\n', true) orelse
            return failNull(*anyopaque, Flow.throwError("Error", "Missing or invalid TLS key option"));
        defer allocator.free(key);
        const alpn_raw = extractJoined(opts_v.asCol(), "ALPNProtocols", ',', false);
        defer if (alpn_raw) |ar| allocator.free(ar);
        const alpn_z: ?[:0]u8 =
            if (alpn_raw orelse default_alpn) |s|
                allocator.dupeZ(u8, s) catch @panic("out of memory")
            else
                null;
        defer if (alpn_z) |az| allocator.free(az);
        return jex_tls_srv_cfg_new(
            cert.ptr,
            cert.len,
            key.ptr,
            key.len,
            if (alpn_z) |az| az.ptr else null,
        ) orelse
            failNull(*anyopaque, Flow.throwError("Error", "Failed to initialize TLS server context"));
    }

    fn stopAccept(srv: anytype) void {
        srv.stopping.store(true, .release);
        if (srv.accept_thread) |t| {
            const wake: std.Io.net.IpAddress =
                if (srv.bound_addr == .ip4 and eq(u8, &srv.bound_addr.ip4.bytes, &.{ 0, 0, 0, 0 }))
                    .{ .ip4 = .loopback(srv.bound_addr.ip4.port) }
                else if (srv.bound_addr == .ip6 and eq(u8, &srv.bound_addr.ip6.bytes, &([1]u8{0} ** 16)))
                    .{ .ip6 = .loopback(srv.bound_addr.ip6.port) }
                else
                    srv.bound_addr;
            const dummy = wake.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
            t.join();
            srv.accept_thread = null;
            if (dummy) |d| d.close(global_io);
        }
        if (srv.net_server) |*ns| ns.deinit(global_io);
        srv.net_server = null;
    }

    fn listenCommon(srv: anytype, receiver: V, args: []const V, comptime worker_fn: anytype) V {
        if (srv.f.listening) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_SERVER_ALREADY_LISTEN",
                "Server is already listening",
            );
        }
        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;
        const addr: std.Io.net.IpAddress =
            if (std.ascii.eqlIgnoreCase(spec.host, "localhost"))
                .{ .ip4 = .loopback(spec.port) }
            else
                std.Io.net.IpAddress.parse(spec.host, spec.port) catch
                    return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 =
                if (err == error.AddressInUse)
                    "EADDRINUSE"
                else
                    "EADDRNOTAVAIL";
            if (srv.listeners[3].items.items.len == 0) {
                return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            }
            const ev = Collection.make(false, &.{
                str("name"),
                str("Error"),
                str("message"),
                str("Failed to listen on address"),
                str("code"),
                str(code),
            });
            ev.asCol().is_error = true;
            defer ev.drop();
            for (srv.listeners[3].items.items) |it| RtHelpers.scheduleCallback(it.cb, ev);
            return receiver.read();
        };
        srv.net_server = net_srv;
        srv.bound_addr = net_srv.socket.address;
        srv.stopping.store(false, .release);
        srv.f = .{
            .listening = true,
            .ever_started = true,
            .emit_listening = true,
            .refed = srv.f.refed,
        };
        if (spec.cb) |cb| srv.listeners[0].add(cb, true);
        srv.accept_thread = std.Thread.spawn(.{}, worker_fn, .{srv}) catch @panic("thread spawn failed");
        return receiver.read();
    }

    fn closeCommon(srv: anytype, receiver: V, args: []const V) V {
        srv.f = .{
            .ever_started = srv.f.ever_started,
            .closed = true,
            .close_emitted = srv.f.close_emitted,
            .refed = srv.f.refed,
        };
        stopAccept(srv);
        const cb = Builtins.arg(args, 0);
        if (!srv.f.ever_started or srv.f.close_emitted) {
            srv.f.close_emitted = true;
            if (cb.isCall()) RtHelpers.scheduleCallback(cb, null);
            NetEventList.clearAll(&srv.listeners);
        } else if (cb.isCall()) srv.listeners[2].add(cb, true);
        return receiver.read();
    }

    fn applyEvOp(
        comptime op: SrvOp,
        receiver: V,
        args: []const V,
        names: []const []const u8,
        lists: []NetEventList,
    ) V {
        if (comptime op != .remove_all) {
            return NetEventList.applyMethod(comptime @tagName(op), receiver, args, names, lists);
        }
        const a0 = Builtins.arg(args, 0);
        if (a0.isUndef() or
            a0.isNil())
        {
            NetEventList.clearAll(lists);
        } else if (a0.isStr()) {
            for (names, 0..) |nm, i| {
                if (eq(u8, a0.asStr().bytes, nm)) lists[i].clear();
            }
        }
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
                    .address => blk: {
                        if (!srv.f.listening) break :blk .nil;
                        break :blk addrObj(srv.bound_addr);
                    },
                    .close => closeCommon(srv, frame.receiver, frame.args),
                    .ref, .unref => frame.receiver.read(),
                    .on, .once, .off, .remove_all => applyEvOp(
                        op,
                        frame.receiver,
                        frame.args,
                        &Owner.srv_ev_names,
                        &srv.listeners,
                    ),
                };
            }
        };
    }

    fn makeServerObj(comptime Owner: type, comptime tag: []const u8, comptime base_id: usize, id: u64) V {
        var pairs: [28]V = undefined;
        pairs[0..4].* = .{ str("\x00tag"), str(tag), str("\x00id"), num(@floatFromInt(id)) };
        inline for (srv_specs, 0..) |sp, i| pairs[4 + i * 2 ..][0..2].* = .{
            str(sp[0]),
            Callable.make(SrvFn(Owner, sp[1]).call, sp[2], base_id + 1 + i, &.{}),
        };
        return Collection.make(false, &pairs);
    }
};
// @jex-rt:end
