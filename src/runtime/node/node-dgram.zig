// Native node:dgram runtime: UDP4/UDP6 sockets, recv worker, and event bridge.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const addrFamily = _zls.addrFamily;
const addrPort = _zls.addrPort;
const boolean = _zls.boolean;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
const makeAddrObj = _zls.makeAddrObj;
const makeNetErr = _zls.makeNetErr;
const num = _zls.num;
const resolveHostIp = _zls.resolveHostIp;
const str = _zls.str;
const wakeLoopbackAddr = _zls.wakeLoopbackAddr;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
const DgramPacket = struct { data: []u8, from: std.Io.net.IpAddress };

pub const DgramSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "listening", "message", "close", "error" };

    family: std.Io.net.IpAddress.Family,
    bound: bool = false,
    closed: bool = false,
    emit_listening: bool = false,
    recv_buf_size: u32 = 65536,
    send_buf_size: u32 = 65536,
    bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    socket: ?std.Io.net.Socket = null,
    recv_thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    has_packets: std.atomic.Value(bool) = .init(false),
    queue_mutex: std.Io.Mutex = .init,
    incoming: std.ArrayList(DgramPacket) = .empty,
    listeners: [4]NetEventList = @splat(.{}),

    fn clearListeners(self: *DgramSocketObj) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn reaches(self: *const DgramSocketObj, target: *Collection) bool {
        return NetEventList.reachesAll(&self.listeners, target);
    }
    fn sendWake(self: *DgramSocketObj) void {
        const wake = wakeLoopbackAddr(self.bound_addr);
        if (self.socket) |*s| s.send(global_io, &wake, &.{0}) catch {
            const tmp_addr: std.Io.net.IpAddress = if (self.family == .ip4) .{ .ip4 = .loopback(0) } else .{ .ip6 = .loopback(0) };
            if (tmp_addr.bind(global_io, .{ .mode = .dgram, .protocol = .udp })) |tmp| {
                tmp.send(global_io, &wake, &.{0}) catch {};
                tmp.close(global_io);
            } else |_| {}
        };
    }
    fn stopRecv(self: *DgramSocketObj) void {
        self.stopping.store(true, .release);
        if (self.recv_thread) |t| {
            self.sendWake();
            t.join();
            self.recv_thread = null;
        }
        if (self.socket) |*s| {
            s.close(global_io);
            self.socket = null;
        }
        self.queue_mutex.lockUncancelable(global_io);
        var queued = self.incoming;
        self.incoming = .empty;
        self.queue_mutex.unlock(global_io);
        for (queued.items) |pkt| RtHelpers.freeBytes(work_alloc, pkt.data);
        queued.deinit(work_alloc);
    }
    fn deinit(self: *DgramSocketObj) void {
        if (std.mem.indexOfScalar(*DgramSocketObj, DgramRuntime.all_sockets.items, self)) |i| _ = DgramRuntime.all_sockets.swapRemove(i);
        self.stopRecv();
        self.clearListeners();
        allocator.destroy(self);
    }
    fn recvWorker(ds: *DgramSocketObj) void {
        const buf = work_alloc.alloc(u8, 65536) catch return;
        defer work_alloc.free(buf);
        while (!ds.stopping.load(.acquire)) {
            const msg = ds.socket.?.receive(global_io, buf) catch |err| {
                if (ds.stopping.load(.acquire)) break;
                if (err != error.PortUnreachable and err != error.ConnectionResetByPeer) global_io.sleep(.{ .nanoseconds = 1 * std.time.ns_per_ms }, .awake) catch {};
                continue;
            };
            if (ds.stopping.load(.acquire)) break;
            const copy = RtHelpers.dupeBytes(work_alloc, msg.data);
            ds.queue_mutex.lockUncancelable(global_io);
            if (!ds.stopping.load(.acquire)) {
                ds.incoming.append(work_alloc, .{ .data = copy, .from = msg.from }) catch @panic("out of memory");
                ds.has_packets.store(true, .release);
            } else RtHelpers.freeBytes(work_alloc, copy);
            ds.queue_mutex.unlock(global_io);
        }
    }
};

