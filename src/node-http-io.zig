// Non-blocking OS socket layer (Windows ws2_32.dll / POSIX) and HTTP/1.1 connection state machine.
const HttpHdrSpan = struct { name_off: u32, name_len: u32, val_off: u32, val_len: u32 };
const HttpNbConn = HttpNbIo.Conn;

const HttpNbIo = struct {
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
    fn cleanup() void {
        if (comptime is_win) WinWs.deinit();
    }
    fn setNonBlockAndNoDelay(sock: Sock, nodelay: bool) void {
        var one: u32 = 1;
        if (comptime is_win) {
            _ = WinWs.api.ioctlsocket(sock, 0x8004667E, &one);
            if (nodelay) _ = WinWs.api.setsockopt(sock, 6, 1, std.mem.asBytes(&one), 4);
        } else {
            if (nodelay) std.posix.setsockopt(sock, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&one)) catch {};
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
        if (comptime is_win) if (s == invalid_sock) return null;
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
            if (WinWs.api.WSASend(sock, &bufs, 2, &sent, 0, null, null) == 0) return .{ .n = sent, .status = .ok };
            return .{ .n = 0, .status = if (WinWs.api.WSAGetLastError() == 10035) .would_block else .err };
        }
        var iov: [2]std.posix.iovec_const = .{ .{ .base = a.ptr, .len = a.len }, .{ .base = b.ptr, .len = b.len } };
        const n = std.posix.writev(sock, &iov) catch |e| return .{ .n = 0, .status = if (e == error.WouldBlock) .would_block else .err };
        return .{ .n = n, .status = .ok };
    }
    fn nbShutdownBoth(sock: Sock) void {
        if (sock != invalid_sock) if (comptime is_win) {
            _ = WinWs.api.shutdown(sock, 1);
        } else std.posix.shutdown(sock, .send) catch {};
    }
    fn nbClose(sock: Sock) void {
        if (sock != invalid_sock) if (comptime is_win) {
            _ = WinWs.api.closesocket(sock);
        } else std.posix.close(sock);
    }
    fn nbPoll(fds: []PollFd, timeout_ms: i32) i32 {
        if (fds.len == 0) return 0;
        return if (comptime is_win) WinWs.api.WSAPoll(fds.ptr, @intCast(fds.len), timeout_ms) else @intCast(std.posix.poll(fds, timeout_ms) catch 0);
    }
    fn hasConnToken(value: []const u8, token: []const u8) bool {
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " \t"), token)) return true;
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
            if (std.mem.indexOfScalar(*Conn, self.srv.conns.items, self)) |i| _ = self.srv.conns.swapRemove(i);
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
            if (!self.in_dispatch and self.read_pos < self.read_len) self.srv.has_ready_pipeline = true;
        }
        fn writeHeadAndChunk(self: *Conn, status_code: u16, status_msg: []const u8, headers: []const HttpHeaderPair, first_chunk: []const u8, is_end: bool) bool {
            if (self.closed) return false;
            var has_cl, var has_te, var has_te_chunked, var has_conn, var resp_close = .{ false, false, false, false, false };
            for (headers) |h| {
                if (std.ascii.eqlIgnoreCase(h.name, "content-length")) has_cl = true else if (std.ascii.eqlIgnoreCase(h.name, "transfer-encoding")) {
                    has_te = true;
                    has_te_chunked = has_te_chunked or hasConnToken(h.value, "chunked");
                } else if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
                    has_conn = true;
                    resp_close = resp_close or hasConnToken(h.value, "close");
                }
            }
            const no_body = (status_code >= 100 and status_code < 200) or status_code == 204 or status_code == 304;
            const keep_alive = self.client_keep_alive and !self.srv.stopping and !resp_close and (is_end or self.req_is_http11 or has_cl);
            var hstack: [4096]u8 = undefined;
            var hlen: usize, var use_heap = .{ 0, false };
            var hheap: std.ArrayList(u8) = .empty;
            defer if (use_heap) hheap.deinit(allocator);
            const fast_line: ?[]const u8 = if (status_msg.len > 0) null else switch (status_code) {
                200 => "HTTP/1.1 200 OK\r\n",
                201 => "HTTP/1.1 201 Created\r\n",
                204 => "HTTP/1.1 204 No Content\r\n",
                304 => "HTTP/1.1 304 Not Modified\r\n",
                400 => "HTTP/1.1 400 Bad Request\r\n",
                404 => "HTTP/1.1 404 Not Found\r\n",
                500 => "HTTP/1.1 500 Internal Server Error\r\n",
                else => null,
            };
            if (fast_line) |l| appendBuf(&hheap, &hstack, &hlen, &use_heap, l) else {
                var cbuf: [24]u8 = undefined;
                inline for (.{ "HTTP/1.1 ", writeDec(&cbuf, status_code), " ", if (status_msg.len > 0) status_msg else NodeHttpServer.statusPhrase(status_code), "\r\n" }) |s| appendBuf(&hheap, &hstack, &hlen, &use_heap, s);
            }
            for (headers) |h| inline for (.{ h.name, ": ", h.value, "\r\n" }) |s| appendBuf(&hheap, &hstack, &hlen, &use_heap, s);
            if (is_end) {
                if (!has_cl and !has_te and !no_body) {
                    var lbuf: [24]u8 = undefined;
                    inline for (.{ "Content-Length: ", writeDec(&lbuf, first_chunk.len), "\r\n" }) |s| appendBuf(&hheap, &hstack, &hlen, &use_heap, s);
                }
                if (!has_conn) appendBuf(&hheap, &hstack, &hlen, &use_heap, if (keep_alive) "Connection: keep-alive\r\n" else "Connection: close\r\n");
                appendBuf(&hheap, &hstack, &hlen, &use_heap, "\r\n");
                const hdr = if (use_heap) hheap.items else hstack[0..hlen];
                if (!self.req_is_head and !no_body) {
                    if (has_te_chunked) {
                        self.enqueueOut(hdr);
                        self.sendChunked(first_chunk, true);
                    } else self.sendPair(hdr, first_chunk);
                } else self.enqueueOut(hdr);
                self.onResponseComplete(keep_alive);
                return false;
            }
            const use_chunked = !no_body and !has_cl and (has_te_chunked or self.req_is_http11);
            if (!has_cl and !has_te and !no_body and self.req_is_http11) appendBuf(&hheap, &hstack, &hlen, &use_heap, "Transfer-Encoding: chunked\r\n");
            if (!has_conn) appendBuf(&hheap, &hstack, &hlen, &use_heap, if (keep_alive) "Connection: keep-alive\r\n" else "Connection: close\r\n");
            appendBuf(&hheap, &hstack, &hlen, &use_heap, "\r\n");
            self.cur_no_body, self.pending_keep_alive = .{ no_body, keep_alive };
            const hdr = if (use_heap) hheap.items else hstack[0..hlen];
            if (!self.req_is_head and !no_body and first_chunk.len > 0) {
                if (use_chunked) {
                    self.enqueueOut(hdr);
                    self.sendChunked(first_chunk, false);
                } else self.sendPair(hdr, first_chunk);
            } else self.enqueueOut(hdr);
            return use_chunked;
        }
        fn writeMoreChunk(self: *Conn, chunk: []const u8, is_end: bool, stream_chunked: bool) void {
            if (self.closed) return;
            if (!self.req_is_head and !self.cur_no_body) {
                if (stream_chunked) self.sendChunked(chunk, is_end) else if (chunk.len > 0) self.enqueueOut(chunk);
            }
            if (is_end) self.onResponseComplete(self.pending_keep_alive);
        }
        fn parseAndAdvanceHead(self: *Conn) bool {
            const avail = self.read_buf.items[self.read_pos..self.read_len];
            const end_idx = std.mem.indexOf(u8, avail, "\r\n\r\n") orelse {
                if (avail.len > max_header_bytes) self.closeSocket();
                return false;
            };
            const raw_head = avail[0..end_idx];
            const head_end_pos = self.read_pos + end_idx + 4;
            const rl_end = std.mem.indexOf(u8, raw_head, "\r\n") orelse raw_head.len;
            const req_line = raw_head[0..rl_end];
            const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse {
                self.closeSocket();
                return false;
            };
            const rest1 = req_line[sp1 + 1 ..];
            const sp2 = std.mem.indexOfScalar(u8, rest1, ' ') orelse {
                self.closeSocket();
                return false;
            };
            const method = req_line[0..sp1];
            const url_off: u32, const url_len: u32 = .{ @intCast(sp1 + 1), @intCast(sp2) };
            const is_http10 = std.mem.eql(u8, std.mem.trim(u8, rest1[sp2 + 1 ..], " \t"), "HTTP/1.0");
            self.is_http10, self.req_is_http11, self.req_is_head = .{ is_http10, !is_http10, std.mem.eql(u8, method, "HEAD") };
            self.hdr_spans.clearRetainingCapacity();
            var saw_close, var saw_keep, var is_chunked, var expect_100 = .{ false, false, false, false };
            var content_length: usize = 0;
            var cur: usize = if (rl_end < raw_head.len) rl_end + 2 else raw_head.len;
            while (cur < raw_head.len) {
                const l_rel = std.mem.indexOf(u8, raw_head[cur..], "\r\n") orelse (raw_head.len - cur);
                const line = raw_head[cur .. cur + l_rel];
                if (std.mem.indexOfScalar(u8, line, ':')) |colon| {
                    const nm, const vl = .{ std.mem.trim(u8, line[0..colon], " \t"), std.mem.trim(u8, line[colon + 1 ..], " \t") };
                    const n_off: u32 = @intCast(cur + (@intFromPtr(nm.ptr) - @intFromPtr(line.ptr)));
                    const v_off: u32 = @intCast(cur + (@intFromPtr(vl.ptr) - @intFromPtr(line.ptr)));
                    self.hdr_spans.append(allocator, .{ .name_off = n_off, .name_len = @intCast(nm.len), .val_off = v_off, .val_len = @intCast(vl.len) }) catch @panic("out of memory");
                    if (std.ascii.eqlIgnoreCase(nm, "connection")) {
                        saw_close = saw_close or hasConnToken(vl, "close");
                        saw_keep = saw_keep or hasConnToken(vl, "keep-alive");
                    } else if (std.ascii.eqlIgnoreCase(nm, "content-length")) {
                        content_length = std.fmt.parseInt(usize, vl, 10) catch {
                            self.closeSocket();
                            return false;
                        };
                        if (content_length > max_body_bytes) {
                            self.closeSocket();
                            return false;
                        }
                    } else if (std.ascii.eqlIgnoreCase(nm, "transfer-encoding")) is_chunked = is_chunked or hasConnToken(vl, "chunked") else if (std.ascii.eqlIgnoreCase(nm, "expect")) expect_100 = expect_100 or std.ascii.eqlIgnoreCase(vl, "100-continue");
                }
                cur += if (cur + l_rel < raw_head.len) l_rel + 2 else l_rel;
            }
            self.client_keep_alive = if (saw_close) false else if (is_http10) saw_keep else true;
            if (!is_chunked and content_length == 0) {
                self.read_pos = head_end_pos;
                self.srv.dispatchParsed(self, raw_head, method, url_off, url_len, is_http10, &.{});
                return true;
            }
            self.pending_head.clearRetainingCapacity();
            self.pending_head.appendSlice(allocator, raw_head) catch @panic("out of memory");
            self.method_len, self.url_off, self.url_len = .{ @intCast(method.len), url_off, url_len };
            self.read_pos = head_end_pos;
            self.body_buf.clearRetainingCapacity();
            if (expect_100) self.enqueueOut("HTTP/1.1 100 Continue\r\n\r\n");
            self.chunk_state, self.chunk_rem, self.body_need = .{ 0, 0, content_length };
            self.state = if (is_chunked) .read_chunked_body else .read_fixed_body;
            return true;
        }
        fn stepFixedBody(self: *Conn) bool {
            const avail = self.read_buf.items[self.read_pos..self.read_len];
            if (avail.len == 0) return false;
            const take = @min(avail.len, self.body_need - self.body_buf.items.len);
            self.body_buf.appendSlice(allocator, avail[0..take]) catch @panic("out of memory");
            self.read_pos += take;
            if (self.body_buf.items.len < self.body_need) return false;
            const owned = self.body_buf.toOwnedSlice(allocator) catch @panic("out of memory");
            self.body_buf = .empty;
            const rh = self.pending_head.items;
            self.srv.dispatchParsed(self, rh, rh[0..self.method_len], self.url_off, self.url_len, self.is_http10, owned);
            return true;
        }
        fn stepChunkedBody(self: *Conn) bool {
            while (!self.closed) {
                const avail = self.read_buf.items[self.read_pos..self.read_len];
                if (avail.len == 0) return false;
                if (self.chunk_state == 0) {
                    const nl = std.mem.indexOf(u8, avail, "\r\n") orelse {
                        if (avail.len > 4096) self.closeSocket();
                        return false;
                    };
                    const semi = std.mem.indexOfScalar(u8, avail[0..nl], ';') orelse nl;
                    const sz = std.fmt.parseInt(usize, std.mem.trim(u8, avail[0..semi], " \t"), 16) catch {
                        self.closeSocket();
                        return false;
                    };
                    if (self.body_buf.items.len + sz > max_body_bytes) {
                        self.closeSocket();
                        return false;
                    }
                    self.read_pos += nl + 2;
                    if (sz == 0) self.chunk_state = 3 else {
                        self.chunk_rem = sz;
                        self.chunk_state = 1;
                    }
                } else if (self.chunk_state == 1) {
                    const take = @min(avail.len, self.chunk_rem);
                    self.body_buf.appendSlice(allocator, avail[0..take]) catch @panic("out of memory");
                    self.read_pos += take;
                    self.chunk_rem -= take;
                    if (self.chunk_rem == 0) self.chunk_state = 2 else return false;
                } else if (self.chunk_state == 2) {
                    if (avail.len < 2) return false;
                    if (avail[0] != '\r' or avail[1] != '\n') {
                        self.closeSocket();
                        return false;
                    }
                    self.read_pos += 2;
                    self.chunk_state = 0;
                } else {
                    if (avail.len >= 2 and avail[0] == '\r' and avail[1] == '\n') self.read_pos += 2 else if (std.mem.indexOf(u8, avail, "\r\n\r\n")) |t_end| self.read_pos += t_end + 4 else {
                        if (avail.len > max_header_bytes) self.closeSocket();
                        return false;
                    }
                    const owned: []u8 = if (self.body_buf.items.len > 0) self.body_buf.toOwnedSlice(allocator) catch @panic("out of memory") else &.{};
                    if (owned.len > 0) self.body_buf = .empty;
                    const rh = self.pending_head.items;
                    self.srv.dispatchParsed(self, rh, rh[0..self.method_len], self.url_off, self.url_len, self.is_http10, owned);
                    return true;
                }
            }
            return false;
        }
        fn pumpRead(self: *Conn) bool {
            var did_work = false;
            if (self.read_buf.items.len == 0) self.read_buf.resize(allocator, init_read_cap) catch @panic("out of memory");
            if (self.state != .awaiting_res and self.state != .closing) {
                if (self.read_pos == self.read_len) {
                    self.read_pos, self.read_len = .{ 0, 0 };
                } else if (self.read_pos > 0 and (self.read_len == self.read_buf.items.len or self.read_pos >= self.read_buf.items.len / 2)) {
                    const rem = self.read_len - self.read_pos;
                    std.mem.copyForwards(u8, self.read_buf.items[0..rem], self.read_buf.items[self.read_pos..self.read_len]);
                    self.read_pos, self.read_len = .{ 0, rem };
                }
                if (self.read_len == self.read_buf.items.len and self.read_buf.items.len < max_header_bytes + init_read_cap)
                    self.read_buf.resize(allocator, @min(self.read_buf.items.len * 2, max_header_bytes + init_read_cap)) catch @panic("out of memory");
                if (self.read_len < self.read_buf.items.len) {
                    const r = nbRecv(self.sock, self.read_buf.items[self.read_len..]);
                    if (r.status == .ok and r.n > 0) {
                        self.read_len += r.n;
                        did_work = true;
                    } else if (r.status == .err and self.read_pos == self.read_len) {
                        self.closeSocket();
                        return did_work;
                    }
                }
            }
            var steps: usize = 0;
            while (!self.closed and pending == null and steps < max_pipeline_batch) : (steps += 1) {
                const ok = switch (self.state) {
                    .read_head => self.parseAndAdvanceHead(),
                    .read_fixed_body => self.stepFixedBody(),
                    .read_chunked_body => self.stepChunkedBody(),
                    .awaiting_res, .closing => false,
                };
                if (ok) did_work = true else break;
            }
            if (!self.closed and self.state == .read_head and self.read_pos < self.read_len) self.srv.has_ready_pipeline = true;
            if (!self.closed and self.read_pos == self.read_len) {
                self.read_pos, self.read_len = .{ 0, 0 };
            }
            return did_work;
        }
    };
};
