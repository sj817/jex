// Native node:http2 nghttp2/TLS callbacks and TCP helpers (NodeHttp2IoCbs).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2Io = _zls.NodeHttp2Io;
const RtHelpers = _zls.RtHelpers;
const formatIp = _zls.formatIp;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeHttp2IoCbs = struct {
    const builtin = NodeHttp2Io.builtin;
    const poll_timeout_ms = NodeHttp2Io.poll_timeout_ms;
    const wakeLoop = NodeHttp2Io.wakeLoop;
    const ConnCore = NodeHttp2Io.ConnCore;
    const WinEvHandle = NodeHttp2Io.WinEvHandle;
    const eq = std.mem.eql;
    const takeList = NodeHttp2Io.takeList;
    const work_alloc = NodeHttp2Io.work_alloc;
    pub fn onHeaderCb(
        user: ?*anyopaque,
        sid: i32,
        name: [*]const u8,
        nlen: usize,
        val: [*]const u8,
        vlen: usize,
    ) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        const grp = for (core.pending_hdrs.items) |*g| {
            if (g.stream_id == sid) break g;
        } else blk: {
            core.pending_hdrs.append(work_alloc, .{ .stream_id = sid }) catch @panic("out of memory");
            break :blk &core.pending_hdrs.items[core.pending_hdrs.items.len - 1];
        };
        grp.items.append(
            work_alloc,
            .{
                .name = RtHelpers.dupeBytes(
                    work_alloc,
                    name[0..nlen],
                ),
                .value = RtHelpers.dupeBytes(
                    work_alloc,
                    val[0..vlen],
                ),
            },
        ) catch @panic("out of memory");
    }

    pub fn onHeadersDoneCb(user: ?*anyopaque, sid: i32, end_stream: c_int) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        const hdrs = core.takePendingHdrs(sid);
        if (core.f.is_server and std.mem.indexOfScalar(i32, core.seen_sids.items, sid) == null) {
            core.seen_sids.append(work_alloc, sid) catch @panic("out of memory");
            core.open_streams += 1;
        }
        core.pushEv(.{
            .kind = .headers,
            .stream_id = core.mapSid(sid, false),
            .headers = hdrs,
            .end_stream = end_stream != 0,
        });
    }

    pub fn onDataCb(user: ?*anyopaque, sid: i32, data: [*]const u8, len: usize) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        if (len > 0) {
            core.pushEv(.{ .kind = .data, .stream_id = core.mapSid(sid, false), .data = RtHelpers.dupeBytes(
                work_alloc,
                data[0..len],
            ) });
        }
    }

    pub fn onEndStreamCb(user: ?*anyopaque, sid: i32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        core.pushEv(.{ .kind = .end_stream, .stream_id = core.mapSid(sid, false) });
    }

    pub fn onCloseCb(user: ?*anyopaque, sid: i32, err_code: u32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        NodeHttp2Codec.freePairs(work_alloc, core.takePendingHdrs(sid));
        if (core.open_streams > 0) core.open_streams -= 1;
        core.pushEv(.{ .kind = .stream_close, .stream_id = core.mapSid(sid, false), .code = err_code });
    }

    pub fn onGoawayCb(user: ?*anyopaque, last_sid: i32, err_code: u32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        core.pushEv(.{ .kind = .goaway, .last_sid = last_sid, .code = err_code });
    }

    pub fn onPushPromiseCb(user: ?*anyopaque, parent_sid: i32, promised_sid: i32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        const hdrs = core.takePendingHdrs(promised_sid);
        core.open_streams += 1;
        core.pushEv(.{
            .kind = .push_promise,
            .stream_id = promised_sid,
            .last_sid = core.mapSid(parent_sid, false),
            .headers = hdrs,
        });
    }

    pub fn onSettingsCb(user: ?*anyopaque, push_enabled: c_int) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        core.pushEv(.{ .kind = .remote_settings, .end_stream = push_enabled != 0 });
    }

    pub fn tlsSendCb(ctx: ?*anyopaque, buf: [*]const u8, len: usize) callconv(.c) c_int {
        const core: *ConnCore = @ptrCast(@alignCast(ctx.?));
        writeTcp(core.tcp_stream orelse return -1, buf[0..len]) catch return -1;
        return @intCast(len);
    }

    pub fn tlsRecvCb(ctx: ?*anyopaque, buf: [*]u8, len: usize) callconv(.c) c_int {
        const core: *ConnCore = @ptrCast(@alignCast(ctx.?));
        if (core.stopping.load(.acquire)) return -1;
        return @intCast(tcpRecvTimed(
            core.tcp_stream orelse return -1,
            core.win_ev,
            buf[0..@min(len, 16384)],
            poll_timeout_ms,
        ));
    }

    pub const AcceptCore = struct {
        bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
        net_server: ?std.Io.net.Server = null,
        accept_thread: ?std.Thread = null,
        stopping: std.atomic.Value(bool) = .init(false),
        queue_mutex: std.Io.Mutex = .init,
        accepted: std.ArrayList(std.Io.net.Stream) = .empty,

        fn worker(self: *AcceptCore) void {
            while (!self.stopping.load(.acquire)) {
                const stream = self.net_server.?.accept(global_io) catch continue;
                self.queue_mutex.lockUncancelable(global_io);
                const ok = !self.stopping.load(.acquire) and
                    (self.accepted.append(work_alloc, stream) catch null) != null;
                self.queue_mutex.unlock(global_io);
                if (ok) wakeLoop() else stream.close(global_io);
            }
        }

        fn stopAndDestroy(self: *AcceptCore) void {
            self.stopping.store(true, .release);
            if (self.accept_thread) |t| {
                const dummy = wakeLoopback(self.bound_addr).connect(
                    global_io,
                    .{ .mode = .stream, .protocol = .tcp },
                ) catch null;
                t.join();
                if (dummy) |d| d.close(global_io);
            }
            if (self.net_server) |*ns| ns.deinit(global_io);
            var rem = takeList(std.Io.net.Stream, &self.queue_mutex, &self.accepted);
            for (rem.items) |s| s.close(global_io);
            rem.deinit(work_alloc);
            work_alloc.destroy(self);
        }
    };

    pub fn writeTcp(s: std.Io.net.Stream, bytes: []const u8) !void {
        var wbuf: [4096]u8 = undefined;
        var sw = s.writer(global_io, &wbuf);
        sw.interface.writeAll(bytes) catch return sw.err orelse error.ConnectionResetByPeer;
        sw.interface.flush() catch return sw.err orelse error.ConnectionResetByPeer;
    }

    pub fn tcpRecvTimed(s: std.Io.net.Stream, win_ev: WinEvHandle, dst: []u8, timeout_ms: i32) isize {
        if (builtin.os.tag == .windows) {
            const windows = std.os.windows;
            const ev = win_ev orelse return -1;
            var iosb: windows.IO_STATUS_BLOCK = std.mem.zeroes(windows.IO_STATUS_BLOCK);
            var iovecs: [1]windows.AFD.WSABUF(.@"var") = .{.{
                .buf = dst.ptr,
                .len = @intCast(@min(dst.len, 65536)),
            }};
            const info: windows.AFD.RECV_INFO = .{
                .BufferArray = &iovecs,
                .BufferCount = 1,
                .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true },
                .TdiFlags = .{ .NORMAL = true },
            };
            const st = windows.ntdll.NtDeviceIoControlFile(
                s.socket.handle,
                ev,
                null,
                null,
                &iosb,
                windows.IOCTL.AFD.RECEIVE,
                &info,
                @sizeOf(windows.AFD.RECV_INFO),
                null,
                0,
            );
            if (st == .SUCCESS) return @intCast(iosb.Information);
            if (st != .PENDING) return -1;
            var timeout: windows.LARGE_INTEGER = -@as(windows.LARGE_INTEGER, timeout_ms) * 10_000;
            const wst = windows.ntdll.NtWaitForSingleObject(ev, .FALSE, &timeout);
            if (wst == .SUCCESS) {
                if (iosb.u.Status == .SUCCESS) {
                    return @intCast(iosb.Information);
                } else {
                    return -1;
                }
            }
            var ciosb: windows.IO_STATUS_BLOCK = std.mem.zeroes(windows.IO_STATUS_BLOCK);
            _ = windows.ntdll.NtCancelIoFileEx(s.socket.handle, &iosb, &ciosb);
            _ = windows.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
            if (iosb.u.Status == .SUCCESS) return @intCast(iosb.Information);
            if (wst == .TIMEOUT and iosb.u.Status == .CANCELLED) {
                return -2;
            }
            return -1;
        } else {
            var pfd = [1]std.posix.pollfd{.{
                .fd = s.socket.handle,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            if ((std.posix.poll(&pfd, timeout_ms) catch return -1) == 0) return -2;
            const n = std.posix.read(
                s.socket.handle,
                dst,
            ) catch |err| return if (err == error.WouldBlock)
                -2
            else
                -1;
            return @intCast(n);
        }
    }

    pub fn resolveHost(host: []const u8, port: u16) !std.Io.net.IpAddress {
        if (std.Io.net.IpAddress.parse(host, port)) |parsed|
            return parsed
        else |_| {}
        if (std.ascii.eqlIgnoreCase(host, "localhost")) return .{ .ip4 = .loopback(port) };
        const hn = try std.Io.net.HostName.init(host);
        var res_buf: [16]std.Io.net.HostName.LookupResult = undefined;
        var q = std.Io.Queue(std.Io.net.HostName.LookupResult).init(&res_buf);
        var canon_buf: [std.Io.net.HostName.max_len]u8 = undefined;
        const lookup_res = hn.lookup(global_io, &q, .{ .port = port, .canonical_name_buffer = &canon_buf });
        var found: ?std.Io.net.IpAddress = null;
        while (q.getOneUncancelable(global_io)) |item| {
            if (item == .address and found == null) found = item.address;
        } else |_| {}
        if (found) |a| return a;
        try lookup_res;
        return error.UnknownHostName;
    }

    pub fn wakeLoopback(addr: std.Io.net.IpAddress) std.Io.net.IpAddress {
        return switch (addr) {
            .ip4 => |a| sw_blk: {
                if (eq(u8, &a.bytes, &.{ 0, 0, 0, 0 })) {
                    break :sw_blk .{ .ip4 = .loopback(a.port) };
                }
                break :sw_blk addr;
            },
            .ip6 => |a| sw_blk: {
                if (eq(u8, &a.bytes, &([1]u8{0} ** 16))) {
                    break :sw_blk .{ .ip6 = .loopback(a.port) };
                }
                break :sw_blk addr;
            },
        };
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
};
