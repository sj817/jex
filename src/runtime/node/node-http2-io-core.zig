// Native node:http2 IO core, connection state, and worker lifecycle.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2Io = _zls.NodeHttp2Io;
const RtHelpers = _zls.RtHelpers;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeHttp2IoCore = struct {
    const Cmd = NodeHttp2Io.Cmd;
    const Ev = NodeHttp2Io.Ev;
    const WinEvHandle = NodeHttp2Io.WinEvHandle;
    const PendingHdrGroup = NodeHttp2Io.PendingHdrGroup;
    const SidMapRow = NodeHttp2Io.SidMapRow;
    const pushList = NodeHttp2Io.pushList;
    const takeList = NodeHttp2Io.takeList;
    const work_alloc = NodeHttp2Io.work_alloc;
    const HdrPair = NodeHttp2Io.HdrPair;
    const JexH2Header = NodeHttp2Io.JexH2Header;

    const resolveHost = NodeHttp2Io.resolveHost;

    const wakeLoop = NodeHttp2Io.wakeLoop;
    const jex_tls_conn_write = NodeHttp2Io.jex_tls_conn_write;
    const jex_tls_conn_read_once = NodeHttp2Io.jex_tls_conn_read_once;
    const jex_tls_conn_close = NodeHttp2Io.jex_tls_conn_close;
    const jex_tls_conn_free = NodeHttp2Io.jex_tls_conn_free;
    const jex_h2_session_take_out = NodeHttp2Io.jex_h2_session_take_out;
    const jex_h2_session_recv = NodeHttp2Io.jex_h2_session_recv;
    const freePayload = NodeHttp2Io.freePayload;
    const writeTcp = NodeHttp2Io.writeTcp;
    const jex_h2_free = NodeHttp2Io.jex_h2_free;
    const empty_byte = NodeHttp2Io.empty_byte;
    const jex_tls_conn_pending = NodeHttp2Io.jex_tls_conn_pending;
    const jex_tls_conn_new = NodeHttp2Io.jex_tls_conn_new;
    const jex_h2_session_want_io = NodeHttp2Io.jex_h2_session_want_io;
    const JexH2Callbacks = NodeHttp2Io.JexH2Callbacks;
    const jex_h2_submit_request = NodeHttp2Io.jex_h2_submit_request;
    const jex_h2_stream_write = NodeHttp2Io.jex_h2_stream_write;
    const tcpRecvTimed = NodeHttp2Io.tcpRecvTimed;
    const tlsSendCb = NodeHttp2Io.tlsSendCb;

    const onHeaderCb = NodeHttp2Io.onHeaderCb;

    const jex_h2_submit_response = NodeHttp2Io.jex_h2_submit_response;
    const jex_h2_submit_rst_stream = NodeHttp2Io.jex_h2_submit_rst_stream;
    const poll_timeout_ms = NodeHttp2Io.poll_timeout_ms;
    const tlsRecvCb = NodeHttp2Io.tlsRecvCb;
    const onHeadersDoneCb = NodeHttp2Io.onHeadersDoneCb;
    const onDataCb = NodeHttp2Io.onDataCb;
    const onStreamCloseCb = NodeHttp2Io.onStreamCloseCb;
    const onGoawayCb = NodeHttp2Io.onGoawayCb;
    const onSettingsCb = NodeHttp2Io.onSettingsCb;
    const onPingCb = NodeHttp2Io.onPingCb;
    const jex_h2_submit_goaway = NodeHttp2Io.jex_h2_submit_goaway;
    const jex_h2_submit_settings = NodeHttp2Io.jex_h2_submit_settings;
    const jex_h2_submit_ping = NodeHttp2Io.jex_h2_submit_ping;
    const jex_h2_session_new_client = NodeHttp2Io.jex_h2_session_new_client;
    const jex_h2_session_new_server = NodeHttp2Io.jex_h2_session_new_server;
    const jex_h2_session_free = NodeHttp2Io.jex_h2_session_free;
    const jex_h2_submit_push_promise = NodeHttp2Io.jex_h2_submit_push_promise;
    const jex_tls_conn_handshake = NodeHttp2Io.jex_tls_conn_handshake;
    const onEndStreamCb = NodeHttp2Io.onEndStreamCb;
    const onRstStreamCb = NodeHttp2Io.onRstStreamCb;
    const jex_tls_conn_alpn = NodeHttp2Io.jex_tls_conn_alpn;
    const onCloseCb = NodeHttp2Io.onCloseCb;
    const onPushPromiseCb = NodeHttp2Io.onPushPromiseCb;
    const onAltSvcCb = NodeHttp2Io.onAltSvcCb;
    const jex_h2_session_new = NodeHttp2Io.jex_h2_session_new;
    const builtin = @import("builtin");

    const ConnCore = struct {
        const Flags =
            packed struct {
                is_server: bool = false,
                is_tls: bool = false,
                closing_graceful: bool = false,
                enable_push: bool = true,
            };
        f: Flags = .{},
        tls_cfg: ?*NodeHttp2Io.SharedTlsCfg = null,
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

        fn hasPendingCmds(self: *ConnCore) bool {
            self.cmd_mutex.lockUncancelable(global_io);
            defer self.cmd_mutex.unlock(global_io);
            return self.cmds.items.len > 0;
        }

        fn pushEv(self: *ConnCore, ev: Ev) void {
            pushList(Ev, &self.ev_mutex, &self.evs, ev);
            wakeLoop();
        }

        fn failEv(self: *ConnCore, msg: []const u8) void {
            if (!self.stopping.load(.acquire)) {
                self.pushEv(.{ .kind = .err, .data = RtHelpers.dupeBytes(work_alloc, msg) });
            }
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
            for (self.pending_hdrs.items) |*g| NodeHttp2Codec.freePairs(
                work_alloc,
                g.items.toOwnedSlice(work_alloc) catch @panic("out of memory"),
            );
            inline for (.{ &self.pending_hdrs, &self.sid_map, &self.seen_sids }) |l| {
                l.deinit(work_alloc);
                l.* = .empty;
            }
        }

        fn mapSid(self: *const ConnCore, id: i32, to_real: bool) i32 {
            if (self.f.is_server) return id;
            for (self.sid_map.items) |row| {
                const match_id = if (to_real)
                    row.local_id == id
                else
                    row.real_id == id;
                if (match_id)
                    return if (to_real) row.real_id else row.local_id;
            }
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
            if (out_len == 0 or out_ptr == null) {
                return true;
            }
            return self.writeWire(out_ptr.?[0..out_len]);
        }

        fn submitHeadersCmd(self: *ConnCore, cmd: *const Cmd) void {
            const sess = self.h2_sess orelse return;
            var stack_hdrs: [32]JexH2Header = undefined;
            const heap_hdrs: ?[]JexH2Header = if (cmd.headers.len > stack_hdrs.len) work_alloc.alloc(
                JexH2Header,
                cmd.headers.len,
            ) catch @panic("out of memory") else null;
            defer if (heap_hdrs) |h| work_alloc.free(h);
            const dst: []JexH2Header = if (heap_hdrs) |h|
                h
            else
                stack_hdrs[0..cmd.headers.len];
            for (cmd.headers, 0..) |p, i| {
                dst[i] = .{
                    .name = if (p.name.len > 0) p.name.ptr else &empty_byte,
                    .name_len = p.name.len,
                    .value = if (p.value.len > 0) p.value.ptr else &empty_byte,
                    .value_len = p.value.len,
                };
            }
            const ptr: [*]const JexH2Header = if (dst.len > 0)
                dst.ptr
            else
                &stack_hdrs;
            const es: c_int = if (cmd.end_stream) 1 else 0;

            switch (cmd.kind) {
                .req => {
                    const sid = jex_h2_submit_request(sess, ptr, dst.len, es);
                    if (sid > 0) {
                        self.sid_map.append(
                            work_alloc,
                            .{ .local_id = cmd.local_id, .real_id = sid },
                        ) catch @panic("out of memory");
                        self.open_streams += 1;
                    } else self.pushEv(.{ .kind = .stream_close, .stream_id = cmd.local_id, .code = 2 });
                },
                .resp => _ = jex_h2_submit_response(sess, cmd.local_id, ptr, dst.len, es),
                .push_promise => {
                    const pid = jex_h2_submit_push_promise(sess, cmd.local_id, ptr, dst.len);
                    if (pid > 0) {
                        self.open_streams += 1;
                        self.pushEv(.{
                            .kind = .push_result,
                            .stream_id = pid,
                            .last_sid = @intCast(cmd.code),
                        });
                    } else {
                        const err_code: u32 = if (pid < 0) @intCast(-pid) else 2;
                        self.pushEv(.{
                            .kind = .push_result,
                            .stream_id = 0,
                            .last_sid = @intCast(cmd.code),
                            .code = err_code,
                        });
                    }
                },
                else => unreachable,
            }
        }

        fn processCmds(self: *ConnCore) bool {
            const sess = self.h2_sess orelse return false;
            var batch = takeList(Cmd, &self.cmd_mutex, &self.cmds);
            defer batch.deinit(work_alloc);
            for (batch.items) |*cmd| {
                defer freePayload(cmd.headers, cmd.data);
                switch (cmd.kind) {
                    .req, .resp, .push_promise => self.submitHeadersCmd(cmd),
                    .write => _ = jex_h2_stream_write(
                        sess,
                        self.mapSid(cmd.local_id, true),
                        if (cmd.data.len > 0) cmd.data.ptr else &empty_byte,
                        cmd.data.len,
                        if (cmd.end_stream) 1 else 0,
                    ),
                    .rst => _ = jex_h2_submit_rst_stream(sess, self.mapSid(cmd.local_id, true), cmd.code),
                    .goaway => _ = jex_h2_submit_goaway(sess, cmd.code),
                    .close => if (!self.f.closing_graceful) {
                        self.f.closing_graceful = true;
                        _ = jex_h2_submit_goaway(sess, 0);
                    },
                }
            }
            return batch.items.len > 0;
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
            if (self.feedRecv(rbuf[0..@intCast(n)])) {
                return .ok;
            }
            return .eof;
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
            const addr = resolveHost(
                self.target_host,
                self.target_port,
            ) catch return self.failTcp("Failed to resolve host");
            return addr.connect(
                global_io,
                .{ .mode = .stream, .protocol = .tcp },
            ) catch return self.failTcp("connect ECONNREFUSED");
        }

        fn setupTls(self: *ConnCore, rc_out: *c_int) ?[]u8 {
            const cfg = self.tls_cfg orelse return null;
            const sni_z: ?[:0]u8 = if (!self.f.is_server and self.sni_host.len > 0)
                work_alloc.dupeZ(u8, self.sni_host) catch @panic("out of memory")
            else
                null;
            defer if (sni_z) |sz| work_alloc.free(sz);
            const tc = jex_tls_conn_new(
                cfg.ptr,
                if (sni_z) |sz| sz.ptr else null,
                tlsSendCb,
                tlsRecvCb,
                self,
            ) orelse return null;
            self.tls_conn = tc;
            const rc = jex_tls_conn_handshake(tc);
            if (rc != 0) {
                rc_out.* = rc;
                return null;
            }
            return RtHelpers.dupeBytes(work_alloc, if (jex_tls_conn_alpn(tc)) |p|
                std.mem.span(p)
            else
                "");
        }

        fn finishGraceful(self: *ConnCore) void {
            if (self.tls_conn) |tc| jex_tls_conn_close(tc);
            if (self.tcp_stream) |tcp| tcp.shutdown(global_io, .send) catch {};
        }

        fn runLoop(self: *ConnCore) void {
            if (!self.flushOut()) return;
            var rbuf: [16384]u8 = undefined;
            while (!self.stopping.load(.acquire)) {
                const had_cmds = self.processCmds();
                if (!self.flushOut()) break;
                if (had_cmds) wakeLoop();
                if (self.f.closing_graceful and self.open_streams == 0) {
                    return self.finishGraceful();
                }
                if (self.hasPendingCmds()) continue;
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
                const mask = std.os.windows.ACCESS_MASK.Specific.Event.ALL_ACCESS;
                if (std.os.windows.ntdll.NtCreateEvent(
                    &ev_h,
                    mask,
                    null,
                    .Synchronization,
                    .FALSE,
                ) != .SUCCESS) {
                    return self.failEv("Failed to create wait event");
                }
                self.win_ev = ev_h;
            }

            defer if (builtin.os.tag == .windows)
                if (self.win_ev) |ev_h| {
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
                const emsg = std.fmt.bufPrint(
                    &ebuf,
                    "TLS handshake failed ({d})",
                    .{hs_rc},
                ) catch "TLS handshake failed";
                return self.failEv(emsg);
            }) else &.{};
            self.pushEv(.{ .kind = .connected, .data = alpn_owned });
            const cbs: JexH2Callbacks = .{
                .on_header = onHeaderCb,
                .on_headers_done = onHeadersDoneCb,
                .on_data = onDataCb,
                .on_end_stream = onEndStreamCb,
                .on_close = onCloseCb,
                .on_goaway = onGoawayCb,
                .on_push_promise = onPushPromiseCb,
                .on_settings = onSettingsCb,
            };
            self.h2_sess = jex_h2_session_new(
                if (self.f.is_server) 1 else 0,
                if (self.f.enable_push) 1 else 0,
                &cbs,
                self,
            ) orelse return;

            defer {
                jex_h2_session_free(self.h2_sess);
                self.h2_sess = null;
            }
            self.runLoop();
        }
    };
};
