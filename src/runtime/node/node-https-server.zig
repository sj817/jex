// Native node:https server runtime backed by Mbed-TLS (MbedTlsBio) and shared HTTP exchange objects.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const HttpIncoming = _zls.HttpIncoming;
const HttpServerRes = _zls.HttpServerRes;
const MbedTlsBio = _zls.MbedTlsBio;
const NetEventList = _zls.NetEventList;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const PendingExchange = _zls.PendingExchange;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttpsServer = struct {
    const work_alloc = std.heap.smp_allocator;
    const eq = std.mem.eql;
    const max_header_bytes: usize = 64 * 1024;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const srv_ev_names = [_][]const u8{ "listening", "request", "close", "error", "tlsClientError" };
    extern "c" fn jex_tls_conn_read(ptr: *anyopaque, buf: [*]u8, len: usize) c_int;

    const StreamBio = struct {
        stream: std.Io.net.Stream,
        rbuf: [8192]u8 = undefined,
        sr: std.Io.net.Stream.Reader = undefined,

        fn initInPlace(self: *StreamBio, stream: std.Io.net.Stream) void {
            self.stream = stream;
            self.sr = stream.reader(global_io, &self.rbuf);
        }

        fn sendCb(ctx: ?*anyopaque, buf: [*]const u8, len: usize) callconv(.c) c_int {
            const self: *StreamBio = @ptrCast(@alignCast(ctx orelse return -1));
            return MbedTlsBio.sendStream(self.stream, buf, len);
        }

        fn recvCb(ctx: ?*anyopaque, buf: [*]u8, len: usize) callconv(.c) c_int {
            const self: *StreamBio = @ptrCast(@alignCast(ctx orelse return -1));
            if (len == 0) return 0;
            const avail = self.sr.interface.peekGreedy(1) catch |err| {
                return if (err == error.EndOfStream) 0 else -1;
            };
            const take = @min(@min(avail.len, len), 65536);
            @memcpy(buf[0..take], avail[0..take]);
            self.sr.interface.toss(take);
            return @intCast(take);
        }
    };

    const ConnSlot = struct {
        thread: std.Thread = undefined,
        done: std.atomic.Value(bool) = .init(false),
        stream_mutex: std.Io.Mutex = .init,
        stream: ?std.Io.net.Stream = null,
        active_ex: ?*PendingExchange = null,
    };

    const HttpsServer = struct {
        id: u64,
        cfg: *anyopaque,
        listeners: [5]NetEventList = @splat(.{}),
        f: MbedTlsBio.SrvFlags = .{},
        bound_addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
        net_server: ?std.Io.net.Server = null,
        accept_thread: ?std.Thread = null,
        stopping: std.atomic.Value(bool) = .init(false),
        queue_mutex: std.Io.Mutex = .init,
        incoming_queue: std.ArrayList(*PendingExchange) = .empty,
        conn_slots: std.ArrayList(*ConnSlot) = .empty,
        hs_errors: std.atomic.Value(usize) = .init(0),

        fn reapConns(self: *HttpsServer, force: bool) bool {
            var slots: std.ArrayList(*ConnSlot) = .empty;
            defer slots.deinit(work_alloc);
            self.queue_mutex.lockUncancelable(global_io);
            var i: usize = 0;
            while (i < self.conn_slots.items.len) {
                if (force or self.conn_slots.items[i].done.load(.acquire)) {
                    const slot = self.conn_slots.swapRemove(i);
                    if (force) {
                        slot.stream_mutex.lockUncancelable(global_io);
                        if (slot.stream) |st| st.shutdown(global_io, .both) catch {};
                        slot.stream_mutex.unlock(global_io);
                        if (slot.active_ex) |ex| ex.abort();
                    }
                    slots.append(work_alloc, slot) catch @panic("out of memory");
                } else i += 1;
            }
            const idle = self.conn_slots.items.len == 0 and self.incoming_queue.items.len == 0;
            self.queue_mutex.unlock(global_io);
            for (slots.items) |slot| {
                slot.thread.join();
                work_alloc.destroy(slot);
            }
            return idle;
        }

        fn forceStop(self: *HttpsServer) void {
            MbedTlsBio.stopAccept(self);
            self.queue_mutex.lockUncancelable(global_io);
            var queued = self.incoming_queue;
            self.incoming_queue = .empty;
            self.queue_mutex.unlock(global_io);
            for (queued.items) |ex| {
                ex.abort();
                ex.release();
            }
            queued.deinit(work_alloc);
            _ = self.reapConns(true);
        }
    };

    var servers: std.ArrayList(*HttpsServer) = .empty;
    var next_srv_id: u64 = 1;

    fn acceptWorker(srv: *HttpsServer) void {
        while (!srv.stopping.load(.acquire)) {
            const stream = srv.net_server.?.accept(global_io) catch continue;
            if (srv.stopping.load(.acquire)) {
                stream.close(global_io);
                break;
            }
            const slot = work_alloc.create(ConnSlot) catch {
                stream.close(global_io);
                continue;
            };
            slot.* = .{ .stream = stream };
            srv.queue_mutex.lockUncancelable(global_io);
            const spawned = blk: {
                if (srv.stopping.load(.acquire)) break :blk null;
                break :blk std.Thread.spawn(.{}, connWorker, .{ srv, slot, stream }) catch null;
            };
            if (spawned) |t| {
                slot.thread = t;
                srv.conn_slots.append(work_alloc, slot) catch @panic("out of memory");
            } else {
                work_alloc.destroy(slot);
                stream.close(global_io);
            }
            srv.queue_mutex.unlock(global_io);
        }
    }

    fn readMoreTls(ssl: *anyopaque, buf: *std.ArrayList(u8), cap: usize) bool {
        if (buf.items.len >= cap) return false;
        var tmp: [4096]u8 = undefined;
        const rc = jex_tls_conn_read(ssl, &tmp, @min(tmp.len, cap - buf.items.len));
        if (rc <= 0) return false;
        buf.appendSlice(work_alloc, tmp[0..@intCast(rc)]) catch @panic("out of memory");
        return true;
    }

    fn readChunkedBody(ssl: *anyopaque, extra: []const u8, body_out: *[]u8) bool {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(work_alloc);
        buf.appendSlice(work_alloc, extra) catch @panic("out of memory");
        var body: std.ArrayList(u8) = .empty;
        var ok = false;
        defer if (!ok) body.deinit(work_alloc);
        var pos: usize = 0;
        while (true) {
            var line_end = std.mem.indexOfPos(u8, buf.items, pos, "\r\n");
            while (line_end == null) {
                if (!readMoreTls(ssl, &buf, pos + max_header_bytes)) return false;
                line_end = std.mem.indexOfPos(u8, buf.items, pos, "\r\n");
            }
            const raw_line = buf.items[pos..line_end.?];
            const semi = std.mem.indexOfScalar(u8, raw_line, ';') orelse raw_line.len;
            const len_str = std.mem.trim(u8, raw_line[0..semi], " \t");
            const chunk_len = std.fmt.parseInt(usize, len_str, 16) catch return false;
            pos = line_end.? + 2;
            if (chunk_len == 0) {
                while (buf.items.len < pos + 2) if (!readMoreTls(ssl, &buf, pos + max_header_bytes)) break;
                if (buf.items.len >= pos + 2 and !(buf.items[pos] == '\r' and buf.items[pos + 1] == '\n')) {
                    while (std.mem.indexOfPos(u8, buf.items, pos, "\r\n\r\n") == null) {
                        if (!readMoreTls(ssl, &buf, pos + max_header_bytes)) break;
                    }
                }
                break;
            }
            if (chunk_len > max_body_bytes or body.items.len > max_body_bytes - chunk_len) {
                return false;
            }
            while (buf.items.len < pos + chunk_len + 2) {
                if (!readMoreTls(ssl, &buf, pos + chunk_len + 2 + 4096)) return false;
            }
            body.appendSlice(work_alloc, buf.items[pos .. pos + chunk_len]) catch @panic("out of memory");
            pos += chunk_len + 2;
            if (pos >= 8192) {
                const rem = buf.items.len - pos;
                std.mem.copyForwards(u8, buf.items[0..rem], buf.items[pos..]);
                buf.items.len = rem;
                pos = 0;
            }
        }
        ok = true;
        if (body.items.len == 0) {
            body_out.* = &.{};
        } else {
            body_out.* = body.toOwnedSlice(work_alloc) catch @panic("out of memory");
        }

        return true;
    }

    fn readFixedBody(ssl: *anyopaque, extra: []const u8, content_len: usize, body_out: *[]u8) bool {
        if (content_len > max_body_bytes) return false;
        const body = work_alloc.alloc(u8, content_len) catch @panic("out of memory");
        const init_n = @min(extra.len, content_len);
        if (init_n > 0) @memcpy(body[0..init_n], extra[0..init_n]);
        var got: usize = init_n;
        while (got < content_len) {
            const rc = jex_tls_conn_read(ssl, body[got..].ptr, content_len - got);
            if (rc <= 0) {
                work_alloc.free(body);
                return false;
            }
            got += @intCast(rc);
        }
        body_out.* = body;
        return true;
    }

    fn readHttpRequest(ssl: *anyopaque, ex: *PendingExchange) bool {
        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(work_alloc);
        var hdr_end = std.mem.indexOf(u8, raw.items, "\r\n\r\n");
        while (hdr_end == null) {
            if (!readMoreTls(ssl, &raw, max_header_bytes)) return false;
            hdr_end = std.mem.indexOf(u8, raw.items, "\r\n\r\n");
        }
        const head = raw.items[0..hdr_end.?];
        const extra = raw.items[hdr_end.? + 4 ..];
        const first_end = std.mem.indexOf(u8, head, "\r\n") orelse head.len;
        const req_line = head[0..first_end];
        const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse return false;
        const sp2 = std.mem.indexOfScalarPos(u8, req_line, sp1 + 1, ' ') orelse return false;
        ex.method = RtHelpers.dupeBytes(work_alloc, req_line[0..sp1]);
        ex.url = RtHelpers.dupeBytes(work_alloc, req_line[sp1 + 1 .. sp2]);
        const ver: []const u8 = blk: {
            if (eq(u8, req_line[sp2 + 1 ..], "HTTP/1.0")) break :blk "1.0";
            break :blk "1.1";
        };
        ex.http_version = RtHelpers.dupeBytes(work_alloc, ver);
        var content_len: ?usize = null;
        var is_chunked = false;
        var has_expect = false;

        if (first_end + 2 <= head.len) {
            var it = std.mem.splitSequence(u8, head[first_end + 2 ..], "\r\n");
            while (it.next()) |line| {
                const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
                const name = std.mem.trim(u8, line[0..colon], " \t");
                const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
                if (name.len == 0) continue;
                ex.req_headers.append(work_alloc, .{
                    .name = RtHelpers.dupeBytes(work_alloc, name),
                    .value = RtHelpers.dupeBytes(work_alloc, val),
                }) catch @panic("out of memory");
                if (std.ascii.eqlIgnoreCase(name, "content-length")) {
                    content_len = std.fmt.parseInt(usize, val, 10) catch return false;
                } else if (std.ascii.eqlIgnoreCase(name, "transfer-encoding")) {
                    if (std.ascii.findIgnoreCase(val, "chunked") != null) is_chunked = true;
                } else if (std.ascii.eqlIgnoreCase(name, "expect")) {
                    if (std.ascii.findIgnoreCase(val, "100-continue") != null) {
                        has_expect = true;
                    }
                }
            }
        }

        if (has_expect and !MbedTlsBio.writeAll(ssl, "HTTP/1.1 100 Continue\r\n\r\n")) {
            return false;
        }
        if (is_chunked) return readChunkedBody(ssl, extra, &ex.req_body);
        if (content_len) |cl| {
            if (cl > 0) {
                return readFixedBody(ssl, extra, cl, &ex.req_body);
            }
        }

        return true;
    }

    fn writeHttpResponse(ssl: *anyopaque, ex: *const PendingExchange, is_head: bool) void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(work_alloc);
        const phrase = blk: {
            if (ex.status_message.len > 0) break :blk ex.status_message;
            break :blk NodeHttpServer.statusPhrase(ex.status_code);
        };
        var line_buf: [64]u8 = undefined;
        const sl = std.fmt.bufPrint(&line_buf, "HTTP/1.1 {d} ", .{ex.status_code}) catch return;
        out.appendSlice(work_alloc, sl) catch return;
        out.appendSlice(work_alloc, phrase) catch return;
        out.appendSlice(work_alloc, "\r\n") catch return;
        var flags: [3]bool = .{ false, false, false };
        for (ex.res_headers.items) |h| {
            const hdr_keys = .{ "content-length", "transfer-encoding", "connection" };
            inline for (hdr_keys, 0..) |nm, k| {
                flags[k] = flags[k] or std.ascii.eqlIgnoreCase(h.name, nm);
            }
            inline for (.{ h.name, ": ", h.value, "\r\n" }) |part| {
                out.appendSlice(work_alloc, part) catch return;
            }
        }
        const no_body = (ex.status_code >= 100 and ex.status_code < 200) or
            ex.status_code == 204 or ex.status_code == 304;
        if (!flags[0] and !flags[1] and !no_body) {
            const cl = std.fmt.bufPrint(
                &line_buf,
                "Content-Length: {d}\r\n",
                .{ex.res_body.len},
            ) catch return;
            out.appendSlice(work_alloc, cl) catch return;
        }
        if (!flags[2]) out.appendSlice(work_alloc, "Connection: close\r\n") catch return;
        out.appendSlice(work_alloc, "\r\n") catch return;
        if (!is_head and !no_body and ex.res_body.len > 0) {
            out.appendSlice(work_alloc, ex.res_body) catch return;
        }
        _ = MbedTlsBio.writeAll(ssl, out.items);
    }

    fn connWorker(srv: *HttpsServer, slot: *ConnSlot, stream: std.Io.net.Stream) void {
        defer slot.done.store(true, .release);
        defer {
            slot.stream_mutex.lockUncancelable(global_io);
            const s = slot.stream;
            slot.stream = null;
            slot.stream_mutex.unlock(global_io);
            if (s) |st| st.close(global_io);
        }
        var bio: StreamBio = undefined;
        bio.initInPlace(stream);
        const ssl = MbedTlsBio.jex_tls_conn_new(
            srv.cfg,
            null,
            StreamBio.sendCb,
            StreamBio.recvCb,
            &bio,
        ) orelse return;

        defer MbedTlsBio.jex_tls_conn_free(ssl);
        if (MbedTlsBio.jex_tls_conn_handshake(ssl) != 0) {
            _ = srv.hs_errors.fetchAdd(1, .monotonic);
            return;
        }
        const ex = work_alloc.create(PendingExchange) catch @panic("out of memory");
        ex.* = .{};
        defer ex.release();

        defer ex.worker_done.store(true, .release);
        if (!readHttpRequest(ssl, ex)) return;
        const is_head = std.ascii.eqlIgnoreCase(ex.method, "HEAD");
        srv.queue_mutex.lockUncancelable(global_io);
        if (srv.stopping.load(.acquire)) {
            srv.queue_mutex.unlock(global_io);
            return;
        }
        slot.active_ex = ex;
        ex.refs.store(2, .release);
        srv.incoming_queue.append(work_alloc, ex) catch @panic("out of memory");
        srv.queue_mutex.unlock(global_io);

        defer {
            srv.queue_mutex.lockUncancelable(global_io);
            slot.active_ex = null;
            srv.queue_mutex.unlock(global_io);
        }
        ex.mutex.lockUncancelable(global_io);
        while (!ex.res_ready and !ex.aborted) ex.cond.waitUncancelable(global_io, &ex.mutex);
        const ready = ex.res_ready and !ex.aborted;
        ex.mutex.unlock(global_io);

        if (ready) {
            writeHttpResponse(ssl, ex, is_head);
            MbedTlsBio.jex_tls_conn_close(ssl);
            stream.shutdown(global_io, .send) catch {};
        }
    }

    fn findServer(frame: Frame) ?*HttpsServer {
        const id = MbedTlsBio.receiverId(frame, "HttpsServer") orelse {
            return MbedTlsBio.failNull(*HttpsServer, Flow.throwError("TypeError", "Illegal invocation"));
        };
        for (servers.items) |srv| if (srv.id == id) return srv;
        return MbedTlsBio.failNull(*HttpsServer, Flow.throwError("Error", "HTTPS server is closed"));
    }

    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:https requires ARC");
        defer Builtins.release(args);
        const cfg = MbedTlsBio.parseServerTlsCfg(Builtins.arg(args, 0), "http/1.1") orelse return .undef;
        const id = next_srv_id;
        next_srv_id += 1;
        const srv = work_alloc.create(HttpsServer) catch @panic("out of memory");
        srv.* = .{ .id = id, .cfg = cfg };
        if (Builtins.arg(args, 1).isCall()) srv.listeners[1].add(args[1], false);
        servers.append(allocator, srv) catch @panic("out of memory");
        return MbedTlsBio.makeServerObj(NodeHttpsServer, "HttpsServer", 0x4853_0000, id);
    }

    fn dispatchExchange(srv: *HttpsServer, ex: *PendingExchange) void {
        const inc = allocator.create(HttpIncoming) catch @panic("out of memory");
        inc.* = .{
            .method = RtHelpers.dupeBytes(allocator, ex.method),
            .url = RtHelpers.dupeBytes(allocator, ex.url),
            .http_version = RtHelpers.dupeBytes(allocator, ex.http_version),
            .headers_obj = NodeHttpClient.buildHeadersObj(ex.req_headers.items),
            .body = RtHelpers.dupeBytes(allocator, ex.req_body),
        };
        const res = allocator.create(HttpServerRes) catch @panic("out of memory");
        res.* = .{ .exchange = ex };
        const inc_v = Collection.makeHttpIncoming(inc);
        const res_v = Collection.makeHttpServerRes(res);
        defer inc_v.drop();
        defer res_v.drop();
        srv.listeners[1].emit(&.{ inc_v, res_v });
        if (pending == null) inc.flushStreamEvents() else inc.clearListeners();
    }

    fn pump() bool {
        if (pending != null) return false;
        var did = false;
        const snap = allocator.dupe(*HttpsServer, servers.items) catch @panic("out of memory");
        defer allocator.free(snap);
        for (snap) |srv| {
            if (pending != null) break;
            if (srv.f.emit_listening) {
                srv.f.emit_listening = false;
                srv.listeners[0].emit(&.{});
                did = true;
                if (pending != null) break;
            }
            _ = srv.reapConns(false);
            const hs_errs = srv.hs_errors.swap(0, .acq_rel);
            if (hs_errs > 0 and srv.listeners[4].items.items.len > 0) {
                const ev = Collection.make(false, &.{
                    str("name"),    str("Error"),
                    str("message"), str("TLS handshake failed"),
                });
                ev.asCol().is_error = true;
                defer ev.drop();
                for (0..hs_errs) |_| {
                    if (pending != null) break;
                    srv.listeners[4].emit(&.{ev});
                }
                did = true;
            }
            srv.queue_mutex.lockUncancelable(global_io);
            var batch = srv.incoming_queue;
            srv.incoming_queue = .empty;
            srv.queue_mutex.unlock(global_io);
            defer batch.deinit(work_alloc);
            if (batch.items.len > 0) did = true;
            for (batch.items) |ex| if (pending != null) {
                ex.abort();
                ex.release();
            } else dispatchExchange(srv, ex);
            if (srv.reapConns(false) and srv.f.closed and !srv.f.close_emitted and pending == null) {
                srv.f.close_emitted = true;
                srv.listeners[2].emit(&.{});
                NetEventList.clearAll(&srv.listeners);
                did = true;
            }
        }

        return did;
    }

    fn hasPending() bool {
        for (servers.items) |srv| {
            const active = (srv.f.listening and srv.f.refed) or
                srv.f.emit_listening or
                (srv.f.closed and !srv.f.close_emitted) or
                srv.hs_errors.load(.acquire) > 0;
            if (active) {
                return true;
            }
            srv.queue_mutex.lockUncancelable(global_io);
            const busy = srv.conn_slots.items.len > 0 or srv.incoming_queue.items.len > 0;
            srv.queue_mutex.unlock(global_io);
            if (busy) return true;
        }
        return false;
    }

    fn cleanup() void {
        var saved = servers;
        servers = .empty;
        for (saved.items) |srv| {
            srv.forceStop();
            NetEventList.clearAll(&srv.listeners);
            MbedTlsBio.jex_tls_cfg_free(srv.cfg);
            work_alloc.destroy(srv);
        }
        saved.deinit(allocator);
        next_srv_id = 1;
    }
};