pub const DgramRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    const PendingCall = struct { cb: V, arg0: ?V = null, arg1: ?V = null, argc: u2 = 0 };

    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_sockets: std.ArrayList(*DgramSocketObj) = .empty;
    var pending_callbacks: std.ArrayList(PendingCall) = .empty;

    fn schedule(cb: V, a0: ?V, a1: ?V, argc: u2) void {
        pending_callbacks.append(allocator, .{ .cb = cb.read(), .arg0 = if (a0) |x| x.read() else null, .arg1 = if (a1) |x| x.read() else null, .argc = argc }) catch @panic("out of memory");
    }
    fn hasActive() bool {
        return active_sockets.items.len > 0 or pending_callbacks.items.len > 0;
    }
    fn drainCallbacks() bool {
        const count = pending_callbacks.items.len;
        for (0..count) |_| {
            if (pending_callbacks.items.len == 0 or pending != null) break;
            const item = pending_callbacks.orderedRemove(0);
            defer item.cb.drop();
            switch (item.argc) {
                0 => item.cb.asCall().call(&.{}).drop(),
                1 => item.cb.asCall().call(&.{item.arg0.?}).drop(),
                else => item.cb.asCall().call(&.{ item.arg0.?, item.arg1.? }).drop(),
            }
            if (pending == null) Microtasks.drainTick();
        }
        return count > 0;
    }
    fn pollSocket(ds_col: *Collection) bool {
        const ds = ds_col.data.dgram_socket.?;
        var did = false;
        if (ds.emit_listening) {
            ds.emit_listening = false;
            ds.listeners[0].emit(&.{});
            did = true;
        }
        if (pending == null and ds.has_packets.swap(false, .acq_rel)) {
            ds.queue_mutex.lockUncancelable(global_io);
            var batch = ds.incoming;
            ds.incoming = .empty;
            ds.queue_mutex.unlock(global_io);
            defer batch.deinit(work_alloc);
            for (batch.items) |pkt| {
                defer RtHelpers.freeBytes(work_alloc, pkt.data);
                if (pending != null or ds.closed) continue;
                var ip_buf: [64]u8 = undefined;
                const msg_v = BufferBuiltin.makeFromRaw(allocator.dupe(u8, pkt.data) catch @panic("out of memory"), true);
                const rinfo_v = Collection.make(false, &.{ str("address"), RtHelpers.makeStr(formatIp(pkt.from, &ip_buf)), str("family"), str(addrFamily(pkt.from)), str("port"), num(@floatFromInt(addrPort(pkt.from))), str("size"), num(@floatFromInt(pkt.data.len)) });
                defer msg_v.drop();
                defer rinfo_v.drop();
                ds.listeners[1].emit(&.{ msg_v, rinfo_v });
                did = true;
            }
        }
        if (pending == null and ds.closed) {
            ds.listeners[2].emit(&.{});
            ds.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_sockets.items, ds_col)) |idx| active_sockets.orderedRemove(idx).drop();
            did = true;
        }
        return did;
    }
    fn poll() bool {
        var did = drainCallbacks();
        if (pending != null) return did;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        defer for (snap.items) |c| c.drop();
        for (active_sockets.items) |c| snap.append(allocator, c.read().asCol()) catch @panic("out of memory");
        for (snap.items) |c| if (pending == null and pollSocket(c)) {
            did = true;
        };
        if (pending == null and pending_callbacks.items.len > 0 and drainCallbacks()) did = true;
        return did;
    }
    fn cleanup() void {
        for (pending_callbacks.items) |item| {
            item.cb.drop();
            if (item.arg0) |a| a.drop();
            if (item.arg1) |a| a.drop();
        }
        pending_callbacks.deinit(allocator);
        pending_callbacks = .empty;
        var socks = active_sockets;
        active_sockets = .empty;
        for (socks.items) |c| {
            c.data.dgram_socket.?.stopRecv();
            c.data.dgram_socket.?.clearListeners();
            c.drop();
        }
        socks.deinit(allocator);
        while (all_sockets.items.len > 0) all_sockets.pop().?.clearListeners();
        all_sockets.deinit(allocator);
        all_sockets = .empty;
    }
};

