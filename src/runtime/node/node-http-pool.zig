// Native node:http Keep-Alive connection pool (HttpAgentPool) and HTTP/HTTPS wire workers (HttpWireClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const HttpClientRuntime = _zls.HttpClientRuntime;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
const TlsStream = _zls.TlsStream;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const HttpAgentPool = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_total_idle: usize = 512;
    const max_idle_ns: i96 = 60 * std.time.ns_per_s;
    const IdleEntry = struct { agent_id: u64, host: []u8, port: u16, stream: std.Io.net.Stream, idle_since_ns: i96 };
    const ActiveSlot = struct { agent_id: u64, host: []u8, port: u16, count: usize };

    var mutex: std.Io.Mutex = .init;
    var cond: std.Io.Condition = .init;
    var idle: std.ArrayList(IdleEntry) = .empty;
    var active: std.ArrayList(ActiveSlot) = .empty;
    var idle_count: std.atomic.Value(usize) = .init(0);
    var shutting_down: bool = false;

    fn keyEq(a_id: u64, a_h: []const u8, a_p: u16, b_id: u64, b_h: []const u8, b_p: u16) bool {
        return a_id == b_id and a_p == b_p and std.ascii.eqlIgnoreCase(a_h, b_h);
    }
    fn closeStreamQuiet(s: std.Io.net.Stream) void {
        s.shutdown(global_io, .both) catch {};
        s.close(global_io);
    }
    fn dropIdle(ent: IdleEntry) void {
        closeStreamQuiet(ent.stream);
        work_alloc.free(ent.host);
    }
    fn isSocketDead(s: std.Io.net.Stream) bool {
        if (comptime @import("builtin").os.tag == .windows) {
            const w = std.os.windows;
            const PollHandle = extern struct { handle: w.HANDLE, events: u32, status: i32 };
            const PollInfo = extern struct { timeout: i64, count: u32, unique: u32, handles: [1]PollHandle };
            var ev: w.HANDLE = undefined;
            if (w.ntdll.NtCreateEvent(&ev, @bitCast(@as(u32, 0x1F0003)), null, .Synchronization, .FALSE) != .SUCCESS) return false;
            defer _ = w.ntdll.NtClose(ev);
            var pi: PollInfo = .{ .timeout = 0, .count = 1, .unique = 0, .handles = .{.{ .handle = s.socket.handle, .events = 0x119, .status = 0 }} };
            var iosb: w.IO_STATUS_BLOCK = std.mem.zeroes(w.IO_STATUS_BLOCK);
            var pst = w.ntdll.NtDeviceIoControlFile(s.socket.handle, ev, null, null, &iosb, w.IOCTL.AFD.POLL, &pi, @sizeOf(PollInfo), &pi, @sizeOf(PollInfo));
            if (pst == .PENDING) {
                _ = w.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
                pst = iosb.u.Status;
            }
            if (pst == .TIMEOUT) return false;
            return pst != .SUCCESS or (pi.count > 0 and (pi.handles[0].events & 0x119) != 0);
        }
        var pfd = [1]std.posix.pollfd{.{ .fd = s.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        const n = std.posix.poll(&pfd, 0) catch return true;
        return n > 0 and (pfd[0].revents & (std.posix.POLL.IN | std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL)) != 0;
    }
    fn findActiveLocked(id: u64, host: []const u8, port: u16) ?usize {
        for (active.items, 0..) |it, i| if (keyEq(it.agent_id, it.host, it.port, id, host, port)) return i;
        return null;
    }
    fn acquireSlot(id: u64, host: []const u8, port: u16, max_sockets: usize) !void {
        if (max_sockets == std.math.maxInt(usize)) return;
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        while (!shutting_down) {
            const idx_opt = findActiveLocked(id, host, port);
            if ((if (idx_opt) |idx| active.items[idx].count else 0) < max_sockets) {
                if (idx_opt) |idx| active.items[idx].count += 1 else active.append(work_alloc, .{ .agent_id = id, .host = work_alloc.dupe(u8, host) catch @panic("out of memory"), .port = port, .count = 1 }) catch @panic("out of memory");
                return;
            }
            cond.waitUncancelable(global_io, &mutex);
        }
        return error.ConnectionResetByPeer;
    }
    fn releaseSlot(id: u64, host: []const u8, port: u16, max_sockets: usize) void {
        if (max_sockets == std.math.maxInt(usize)) return;
        mutex.lockUncancelable(global_io);
        if (findActiveLocked(id, host, port)) |idx| {
            if (active.items[idx].count <= 1) work_alloc.free(active.swapRemove(idx).host) else active.items[idx].count -= 1;
        }
        cond.broadcast(global_io);
        mutex.unlock(global_io);
    }
    fn pruneIdleLocked(now: i96) void {
        var i: usize = 0;
        while (i < idle.items.len) {
            if (now - idle.items[i].idle_since_ns > max_idle_ns or isSocketDead(idle.items[i].stream)) dropIdle(idle.orderedRemove(i)) else i += 1;
        }
        idle_count.store(idle.items.len, .release);
    }
    fn reapDead() void {
        if (idle_count.load(.acquire) == 0) return;
        mutex.lockUncancelable(global_io);
        pruneIdleLocked(std.Io.Clock.awake.now(global_io).nanoseconds);
        mutex.unlock(global_io);
    }
    fn acquire(id: u64, host: []const u8, port: u16, fifo: bool) ?std.Io.net.Stream {
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        if (shutting_down) return null;
        pruneIdleLocked(std.Io.Clock.awake.now(global_io).nanoseconds);
        var found: ?usize = null;
        for (idle.items, 0..) |it, i| if (keyEq(it.agent_id, it.host, it.port, id, host, port) and (found == null or !fifo)) {
            found = i;
        };
        const ent = idle.orderedRemove(found orelse return null);
        idle_count.store(idle.items.len, .release);
        work_alloc.free(ent.host);
        return ent.stream;
    }
    fn release(id: u64, host: []const u8, port: u16, stream: std.Io.net.Stream, max_free: usize) void {
        if (max_free == 0) return closeStreamQuiet(stream);
        var close_now = false;
        mutex.lockUncancelable(global_io);
        if (shutting_down or idle.items.len >= max_total_idle) close_now = true else {
            var count: usize = 0;
            for (idle.items) |it| count += @intFromBool(keyEq(it.agent_id, it.host, it.port, id, host, port));
            if (count >= max_free) close_now = true else {
                idle.append(work_alloc, .{ .agent_id = id, .host = work_alloc.dupe(u8, host) catch @panic("out of memory"), .port = port, .stream = stream, .idle_since_ns = std.Io.Clock.awake.now(global_io).nanoseconds }) catch @panic("out of memory");
                idle_count.store(idle.items.len, .release);
            }
        }
        mutex.unlock(global_io);
        if (close_now) closeStreamQuiet(stream);
    }
    fn destroyAgent(id: u64) void {
        mutex.lockUncancelable(global_io);
        var i: usize = 0;
        while (i < idle.items.len) if (idle.items[i].agent_id == id) dropIdle(idle.orderedRemove(i)) else {
            i += 1;
        };
        idle_count.store(idle.items.len, .release);
        mutex.unlock(global_io);
    }
    fn beginShutdown() void {
        mutex.lockUncancelable(global_io);
        shutting_down = true;
        cond.broadcast(global_io);
        mutex.unlock(global_io);
    }
    fn cleanup() void {
        mutex.lockUncancelable(global_io);
        var saved_idle = idle;
        idle = .empty;
        idle_count.store(0, .release);
        var saved_active = active;
        active = .empty;
        shutting_down = false;
        cond.broadcast(global_io);
        mutex.unlock(global_io);
        for (saved_idle.items) |ent| dropIdle(ent);
        saved_idle.deinit(work_alloc);
        for (saved_active.items) |slot| work_alloc.free(slot.host);
        saved_active.deinit(work_alloc);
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
    fn connectTcp(host: []const u8, port: u16) !std.Io.net.Stream {
        return try (try resolveHost(host, port)).connect(global_io, .{ .mode = .stream, .protocol = .tcp });
    }
};

pub const HttpWireClient = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_head_line: usize = 64 * 1024;
    const max_replay_bytes: usize = 1024 * 1024;
    const ResMeta = struct { content_length: ?usize = null, chunked: bool = false, conn_close: bool = false, conn_keep: bool = false, is_http10: bool = false };

    const BufReader = struct {
        r: *std.Io.Reader,
        sr: ?*std.Io.net.Stream.Reader = null,
        bytes_read: usize = 0,
        fn peek(self: *BufReader) ![]const u8 {
            return self.r.peekGreedy(1) catch |err| if (err == error.EndOfStream) error.EndOfStream else (if (self.sr) |s| s.err else null) orelse error.ConnectionResetByPeer;
        }
        fn toss(self: *BufReader, n: usize) void {
            self.r.toss(n);
            self.bytes_read += n;
        }
        fn readLine(self: *BufReader, out: *std.ArrayList(u8), max_len: usize) !void {
            out.clearRetainingCapacity();
            while (out.items.len < max_len) {
                const avail = try self.peek();
                if (std.mem.indexOfScalar(u8, avail, '\n')) |nl| {
                    if (out.items.len + nl > max_len) return error.InvalidFormat;
                    put(out, avail[0..nl]);
                    self.toss(nl + 1);
                    if (out.items.len > 0 and out.items[out.items.len - 1] == '\r') out.items.len -= 1;
                    return;
                }
                const take = @min(avail.len, max_len - out.items.len);
                put(out, avail[0..take]);
                self.toss(take);
            }
            return error.InvalidFormat;
        }
        fn readExact(self: *BufReader, dst: []u8) !void {
            var pos: usize = 0;
            while (pos < dst.len) {
                const avail = try self.peek();
                const take = @min(avail.len, dst.len - pos);
                @memcpy(dst[pos..][0..take], avail[0..take]);
                self.toss(take);
                pos += take;
            }
        }
    };

    fn put(out: *std.ArrayList(u8), s: []const u8) void {
        out.appendSlice(work_alloc, s) catch @panic("out of memory");
    }
    fn hasToken(value: []const u8, token: []const u8) bool {
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " \t"), token)) return true;
        return false;
    }
    fn writeVec(stream: std.Io.net.Stream, vecs: [][]const u8) !void {
        var wbuf: [4096]u8 = undefined;
        var sw = stream.writer(global_io, &wbuf);
        sw.interface.writeVecAll(vecs) catch return sw.err orelse error.ConnectionResetByPeer;
        sw.interface.flush() catch return sw.err orelse error.ConnectionResetByPeer;
    }
    fn appendReplay(replay: *std.ArrayList(u8), can_replay: *bool, vecs: []const []const u8) void {
        if (!can_replay.*) return;
        var add: usize = 0;
        for (vecs) |v| add += v.len;
        if (replay.items.len + add > max_replay_bytes) {
            can_replay.* = false;
            replay.clearAndFree(work_alloc);
        } else for (vecs) |v| put(replay, v);
    }
    fn buildRequestHead(job: *const HttpClientRuntime.ClientJob, uri: std.Uri, def_port: u16, force_close: bool, body_len: usize, req_close: *bool) []u8 {
        var out: std.ArrayList(u8) = .empty;
        inline for (.{ job.method, " ", if (uri.path.percent_encoded.len > 0) uri.path.percent_encoded else "/" }) |p| put(&out, p);
        if (uri.query) |q| inline for (.{ "?", q.percent_encoded }) |p| put(&out, p);
        put(&out, " HTTP/1.1\r\n");
        var f: [4]bool = .{ false, false, false, false };
        const keep = !force_close and job.agent.use_pool and job.agent.keep_alive;
        req_close.* = !keep;
        for (job.req_headers.items) |h| {
            inline for (.{ "host", "connection", "content-length", "transfer-encoding" }, 0..) |nm, k| f[k] = f[k] or std.ascii.eqlIgnoreCase(h.name, nm);
            if (std.ascii.eqlIgnoreCase(h.name, "connection")) req_close.* = force_close or hasToken(h.value, "close");
        }
        var nbuf: [32]u8 = undefined;
        if (!f[0]) {
            const v6 = std.mem.indexOfScalar(u8, job.host, ':') != null;
            inline for (.{ "Host: ", if (v6) "[" else "", job.host, if (v6) "]" else "" }) |p| put(&out, p);
            if (job.port != def_port) inline for (.{ ":", std.fmt.bufPrint(&nbuf, "{d}", .{job.port}) catch unreachable }) |p| put(&out, p);
            put(&out, "\r\n");
        }
        if (!f[1] or force_close) put(&out, if (keep) "Connection: keep-alive\r\n" else "Connection: close\r\n");
        for (job.req_headers.items) |h| if (!(force_close and std.ascii.eqlIgnoreCase(h.name, "connection"))) inline for (.{ h.name, ": ", h.value, "\r\n" }) |p| put(&out, p);
        if (!force_close and job.use_chunked) {
            if (!f[3]) put(&out, "Transfer-Encoding: chunked\r\n");
        } else if ((force_close or job.direct_end) and !f[2] and !f[3]) {
            if (body_len > 0 or (!force_close and (std.ascii.eqlIgnoreCase(job.method, "POST") or std.ascii.eqlIgnoreCase(job.method, "PUT") or std.ascii.eqlIgnoreCase(job.method, "PATCH")))) {
                inline for (.{ "Content-Length: ", std.fmt.bufPrint(&nbuf, "{d}", .{body_len}) catch unreachable, "\r\n" }) |p| put(&out, p);
            }
        }
        put(&out, "\r\n");
        return out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }
    fn retryFreshSocket(job: *HttpClientRuntime.ClientJob, stream: *std.Io.net.Stream, reused: *bool, head: []const u8, replay: []const u8) !void {
        job.setActiveStream(null);
        HttpAgentPool.closeStreamQuiet(stream.*);
        reused.* = false;
        job.reused_socket.store(false, .release);
        if (job.isAborted()) return error.ConnectionResetByPeer;
        stream.* = try HttpAgentPool.connectTcp(job.host, job.port);
        job.setActiveStream(stream.*);
        var vecs = [2][]const u8{ head, replay };
        try writeVec(stream.*, if (replay.len > 0) &vecs else vecs[0..1]);
    }
    fn writeSeg(job: *HttpClientRuntime.ClientJob, stream: *std.Io.net.Stream, reused: *bool, head: []const u8, replay: *std.ArrayList(u8), can_replay: *bool, vecs: [][]const u8) !void {
        if (reused.*) appendReplay(replay, can_replay, vecs);
        writeVec(stream.*, vecs) catch |err| if (reused.* and can_replay.* and !job.isAborted()) try retryFreshSocket(job, stream, reused, head, replay.items) else return err;
    }
    fn sendAndStream(job: *HttpClientRuntime.ClientJob, stream: *std.Io.net.Stream, reused: *bool, head: []const u8, replay: *std.ArrayList(u8), can_replay: *bool) !void {
        var hv = [1][]const u8{head};
        writeVec(stream.*, &hv) catch |err| if (reused.* and can_replay.* and !job.isAborted()) try retryFreshSocket(job, stream, reused, head, &.{}) else return err;
        while (true) {
            job.stream_mutex.lockUncancelable(global_io);
            while (job.write_chunks.items.len == 0 and !job.write_ended and !job.aborted) job.stream_cond.waitUncancelable(global_io, &job.stream_mutex);
            const ab = job.aborted;
            var batch = job.write_chunks;
            job.write_chunks = .empty;
            const ended = job.write_ended;
            job.stream_mutex.unlock(global_io);
            defer {
                for (batch.items) |c| RtHelpers.freeBytes(work_alloc, c);
                batch.deinit(work_alloc);
            }
            if (ab) return error.ConnectionResetByPeer;
            for (batch.items) |data| if (data.len > 0) {
                var hbuf: [24]u8 = undefined;
                if (!job.use_chunked) {
                    var dv = [1][]const u8{data};
                    try writeSeg(job, stream, reused, head, replay, can_replay, &dv);
                } else {
                    var cv = [3][]const u8{ std.fmt.bufPrint(&hbuf, "{x}\r\n", .{data.len}) catch unreachable, data, "\r\n" };
                    try writeSeg(job, stream, reused, head, replay, can_replay, &cv);
                }
            };
            if (ended) {
                if (job.use_chunked) {
                    var zv = [1][]const u8{"0\r\n\r\n"};
                    try writeSeg(job, stream, reused, head, replay, can_replay, &zv);
                }
                return;
            }
        }
    }
    fn parseHdrLine(ln: []const u8, meta: *ResMeta, job: *HttpClientRuntime.ClientJob, save: bool) void {
        const col = std.mem.indexOfScalar(u8, ln, ':') orelse return;
        const k = std.mem.trim(u8, ln[0..col], " \t");
        const v = std.mem.trim(u8, ln[col + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(k, "transfer-encoding") and hasToken(v, "chunked")) meta.chunked = true;
        if (std.ascii.eqlIgnoreCase(k, "content-length")) if (std.fmt.parseInt(usize, v, 10)) |cl| {
            meta.content_length = cl;
        } else |_| {};
        if (std.ascii.eqlIgnoreCase(k, "connection")) {
            meta.conn_close = meta.conn_close or hasToken(v, "close");
            meta.conn_keep = meta.conn_keep or hasToken(v, "keep-alive");
        }
        if (save) job.res_headers.append(work_alloc, .{ .name = NodeHttpClient.dupeBytes(work_alloc, k), .value = NodeHttpClient.dupeBytes(work_alloc, v) }) catch @panic("out of memory");
    }
    fn parseResponseHead(reader: *BufReader, job: *HttpClientRuntime.ClientJob) !ResMeta {
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(work_alloc);
        while (true) {
            reader.readLine(&line, max_head_line) catch |err| return if (reader.bytes_read == 0) error.StaleSocket else err;
            if (line.items.len == 0) continue;
            const sp1 = std.mem.indexOfScalar(u8, line.items, ' ') orelse return error.InvalidFormat;
            const rest = std.mem.trimStart(u8, line.items[sp1 + 1 ..], " ");
            const sp2 = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
            const code = std.fmt.parseInt(u16, rest[0..sp2], 10) catch return error.InvalidFormat;
            const is_10 = std.mem.endsWith(u8, line.items[0..sp1], "1.0");
            var meta: ResMeta = .{ .is_http10 = is_10 };
            NodeHttpClient.freePairs(work_alloc, &job.res_headers);
            job.res_headers = .empty;
            while (true) {
                try reader.readLine(&line, max_head_line);
                if (line.items.len == 0) break;
                parseHdrLine(line.items, &meta, job, code >= 200);
            }
            if (code >= 200) {
                RtHelpers.freeBytes(work_alloc, job.http_version);
                RtHelpers.freeBytes(work_alloc, job.status_message);
                job.http_version = NodeHttpClient.dupeBytes(work_alloc, if (is_10) "1.0" else "1.1");
                job.status_code = code;
                job.status_message = NodeHttpClient.dupeBytes(work_alloc, if (sp2 < rest.len) std.mem.trimStart(u8, rest[sp2 + 1 ..], " ") else "");
                return meta;
            }
        }
    }
    fn readResponseBody(reader: *BufReader, job: *HttpClientRuntime.ClientJob, meta: ResMeta) !bool {
        const limit = HttpClientRuntime.max_body_bytes;
        if (std.ascii.eqlIgnoreCase(job.method, "HEAD") or job.status_code == 204 or job.status_code == 304) return true;
        if (meta.content_length) |cl| if (!meta.chunked) {
            if (cl > limit) return error.InvalidFormat;
            if (cl > 0) {
                const buf = work_alloc.alloc(u8, cl) catch @panic("out of memory");
                errdefer work_alloc.free(buf);
                try reader.readExact(buf);
                job.res_body = buf;
            }
            return true;
        };
        var body: std.ArrayList(u8) = .empty;
        errdefer body.deinit(work_alloc);
        if (meta.chunked) {
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(work_alloc);
            while (true) {
                try reader.readLine(&line, max_head_line);
                const sz = std.fmt.parseInt(usize, std.mem.trim(u8, std.mem.sliceTo(line.items, ';'), " \t"), 16) catch return error.InvalidFormat;
                if (sz == 0) {
                    while (true) {
                        try reader.readLine(&line, max_head_line);
                        if (line.items.len == 0) break;
                    }
                    job.res_body = body.toOwnedSlice(work_alloc) catch @panic("out of memory");
                    return true;
                }
                if (body.items.len + sz > limit) return error.InvalidFormat;
                const prev = body.items.len;
                body.resize(work_alloc, prev + sz) catch @panic("out of memory");
                try reader.readExact(body.items[prev..][0..sz]);
                try reader.readLine(&line, 16);
            }
        }
        while (body.items.len < limit) {
            const avail = reader.peek() catch |err| if (err == error.EndOfStream) break else return err;
            const take = @min(avail.len, limit - body.items.len);
            put(&body, avail[0..take]);
            reader.toss(take);
        }
        job.res_body = body.toOwnedSlice(work_alloc) catch @panic("out of memory");
        return false;
    }
    fn executePlainHttp(job: *HttpClientRuntime.ClientJob, uri: std.Uri) void {
        const ag = job.agent;
        if (ag.use_pool) HttpAgentPool.acquireSlot(ag.agent_id, job.host, job.port, ag.max_sockets) catch |err| return HttpClientRuntime.setJobErr(job, err);
        defer if (ag.use_pool) HttpAgentPool.releaseSlot(ag.agent_id, job.host, job.port, ag.max_sockets);
        var reused = false;
        var stream: std.Io.net.Stream = blk: {
            if (job.pre_stream) |ps| {
                job.pre_stream = null;
                reused = true;
                break :blk ps;
            }
            if (ag.use_pool and ag.keep_alive) if (HttpAgentPool.acquire(ag.agent_id, job.host, job.port, ag.fifo)) |p| {
                reused = true;
                break :blk p;
            };
            break :blk HttpAgentPool.connectTcp(job.host, job.port) catch |err| return HttpClientRuntime.setJobErr(job, err);
        };
        var keep_stream = false;
        job.reused_socket.store(reused, .release);
        job.setActiveStream(stream);
        defer {
            job.setActiveStream(null);
            if (!keep_stream) HttpAgentPool.closeStreamQuiet(stream);
        }
        var req_close = true;
        const head = buildRequestHead(job, uri, 80, false, job.initial_body_len, &req_close);
        defer work_alloc.free(head);
        var replay: std.ArrayList(u8) = .empty;
        defer replay.deinit(work_alloc);
        var can_replay = true;
        sendAndStream(job, &stream, &reused, head, &replay, &can_replay) catch |err| return HttpClientRuntime.setJobErr(job, err);
        var rbuf: [16384]u8 = undefined;
        var sr = stream.reader(global_io, &rbuf);
        var reader: BufReader = .{ .r = &sr.interface, .sr = &sr };
        const meta = parseResponseHead(&reader, job) catch |err| blk: {
            if (err == error.StaleSocket and reused and can_replay and !job.isAborted()) {
                retryFreshSocket(job, &stream, &reused, head, replay.items) catch |e2| return HttpClientRuntime.setJobErr(job, e2);
                sr = stream.reader(global_io, &rbuf);
                reader = .{ .r = &sr.interface, .sr = &sr };
                break :blk parseResponseHead(&reader, job) catch |e3| return HttpClientRuntime.setJobErr(job, e3);
            }
            return HttpClientRuntime.setJobErr(job, err);
        };
        const clean = readResponseBody(&reader, job, meta) catch |err| return HttpClientRuntime.setJobErr(job, err);
        job.ok = true;
        if (ag.use_pool and ag.keep_alive and !req_close and !meta.conn_close and (!meta.is_http10 or meta.conn_keep) and clean and sr.interface.buffered().len == 0 and !job.isAborted()) {
            job.setActiveStream(null);
            keep_stream = true;
            HttpAgentPool.release(ag.agent_id, job.host, job.port, stream, ag.max_free_sockets);
        }
    }
    fn executeTls(job: *HttpClientRuntime.ClientJob, uri: std.Uri, req_body: []const u8) void {
        if (comptime !feat.tls) unreachable else {
            const is_ip = (std.Io.net.IpAddress.parse(job.host, 0) catch null) != null;
            const tls = TlsStream.connect(job.host, job.port, if (job.servername.len > 0) job.servername else if (is_ip) "" else job.host, job.reject_unauth, if (job.ca_pem.len > 0) job.ca_pem else null) catch |err| return HttpClientRuntime.setJobErr(job, err);
            defer tls.closeAndDeinit();
            var dummy = true;
            const head = buildRequestHead(job, uri, 443, true, req_body.len, &dummy);
            defer work_alloc.free(head);
            tls.writeAll(head) catch |err| return HttpClientRuntime.setJobErr(job, err);
            if (req_body.len > 0) tls.writeAll(req_body) catch |err| return HttpClientRuntime.setJobErr(job, err);
            var reader: BufReader = .{ .r = &tls.client.reader };
            const meta = parseResponseHead(&reader, job) catch |err| return HttpClientRuntime.setJobErr(job, err);
            _ = readResponseBody(&reader, job, meta) catch |err| return HttpClientRuntime.setJobErr(job, err);
            job.ok = true;
        }
    }
    fn executeStdHttps(job: *HttpClientRuntime.ClientJob, uri: std.Uri, req_body: []const u8) void {
        const U = NodeHttpClient;
        const method = std.meta.stringToEnum(std.http.Method, job.method) orelse {
            job.err_code = "ERR_INVALID_ARG_VALUE";
            job.err_msg = U.dupeBytes(work_alloc, "Unsupported HTTP method");
            return;
        };
        var client: std.http.Client = .{ .allocator = work_alloc, .io = global_io };
        defer client.deinit();
        var extra: std.ArrayList(std.http.Header) = .empty;
        defer extra.deinit(work_alloc);
        var hdrs: std.http.Client.Request.Headers = .{ .accept_encoding = .omit };
        var has_cl = false;
        for (job.req_headers.items) |h| {
            var hit_std = false;
            inline for (.{ .{ "host", "host" }, .{ "authorization", "authorization" }, .{ "user-agent", "user_agent" }, .{ "connection", "connection" }, .{ "accept-encoding", "accept_encoding" }, .{ "content-type", "content_type" } }) |p| if (std.ascii.eqlIgnoreCase(h.name, p[0])) {
                @field(hdrs, p[1]) = .{ .override = h.value };
                hit_std = true;
            };
            if (!hit_std) {
                const is_cl = std.ascii.eqlIgnoreCase(h.name, "content-length");
                has_cl = has_cl or is_cl;
                if (!is_cl or !method.requestHasBody()) extra.append(work_alloc, .{ .name = h.name, .value = h.value }) catch @panic("out of memory");
            }
        }
        var cl_buf: [24]u8 = undefined;
        if (!method.requestHasBody() and req_body.len > 0 and !has_cl) extra.append(work_alloc, .{ .name = "Content-Length", .value = std.fmt.bufPrint(&cl_buf, "{d}", .{req_body.len}) catch unreachable }) catch @panic("out of memory");
        var http_req = client.request(method, uri, .{ .keep_alive = false, .redirect_behavior = .unhandled, .headers = hdrs, .extra_headers = extra.items }) catch |err| return HttpClientRuntime.setJobErr(job, err);
        defer http_req.deinit();
        if (method.requestHasBody()) http_req.sendBodyComplete(@constCast(req_body)) catch |err| return HttpClientRuntime.setJobErr(job, err) else if (req_body.len > 0) {
            http_req.sendBodilessUnflushed() catch |err| return HttpClientRuntime.setJobErr(job, err);
            http_req.connection.?.writer().writeAll(req_body) catch |err| return HttpClientRuntime.setJobErr(job, err);
            http_req.connection.?.flush() catch |err| return HttpClientRuntime.setJobErr(job, err);
        } else http_req.sendBodiless() catch |err| return HttpClientRuntime.setJobErr(job, err);
        var response = http_req.receiveHead(&.{}) catch |err| return HttpClientRuntime.setJobErr(job, err);
        job.status_code = @intFromEnum(response.head.status);
        job.status_message = U.dupeBytes(work_alloc, response.head.reason);
        job.http_version = U.dupeBytes(work_alloc, if (response.head.version == .@"HTTP/1.0") "1.0" else "1.1");
        var hit = response.head.iterateHeaders();
        while (hit.next()) |h| job.res_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        if (!(method == .HEAD or response.head.status.class() == .informational or response.head.status == .no_content or response.head.status == .not_modified)) {
            var tbuf: [4096]u8 = undefined;
            job.res_body = response.reader(&tbuf).allocRemaining(work_alloc, .limited(HttpClientRuntime.max_body_bytes)) catch |err| return HttpClientRuntime.setJobErr(job, err);
        }
        job.ok = true;
    }
};
