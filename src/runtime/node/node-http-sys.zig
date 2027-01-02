// Cross-platform non-blocking socket and wakeable poll layer (Win32 Winsock / Linux eventfd / macOS pipe).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
// @jex-zls:end

pub const HttpSys = struct {
    const builtin = @import("builtin");
    const is_win = builtin.os.tag == .windows;
    const is_linux = builtin.os.tag == .linux;
    const is_darwin = builtin.os.tag.isDarwin();

    pub const Sock = if (is_win) usize else c_int;
    pub const invalid_sock: Sock = if (is_win) ~@as(usize, 0) else -1;
    const WinPollFd = extern struct { fd: usize, events: i16, revents: i16 };
    pub const PollFd = if (is_win) WinPollFd else Posix.c.struct_pollfd;
    pub const ev_in: i16 = if (is_win) 0x0300 else @intCast(Posix.c.POLLIN);
    pub const ev_out: i16 = if (is_win) 0x0010 else @intCast(Posix.c.POLLOUT);
    pub const ev_err_hup: i16 = if (is_win)
        0x0007
    else
        @intCast(Posix.c.POLLERR | Posix.c.POLLHUP | Posix.c.POLLNVAL);

    pub const IoStatus = enum { ok, would_block, err };
    pub const IoRet = struct { n: usize, status: IoStatus };

    const WinWs = if (is_win) struct {
        const SockAddrIn = extern struct { family: u16, port: u16, addr: [4]u8, zero: [8]u8 = @splat(0) };
        const SockAddrIn6 = extern struct {
            family: u16,
            port: u16,
            flowinfo: u32 = 0,
            addr: [16]u8,
            scope_id: u32 = 0,
        };
        const WsaBuf = extern struct { len: u32, buf: [*]const u8 };

        const Api = struct {
            WSAStartup: *const fn (u16, *anyopaque) callconv(.winapi) i32,
            WSACleanup: *const fn () callconv(.winapi) i32,
            WSAGetLastError: *const fn () callconv(.winapi) i32,
            socket: *const fn (i32, i32, i32) callconv(.winapi) usize,
            bind: *const fn (usize, *const anyopaque, i32) callconv(.winapi) i32,
            listen: *const fn (usize, i32) callconv(.winapi) i32,
            getsockname: *const fn (usize, *anyopaque, *i32) callconv(.winapi) i32,
            accept: *const fn (usize, ?*anyopaque, ?*i32) callconv(.winapi) usize,
            connect: *const fn (usize, *const anyopaque, i32) callconv(.winapi) i32,
            recv: *const fn (usize, [*]u8, i32, i32) callconv(.winapi) i32,
            send: *const fn (usize, [*]const u8, i32, i32) callconv(.winapi) i32,
            WSASend: *const fn (
                usize,
                [*]const WsaBuf,
                u32,
                *u32,
                u32,
                ?*anyopaque,
                ?*anyopaque,
            ) callconv(.winapi) i32,
            setsockopt: *const fn (usize, i32, i32, [*]const u8, i32) callconv(.winapi) i32,
            ioctlsocket: *const fn (usize, u32, *u32) callconv(.winapi) i32,
            shutdown: *const fn (usize, i32) callconv(.winapi) i32,
            closesocket: *const fn (usize) callconv(.winapi) i32,
            WSAPoll: *const fn ([*]PollFd, u32, i32) callconv(.winapi) i32,
        };
        extern "kernel32" fn LoadLibraryA([*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn FreeLibrary(*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*anyopaque;
        var lib: ?*anyopaque = null;
        var started: bool = false;
        var api: Api = undefined;

        fn init() bool {
            if (lib != null and started) return true;
            const h = LoadLibraryA("ws2_32.dll") orelse return false;
            inline for (@typeInfo(Api).@"struct".fields) |f| {
                const p = GetProcAddress(h, f.name ++ "\x00") orelse {
                    _ = FreeLibrary(h);
                    return false;
                };
                @field(api, f.name) = @ptrCast(@alignCast(p));
            }
            var buf: [512]u8 align(8) = undefined;
            if (api.WSAStartup(0x0202, &buf) != 0) {
                _ = FreeLibrary(h);
                return false;
            }
            lib, started = .{ h, true };
            return true;
        }

        fn deinit() void {
            if (started) _ = api.WSACleanup();
            if (lib) |h| _ = FreeLibrary(h);
            lib, started = .{ null, false };
        }
    } else struct {};
    const Posix = if (!is_win) struct {
        const c = @cImport({
            @cInclude("errno.h");
            @cInclude("fcntl.h");
            @cInclude("netdb.h");
            @cInclude("netinet/in.h");
            @cInclude("netinet/tcp.h");
            @cInclude("poll.h");
            @cInclude("sys/socket.h");
            @cInclude("sys/uio.h");
            @cInclude("unistd.h");
            if (is_linux) @cInclude("sys/eventfd.h");
        });

        const send_flags: c_int = if (is_linux) c.MSG_NOSIGNAL else 0;

        inline fn getErrno() c_int {
            if (comptime is_linux) return c.__errno_location().*;
            if (comptime is_darwin) return c.__error().*;
            return c.errno;
        }

        inline fn isWouldBlock(err: c_int) bool {
            return err == c.EAGAIN or err == c.EWOULDBLOCK;
        }

        inline fn setNonBlockAndCloexec(fd: c_int) void {
            const fl = c.fcntl(fd, c.F_GETFL, @as(c_int, 0));
            if (fl >= 0) _ = c.fcntl(fd, c.F_SETFL, fl | c.O_NONBLOCK);
            const fd_fl = c.fcntl(fd, c.F_GETFD, @as(c_int, 0));
            if (fd_fl >= 0) _ = c.fcntl(fd, c.F_SETFD, fd_fl | c.FD_CLOEXEC);
        }

        inline fn setNoSigpipe(fd: c_int) void {
            if (comptime is_darwin) {
                var one: c_int = 1;
                _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_NOSIGPIPE, &one, @sizeOf(c_int));
            }
        }
    } else struct {};

    var wake_rx: Sock = invalid_sock;
    var wake_tx: Sock = invalid_sock;
    var wake_init_state: std.atomic.Value(u8) = .init(0);
    var wake_pending: std.atomic.Value(bool) = .init(false);
    var poll_waiting: std.atomic.Value(bool) = .init(false);

    fn createWinWakeClient(port: u16) Sock {
        var sa: WinWs.SockAddrIn = .{
            .family = 2,
            .port = std.mem.nativeToBig(u16, port),
            .addr = .{ 127, 0, 0, 1 },
        };
        const tx = WinWs.api.socket(2, 1, 6);
        if (tx == invalid_sock) return invalid_sock;
        setNonBlockAndNoDelay(tx, true);
        const rc = WinWs.api.connect(tx, &sa, @sizeOf(WinWs.SockAddrIn));
        const ok = rc == 0 or WinWs.api.WSAGetLastError() == 10035;
        if (!ok) {
            nbClose(tx);
            return invalid_sock;
        }
        return tx;
    }

    pub fn ensureWakePair() void {
        if (wake_init_state.load(.acquire) != 0) return;
        if (wake_init_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) return;
        if (comptime is_win) {
            const ls = nbListen(.{ .ip4 = .loopback(0) }, false) catch {
                wake_init_state.store(3, .release);
                return;
            };
            defer nbClose(ls.sock);
            const tx = createWinWakeClient(ls.bound.ip4.port);
            if (tx == invalid_sock) {
                wake_init_state.store(3, .release);
                return;
            }
            var pfd = [_]PollFd{.{ .fd = ls.sock, .events = ev_in, .revents = 0 }};
            _ = nbPoll(&pfd, 20);
            const rx = nbAccept(ls.sock) orelse {
                nbClose(tx);
                wake_init_state.store(3, .release);
                return;
            };
            wake_rx, wake_tx = .{ rx, tx };
            wake_init_state.store(2, .release);
            return;
        }
        if (comptime is_linux) {
            const efd = Posix.c.eventfd(0, Posix.c.EFD_NONBLOCK | Posix.c.EFD_CLOEXEC);
            if (efd < 0) {
                wake_init_state.store(3, .release);
                return;
            }
            wake_rx, wake_tx = .{ efd, efd };
            wake_init_state.store(2, .release);
            return;
        }
        var fds: [2]c_int = .{ -1, -1 };
        if (Posix.c.pipe(&fds) != 0) {
            wake_init_state.store(3, .release);
            return;
        }
        Posix.setNonBlockAndCloexec(fds[0]);
        Posix.setNonBlockAndCloexec(fds[1]);
        wake_rx, wake_tx = .{ fds[0], fds[1] };
        wake_init_state.store(2, .release);
    }

    pub fn getWakeRx() Sock {
        if (wake_init_state.load(.acquire) == 2) return wake_rx;
        return invalid_sock;
    }

    pub fn beginPollWait() void {
        poll_waiting.store(true, .seq_cst);
    }

    pub fn endPollWait() void {
        poll_waiting.store(false, .seq_cst);
    }

    pub fn drainWake() void {
        if (wake_rx == invalid_sock) return;
        if (comptime is_win) {
            var buf: [64]u8 = undefined;
            while (true) {
                const r = nbRecv(wake_rx, &buf);
                if (r.status != .ok or r.n == 0) break;
            }
        } else if (comptime is_linux) {
            var val: u64 = 0;
            _ = Posix.c.read(wake_rx, &val, @sizeOf(u64));
        } else {
            var buf: [64]u8 = undefined;
            while (true) {
                const n = Posix.c.read(wake_rx, &buf, buf.len);
                if (n > 0) continue;
                if (n < 0 and Posix.getErrno() == Posix.c.EINTR) continue;
                break;
            }
        }
        wake_pending.store(false, .release);
    }

    pub fn wakePoll() void {
        if (!poll_waiting.load(.seq_cst) or wake_init_state.load(.acquire) != 2) return;
        if (wake_pending.swap(true, .acq_rel)) return;
        if (comptime is_win) {
            if (nbSend(wake_tx, &.{1}).status == .err) wake_pending.store(false, .release);
        } else if (comptime is_linux) {
            const one: u64 = 1;
            const n = Posix.c.write(wake_tx, &one, @sizeOf(u64));
            if (n < 0 and !Posix.isWouldBlock(Posix.getErrno())) wake_pending.store(false, .release);
        } else {
            const one: [1]u8 = .{1};
            const n = Posix.c.write(wake_tx, &one, 1);
            if (n < 0 and !Posix.isWouldBlock(Posix.getErrno())) wake_pending.store(false, .release);
        }
    }

    pub fn cleanup() void {
        poll_waiting.store(false, .seq_cst);
        wake_pending.store(false, .seq_cst);
        if (comptime is_linux) {
            if (wake_rx != invalid_sock) nbClose(wake_rx);
        } else {
            if (wake_rx != invalid_sock) nbClose(wake_rx);
            if (wake_tx != invalid_sock) nbClose(wake_tx);
        }
        wake_rx, wake_tx = .{ invalid_sock, invalid_sock };
        wake_init_state.store(0, .seq_cst);
        if (comptime is_win) WinWs.deinit();
    }

    pub fn setTcpNoDelay(sock: Sock) void {
        var one: c_int = 1;
        if (comptime is_win) {
            _ = WinWs.api.setsockopt(sock, 6, 1, std.mem.asBytes(&one), 4);
        } else {
            _ = Posix.c.setsockopt(sock, Posix.c.IPPROTO_TCP, Posix.c.TCP_NODELAY, &one, @sizeOf(c_int));
        }
    }

    pub fn setNonBlockAndNoDelay(sock: Sock, nodelay: bool) void {
        var one: c_int = 1;
        if (comptime is_win) {
            var bio: u32 = 1;
            _ = WinWs.api.ioctlsocket(sock, 0x8004667E, &bio);
            if (nodelay) _ = WinWs.api.setsockopt(sock, 6, 1, std.mem.asBytes(&one), 4);
        } else {
            Posix.setNonBlockAndCloexec(sock);
            Posix.setNoSigpipe(sock);
            if (nodelay) {
                _ = Posix.c.setsockopt(sock, Posix.c.IPPROTO_TCP, Posix.c.TCP_NODELAY, &one, @sizeOf(c_int));
            }
        }
    }
    pub const ListenRes = struct { sock: Sock, bound: std.Io.net.IpAddress };

    pub fn nbListen(addr: std.Io.net.IpAddress, reuse_port: bool) error{ AddressInUse, Failed }!ListenRes {
        var out = addr;
        const WinSa = extern union { in: WinWs.SockAddrIn, in6: WinWs.SockAddrIn6 };
        const PosixSa = extern union { in: Posix.c.struct_sockaddr_in, in6: Posix.c.struct_sockaddr_in6 };
        const Sa = if (is_win) WinSa else PosixSa;
        var sa: Sa = if (is_win)
            (if (addr == .ip4)
                .{ .in = .{
                    .family = 2,
                    .port = std.mem.nativeToBig(u16, addr.ip4.port),
                    .addr = addr.ip4.bytes,
                } }
            else
                .{ .in6 = .{
                    .family = 23,
                    .port = std.mem.nativeToBig(u16, addr.ip6.port),
                    .flowinfo = 0,
                    .addr = addr.ip6.bytes,
                    .scope_id = addr.ip6.interface.index,
                } })
        else
            (if (addr == .ip4)
                .{ .in = .{
                    .sin_family = Posix.c.AF_INET,
                    .sin_port = std.mem.nativeToBig(u16, addr.ip4.port),
                    .sin_addr = .{ .s_addr = @bitCast(addr.ip4.bytes) },
                    .sin_zero = @splat(0),
                } }
            else blk: {
                var in6 = std.mem.zeroes(Posix.c.struct_sockaddr_in6);
                in6.sin6_family = Posix.c.AF_INET6;
                in6.sin6_port = std.mem.nativeToBig(u16, addr.ip6.port);
                in6.sin6_addr = @bitCast(addr.ip6.bytes);
                in6.sin6_scope_id = addr.ip6.interface.index;
                break :blk .{ .in6 = in6 };
            });
        const sa_len: usize = if (addr == .ip4)
            @sizeOf(@TypeOf(sa.in))
        else
            @sizeOf(@TypeOf(sa.in6));
        if (comptime is_win) {
            if (!WinWs.init()) return error.Failed;
            const sock = WinWs.api.socket(if (addr == .ip4) 2 else 23, 1, 6);
            if (sock == invalid_sock) return error.Failed;
            errdefer _ = WinWs.api.closesocket(sock);
            setNonBlockAndNoDelay(sock, false);
            if (WinWs.api.bind(sock, &sa, @intCast(sa_len)) != 0) {
                if (WinWs.api.WSAGetLastError() == 10048) return error.AddressInUse;
                return error.Failed;
            }
            if (WinWs.api.listen(sock, 512) != 0) return error.Failed;
            var gl: i32 = @intCast(sa_len);
            if (WinWs.api.getsockname(sock, &sa, &gl) == 0) {
                if (addr == .ip4) {
                    out.ip4.port = std.mem.bigToNative(u16, sa.in.port);
                } else {
                    out.ip6.port = std.mem.bigToNative(u16, sa.in6.port);
                }
            }
            return .{ .sock = sock, .bound = out };
        }
        const sock_type: c_int = if (is_linux)
            Posix.c.SOCK_STREAM | Posix.c.SOCK_NONBLOCK | Posix.c.SOCK_CLOEXEC
        else
            Posix.c.SOCK_STREAM;
        const af = if (addr == .ip4) Posix.c.AF_INET else Posix.c.AF_INET6;
        const sock = Posix.c.socket(af, sock_type, Posix.c.IPPROTO_TCP);
        if (sock < 0) return error.Failed;
        errdefer _ = Posix.c.close(sock);
        var one: c_int = 1;
        _ = Posix.c.setsockopt(sock, Posix.c.SOL_SOCKET, Posix.c.SO_REUSEADDR, &one, @sizeOf(c_int));
        if (comptime @hasDecl(Posix.c, "SO_REUSEPORT")) {
            if (reuse_port) {
                const c_sz = @sizeOf(c_int);
                _ = Posix.c.setsockopt(sock, Posix.c.SOL_SOCKET, Posix.c.SO_REUSEPORT, &one, c_sz);
            }
        }
        setNonBlockAndNoDelay(sock, false);
        if (Posix.c.bind(sock, @ptrCast(&sa), @intCast(sa_len)) != 0) {
            if (Posix.getErrno() == Posix.c.EADDRINUSE) return error.AddressInUse;
            return error.Failed;
        }
        if (Posix.c.listen(sock, 512) != 0) return error.Failed;
        var gl: Posix.c.socklen_t = @intCast(sa_len);
        if (Posix.c.getsockname(sock, @ptrCast(&sa), &gl) == 0) {
            if (addr == .ip4) out.ip4.port = std.mem.bigToNative(u16, sa.in.sin_port);
            if (addr != .ip4) out.ip6.port = std.mem.bigToNative(u16, sa.in6.sin6_port);
        }
        return .{ .sock = sock, .bound = out };
    }

    pub fn nbAccept(srv_sock: Sock) ?Sock {
        if (comptime is_win) {
            const s = WinWs.api.accept(srv_sock, null, null);
            if (s == invalid_sock) return null;
            setNonBlockAndNoDelay(s, true);
            return s;
        }
        const s = if (comptime is_linux)
            Posix.c.accept4(srv_sock, null, null, Posix.c.SOCK_NONBLOCK | Posix.c.SOCK_CLOEXEC)
        else
            Posix.c.accept(srv_sock, null, null);
        if (s < 0) return null;
        setNonBlockAndNoDelay(s, true);
        return s;
    }

    pub fn nbRecv(sock: Sock, buf: []u8) IoRet {
        if (comptime is_win) {
            const n = WinWs.api.recv(sock, buf.ptr, @intCast(@min(buf.len, std.math.maxInt(i32))), 0);
            if (n > 0) return .{ .n = @intCast(n), .status = .ok };
            const is_wb = n < 0 and WinWs.api.WSAGetLastError() == 10035;
            return .{ .n = 0, .status = if (is_wb) .would_block else .err };
        }
        while (true) {
            const n = Posix.c.recv(sock, buf.ptr, buf.len, 0);
            if (n > 0) return .{ .n = @intCast(n), .status = .ok };
            if (n == 0) return .{ .n = 0, .status = .err };
            const err = Posix.getErrno();
            if (err == Posix.c.EINTR) continue;
            const st: IoStatus = if (Posix.isWouldBlock(err)) .would_block else .err;
            return .{ .n = 0, .status = st };
        }
    }

    pub fn nbSend(sock: Sock, buf: []const u8) IoRet {
        if (buf.len == 0) return .{ .n = 0, .status = .ok };
        if (comptime is_win) {
            const n = WinWs.api.send(sock, buf.ptr, @intCast(@min(buf.len, std.math.maxInt(i32))), 0);
            if (n >= 0) return .{ .n = @intCast(n), .status = .ok };
            const is_wb = WinWs.api.WSAGetLastError() == 10035;
            return .{ .n = 0, .status = if (is_wb) .would_block else .err };
        }
        while (true) {
            const n = Posix.c.send(sock, buf.ptr, buf.len, Posix.send_flags);
            if (n >= 0) return .{ .n = @intCast(n), .status = .ok };
            const err = Posix.getErrno();
            if (err == Posix.c.EINTR) continue;
            const st: IoStatus = if (Posix.isWouldBlock(err)) .would_block else .err;
            return .{ .n = 0, .status = st };
        }
    }

    pub fn nbSend2(sock: Sock, a: []const u8, b: []const u8) IoRet {
        if (a.len == 0) return nbSend(sock, b);
        if (b.len == 0) return nbSend(sock, a);
        if (comptime is_win) {
            var bufs: [2]WinWs.WsaBuf = .{
                .{ .len = @intCast(@min(a.len, std.math.maxInt(u32))), .buf = a.ptr },
                .{ .len = @intCast(@min(b.len, std.math.maxInt(u32))), .buf = b.ptr },
            };
            var sent: u32 = 0;
            if (WinWs.api.WSASend(sock, &bufs, 2, &sent, 0, null, null) == 0) {
                return .{ .n = sent, .status = .ok };
            }
            const is_wb = WinWs.api.WSAGetLastError() == 10035;
            return .{ .n = 0, .status = if (is_wb) .would_block else .err };
        }
        var iov: [2]Posix.c.struct_iovec = .{
            .{ .iov_base = @constCast(a.ptr), .iov_len = a.len },
            .{ .iov_base = @constCast(b.ptr), .iov_len = b.len },
        };
        var msg = std.mem.zeroes(Posix.c.struct_msghdr);
        msg.msg_iov = &iov;
        msg.msg_iovlen = 2;
        while (true) {
            const n = Posix.c.sendmsg(sock, &msg, Posix.send_flags);
            if (n >= 0) return .{ .n = @intCast(n), .status = .ok };
            const err = Posix.getErrno();
            if (err == Posix.c.EINTR) continue;
            const st: IoStatus = if (Posix.isWouldBlock(err)) .would_block else .err;
            return .{ .n = 0, .status = st };
        }
    }

    pub fn nbShutdownBoth(sock: Sock) void {
        if (sock == invalid_sock) return;
        if (comptime is_win) {
            _ = WinWs.api.shutdown(sock, 1);
        } else {
            _ = Posix.c.shutdown(sock, Posix.c.SHUT_WR);
        }
    }

    pub fn nbClose(sock: Sock) void {
        if (sock == invalid_sock) return;
        if (comptime is_win) {
            _ = WinWs.api.closesocket(sock);
        } else {
            _ = Posix.c.close(sock);
        }
    }

    pub fn nbPoll(fds: []PollFd, timeout_ms: i32) i32 {
        if (fds.len == 0) return 0;
        if (comptime is_win) {
            return WinWs.api.WSAPoll(fds.ptr, @intCast(fds.len), timeout_ms);
        }
        const rc = Posix.c.poll(fds.ptr, @intCast(fds.len), timeout_ms);
        if (rc < 0) return 0;
        return @intCast(rc);
    }
};