const DgramSockOpt = struct {
    const builtin = @import("builtin");
    const IpMreq = extern struct { multiaddr: [4]u8, iface: [4]u8 };
    const Ipv6Mreq = extern struct { multiaddr: [16]u8, iface: u32 };
    const win = builtin.os.tag == .windows;
    const is_linux = builtin.os.tag == .linux;
    const sol_socket: i32 = if (win) std.os.windows.ws2_32.SOL.SOCKET else std.posix.SOL.SOCKET;
    const so_broadcast: u32 = if (win) std.os.windows.ws2_32.SO.BROADCAST else std.posix.SO.BROADCAST;
    const so_rcvbuf: u32 = if (win) std.os.windows.ws2_32.SO.RCVBUF else std.posix.SO.RCVBUF;
    const so_sndbuf: u32 = if (win) std.os.windows.ws2_32.SO.SNDBUF else std.posix.SO.SNDBUF;
    const ipproto_ip: i32 = if (win) std.os.windows.ws2_32.IPPROTO.IP else std.posix.IPPROTO.IP;
    const ipproto_ipv6: i32 = if (win) 41 else std.posix.IPPROTO.IPV6;
    const ip_ttl: u32 = if (win) 4 else std.posix.IP.TTL;
    const ip_mcast_if: u32 = if (win) 9 else std.posix.IP.MULTICAST_IF;
    const ip_mcast_ttl: u32 = if (win) 10 else std.posix.IP.MULTICAST_TTL;
    const ip_mcast_loop: u32 = if (win) 11 else std.posix.IP.MULTICAST_LOOP;
    const ip_add_m: u32 = if (win) 12 else std.posix.IP.ADD_MEMBERSHIP;
    const ip_drop_m: u32 = if (win) 13 else std.posix.IP.DROP_MEMBERSHIP;
    const ipv6_hops: u32 = if (win) 4 else std.posix.IPV6.UNICAST_HOPS;
    const ipv6_mcast_if: u32 = if (win) 9 else std.posix.IPV6.MULTICAST_IF;
    const ipv6_mcast_hops: u32 = if (win) 10 else std.posix.IPV6.MULTICAST_HOPS;
    const ipv6_mcast_loop: u32 = if (win) 11 else std.posix.IPV6.MULTICAST_LOOP;
    const ipv6_add_m: u32 = if (win) 12 else if (@hasDecl(std.posix.IPV6, "ADD_MEMBERSHIP")) std.posix.IPV6.ADD_MEMBERSHIP else std.posix.IPV6.JOIN_GROUP;
    const ipv6_drop_m: u32 = if (win) 13 else if (@hasDecl(std.posix.IPV6, "DROP_MEMBERSHIP")) std.posix.IPV6.DROP_MEMBERSHIP else std.posix.IPV6.LEAVE_GROUP;

    fn mapStatus(status: anytype) []const u8 {
        if (comptime win) {
            return switch (status) {
                .ACCESS_DENIED => "EACCES",
                .INSUFFICIENT_RESOURCES => "ENOMEM",
                .INVALID_ADDRESS, .ADDRESS_NOT_ASSOCIATED => "EADDRNOTAVAIL",
                .NOT_SUPPORTED => "ENOPROTOOPT",
                else => "EINVAL",
            };
        } else {
            return switch (status) {
                .ACCES, .PERM => "EACCES",
                .BADF, .NOTSOCK => "EBADF",
                .NOMEM, .NOBUFS => "ENOMEM",
                .ADDRNOTAVAIL => "EADDRNOTAVAIL",
                .NODEV => "ENODEV",
                .NOPROTOOPT => "ENOPROTOOPT",
                else => "EINVAL",
            };
        }
    }
    fn setRaw(handle: std.Io.net.Socket.Handle, level: i32, optname: u32, bytes: []const u8) ?[]const u8 {
        if (comptime win) {
            const info = std.os.windows.AFD.SOCKOPT_INFO{
                .mode = .set,
                .level = level,
                .optname = optname,
                .optval = @ptrCast(bytes.ptr),
                .optlen = bytes.len,
            };
            const ctl: std.Io.Operation.DeviceIoControl = .{
                .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
                .code = std.os.windows.IOCTL.AFD.SOCKOPT,
                .in = std.mem.asBytes(&info),
            };
            const res = global_io.operate(.{ .device_io_control = ctl }) catch return "EINVAL";
            return if (res.device_io_control.u.Status == .SUCCESS) null else mapStatus(res.device_io_control.u.Status);
        } else {
            const e = std.posix.errno(std.posix.system.setsockopt(handle, level, optname, bytes.ptr, @intCast(bytes.len)));
            return if (e == .SUCCESS) null else mapStatus(e);
        }
    }
    fn setU32(handle: std.Io.net.Socket.Handle, level: i32, optname: u32, val: u32) ?[]const u8 {
        const v: u32 = val;
        return setRaw(handle, level, optname, std.mem.asBytes(&v));
    }
    fn setIpMcastByteOrInt(handle: std.Io.net.Socket.Handle, optname: u32, val: u8) ?[]const u8 {
        if (comptime win or is_linux) return setU32(handle, ipproto_ip, optname, val);
        return setRaw(handle, ipproto_ip, optname, std.mem.asBytes(&val));
    }
    fn setBufSize(ds: *DgramSocketObj, handle: std.Io.net.Socket.Handle, is_recv: bool, size: u32) ?[]const u8 {
        if (comptime win) {
            if (is_recv) ds.recv_buf_size = size else ds.send_buf_size = size;
            if (ds.recv_thread != null) return null;
            var info = std.os.windows.AFD.INFORMATION{
                .InformationType = if (is_recv) .RECEIVE_WINDOW_SIZE else .SEND_WINDOW_SIZE,
                .Information = .{ .Ulong = size },
            };
            const ctl: std.Io.Operation.DeviceIoControl = .{
                .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
                .code = std.os.windows.IOCTL.AFD.SET_INFORMATION,
                .in = std.mem.asBytes(&info),
            };
            const res = global_io.operate(.{ .device_io_control = ctl }) catch return null;
            return if (res.device_io_control.u.Status == .SUCCESS) null else mapStatus(res.device_io_control.u.Status);
        } else {
            return setU32(handle, sol_socket, if (is_recv) so_rcvbuf else so_sndbuf, size);
        }
    }
    fn getBufSize(ds: *const DgramSocketObj, handle: std.Io.net.Socket.Handle, is_recv: bool, err_code: *[]const u8) ?u32 {
        if (comptime win) {
            if (ds.recv_thread != null) return if (is_recv) ds.recv_buf_size else ds.send_buf_size;
            var info = std.os.windows.AFD.INFORMATION{
                .InformationType = if (is_recv) .RECEIVE_WINDOW_SIZE else .SEND_WINDOW_SIZE,
                .Information = .{ .Ulong = 0 },
            };
            const ctl: std.Io.Operation.DeviceIoControl = .{
                .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
                .code = std.os.windows.IOCTL.AFD.GET_INFORMATION,
                .in = std.mem.asBytes(&info),
                .out = std.mem.asBytes(&info),
            };
            const res = global_io.operate(.{ .device_io_control = ctl }) catch return if (is_recv) ds.recv_buf_size else ds.send_buf_size;
            if (res.device_io_control.u.Status != .SUCCESS) return if (is_recv) ds.recv_buf_size else ds.send_buf_size;
            return if (info.Information.Ulong > 0) info.Information.Ulong else if (is_recv) ds.recv_buf_size else ds.send_buf_size;
        } else {
            const opt = if (is_recv) so_rcvbuf else so_sndbuf;
            var val: i32 = 0;
            var len: std.posix.socklen_t = @sizeOf(i32);
            const e = std.posix.errno(std.posix.system.getsockopt(handle, sol_socket, opt, @ptrCast(&val), &len));
            if (e != .SUCCESS) {
                err_code.* = mapStatus(e);
                return null;
            }
            return if (val < 0) 0 else @intCast(val);
        }
    }
};

