// Native node:dgram runtime objects, DgramRuntime, and socket options.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const addrFamily = _zls.addrFamily;
const addrPort = _zls.addrPort;
const formatIp = _zls.formatIp;
const num = _zls.num;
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
            const tmp_addr: std.Io.net.IpAddress = if (self.family == .ip4)
                .{ .ip4 = .loopback(0) }
            else
                .{ .ip6 = .loopback(0) };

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
        if (std.mem.indexOfScalar(*DgramSocketObj, DgramRuntime.all_sockets.items, self)) |i| {
            _ = DgramRuntime.all_sockets.swapRemove(i);
        }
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
                if (err != error.PortUnreachable and err != error.ConnectionResetByPeer) {
                    global_io.sleep(.{ .nanoseconds = 1 * std.time.ns_per_ms }, .awake) catch {};
                }
                continue;
            };
            if (ds.stopping.load(.acquire)) break;
            const copy = RtHelpers.dupeBytes(work_alloc, msg.data);
            ds.queue_mutex.lockUncancelable(global_io);
            if (!ds.stopping.load(.acquire)) {
                ds.incoming.append(
                    work_alloc,
                    .{ .data = copy, .from = msg.from },
                ) catch @panic("out of memory");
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
        pending_callbacks.append(
            allocator,
            .{
                .cb = cb.read(),
                .arg0 = if (a0) |x| x.read() else null,
                .arg1 = if (a1) |x| x.read() else null,
                .argc = argc,
            },
        ) catch @panic("out of memory");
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
                const msg_v = BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, pkt.data) catch @panic("out of memory"),
                    true,
                );
                const rinfo_v = Collection.make(
                    false,
                    &.{
                        str("address"),
                        RtHelpers.makeStr(formatIp(pkt.from, &ip_buf)),
                        str("family"),
                        str(addrFamily(pkt.from)),
                        str("port"),
                        num(@floatFromInt(addrPort(pkt.from))),
                        str("size"),
                        num(@floatFromInt(pkt.data.len)),
                    },
                );
                defer msg_v.drop();
                defer rinfo_v.drop();
                ds.listeners[1].emit(&.{ msg_v, rinfo_v });
                did = true;
            }
        }

        if (pending == null and ds.closed) {
            ds.listeners[2].emit(&.{});
            ds.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_sockets.items, ds_col)) |idx| {
                active_sockets.orderedRemove(idx).drop();
            }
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
        for (active_sockets.items) |c| snap.append(
            allocator,
            c.read().asCol(),
        ) catch @panic("out of memory");
        for (snap.items) |c| if (pending == null and pollSocket(c)) {
            did = true;
        };
        if (pending == null and pending_callbacks.items.len > 0 and drainCallbacks()) {
            did = true;
        }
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

