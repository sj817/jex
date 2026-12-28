// Native node:http2 worker transport, C FFI (nghttp2 + MbedTLS ALPN), timed socket I/O, and JS bridge helpers.
const NodeHttp2Io = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const HdrPair = NodeHttp2Codec.HdrPair;
    const poll_timeout_ms: i32 = 5;
    const empty_byte: [1]u8 = .{0};

    const JexH2Header = extern struct { name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize };
    const JexH2Callbacks = extern struct { on_header: ?*const fn (?*anyopaque, i32, [*]const u8, usize, [*]const u8, usize) callconv(.c) void, on_headers_done: ?*const fn (?*anyopaque, i32, c_int) callconv(.c) void, on_data: ?*const fn (?*anyopaque, i32, [*]const u8, usize) callconv(.c) void, on_end_stream: ?*const fn (?*anyopaque, i32) callconv(.c) void, on_close: ?*const fn (?*anyopaque, i32, u32) callconv(.c) void, on_goaway: ?*const fn (?*anyopaque, i32, u32) callconv(.c) void };
    const JexTlsSendFn = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
    const JexTlsRecvFn = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) c_int;

    extern "c" fn jex_h2_free(p: ?*anyopaque) void;
    extern "c" fn jex_h2_session_new(is_server: c_int, cbs: *const JexH2Callbacks, user_data: ?*anyopaque) ?*anyopaque;
    extern "c" fn jex_h2_session_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_h2_session_recv(ptr: *anyopaque, data: [*]const u8, len: usize) i64;
    extern "c" fn jex_h2_session_take_out(ptr: *anyopaque, out_ptr: *?[*]u8, out_len: *usize) c_int;
    extern "c" fn jex_h2_submit_request(ptr: *anyopaque, hdrs: [*]const JexH2Header, nhdrs: usize, end_stream: c_int) i32;
    extern "c" fn jex_h2_submit_response(ptr: *anyopaque, stream_id: i32, hdrs: [*]const JexH2Header, nhdrs: usize, end_stream: c_int) c_int;
    extern "c" fn jex_h2_stream_write(ptr: *anyopaque, stream_id: i32, data: [*]const u8, len: usize, end_stream: c_int) c_int;
    extern "c" fn jex_h2_submit_rst_stream(ptr: *anyopaque, stream_id: i32, error_code: u32) c_int;
    extern "c" fn jex_h2_submit_goaway(ptr: *anyopaque, error_code: u32) c_int;
    extern "c" fn jex_h2_session_want_io(ptr: *anyopaque) c_int;

    extern "c" fn jex_tls_srv_cfg_new(cert_pem: [*]const u8, cert_len: usize, key_pem: [*]const u8, key_len: usize, alpn_csv: ?[*:0]const u8) ?*anyopaque;
    extern "c" fn jex_tls_cli_cfg_new(ca_pem: ?[*]const u8, ca_len: usize, verify_peer: c_int, alpn_csv: ?[*:0]const u8) ?*anyopaque;
    extern "c" fn jex_tls_cfg_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_new(cfg_ptr: *anyopaque, sni_host: ?[*:0]const u8, send_fn: JexTlsSendFn, recv_fn: JexTlsRecvFn, io_ctx: ?*anyopaque) ?*anyopaque;
    extern "c" fn jex_tls_conn_handshake(ptr: *anyopaque) c_int;
    extern "c" fn jex_tls_conn_read_once(ptr: *anyopaque, buf: [*]u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_pending(ptr: ?*anyopaque) usize;
    extern "c" fn jex_tls_conn_write(ptr: *anyopaque, buf: [*]const u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_close(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_alpn(ptr: ?*anyopaque) ?[*:0]const u8;
    extern "c" fn jex_tls_conn_free(ptr: ?*anyopaque) void;

    const CmdKind = enum { req, resp, write, rst, goaway, close };
    const EvKind = enum { connected, headers, data, end_stream, stream_close, goaway, err, sess_close };
    const SidMapRow = struct { local_id: i32, real_id: i32 };
    const PendingHdrGroup = struct { stream_id: i32, items: std.ArrayList(HdrPair) = .empty };
    const WinEvHandle = if (builtin.os.tag == .windows) ?std.os.windows.HANDLE else void;

    fn freePayload(hdrs: []HdrPair, data: []u8) void {
        NodeHttp2Codec.freePairs(work_alloc, hdrs);
        RtHelpers.freeBytes(work_alloc, data);
    }
    fn takeList(comptime T: type, mtx: *std.Io.Mutex, list: *std.ArrayList(T)) std.ArrayList(T) {
        mtx.lockUncancelable(global_io);
        const batch = list.*;
        list.* = .empty;
        mtx.unlock(global_io);
        return batch;
    }
    fn pushList(comptime T: type, mtx: *std.Io.Mutex, list: *std.ArrayList(T), item: T) void {
        mtx.lockUncancelable(global_io);
        defer mtx.unlock(global_io);
        list.append(work_alloc, item) catch @panic("out of memory");
    }

    const Cmd = struct {
        kind: CmdKind,
        local_id: i32 = 0,
        headers: []HdrPair = &.{},
        data: []u8 = &.{},
        end_stream: bool = false,
        code: u32 = 0,
    };
    const Ev = struct {
        kind: EvKind,
        stream_id: i32 = 0,
        headers: []HdrPair = &.{},
        data: []u8 = &.{},
        end_stream: bool = false,
        code: u32 = 0,
        last_sid: i32 = 0,
    };
    const SharedTlsCfg = struct {
        ptr: *anyopaque,
        refs: std.atomic.Value(u32) = .init(1),
        fn create(ptr: *anyopaque) *SharedTlsCfg {
            const self = work_alloc.create(SharedTlsCfg) catch @panic("out of memory");
            self.* = .{ .ptr = ptr };
            return self;
        }
        fn retain(self: *SharedTlsCfg) *SharedTlsCfg {
            _ = self.refs.fetchAdd(1, .acq_rel);
            return self;
        }
        fn release(self: *SharedTlsCfg) void {
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            jex_tls_cfg_free(self.ptr);
            work_alloc.destroy(self);
        }
    };

    const ConnCore = struct {
        const Flags = packed struct { is_server: bool = false, is_tls: bool = false, closing_graceful: bool = false };
        f: Flags = .{},
        tls_cfg: ?*SharedTlsCfg = null,
        target_host: []u8 = &.{},
        target_port: u16 = 0,
        sni_host: []u8 = &.{},
        accepted_stream: ?std.Io.net.Stream = null,
        stopping: std.atomic.Value(bool) = .init(false),
        done: std.atomic.Value(bool) = .init(false),
        cmd_mutex: std.Io.Mutex = .init,
        cmds: std.ArrayList(Cmd) = .empty,
        ev_mutex: std.Io.Mutex = .init,
        evs: std.ArrayList(Ev) = .empty,
        thread: ?std.Thread = null,
        tcp_stream: ?std.Io.net.Stream = null,
        win_ev: WinEvHandle = if (builtin.os.tag == .windows) null else {},
        tls_conn: ?*anyopaque = null,
        h2_sess: ?*anyopaque = null,
        open_streams: usize = 0,
        pending_hdrs: std.ArrayList(PendingHdrGroup) = .empty,
        sid_map: std.ArrayList(SidMapRow) = .empty,
        seen_sids: std.ArrayList(i32) = .empty,

        fn pushCmd(self: *ConnCore, cmd: Cmd) void {
            pushList(Cmd, &self.cmd_mutex, &self.cmds, cmd);
        }
        fn pushEv(self: *ConnCore, ev: Ev) void {
            pushList(Ev, &self.ev_mutex, &self.evs, ev);
        }
        fn failEv(self: *ConnCore, msg: []const u8) void {
            if (!self.stopping.load(.acquire)) self.pushEv(.{ .kind = .err, .data = RtHelpers.dupeBytes(work_alloc, msg) });
        }
        fn takePendingHdrs(self: *ConnCore, sid: i32) []HdrPair {
            for (self.pending_hdrs.items, 0..) |*g, idx| if (g.stream_id == sid) {
                const hdrs = g.items.toOwnedSlice(work_alloc) catch @panic("out of memory");
                _ = self.pending_hdrs.swapRemove(idx);
                return hdrs;
            };
            return &.{};
        }
        fn stopAndDestroy(self: *ConnCore) void {
            self.stopping.store(true, .release);
            if (self.thread) |t| t.join();
            if (self.accepted_stream) |s| s.close(global_io);
            if (self.tls_cfg) |cfg| cfg.release();
            inline for (.{ self.target_host, self.sni_host }) |s| RtHelpers.freeBytes(work_alloc, s);
            for (self.cmds.items) |c| freePayload(c.headers, c.data);
            for (self.evs.items) |ev| freePayload(ev.headers, ev.data);
            self.cmds.deinit(work_alloc);
            self.evs.deinit(work_alloc);
            work_alloc.destroy(self);
        }
        fn clearWorkerState(self: *ConnCore) void {
            for (self.pending_hdrs.items) |*g| NodeHttp2Codec.freePairs(work_alloc, g.items.toOwnedSlice(work_alloc) catch @panic("out of memory"));
            inline for (.{ &self.pending_hdrs, &self.sid_map, &self.seen_sids }) |l| {
                l.deinit(work_alloc);
                l.* = .empty;
            }
        }
        fn mapSid(self: *const ConnCore, id: i32, to_real: bool) i32 {
            if (self.f.is_server) return id;
            for (self.sid_map.items) |row| if (if (to_real) row.local_id == id else row.real_id == id) return if (to_real) row.real_id else row.local_id;
            return id;
        }
        fn writeWire(self: *ConnCore, bytes: []const u8) bool {
            if (bytes.len == 0) return true;
            if (self.tls_conn) |tc| return jex_tls_conn_write(tc, bytes.ptr, bytes.len) >= 0;
            writeTcp(self.tcp_stream orelse return false, bytes) catch return false;
            return true;
        }
        fn flushOut(self: *ConnCore) bool {
            const sess = self.h2_sess orelse return false;
            var out_ptr: ?[*]u8 = null;
            var out_len: usize = 0;
            const rc = jex_h2_session_take_out(sess, &out_ptr, &out_len);
            defer if (out_ptr) |p| jex_h2_free(p);
            if (rc != 0) return false;
            return if (out_len == 0 or out_ptr == null) true else self.writeWire(out_ptr.?[0..out_len]);
        }
        fn submitHeadersCmd(self: *ConnCore, cmd: *const Cmd, is_req: bool) void {
            const sess = self.h2_sess orelse return;
            var stack_hdrs: [32]JexH2Header = undefined;
            const heap_hdrs: ?[]JexH2Header = if (cmd.headers.len > stack_hdrs.len) work_alloc.alloc(JexH2Header, cmd.headers.len) catch @panic("out of memory") else null;
            defer if (heap_hdrs) |h| work_alloc.free(h);
            const dst: []JexH2Header = if (heap_hdrs) |h| h else stack_hdrs[0..cmd.headers.len];
            for (cmd.headers, 0..) |p, i| {
                dst[i] = .{ .name = if (p.name.len > 0) p.name.ptr else &empty_byte, .name_len = p.name.len, .value = if (p.value.len > 0) p.value.ptr else &empty_byte, .value_len = p.value.len };
            }
            const ptr: [*]const JexH2Header = if (dst.len > 0) dst.ptr else &stack_hdrs;
            const es: c_int = if (cmd.end_stream) 1 else 0;
            if (is_req) {
                const sid = jex_h2_submit_request(sess, ptr, dst.len, es);
                if (sid > 0) {
                    self.sid_map.append(work_alloc, .{ .local_id = cmd.local_id, .real_id = sid }) catch @panic("out of memory");
                    self.open_streams += 1;
                } else self.pushEv(.{ .kind = .stream_close, .stream_id = cmd.local_id, .code = 2 });
            } else {
                _ = jex_h2_submit_response(sess, cmd.local_id, ptr, dst.len, es);
            }
        }
        fn processCmds(self: *ConnCore) void {
            const sess = self.h2_sess orelse return;
            var batch = takeList(Cmd, &self.cmd_mutex, &self.cmds);
            defer batch.deinit(work_alloc);
            for (batch.items) |*cmd| {
                defer freePayload(cmd.headers, cmd.data);
                switch (cmd.kind) {
                    .req => self.submitHeadersCmd(cmd, true),
                    .resp => self.submitHeadersCmd(cmd, false),
                    .write => _ = jex_h2_stream_write(sess, self.mapSid(cmd.local_id, true), if (cmd.data.len > 0) cmd.data.ptr else &empty_byte, cmd.data.len, if (cmd.end_stream) 1 else 0),
                    .rst => _ = jex_h2_submit_rst_stream(sess, self.mapSid(cmd.local_id, true), cmd.code),
                    .goaway => _ = jex_h2_submit_goaway(sess, cmd.code),
                    .close => if (!self.f.closing_graceful) {
                        self.f.closing_graceful = true;
                        _ = jex_h2_submit_goaway(sess, 0);
                    },
                }
            }
        }
        fn feedRecv(self: *ConnCore, bytes: []const u8) bool {
            const sess = self.h2_sess orelse return false;
            return jex_h2_session_recv(sess, bytes.ptr, bytes.len) >= 0 and self.flushOut();
        }
        fn readStep(self: *ConnCore, rbuf: []u8) enum { ok, timeout, eof } {
            if (self.tls_conn) |tc| {
                while (true) {
                    const n = jex_tls_conn_read_once(tc, rbuf.ptr, rbuf.len);
                    if (n == -2) return .timeout;
                    if (n <= 0) return .eof;
                    if (!self.feedRecv(rbuf[0..@intCast(n)])) return .eof;
                    if (jex_tls_conn_pending(tc) == 0) return .ok;
                }
            }
            const n = tcpRecvTimed(self.tcp_stream orelse return .eof, self.win_ev, rbuf, poll_timeout_ms);
            if (n == -2) return .timeout;
            if (n <= 0) return .eof;
            return if (self.feedRecv(rbuf[0..@intCast(n)])) .ok else .eof;
        }
        fn failTcp(self: *ConnCore, msg: []const u8) ?std.Io.net.Stream {
            self.failEv(msg);
            return null;
        }
        fn openTcp(self: *ConnCore) ?std.Io.net.Stream {
            if (self.f.is_server) {
                defer self.accepted_stream = null;
                return self.accepted_stream;
            }
            const addr = resolveHost(self.target_host, self.target_port) catch return self.failTcp("Failed to resolve host");
            return addr.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch return self.failTcp("connect ECONNREFUSED");
        }
        fn setupTls(self: *ConnCore, rc_out: *c_int) ?[]u8 {
            const cfg = self.tls_cfg orelse return null;
            const sni_z: ?[:0]u8 = if (!self.f.is_server and self.sni_host.len > 0) work_alloc.dupeZ(u8, self.sni_host) catch @panic("out of memory") else null;
            defer if (sni_z) |sz| work_alloc.free(sz);
            const tc = jex_tls_conn_new(cfg.ptr, if (sni_z) |sz| sz.ptr else null, tlsSendCb, tlsRecvCb, self) orelse return null;
            self.tls_conn = tc;
            const rc = jex_tls_conn_handshake(tc);
            if (rc != 0) {
                rc_out.* = rc;
                return null;
            }
            return RtHelpers.dupeBytes(work_alloc, if (jex_tls_conn_alpn(tc)) |p| std.mem.span(p) else "");
        }
        fn finishGraceful(self: *ConnCore) void {
            if (self.tls_conn) |tc| jex_tls_conn_close(tc);
            if (self.tcp_stream) |tcp| tcp.shutdown(global_io, .send) catch {};
        }
        fn runLoop(self: *ConnCore) void {
            if (!self.flushOut()) return;
            var rbuf: [16384]u8 = undefined;
            while (!self.stopping.load(.acquire)) {
                self.processCmds();
                if (!self.flushOut()) break;
                if (self.f.closing_graceful and self.open_streams == 0) return self.finishGraceful();
                if (self.readStep(&rbuf) == .eof) break;
                if (jex_h2_session_want_io(self.h2_sess.?) == 0) return self.finishGraceful();
            }
        }
        fn workerMain(self: *ConnCore) void {
            defer {
                self.clearWorkerState();
                self.pushEv(.{ .kind = .sess_close });
                self.done.store(true, .release);
            }
            if (builtin.os.tag == .windows) {
                var ev_h: std.os.windows.HANDLE = undefined;
                if (std.os.windows.ntdll.NtCreateEvent(&ev_h, std.os.windows.ACCESS_MASK.Specific.Event.ALL_ACCESS, null, .Synchronization, .FALSE) != .SUCCESS) return self.failEv("Failed to create wait event");
                self.win_ev = ev_h;
            }
            defer if (builtin.os.tag == .windows) if (self.win_ev) |ev_h| {
                _ = std.os.windows.ntdll.NtClose(ev_h);
                self.win_ev = null;
            };
            const tcp = self.openTcp() orelse return;
            self.tcp_stream = tcp;
            defer {
                if (self.tls_conn) |tc| jex_tls_conn_free(tc);
                self.tls_conn = null;
                tcp.close(global_io);
                self.tcp_stream = null;
            }
            var hs_rc: c_int = 0;
            const alpn_owned: []u8 = if (self.f.is_tls) (self.setupTls(&hs_rc) orelse {
                var ebuf: [64]u8 = undefined;
                const emsg = std.fmt.bufPrint(&ebuf, "TLS handshake failed ({d})", .{hs_rc}) catch "TLS handshake failed";
                return self.failEv(emsg);
            }) else &.{};
            self.pushEv(.{ .kind = .connected, .data = alpn_owned });
            const cbs: JexH2Callbacks = .{ .on_header = onHeaderCb, .on_headers_done = onHeadersDoneCb, .on_data = onDataCb, .on_end_stream = onEndStreamCb, .on_close = onCloseCb, .on_goaway = onGoawayCb };
            self.h2_sess = jex_h2_session_new(if (self.f.is_server) 1 else 0, &cbs, self) orelse return;
            defer {
                jex_h2_session_free(self.h2_sess);
                self.h2_sess = null;
            }
            self.runLoop();
        }
    };

    fn onHeaderCb(user: ?*anyopaque, sid: i32, name: [*]const u8, nlen: usize, val: [*]const u8, vlen: usize) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        const grp = for (core.pending_hdrs.items) |*g| {
            if (g.stream_id == sid) break g;
        } else blk: {
            core.pending_hdrs.append(work_alloc, .{ .stream_id = sid }) catch @panic("out of memory");
            break :blk &core.pending_hdrs.items[core.pending_hdrs.items.len - 1];
        };
        grp.items.append(work_alloc, .{ .name = RtHelpers.dupeBytes(work_alloc, name[0..nlen]), .value = RtHelpers.dupeBytes(work_alloc, val[0..vlen]) }) catch @panic("out of memory");
    }
    fn onHeadersDoneCb(user: ?*anyopaque, sid: i32, end_stream: c_int) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        const hdrs = core.takePendingHdrs(sid);
        if (core.f.is_server and std.mem.indexOfScalar(i32, core.seen_sids.items, sid) == null) {
            core.seen_sids.append(work_alloc, sid) catch @panic("out of memory");
            core.open_streams += 1;
        }
        core.pushEv(.{ .kind = .headers, .stream_id = core.mapSid(sid, false), .headers = hdrs, .end_stream = end_stream != 0 });
    }
    fn onDataCb(user: ?*anyopaque, sid: i32, data: [*]const u8, len: usize) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        if (len > 0) core.pushEv(.{ .kind = .data, .stream_id = core.mapSid(sid, false), .data = RtHelpers.dupeBytes(work_alloc, data[0..len]) });
    }
    fn onEndStreamCb(user: ?*anyopaque, sid: i32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        core.pushEv(.{ .kind = .end_stream, .stream_id = core.mapSid(sid, false) });
    }
    fn onCloseCb(user: ?*anyopaque, sid: i32, err_code: u32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        NodeHttp2Codec.freePairs(work_alloc, core.takePendingHdrs(sid));
        if (core.open_streams > 0) core.open_streams -= 1;
        core.pushEv(.{ .kind = .stream_close, .stream_id = core.mapSid(sid, false), .code = err_code });
    }
    fn onGoawayCb(user: ?*anyopaque, last_sid: i32, err_code: u32) callconv(.c) void {
        const core: *ConnCore = @ptrCast(@alignCast(user.?));
        core.pushEv(.{ .kind = .goaway, .last_sid = last_sid, .code = err_code });
    }
    fn tlsSendCb(ctx: ?*anyopaque, buf: [*]const u8, len: usize) callconv(.c) c_int {
        const core: *ConnCore = @ptrCast(@alignCast(ctx.?));
        writeTcp(core.tcp_stream orelse return -1, buf[0..len]) catch return -1;
        return @intCast(len);
    }
    fn tlsRecvCb(ctx: ?*anyopaque, buf: [*]u8, len: usize) callconv(.c) c_int {
        const core: *ConnCore = @ptrCast(@alignCast(ctx.?));
        if (core.stopping.load(.acquire)) return -1;
        return @intCast(tcpRecvTimed(core.tcp_stream orelse return -1, core.win_ev, buf[0..@min(len, 16384)], poll_timeout_ms));
    }

    const AcceptCore = struct {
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
                const ok = !self.stopping.load(.acquire) and (self.accepted.append(work_alloc, stream) catch null) != null;
                self.queue_mutex.unlock(global_io);
                if (!ok) stream.close(global_io);
            }
        }
        fn stopAndDestroy(self: *AcceptCore) void {
            self.stopping.store(true, .release);
            if (self.accept_thread) |t| {
                const dummy = wakeLoopback(self.bound_addr).connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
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

    fn writeTcp(s: std.Io.net.Stream, bytes: []const u8) !void {
        var wbuf: [4096]u8 = undefined;
        var sw = s.writer(global_io, &wbuf);
        sw.interface.writeAll(bytes) catch return sw.err orelse error.ConnectionResetByPeer;
        sw.interface.flush() catch return sw.err orelse error.ConnectionResetByPeer;
    }
    fn tcpRecvTimed(s: std.Io.net.Stream, win_ev: WinEvHandle, dst: []u8, timeout_ms: i32) isize {
        if (builtin.os.tag == .windows) {
            const windows = std.os.windows;
            const ev = win_ev orelse return -1;
            var iosb: windows.IO_STATUS_BLOCK = std.mem.zeroes(windows.IO_STATUS_BLOCK);
            var iovecs: [1]windows.AFD.WSABUF(.@"var") = .{.{ .buf = dst.ptr, .len = @intCast(@min(dst.len, 65536)) }};
            const info: windows.AFD.RECV_INFO = .{ .BufferArray = &iovecs, .BufferCount = 1, .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true }, .TdiFlags = .{ .NORMAL = true } };
            const st = windows.ntdll.NtDeviceIoControlFile(s.socket.handle, ev, null, null, &iosb, windows.IOCTL.AFD.RECEIVE, &info, @sizeOf(windows.AFD.RECV_INFO), null, 0);
            if (st == .SUCCESS) return @intCast(iosb.Information);
            if (st != .PENDING) return -1;
            var timeout: windows.LARGE_INTEGER = -@as(windows.LARGE_INTEGER, timeout_ms) * 10_000;
            const wst = windows.ntdll.NtWaitForSingleObject(ev, .FALSE, &timeout);
            if (wst == .SUCCESS) return if (iosb.u.Status == .SUCCESS) @intCast(iosb.Information) else -1;
            var ciosb: windows.IO_STATUS_BLOCK = std.mem.zeroes(windows.IO_STATUS_BLOCK);
            _ = windows.ntdll.NtCancelIoFileEx(s.socket.handle, &iosb, &ciosb);
            _ = windows.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
            if (iosb.u.Status == .SUCCESS) return @intCast(iosb.Information);
            return if (wst == .TIMEOUT and iosb.u.Status == .CANCELLED) -2 else -1;
        } else {
            var pfd = [1]std.posix.pollfd{.{ .fd = s.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if ((std.posix.poll(&pfd, timeout_ms) catch return -1) == 0) return -2;
            const n = std.posix.read(s.socket.handle, dst) catch |err| return if (err == error.WouldBlock) -2 else -1;
            return @intCast(n);
        }
    }
    fn resolveHost(host: []const u8, port: u16) !std.Io.net.IpAddress {
        if (std.Io.net.IpAddress.parse(host, port)) |parsed| return parsed else |_| {}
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
    fn wakeLoopback(addr: std.Io.net.IpAddress) std.Io.net.IpAddress {
        return switch (addr) {
            .ip4 => |a| if (eq(u8, &a.bytes, &.{ 0, 0, 0, 0 })) .{ .ip4 = .loopback(a.port) } else addr,
            .ip6 => |a| if (eq(u8, &a.bytes, &([1]u8{0} ** 16))) .{ .ip6 = .loopback(a.port) } else addr,
        };
    }
    fn formatIp(addr: std.Io.net.IpAddress, buf: *[64]u8) []const u8 {
        return switch (addr) {
            .ip4 => |a| std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ a.bytes[0], a.bytes[1], a.bytes[2], a.bytes[3] }) catch unreachable,
            .ip6 => |a| std.fmt.bufPrint(buf, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = a.bytes, .interface_name = null }}) catch unreachable,
        };
    }
};