pub const NodeDgram = struct {
    const eq = std.mem.eql;

    fn parseType(arg: V) ?std.Io.net.IpAddress.Family {
        const t_v: V = if (arg.isStr()) arg else if (arg.isCol() and arg.asCol().kind == .object) (if (arg.asCol().lookup("type")) |s| s.* else .undef) else .undef;
        if (t_v.isStr()) {
            if (eq(u8, t_v.asStr().bytes, "udp4")) return .ip4;
            if (eq(u8, t_v.asStr().bytes, "udp6")) return .ip6;
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_SOCKET_BAD_TYPE", "Bad socket type specified. Valid types are: udp4, udp6");
        return null;
    }
    fn createSocket(args: []const V) V {
        if (!use_arc) fail("node:dgram requires ARC");
        defer Builtins.release(args);
        const fam = parseType(Builtins.arg(args, 0)) orelse return .undef;
        const ds = allocator.create(DgramSocketObj) catch @panic("out of memory");
        ds.* = .{ .family = fam };
        DgramRuntime.all_sockets.append(allocator, ds) catch @panic("out of memory");
        if (Builtins.arg(args, 1) == .asCall()) ds.listeners[1].add(args[1], false);
        return Collection.makeDgramSocket(ds);
    }
    fn getProperty(ds: *const DgramSocketObj, name: []const u8) V {
        _ = ds;
        for ([_][]const u8{ "bind", "address", "send", "close", "on", "once", "off", "removeListener", "setBroadcast", "setTTL", "setMulticastTTL", "setMulticastLoopback", "setMulticastInterface", "addMembership", "dropMembership", "getRecvBufferSize", "setRecvBufferSize", "getSendBufferSize", "setSendBufferSize" }) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        return .undef;
    }
    fn bindSocket(base: V, port: u16, host_opt: ?[]const u8, cb: ?V) bool {
        const ds = base.asCol().data.dgram_socket.?;
        const host = host_opt orelse if (ds.family == .ip4) "0.0.0.0" else "::";
        const addr = resolveHostIp(host, port, ds.family) catch {
            _ = RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid bind address");
            return false;
        };
        const sock = addr.bind(global_io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (ds.listeners[3].items.items.len == 0) {
                _ = RtHelpers.throwCodeError("Error", code, "Failed to bind UDP socket");
                return false;
            }
            const ev = makeNetErr(code, "bind", "Failed to bind UDP socket");
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return false;
        };
        ds.socket = sock;
        ds.bound_addr = sock.address;
        ds.bound = true;
        ds.closed = false;
        ds.emit_listening = true;
        ds.stopping.store(false, .release);
        ds.recv_thread = std.Thread.spawn(.{}, DgramSocketObj.recvWorker, .{ds}) catch @panic("thread spawn failed");
        if (std.mem.indexOfScalar(*Collection, DgramRuntime.active_sockets.items, base.asCol()) == null) DgramRuntime.active_sockets.append(allocator, base.read().asCol()) catch @panic("out of memory");
        if (cb) |f| ds.listeners[0].add(f, true);
        return true;
    }
    fn handleBind(base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (ds.bound) return RtHelpers.throwCodeError("Error", "ERR_SOCKET_ALREADY_BOUND", "Socket is already bound");
        var port: u16 = 0;
        var host: ?[]const u8 = null;
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0.isCall()) cb = a0 else if (a0.isCol() and a0.asCol().kind == .object) {
            if (a0.asCol().lookup("port")) |ps| port = RtHelpers.parsePortOrThrow(ps.*) orelse return .undef;
            if (a0.asCol().lookup("address")) |as| if (as.isStr() and as.asStr().bytes.len > 0) {
                host = as.asStr().bytes;
            };
            if (a1.isCall()) cb = a1;
        } else {
            if (!a0.isUndef() and !a0.isNil()) port = RtHelpers.parsePortOrThrow(a0) orelse return .undef;
            if (a1.isCall()) cb = a1 else {
                if (a1.isStr() and a1.asStr().bytes.len > 0) host = a1.asStr().bytes;
                if (Builtins.arg(args, 2) == .asCall()) cb = args[2];
            }
        }
        return if (bindSocket(base, port, host, cb) or pending == null) base.read() else .undef;
    }
    fn failSend(ds: *DgramSocketObj, cb: ?V, code: []const u8, msg: []const u8) V {
        const ev = makeNetErr(code, "send", msg);
        if (cb) |f| {
            defer ev.drop();
            DgramRuntime.schedule(f, ev, null, 1);
            return .undef;
        }
        if (ds.listeners[3].items.items.len > 0) {
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return .undef;
        }
        pending = ev;
        return .undef;
    }
    fn handleSend(base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (ds.closed) return RtHelpers.throwCodeError("Error", "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
        const msg_v = Builtins.arg(args, 0);
        const raw: []const u8 = if (msg_v.isStr()) msg_v.asStr().bytes else BinaryViews.extractBytes(msg_v) orelse return Flow.throwError("TypeError", "First argument must be a Buffer, TypedArray, DataView, or string");
        var slice = raw;
        var port_v: V = Builtins.arg(args, 1);
        var addr_arg: V = Builtins.arg(args, 2);
        var cb_arg: V = Builtins.arg(args, 3);
        if (args.len >= 4 and args[2].isNum()) {
            const off = BinaryViews.parseNonNegInt(args[1], raw.len, "Offset is out of range") orelse return .undef;
            const len = BinaryViews.parseNonNegInt(args[2], raw.len - off, "Length is out of range") orelse return .undef;
            slice = raw[off .. off + len];
            port_v = args[3];
            addr_arg = Builtins.arg(args, 4);
            cb_arg = Builtins.arg(args, 5);
        }
        const port = RtHelpers.parsePortOrThrow(port_v) orelse return .undef;
        if (port == 0) return RtHelpers.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Port should be > 0 and < 65536");
        var host: []const u8 = if (ds.family == .ip4) "127.0.0.1" else "::1";
        var cb: ?V = null;
        if (addr_arg.isCall()) cb = addr_arg else {
            if (addr_arg.isStr() and addr_arg.asStr().bytes.len > 0) host = addr_arg.asStr().bytes;
            if (cb_arg.isCall()) cb = cb_arg;
        }
        if (!ds.bound and !bindSocket(base, 0, null, null)) return .undef;
        const dest = resolveHostIp(host, port, ds.family) catch return failSend(ds, cb, "ENOTFOUND", "Failed to resolve destination host");
        ds.socket.?.send(global_io, &dest, slice) catch |err| return failSend(ds, cb, if (err == error.MessageOversize) "EMSGSIZE" else "EHOSTUNREACH", "Failed to send datagram");
        if (cb) |f| DgramRuntime.schedule(f, .nil, num(@floatFromInt(slice.len)), 2);
        return .undef;
    }
    fn requireRunningHandle(ds: *const DgramSocketObj) ?std.Io.net.Socket.Handle {
        if (!ds.bound or ds.closed or ds.socket == null) {
            _ = RtHelpers.throwCodeError("Error", "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
            return null;
        }
        return ds.socket.?.handle;
    }
    fn throwSockErr(code: []const u8, syscall: []const u8) V {
        var msg_buf: [96]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "{s} {s}", .{ syscall, code }) catch syscall;
        pending = makeNetErr(code, syscall, msg);
        return .undef;
    }
    fn parseTtl(v: V, min_v: u8, max_v: u8) ?u8 {
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"ttl\" argument must be of type number");
            return null;
        }
        if (!std.math.isFinite(v.asNum()) or v.asNum() < @as(f64, @floatFromInt(min_v)) or v.asNum() > @as(f64, @floatFromInt(max_v))) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "TTL must be within valid range");
            return null;
        }
        return @intFromFloat(@trunc(v.asNum()));
    }
    fn parseIp4Opt(s: []const u8, syscall: []const u8) ?[4]u8 {
        if (s.len == 0) return .{ 0, 0, 0, 0 };
        const parsed = std.Io.net.Ip4Address.parse(s, 0) catch {
            _ = throwSockErr("EINVAL", syscall);
            return null;
        };
        return parsed.bytes;
    }
    fn parseIp6Scope(s: []const u8) ?u32 {
        if (s.len == 0 or eq(u8, s, "::") or eq(u8, s, "::%0")) return 0;
        if (std.mem.indexOfScalar(u8, s, '%')) |pos| return std.fmt.parseInt(u32, s[pos + 1 ..], 10) catch null;
        return if (std.Io.net.Ip6Address.parse(s, 0)) |_| @as(u32, 0) else |_| null;
    }
    fn handleSetTtl(ds: *DgramSocketObj, args: []const V, comptime is_mcast: bool) V {
        const syscall = if (is_mcast) "setMulticastTTL" else "setTTL";
        const ttl = parseTtl(Builtins.arg(args, 0), if (is_mcast) 0 else 1, 255) orelse return .undef;
        const handle = requireRunningHandle(ds) orelse return .undef;
        const err = if (ds.family == .ip4)
            (if (is_mcast) DgramSockOpt.setIpMcastByteOrInt(handle, DgramSockOpt.ip_mcast_ttl, ttl) else DgramSockOpt.setU32(handle, DgramSockOpt.ipproto_ip, DgramSockOpt.ip_ttl, ttl))
        else
            DgramSockOpt.setU32(handle, DgramSockOpt.ipproto_ipv6, if (is_mcast) DgramSockOpt.ipv6_mcast_hops else DgramSockOpt.ipv6_hops, ttl);
        if (err) |code| return throwSockErr(code, syscall);
        return num(@floatFromInt(ttl));
    }
    fn handleMulticastIface(ds: *DgramSocketObj, args: []const V) V {
        const iface_v = Builtins.arg(args, 0);
        if (!iface_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"multicastInterface\" argument must be of type string");
        const handle = requireRunningHandle(ds) orelse return .undef;
        if (ds.family == .ip4) {
            const iface = parseIp4Opt(iface_v.asStr().bytes, "setMulticastInterface") orelse return .undef;
            if (DgramSockOpt.setRaw(handle, DgramSockOpt.ipproto_ip, DgramSockOpt.ip_mcast_if, &iface)) |code| return throwSockErr(code, "setMulticastInterface");
        } else {
            const idx = parseIp6Scope(iface_v.asStr().bytes) orelse return throwSockErr("EINVAL", "setMulticastInterface");
            if (DgramSockOpt.setU32(handle, DgramSockOpt.ipproto_ipv6, DgramSockOpt.ipv6_mcast_if, idx)) |code| return throwSockErr(code, "setMulticastInterface");
        }
        return .undef;
    }
    fn handleMembership(ds: *DgramSocketObj, args: []const V, comptime is_add: bool) V {
        const syscall = if (is_add) "addMembership" else "dropMembership";
        const addr_v = Builtins.arg(args, 0);
        if (addr_v.isUndef() or addr_v.isNil()) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "Multicast address must be specified");
        if (!addr_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"multicastAddress\" argument must be of type string");
        const iface_v = Builtins.arg(args, 1);
        if (!iface_v.isUndef() and !iface_v.isNil() and !iface_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"multicastInterface\" argument must be of type string");
        const handle = requireRunningHandle(ds) orelse return .undef;
        if (ds.family == .ip4) {
            const mcast = std.Io.net.Ip4Address.parse(addr_v.asStr().bytes, 0) catch return throwSockErr("EINVAL", syscall);
            if ((mcast.bytes[0] & 0xF0) != 0xE0) return throwSockErr("EINVAL", syscall);
            const iface = if (iface_v.isStr()) (parseIp4Opt(iface_v.asStr().bytes, syscall) orelse return .undef) else [4]u8{ 0, 0, 0, 0 };
            const mreq = DgramSockOpt.IpMreq{ .multiaddr = mcast.bytes, .iface = iface };
            const opt = if (is_add) DgramSockOpt.ip_add_m else DgramSockOpt.ip_drop_m;
            if (DgramSockOpt.setRaw(handle, DgramSockOpt.ipproto_ip, opt, std.mem.asBytes(&mreq))) |code| return throwSockErr(code, syscall);
        } else {
            const mcast = std.Io.net.Ip6Address.parse(addr_v.asStr().bytes, 0) catch return throwSockErr("EINVAL", syscall);
            if (mcast.bytes[0] != 0xFF) return throwSockErr("EINVAL", syscall);
            const idx = if (iface_v.isStr()) (parseIp6Scope(iface_v.asStr().bytes) orelse return throwSockErr("EINVAL", syscall)) else @as(u32, 0);
            const mreq6 = DgramSockOpt.Ipv6Mreq{ .multiaddr = mcast.bytes, .iface = idx };
            const opt = if (is_add) DgramSockOpt.ipv6_add_m else DgramSockOpt.ipv6_drop_m;
            if (DgramSockOpt.setRaw(handle, DgramSockOpt.ipproto_ipv6, opt, std.mem.asBytes(&mreq6))) |code| return throwSockErr(code, syscall);
        }
        return .undef;
    }
    fn handleBufSize(ds: *DgramSocketObj, args: []const V, comptime is_recv: bool, comptime is_set: bool) V {
        const syscall = if (is_set) (if (is_recv) "setRecvBufferSize" else "setSendBufferSize") else (if (is_recv) "getRecvBufferSize" else "getSendBufferSize");
        if (comptime is_set) {
            const sz_v = Builtins.arg(args, 0);
            if (!sz_v.isNum()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"size\" argument must be of type number");
            if (!std.math.isFinite(sz_v.asNum()) or sz_v.asNum() < 1 or sz_v.asNum() > 2147483647) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Buffer size is out of range");
            const handle = requireRunningHandle(ds) orelse return .undef;
            if (DgramSockOpt.setBufSize(ds, handle, is_recv, @intFromFloat(@trunc(sz_v.asNum())))) |code| return throwSockErr(code, syscall);
            return .undef;
        }
        const handle = requireRunningHandle(ds) orelse return .undef;
        var code: []const u8 = "EINVAL";
        const sz = DgramSockOpt.getBufSize(ds, handle, is_recv, &code) orelse return throwSockErr(code, syscall);
        return num(@floatFromInt(sz));
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (comptime eq(u8, name, "bind")) return handleBind(base, args);
        if (comptime eq(u8, name, "address")) return if (!ds.bound or ds.closed) RtHelpers.throwCodeError("Error", "EBADF", "getsockname EBADF") else makeAddrObj(ds.bound_addr);
        if (comptime eq(u8, name, "send")) return handleSend(base, args);
        if (comptime eq(u8, name, "setBroadcast")) {
            const handle = requireRunningHandle(ds) orelse return .undef;
            const on: u32 = if (Builtins.arg(args, 0).truthy()) 1 else 0;
            if (DgramSockOpt.setU32(handle, DgramSockOpt.sol_socket, DgramSockOpt.so_broadcast, on)) |code| return throwSockErr(code, "setBroadcast");
            return .undef;
        }
        if (comptime eq(u8, name, "setTTL")) return handleSetTtl(ds, args, false);
        if (comptime eq(u8, name, "setMulticastTTL")) return handleSetTtl(ds, args, true);
        if (comptime eq(u8, name, "setMulticastLoopback")) {
            const handle = requireRunningHandle(ds) orelse return .undef;
            const on = Builtins.arg(args, 0).truthy();
            const err = if (ds.family == .ip4)
                DgramSockOpt.setIpMcastByteOrInt(handle, DgramSockOpt.ip_mcast_loop, @intFromBool(on))
            else
                DgramSockOpt.setU32(handle, DgramSockOpt.ipproto_ipv6, DgramSockOpt.ipv6_mcast_loop, @intFromBool(on));
            if (err) |code| return throwSockErr(code, "setMulticastLoopback");
            return boolean(on);
        }
        if (comptime eq(u8, name, "setMulticastInterface")) return handleMulticastIface(ds, args);
        if (comptime eq(u8, name, "addMembership")) return handleMembership(ds, args, true);
        if (comptime eq(u8, name, "dropMembership")) return handleMembership(ds, args, false);
        if (comptime eq(u8, name, "getRecvBufferSize")) return handleBufSize(ds, args, true, false);
        if (comptime eq(u8, name, "setRecvBufferSize")) return handleBufSize(ds, args, true, true);
        if (comptime eq(u8, name, "getSendBufferSize")) return handleBufSize(ds, args, false, false);
        if (comptime eq(u8, name, "setSendBufferSize")) return handleBufSize(ds, args, false, true);
        if (comptime eq(u8, name, "close")) {
            if (!ds.closed) {
                ds.closed = true;
                ds.bound = false;
                ds.stopRecv();
                const active = std.mem.indexOfScalar(*Collection, DgramRuntime.active_sockets.items, base.asCol()) != null;
                if (Builtins.arg(args, 0) == .asCall()) if (active) ds.listeners[2].add(args[0], true) else DgramRuntime.schedule(args[0], null, null, 0);
                if (!active) {
                    for (ds.listeners[2].items.items) |it| DgramRuntime.schedule(it.cb, null, null, 0);
                    ds.clearListeners();
                }
            }
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener")) return NetEventList.applyMethod(name, base, args, &DgramSocketObj.ev_names, &ds.listeners);
        fail("unsupported dgram.Socket method");
    }
};
