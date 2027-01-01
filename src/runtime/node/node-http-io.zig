// Native node:http non-blocking socket IO and Conn core (HttpNbIo).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const EventLoop = _zls.EventLoop;
const HttpNbIoProto = _zls.HttpNbIoProto;
const HttpServer = _zls.HttpServer;
const HttpSwar = _zls.HttpSwar;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const HttpHdrSpan = struct { name_off: u32, name_len: u32, val_off: u32, val_len: u32 };
pub const HttpNbConn = HttpNbIo.Conn;

pub const HttpNbIo = struct {
    const is_win = @import("builtin").os.tag == .windows;
    const Sock = if (is_win) usize else std.posix.fd_t;
    const invalid_sock: Sock = if (is_win) ~@as(usize, 0) else -1;
    const max_header_bytes: usize = 64 * 1024;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const init_read_cap: usize = 16 * 1024;
    const max_idle_out_cap: usize = 64 * 1024;
    const max_accept_batch: usize = 64;
    const max_pipeline_batch: usize = 32;
    const PollFd = if (is_win) extern struct { fd: usize, events: i16, revents: i16 } else std.posix.pollfd;
    const ev_in: i16 = if (is_win) 0x0300 else std.posix.POLL.IN;
    const ev_out: i16 = if (is_win) 0x0010 else std.posix.POLL.OUT;
    const ev_err_hup: i16 = if (is_win) 0x0007 else (std.posix.POLL.ERR | std.posix.POLL.HUP | std.posix.POLL.NVAL);

    const IoRet = struct { n: usize, status: enum { ok, would_block, err } };

    const WinWs = if (is_win) struct {
        const SockAddrIn = extern struct { family: u16, port: u16, addr: [4]u8, zero: [8]u8 = @splat(0) };

        const SockAddrIn6 = extern struct { family: u16, port: u16, flowinfo: u32 = 0, addr: [16]u8, scope_id: u32 = 0 };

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
            WSASend: *const fn (usize, [*]const WsaBuf, u32, *u32, u32, ?*anyopaque, ?*anyopaque) callconv(.winapi) i32,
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

    var wake_rx: Sock = invalid_sock;
    var wake_tx: Sock = invalid_sock;
    var wake_init_state: std.atomic.Value(u8) = .init(0);
    var wake_pending: std.atomic.Value(bool) = .init(false);
    var poll_waiting: std.atomic.Value(bool) = .init(false);

    fn createWakeClient(port: u16) Sock {
        const Sa = if (is_win) WinWs.SockAddrIn else std.posix.sockaddr.in;
        var sa: Sa = .{ .family = if (is_win) 2 else std.posix.AF.INET, .port = std.mem.nativeToBig(u16, port), .addr = if (is_win) .{ 127, 0, 0, 1 } else @bitCast([4]u8{ 127, 0, 0, 1 }) };
        const tx = if (is_win) WinWs.api.socket(2, 1, 6) else std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, std.posix.IPPROTO.TCP) catch return invalid_sock;
        if (tx == invalid_sock) return invalid_sock;
        setNonBlockAndNoDelay(tx, true);
        const ok = if (is_win) (WinWs.api.connect(tx, &sa, @sizeOf(Sa)) == 0 or WinWs.api.WSAGetLastError() == 10035) else blk: {
            std.posix.connect(tx, @ptrCast(&sa), @sizeOf(Sa)) catch |e| break :blk (e == error.WouldBlock or e == error.ConnectionPending);
            break :blk true;
        };
        if (!ok) {
            nbClose(tx);
            return invalid_sock;
        }
        return tx;
    }

    fn ensureWakePair() void {
        if (wake_init_state.load(.acquire) != 0 or wake_init_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) return;
        const ls = nbListen(.{ .ip4 = .loopback(0) }) catch {
            wake_init_state.store(3, .release);
            return;
        };
        defer nbClose(ls.sock);
        const tx = createWakeClient(ls.bound.ip4.port);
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
    }

    fn getWakeRx() Sock {
        return if (wake_init_state.load(.acquire) == 2) wake_rx else invalid_sock;
    }
    fn beginPollWait() void {
        poll_waiting.store(true, .seq_cst);
    }
    fn endPollWait() void {
        poll_waiting.store(false, .seq_cst);
    }

    fn drainWake() void {
        if (wake_rx == invalid_sock) return;
        var buf: [64]u8 = undefined;
        while (true) {
            const r = nbRecv(wake_rx, &buf);
            if (r.status != .ok or r.n == 0) break;
        }
        wake_pending.store(false, .release);
    }

    fn wakePoll() void {
        if (!poll_waiting.load(.seq_cst) or wake_init_state.load(.acquire) != 2 or wake_pending.swap(true, .acq_rel)) return;
        if (nbSend(wake_tx, &.{1}).status == .err) wake_pending.store(false, .release);
    }

    fn cleanup() void {
        poll_waiting.store(false, .seq_cst);
        wake_pending.store(false, .seq_cst);
        if (wake_rx != invalid_sock) nbClose(wake_rx);
        if (wake_tx != invalid_sock) nbClose(wake_tx);
        wake_rx, wake_tx = .{ invalid_sock, invalid_sock };
        wake_init_state.store(0, .seq_cst);
        if (comptime is_win) WinWs.deinit();
    }

    fn setNonBlockAndNoDelay(sock: Sock, nodelay: bool) void {
        var one: u32 = 1;
        if (comptime is_win) {
            _ = WinWs.api.ioctlsocket(sock, 0x8004667E, &one);
            if (nodelay) _ = WinWs.api.setsockopt(sock, 6, 1, std.mem.asBytes(&one), 4);
        } else {
            if (nodelay) {
                std.posix.setsockopt(sock, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&one)) catch {};
            }
            const fl = std.posix.fcntl(sock, std.posix.F.GETFL, 0) catch return;
            _ = std.posix.fcntl(sock, std.posix.F.SETFL, fl | (@as(usize, 1) << @bitOffsetOf(std.posix.O, "NONBLOCK"))) catch {};
        }
    }

    fn nbListen(addr: std.Io.net.IpAddress) error{ AddressInUse, Failed }!struct { sock: Sock, bound: std.Io.net.IpAddress } {
        var out = addr;
        const Sa = if (is_win) extern union { in: WinWs.SockAddrIn, in6: WinWs.SockAddrIn6 } else extern union { in: std.posix.sockaddr.in, in6: std.posix.sockaddr.in6 };
        var sa: Sa = if (addr == .ip4) .{ .in = .{ .family = 2, .port = std.mem.nativeToBig(u16, addr.ip4.port), .addr = if (is_win) addr.ip4.bytes else @bitCast(addr.ip4.bytes) } } else .{ .in6 = .{ .family = if (is_win) 23 else std.posix.AF.INET6, .port = std.mem.nativeToBig(u16, addr.ip6.port), .flowinfo = 0, .addr = addr.ip6.bytes, .scope_id = addr.ip6.interface.index } };
        const sa_len: usize = if (addr == .ip4) @sizeOf(@TypeOf(sa.in)) else @sizeOf(@TypeOf(sa.in6));
        if (comptime is_win) {
            if (!WinWs.init()) return error.Failed;
            const sock = WinWs.api.socket(if (addr == .ip4) 2 else 23, 1, 6);
            if (sock == invalid_sock) return error.Failed;
            errdefer _ = WinWs.api.closesocket(sock);
            setNonBlockAndNoDelay(sock, false);
            if (WinWs.api.bind(sock, &sa, @intCast(sa_len)) != 0) return if (WinWs.api.WSAGetLastError() == 10048) error.AddressInUse else error.Failed;
            if (WinWs.api.listen(sock, 512) != 0) return error.Failed;
            var gl: i32 = @intCast(sa_len);
            if (WinWs.api.getsockname(sock, &sa, &gl) == 0) {
                if (addr == .ip4) out.ip4.port = std.mem.bigToNative(u16, sa.in.port) else out.ip6.port = std.mem.bigToNative(u16, sa.in6.port);
            }
            return .{ .sock = sock, .bound = out };
        }
        const sock = std.posix.socket(if (addr == .ip4) std.posix.AF.INET else std.posix.AF.INET6, std.posix.SOCK.STREAM, std.posix.IPPROTO.TCP) catch return error.Failed;

        errdefer std.posix.close(sock);
        var one: u32 = 1;
        std.posix.setsockopt(sock, std.posix.SOL.SOCKET, std.posix.SO.REUSEADDR, std.mem.asBytes(&one)) catch {};
        setNonBlockAndNoDelay(sock, false);
        std.posix.bind(sock, @ptrCast(&sa), @intCast(sa_len)) catch |e| return if (e == error.AddressInUse) error.AddressInUse else error.Failed;
        std.posix.listen(sock, 512) catch return error.Failed;
        var gl: std.posix.socklen_t = @intCast(sa_len);
        std.posix.getsockname(sock, @ptrCast(&sa), &gl) catch {};

        if (addr == .ip4) out.ip4.port = std.mem.bigToNative(u16, sa.in.port) else out.ip6.port = std.mem.bigToNative(u16, sa.in6.port);
        return .{ .sock = sock, .bound = out };
    }

    fn nbAccept(srv_sock: Sock) ?Sock {
        const s = if (comptime is_win) WinWs.api.accept(srv_sock, null, null) else (std.posix.accept(srv_sock, null, null, 0) catch return null);
        if (comptime is_win) {
            if (s == invalid_sock) {
                return null;
            }
        }
        setNonBlockAndNoDelay(s, true);
        return s;
    }

    fn nbRecv(sock: Sock, buf: []u8) IoRet {
        if (comptime is_win) {
            const n = WinWs.api.recv(sock, buf.ptr, @intCast(@min(buf.len, std.math.maxInt(i32))), 0);
            if (n > 0) return .{ .n = @intCast(n), .status = .ok };
            return .{ .n = 0, .status = if (n < 0 and WinWs.api.WSAGetLastError() == 10035) .would_block else .err };
        }
        const n = std.posix.recv(sock, buf, 0) catch |e| return .{ .n = 0, .status = if (e == error.WouldBlock) .would_block else .err };
        return if (n == 0) .{ .n = 0, .status = .err } else .{ .n = n, .status = .ok };
    }

    fn nbSend(sock: Sock, buf: []const u8) IoRet {
        if (buf.len == 0) return .{ .n = 0, .status = .ok };
        if (comptime is_win) {
            const n = WinWs.api.send(sock, buf.ptr, @intCast(@min(buf.len, std.math.maxInt(i32))), 0);
            if (n >= 0) return .{ .n = @intCast(n), .status = .ok };
            return .{ .n = 0, .status = if (WinWs.api.WSAGetLastError() == 10035) .would_block else .err };
        }
        const n = std.posix.send(sock, buf, 0) catch |e| return .{ .n = 0, .status = if (e == error.WouldBlock) .would_block else .err };
        return .{ .n = n, .status = .ok };
    }

    fn nbSend2(sock: Sock, a: []const u8, b: []const u8) IoRet {
        if (a.len == 0) return nbSend(sock, b);
        if (b.len == 0) return nbSend(sock, a);
        if (comptime is_win) {
            var bufs: [2]WinWs.WsaBuf = .{ .{ .len = @intCast(@min(a.len, std.math.maxInt(u32))), .buf = a.ptr }, .{ .len = @intCast(@min(b.len, std.math.maxInt(u32))), .buf = b.ptr } };
            var sent: u32 = 0;
            if (WinWs.api.WSASend(sock, &bufs, 2, &sent, 0, null, null) == 0) {
                return .{ .n = sent, .status = .ok };
            }
            return .{ .n = 0, .status = if (WinWs.api.WSAGetLastError() == 10035) .would_block else .err };
        }
        var iov: [2]std.posix.iovec_const = .{ .{ .base = a.ptr, .len = a.len }, .{ .base = b.ptr, .len = b.len } };
        const n = std.posix.writev(sock, &iov) catch |e| return .{ .n = 0, .status = if (e == error.WouldBlock) .would_block else .err };
        return .{ .n = n, .status = .ok };
    }

    fn nbShutdownBoth(sock: Sock) void {
        if (sock != invalid_sock)
            if (comptime is_win) {
                _ = WinWs.api.shutdown(sock, 1);
            } else std.posix.shutdown(sock, .send) catch {};
    }

    fn nbClose(sock: Sock) void {
        if (sock != invalid_sock)
            if (comptime is_win) {
                _ = WinWs.api.closesocket(sock);
            } else std.posix.close(sock);
    }

    fn nbPoll(fds: []PollFd, timeout_ms: i32) i32 {
        if (fds.len == 0) return 0;
        return if (comptime is_win) WinWs.api.WSAPoll(fds.ptr, @intCast(fds.len), timeout_ms) else @intCast(std.posix.poll(fds, timeout_ms) catch 0);
    }

    fn hasConnToken(value: []const u8, comptime token: []const u8) bool {
        if (HttpSwar.eqlLower(value, token)) return true;
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| if (HttpSwar.eqlLower(std.mem.trim(u8, part, " \t"), token)) return true;
        return false;
    }

    fn writeDec(buf: *[24]u8, val: usize) []const u8 {
        var v, var i: usize = .{ val, buf.len };
        if (v == 0) {
            buf[i - 1] = '0';
            return buf[i - 1 ..];
        }
        while (v > 0) : (v /= 10) {
            i -= 1;
            buf[i] = '0' + @as(u8, @intCast(v % 10));
        }
        return buf[i..];
    }

    fn writeHex(buf: *[20]u8, val: usize) []const u8 {
        var v, var i: usize = .{ val, buf.len };
        if (v == 0) {
            buf[i - 1] = '0';
            return buf[i - 1 ..];
        }
        while (v > 0) : (v >>= 4) {
            i -= 1;
            buf[i] = "0123456789abcdef"[v & 0xf];
        }
        return buf[i..];
    }

    fn appendBuf(list: *std.ArrayList(u8), stack: []u8, stack_len: *usize, heap: *bool, data: []const u8) void {
        if (!heap.*) {
            if (stack_len.* + data.len <= stack.len) {
                @memcpy(stack[stack_len.*..][0..data.len], data);
                stack_len.* += data.len;
                return;
            }
            list.appendSlice(allocator, stack[0..stack_len.*]) catch @panic("out of memory");
            heap.* = true;
        }
        list.appendSlice(allocator, data) catch @panic("out of memory");
    }

    const Conn = struct {
        const State = enum { read_head, read_fixed_body, read_chunked_body, awaiting_res, closing };
        srv: *HttpServer,
        sock: Sock = invalid_sock,
        refs: u32 = 1,
        state: State = .read_head,
        closed: bool = false,
        close_after_drain: bool = false,
        sent_fin: bool = false,
        fin_ns: i96 = 0,
        in_dispatch: bool = false,
        client_keep_alive: bool = true,
        pending_keep_alive: bool = true,
        req_is_http11: bool = true,
        req_is_head: bool = false,
        cur_no_body: bool = false,
        is_http10: bool = false,
        read_buf: std.ArrayList(u8) = .empty,
        read_pos: usize = 0,
        read_len: usize = 0,
        pending_head: std.ArrayList(u8) = .empty,
        hdr_spans: std.ArrayList(HttpHdrSpan) = .empty,
        method_len: u32 = 0,
        url_off: u32 = 0,
        url_len: u32 = 0,
        body_need: usize = 0,
        body_buf: std.ArrayList(u8) = .empty,
        chunk_state: u8 = 0,
        chunk_rem: usize = 0,
        out_buf: std.ArrayList(u8) = .empty,
        out_pos: usize = 0,

        fn retain(self: *Conn) void {
            self.refs += 1;
        }

        fn release(self: *Conn) void {
            self.refs -= 1;
            if (self.refs != 0) return;
            inline for (.{ &self.read_buf, &self.pending_head, &self.body_buf, &self.out_buf }) |l| l.deinit(allocator);
            self.hdr_spans.deinit(allocator);
            allocator.destroy(self);
        }

        fn outLen(self: *const Conn) usize {
            return self.out_buf.items.len - self.out_pos;
        }

        fn isIdle(self: *const Conn) bool {
            return self.outLen() == 0 and (self.sent_fin or (self.state == .read_head and self.read_pos == self.read_len));
        }

        fn drainAndClose(self: *Conn) void {
            var dbuf: [512]u8 = undefined;
            if (self.sock != invalid_sock) while (nbRecv(self.sock, &dbuf).n > 0) {};
            self.closeSocket();
        }

        fn closeSocket(self: *Conn) void {
            if (self.closed) return;
            self.closed, self.state = .{ true, .closing };
            if (self.sock != invalid_sock) {
                nbShutdownBoth(self.sock);
                nbClose(self.sock);
                self.sock = invalid_sock;
            }
            if (std.mem.indexOfScalar(*Conn, self.srv.conns.items, self)) |i| {
                _ = self.srv.conns.swapRemove(i);
            }
            self.release();
        }

        fn finishGracefulClose(self: *Conn) void {
            if (self.closed) return;
            if (!self.sent_fin and self.sock != invalid_sock) {
                self.sent_fin, self.state, self.fin_ns = .{ true, .closing, EventLoop.monotonicNs() };
                nbShutdownBoth(self.sock);
                if (!self.srv.stopping) return;
            }
            self.drainAndClose();
        }

        fn abortResponse(self: *Conn) void {
            self.closeSocket();
        }

        fn enqueueOut(self: *Conn, data: []const u8) void {
            if (data.len == 0 or self.closed) return;
            if (self.outLen() == 0) {
                const r = nbSend(self.sock, data);
                if (r.status == .err) return self.closeSocket();
                if (r.n >= data.len) return;
                self.out_buf.appendSlice(allocator, data[r.n..]) catch @panic("out of memory");
            } else self.out_buf.appendSlice(allocator, data) catch @panic("out of memory");
        }

        fn sendPair(self: *Conn, a: []const u8, b: []const u8) void {
            if (self.closed) return;
            if (self.outLen() > 0) {
                self.out_buf.appendSlice(allocator, a) catch @panic("out of memory");
                self.out_buf.appendSlice(allocator, b) catch @panic("out of memory");
                return;
            }
            if (a.len + b.len <= 16384) {
                var stack: [16384]u8 = undefined;
                @memcpy(stack[0..a.len], a);
                @memcpy(stack[a.len..][0..b.len], b);
                return self.enqueueOut(stack[0 .. a.len + b.len]);
            }
            const r = nbSend2(self.sock, a, b);
            if (r.status == .err) return self.closeSocket();
            if (r.n >= a.len + b.len) return;
            if (r.n < a.len) {
                self.out_buf.appendSlice(allocator, a[r.n..]) catch @panic("out of memory");
                self.out_buf.appendSlice(allocator, b) catch @panic("out of memory");
            } else self.out_buf.appendSlice(allocator, b[r.n - a.len ..]) catch @panic("out of memory");
        }

        fn sendChunked(self: *Conn, data: []const u8, final: bool) void {
            if (data.len > 0) {
                var hbuf: [20]u8 = undefined;
                self.enqueueOut(writeHex(&hbuf, data.len));
                self.enqueueOut("\r\n");
                self.enqueueOut(data);
                self.enqueueOut("\r\n");
            }
            if (final) self.enqueueOut("0\r\n\r\n");
        }

        fn flushOut(self: *Conn) void {
            while (!self.closed and self.outLen() > 0) {
                const r = nbSend(self.sock, self.out_buf.items[self.out_pos..]);
                if (r.status == .would_block) return;
                if (r.status == .err or r.n == 0) return self.closeSocket();
                self.out_pos += r.n;
            }
            if (self.closed) return;
            self.out_pos = 0;
            if (self.out_buf.capacity > max_idle_out_cap) {
                self.out_buf.deinit(allocator);
                self.out_buf = .empty;
            } else self.out_buf.clearRetainingCapacity();
            if (self.close_after_drain) self.finishGracefulClose();
        }

        fn onResponseComplete(self: *Conn, keep_alive: bool) void {
            if (self.closed) return;
            if (!keep_alive or self.srv.stopping) {
                if (self.outLen() > 0) {
                    self.close_after_drain, self.state = .{ true, .closing };
                } else self.finishGracefulClose();
                return;
            }
            self.state = .read_head;
            if (!self.in_dispatch and self.read_pos < self.read_len) {
                self.srv.has_ready_pipeline = true;
            }
        }

        const writeHeadAndChunk = HttpNbIoProto.writeHeadAndChunk;
        const writeMoreChunk = HttpNbIoProto.writeMoreChunk;
        const parseAndAdvanceHead = HttpNbIoProto.parseAndAdvanceHead;
        const stepFixedBody = HttpNbIoProto.stepFixedBody;
        const stepChunkedBody = HttpNbIoProto.stepChunkedBody;
        const pumpRead = HttpNbIoProto.pumpRead;
    };
};