pub const DgramSockOpt = struct {
    const builtin = @import("builtin");

    const IpMreq = extern struct { multiaddr: [4]u8, iface: [4]u8 };

    const Ipv6Mreq = extern struct { multiaddr: [16]u8, iface: u32 };
    const win = builtin.os.tag == .windows;
    const is_linux = builtin.os.tag == .linux;
    const sol_socket: i32 = if (win)
        std.os.windows.ws2_32.SOL.SOCKET
    else
        std.posix.SOL.SOCKET;
    const so_broadcast: u32 = if (win)
        std.os.windows.ws2_32.SO.BROADCAST
    else
        std.posix.SO.BROADCAST;
    const so_rcvbuf: u32 = if (win)
        std.os.windows.ws2_32.SO.RCVBUF
    else
        std.posix.SO.RCVBUF;
    const so_sndbuf: u32 = if (win)
        std.os.windows.ws2_32.SO.SNDBUF
    else
        std.posix.SO.SNDBUF;
    const ipproto_ip: i32 = if (win)
        std.os.windows.ws2_32.IPPROTO.IP
    else
        std.posix.IPPROTO.IP;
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
    const ipv6_add_m: u32 = if (win)
        12
    else if (@hasDecl(std.posix.IPV6, "ADD_MEMBERSHIP"))
        std.posix.IPV6.ADD_MEMBERSHIP
    else
        std.posix.IPV6.JOIN_GROUP;
    const ipv6_drop_m: u32 = if (win)
        13
    else if (@hasDecl(std.posix.IPV6, "DROP_MEMBERSHIP"))
        std.posix.IPV6.DROP_MEMBERSHIP
    else
        std.posix.IPV6.LEAVE_GROUP;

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
            if (res.device_io_control.u.Status == .SUCCESS) {
                return null;
            }
            return mapStatus(res.device_io_control.u.Status);
        } else {
            const e = std.posix.errno(std.posix.system.setsockopt(
                handle,
                level,
                optname,
                bytes.ptr,
                @intCast(bytes.len),
            ));
            if (e == .SUCCESS) {
                return null;
            }
            return mapStatus(e);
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

    fn setBufSize(
        ds: *DgramSocketObj,
        handle: std.Io.net.Socket.Handle,
        is_recv: bool,
        size: u32,
    ) ?[]const u8 {
        if (comptime win) {
            if (is_recv) ds.recv_buf_size = size else ds.send_buf_size = size;
            if (ds.recv_thread != null) return null;
            var info = std.os.windows.AFD.INFORMATION{
                .InformationType = if (is_recv)
                    .RECEIVE_WINDOW_SIZE
                else
                    .SEND_WINDOW_SIZE,
                .Information = .{ .Ulong = size },
            };
            const ctl: std.Io.Operation.DeviceIoControl = .{
                .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
                .code = std.os.windows.IOCTL.AFD.SET_INFORMATION,
                .in = std.mem.asBytes(&info),
            };
            const res = global_io.operate(.{ .device_io_control = ctl }) catch return null;
            if (res.device_io_control.u.Status == .SUCCESS) {
                return null;
            }
            return mapStatus(res.device_io_control.u.Status);
        } else {
            const opt_name = if (is_recv) so_rcvbuf else so_sndbuf;
            return setU32(handle, sol_socket, opt_name, size);
        }
    }

    fn getBufSize(
        ds: *const DgramSocketObj,
        handle: std.Io.net.Socket.Handle,
        is_recv: bool,
        err_code: *[]const u8,
    ) ?u32 {
        if (comptime win) {
            if (ds.recv_thread != null) {
                if (is_recv) {
                    return ds.recv_buf_size;
                }
                return ds.send_buf_size;
            }
            var info = std.os.windows.AFD.INFORMATION{
                .InformationType = if (is_recv)
                    .RECEIVE_WINDOW_SIZE
                else
                    .SEND_WINDOW_SIZE,
                .Information = .{ .Ulong = 0 },
            };
            const ctl: std.Io.Operation.DeviceIoControl = .{
                .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
                .code = std.os.windows.IOCTL.AFD.GET_INFORMATION,
                .in = std.mem.asBytes(&info),
                .out = std.mem.asBytes(&info),
            };
            const res = global_io.operate(.{ .device_io_control = ctl }) catch {
                return if (is_recv) ds.recv_buf_size else ds.send_buf_size;
            };
            if (res.device_io_control.u.Status != .SUCCESS) {
                if (is_recv) {
                    return ds.recv_buf_size;
                }
                return ds.send_buf_size;
            }
            if (info.Information.Ulong > 0) {
                return info.Information.Ulong;
            }
            if (is_recv) {
                return ds.recv_buf_size;
            }
            return ds.send_buf_size;
        } else {
            const opt = if (is_recv) so_rcvbuf else so_sndbuf;
            var val: i32 = 0;
            var len: std.posix.socklen_t = @sizeOf(i32);
            const e = std.posix.errno(std.posix.system.getsockopt(
                handle,
                sol_socket,
                opt,
                @ptrCast(&val),
                &len,
            ));
            if (e != .SUCCESS) {
                err_code.* = mapStatus(e);
                return null;
            }
            if (val < 0) {
                return 0;
            }
            return @intCast(val);
        }
    }
};
