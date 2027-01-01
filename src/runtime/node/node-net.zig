// Native node:net runtime: IP helpers, TCP & Unix Domain Socket Server/Socket objects, background
// workers, and event bridge.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const NetEventList = _zls.NetEventList;
const NetRuntime = _zls.NetRuntime;
const NetSocketObj = _zls.NetSocketObj;
const NetUnix = _zls.NetUnix;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const countIp6Groups = _zls.countIp6Groups;
const fail = _zls.fail;
const makeAddrObj = _zls.makeAddrObj;
const makeNetErr = _zls.makeNetErr;
const num = _zls.num;
const resolveHostIp = _zls.resolveHostIp;
const str = _zls.str;
const wakeLoopbackAddr = _zls.wakeLoopbackAddr;
const writeTcpStream = _zls.writeTcpStream;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub fn isIPv4Str(s: []const u8) bool {
    if (std.Io.net.Ip4Address.parse(s, 0)) |_| return true else |_| return false;
}

pub fn isIPv6Str(s: []const u8) bool {
    if (s.len < 2 or s.len > 45 or std.mem.indexOfScalar(u8, s, ':') == null) return false;
    for (s) |c| {
        if (c == '[' or c == ']' or c == '%') return false;
    }

    if (std.mem.indexOf(u8, s, "::")) |pos| {
        const l = s[0..pos];
        const r = s[pos + 2 ..];
        if (std.mem.indexOf(u8, r, "::") != null or (l.len > 0 and (l[0] == ':' or
            l[l.len - 1] == ':')) or (r.len > 0 and (r[0] == ':' or r[r.len - 1] == ':')))
        {
            return false;
        }

        const lc: u8 = if (l.len == 0) 0 else countIp6Groups(l, false) orelse
            return false;
        const rc: u8 = rc_blk: {
            if (r.len == 0) break :rc_blk 0;
            break :rc_blk countIp6Groups(r, true) orelse return false;
        };
        return lc + rc < 8;
    }

    return s[0] != ':' and s[s.len - 1] != ':' and (countIp6Groups(s, true) orelse return false) == 8;
}

pub fn formatIp(addr: std.Io.net.IpAddress, buf: *[64]u8) []const u8 {
    return switch (addr) {
        .ip4 => |a| std.fmt.bufPrint(
            buf,
            "{d}.{d}.{d}.{d}",
            .{ a.bytes[0], a.bytes[1], a.bytes[2], a.bytes[3] },
        ) catch unreachable,
        .ip6 => |a| std.fmt.bufPrint(
            buf,
            "{f}",
            .{std.Io.net.Ip6Address.Unresolved{ .bytes = a.bytes, .interface_name = null }},
        ) catch unreachable,
    };
}

pub fn addrFamily(addr: std.Io.net.IpAddress) []const u8 {
    if (addr == .ip4) {
        return "IPv4";
    }

    return "IPv6";
}

pub fn addrPort(addr: std.Io.net.IpAddress) u16 {
    return addr.getPort();
}

pub fn netWakeLoop() void {
    if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
}