// Main-thread JS/TLS bridge helpers for NodeHttp2 (never called from worker threads).
const NodeHttp2Helpers = struct {
    fn parseU32Arg(v: V) u32 {
        return if (v == .num and std.math.isFinite(v.num) and v.num >= 0) @intFromFloat(@trunc(v.num)) else 0;
    }
    fn optEndStream(opts: V, def: bool) bool {
        if (opts == .collection and opts.collection.kind == .object) if (opts.collection.lookup("endStream")) |sl| if (sl.* != .undef) return sl.truthy();
        return def;
    }
    fn addCloseCb(list: *NetEventList, cb: V, done: bool) void {
        if (cb != .callable) return;
        if (done) RtHelpers.scheduleCallback(cb, null) else list.add(cb, true);
    }
    fn makeErrObj(code: []const u8, msg: []const u8) V {
        const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code) });
        ev.collection.is_error = true;
        return ev;
    }
    fn emitEv(list: *NetEventList, borrowed: []const V) void {
        if (list.items.items.len == 0) return;
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        var i: usize = 0;
        while (i < list.items.items.len) {
            snap.append(allocator, list.items.items[i].cb.read()) catch @panic("out of memory");
            if (list.items.items[i].once) list.items.orderedRemove(i).cb.drop() else i += 1;
        }
        for (snap.items) |cb| {
            if (pending != null) return;
            var owned: [4]V = undefined;
            for (borrowed, 0..) |v, k| owned[k] = v.read();
            cb.callable.call(owned[0..borrowed.len]).drop();
            if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
        }
    }
    fn appendWriteChunk(buf: *std.ArrayList(u8), chunk: V, enc: V) bool {
        if (chunk != .str) if (NodeHttp2Codec.extractBytesVal(chunk)) |raw| {
            buf.appendSlice(allocator, raw) catch @panic("out of memory");
            return true;
        };
        return RtHelpers.appendChunk(buf, chunk, enc);
    }
    fn failNull(comptime T: type, kind: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = RtHelpers.throwCodeError(kind, code, msg);
        return null;
    }
    fn openServerTlsCfg(opts_v: V) ?*NodeHttp2Io.SharedTlsCfg {
        const T = *NodeHttp2Io.SharedTlsCfg;
        if (opts_v != .collection or opts_v.collection.kind != .object) return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const key_sl = opts_v.collection.lookup("key") orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Missing TLS key option");
        const cert_sl = opts_v.collection.lookup("cert") orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Missing TLS cert option");
        const key_b = NodeHttp2Codec.extractBytesVal(key_sl.*) orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid TLS key option");
        const cert_b = NodeHttp2Codec.extractBytesVal(cert_sl.*) orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid TLS cert option");
        if (key_b.len == 0 or cert_b.len == 0) return failNull(T, "Error", "ERR_TLS_CERT_ALTNAME_INVALID", "Empty TLS key or cert");
        const raw = NodeHttp2Io.jex_tls_srv_cfg_new(cert_b.ptr, cert_b.len, key_b.ptr, key_b.len, "h2") orelse return failNull(T, "Error", "ERR_HTTP2_ERROR", "Failed to initialize HTTP/2 TLS server config");
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }
    fn openClientTlsCfg(copts: *const NodeHttp2Codec.ConnectOpts) ?*NodeHttp2Io.SharedTlsCfg {
        const raw = NodeHttp2Io.jex_tls_cli_cfg_new(if (copts.ca_pem.len > 0) copts.ca_pem.ptr else null, copts.ca_pem.len, if (copts.reject_unauth) 1 else 0, "h2") orelse return failNull(*NodeHttp2Io.SharedTlsCfg, "Error", "ERR_HTTP2_ERROR", "Failed to initialize HTTP/2 TLS client config");
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }
    fn makeAddrObj(addr: std.Io.net.IpAddress) V {
        var buf: [64]u8 = undefined;
        return Collection.make(false, &.{ str("address"), RtHelpers.makeStr(NodeHttp2Io.formatIp(addr, &buf)), str("family"), str(if (addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(addr.getPort())) });
    }
    fn startAccept(args: []const V, err_list: *NetEventList, listen_list: *NetEventList) ?*NodeHttp2Io.AcceptCore {
        const T = *NodeHttp2Io.AcceptCore;
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        const addr = NodeHttp2Io.resolveHost(spec.host, spec.port) catch return failNull(T, "Error", "EADDRNOTAVAIL", "Invalid listen host");
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (err_list.items.items.len == 0) return failNull(T, "Error", code, "Failed to listen on address");
            const ev = makeErrObj(code, "Failed to listen on address");
            defer ev.drop();
            for (err_list.items.items) |it| RtHelpers.scheduleCallback(it.cb, ev);
            return null;
        };
        const ac = NodeHttp2Io.work_alloc.create(NodeHttp2Io.AcceptCore) catch @panic("out of memory");
        ac.* = .{ .bound_addr = net_srv.socket.address, .net_server = net_srv };
        ac.accept_thread = std.Thread.spawn(.{}, NodeHttp2Io.AcceptCore.worker, .{ac}) catch @panic("thread spawn failed");
        if (spec.cb) |cb| listen_list.add(cb, true);
        return ac;
    }
};