pub const NetServerObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "listening", "connection", "close", "error" };

    const Flags = packed struct {
        half_open: bool = false,
        listening: bool = false,
        closed: bool = false,
        emit_listening: bool = false,
    };

    listeners: [4]NetEventList = @splat(.{}),
    f: Flags = .{},
    pending_err: V = .undef,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    unix_path: []u8 = &.{},
    unix_fs_path: []u8 = &.{},
    net_server: ?std.Io.net.Server = null,
    accept_thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    accepted: std.ArrayList(std.Io.net.Stream) = .empty,

    fn clearListeners(self: *NetServerObj) void {
        NetEventList.clearAll(&self.listeners);
        self.pending_err.replace(.undef);
    }

    fn reaches(self: *const NetServerObj, target: *Collection) bool {
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or
            NetEventList.reachesAll(&self.listeners, target);
    }

    fn stop(self: *NetServerObj, drain: bool) void {
        self.stopping.store(true, .release);
        if (self.accept_thread) |t| {
            const dummy = wake_blk: {
                if (self.unix_fs_path.len > 0) break :wake_blk NetUnix.wakeUnixServer(self.unix_fs_path);
                break :wake_blk wakeLoopbackAddr(self.bound_addr).connect(
                    global_io,
                    .{ .mode = .stream, .protocol = .tcp },
                ) catch null;
            };
            t.join();
            if (dummy) |d| d.close(global_io);
        }
        self.accept_thread = null;
        if (self.net_server) |*ns| ns.deinit(global_io);
        self.net_server = null;
        if (self.unix_fs_path.len > 0) {
            NetUnix.unlinkSocket(self.unix_fs_path);
            work_alloc.free(self.unix_fs_path);
            self.unix_fs_path = &.{};
        }
        if (!drain) return;
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.accepted;
        self.accepted = .empty;
        self.queue_mutex.unlock(global_io);
        for (queued.items) |s| s.close(global_io);
        queued.deinit(work_alloc);
    }

    fn deinit(self: *NetServerObj) void {
        if (std.mem.indexOfScalar(*NetServerObj, NetRuntime.all_servers.items, self)) |i| {
            _ = NetRuntime.all_servers.swapRemove(i);
        }
        self.stop(true);
        RtHelpers.freeBytes(allocator, self.unix_path);
        self.unix_path = &.{};
        self.clearListeners();
        allocator.destroy(self);
    }

    fn acceptWorker(srv: *NetServerObj) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            srv.queue_mutex.lockUncancelable(global_io);
            const ok = !srv.stopping.load(.acquire) and
                (srv.accepted.append(work_alloc, stream) catch null) != null;
            srv.queue_mutex.unlock(global_io);
            if (ok) netWakeLoop() else stream.close(global_io);
        }
    }
};

pub const NodeNet = struct {
    const eq = std.mem.eql;

    fn isIP(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (!a0.isStr()) return num(0);
        if (isIPv4Str(a0.asStr().bytes)) return num(4);
        if (isIPv6Str(a0.asStr().bytes)) return num(6);
        return num(0);
    }

    fn isIPv4(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).isStr() and isIPv4Str(args[0].asStr().bytes));
    }

    fn isIPv6(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).isStr() and isIPv6Str(args[0].asStr().bytes));
    }

    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const srv = allocator.create(NetServerObj) catch @panic("out of memory");
        const a0 = Builtins.arg(args, 0);
        const half = a0.isCol() and a0.asCol().kind == .object and
            half_blk: {
                if (a0.asCol().lookup("allowHalfOpen")) |s| {
                    break :half_blk s.*.isBool() and s.asBool();
                }
                break :half_blk false;
            };
        srv.* = .{ .f = .{ .half_open = half } };
        NetRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const cb = if (a0.isCall()) a0 else Builtins.arg(args, 1);
        if (cb.isCall()) srv.listeners[1].add(cb, false);
        return Collection.makeNetServer(srv);
    }

    fn socketNew(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        const half = a0.isCol() and a0.asCol().kind == .object and
            half_blk2: {
                if (a0.asCol().lookup("allowHalfOpen")) |s| {
                    break :half_blk2 s.*.isBool() and s.asBool();
                }
                break :half_blk2 false;
            };
        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{ .f = .{ .half_open = half } };
        NetRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        return Collection.makeNetSocket(sock);
    }

    fn startConnect(base: V, args: []const V) V {
        const sock = base.asCol().data.net_socket.?;
        const target = NetUnix.parseConnectTarget(args) orelse return .undef;
        if (sock.f.has_conn or sock.f.destroyed) return base.read();
        sock.f.has_conn = true;
        sock.f.connecting = true;
        sock.f.is_unix = (target == .unix);
        if (target == .tcp) {
            if (target.tcp.cb) |f| sock.listeners[0].add(f, true);
            sock.target_host = RtHelpers.dupeBytes(NetSocketObj.work_alloc, target.tcp.host);
            sock.target_port = target.tcp.port;
        } else {
            if (target.unix.cb) |f| sock.listeners[0].add(f, true);
            sock.target_unix_path = NetUnix.resolveFsPath(NetSocketObj.work_alloc, target.unix.path);
        }
        NetRuntime.addActive(&NetRuntime.active_sockets, base.asCol());
        sock.worker_thread = std.Thread.spawn(.{}, NetSocketObj.socketWorker, .{sock}) catch
            @panic("thread spawn failed");
        return base.read();
    }

    fn connect(args: []const V) V {
        if (!use_arc) fail("node:net requires ARC");
        defer Builtins.release(args);
        const sock_v = socketNew(&.{});
        startConnect(sock_v, args).drop();
        if (pending == null) return sock_v;
        sock_v.drop();
        return .undef;
    }

    fn serverGetProperty(srv: *const NetServerObj, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(srv.f.listening);
        for ([_][]const u8{ "listen", "address", "close", "on", "once", "off", "removeListener" }) |m| {
            if (eq(u8, name, m)) fail("net.Server methods require direct calls");
        }
        return .undef;
    }

    fn queueListenErr(srv: *NetServerObj, base: V, code: []const u8) V {
        srv.pending_err.replace(makeNetErr(code, "listen", "Failed to listen on address"));
        NetRuntime.addActive(&NetRuntime.active_servers, base.asCol());
        netWakeLoop();
        return base.read();
    }

    fn serverListen(base: V, args: []const V) V {
        const srv = base.asCol().data.net_server.?;
        if (srv.f.listening) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_SERVER_ALREADY_LISTEN",
                "Server is already listening",
            );
        }
        const target = NetUnix.parseListenTarget(args) orelse return .undef;
        const cb: ?V = if (target == .tcp) target.tcp.cb else target.unix.cb;
        if (target == .tcp) {
            const addr = resolveHostIp(target.tcp.host, target.tcp.port, null) catch
                return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
            srv.net_server = addr.listen(global_io, .{ .reuse_address = true }) catch |err|
                return queueListenErr(
                    srv,
                    base,
                    if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL",
                );
            RtHelpers.replaceStr(&srv.unix_path, "");
            srv.bound_addr = srv.net_server.?.socket.address;
        } else {
            const fs_path = NetUnix.resolveFsPath(NetServerObj.work_alloc, target.unix.path);
            srv.net_server =
                NetUnix.listenUnix(fs_path, target.unix.readable_all, target.unix.writable_all) catch |err|
                    {
                        RtHelpers.freeBytes(NetServerObj.work_alloc, fs_path);
                        return queueListenErr(srv, base, NetUnix.mapListenErr(err));
                    };
            RtHelpers.replaceStr(&srv.unix_path, target.unix.path);
            srv.unix_fs_path = fs_path;
        }
        srv.stopping.store(false, .release);
        srv.f = .{ .half_open = srv.f.half_open, .listening = true, .emit_listening = true };
        srv.accept_thread = std.Thread.spawn(.{}, NetServerObj.acceptWorker, .{srv}) catch
            @panic("thread spawn failed");
        NetRuntime.addActive(&NetRuntime.active_servers, base.asCol());
        if (cb) |f| srv.listeners[0].add(f, true);
        netWakeLoop();
        return base.read();
    }

    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.asCol().data.net_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(
            u8,
            name,
            "address",
        )) {
            if (!srv.f.listening) return .nil;
            if (srv.unix_path.len > 0) return RtHelpers.makeStr(srv.unix_path);
            return makeAddrObj(srv.bound_addr);
        }
        if (comptime eq(u8, name, "close")) {
            srv.f = .{ .half_open = srv.f.half_open, .closed = true };
            srv.stop(false);
            netWakeLoop();
            const active =
                std.mem.indexOfScalar(*Collection, NetRuntime.active_servers.items, base.asCol()) != null;
            if (Builtins.arg(args, 0).isCall()) {
                if (active) {
                    srv.listeners[2].add(args[0], true);
                } else {
                    RtHelpers.scheduleCallback(args[0], null);
                }
            }
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(
            u8,
            name,
            "removeListener",
        )) {
            return NetEventList.applyMethod(name, base, args, &NetServerObj.ev_names, &srv.listeners);
        }
        fail("unsupported net.Server method");
    }

    fn socketGetProperty(sock: *const NetSocketObj, name: []const u8) V {
        var buf: [64]u8 = undefined;
        const ok = !sock.f.connecting;
        if (eq(u8, name, "remoteAddress")) {
            if (ok and sock.remote_addr != null) return RtHelpers.makeStr(formatIp(sock.remote_addr.?, &buf));
            return .undef;
        }
        if (eq(u8, name, "remotePort")) {
            if (ok and sock.remote_addr != null) return num(@floatFromInt(addrPort(sock.remote_addr.?)));
            return .undef;
        }
        if (eq(u8, name, "remoteFamily")) {
            if (ok and sock.remote_addr != null) return str(addrFamily(sock.remote_addr.?));
            return .undef;
        }
        if (eq(u8, name, "localAddress")) {
            if (ok and sock.local_addr != null) return RtHelpers.makeStr(formatIp(sock.local_addr.?, &buf));
            return .undef;
        }
        if (eq(u8, name, "localPort")) {
            if (ok and sock.local_addr != null) return num(@floatFromInt(addrPort(sock.local_addr.?)));
            return .undef;
        }
        if (eq(u8, name, "bytesRead")) return num(@floatFromInt(sock.bytes_read));
        if (eq(u8, name, "bytesWritten")) return num(@floatFromInt(sock.bytes_written));
        if (eq(u8, name, "destroyed")) return boolean(sock.f.destroyed);
        if (eq(u8, name, "readyState")) return str(sock.readyStateStr());
        const methods = [_][]const u8{
            "connect",
            "write",
            "end",
            "destroy",
            "setEncoding",
            "on",
            "once",
            "off",
            "removeListener",
        };
        for (methods) |m| {
            if (eq(u8, name, m)) fail("net.Socket methods require direct calls");
        }
        return .undef;
    }

    fn socketWriteEnd(base: V, args: []const V, comptime is_end: bool) V {
        const sock = base.asCol().data.net_socket.?;
        if (sock.f.write_ended or sock.f.destroyed) {
            if (is_end) return base.read();
            return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        }
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch
            @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        if (!sock.f.has_conn) {
            return RtHelpers.throwCodeError("Error", "ERR_SOCKET_CLOSED", "Socket is closed");
        }
        sock.bytes_written += buf.items.len;
        if (is_end) {
            sock.f.write_ended = true;
            sock.f.writable = false;
        }
        sock.io_mutex.lockUncancelable(global_io);
        if (!sock.connected) {
            if (buf.items.len > 0) {
                sock.out_queue.appendSlice(NetSocketObj.work_alloc, buf.items) catch
                    @panic("out of memory");
            }
            if (is_end) sock.pending_end = true;
        } else if (sock.stream) |s| {
            if (!sock.stopping.load(.acquire)) {
                if (buf.items.len > 0) writeTcpStream(s, buf.items) catch |err| {
                    _ = sock.setError("write", err);
                    sock.stopping.store(true, .release);
                    s.shutdown(global_io, .both) catch {};
                };
                if (is_end) s.shutdown(global_io, .send) catch {};
            }
        }
        sock.io_mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        if (is_end) {
            return base.read();
        }
        return boolean(true);
    }

    fn socketMethod(comptime name: []const u8, base: V, args: []const V) V {
        const sock = base.asCol().data.net_socket.?;
        if (comptime eq(u8, name, "connect")) return startConnect(base, args);
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            return socketWriteEnd(base, args, comptime eq(u8, name, "end"));
        }
        if (comptime eq(u8, name, "destroy")) {
            if (sock.f.destroyed) return base.read();
            sock.markClosed();
            const ea = Builtins.arg(args, 0);
            if (!ea.isUndef() and !ea.isNil()) sock.pending_err.replace(ea.read());
            if (sock.f.has_conn) sock.requestStop();
            NetRuntime.addActive(&NetRuntime.active_sockets, base.asCol());
            netWakeLoop();
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const a0 = Builtins.arg(args, 0);
            sock.encoding = enc_blk: {
                if (a0.isUndef() or a0.isNil()) break :enc_blk null;
                break :enc_blk BufferBuiltin.parseEncoding(a0) orelse
                    return Flow.throwError("TypeError", "Unknown encoding");
            };
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(
            u8,
            name,
            "removeListener",
        )) {
            const out = NetEventList.applyMethod(name, base, args, &NetSocketObj.ev_names, &sock.listeners);
            if (pending == null and (comptime eq(u8, name, "on") or eq(u8, name, "once")) and eq(
                u8,
                args[0].asStr().bytes,
                "data",
            )) {
                sock.flushBuffered();
            }
            return out;
        }
        fail("unsupported net.Socket method");
    }
};
