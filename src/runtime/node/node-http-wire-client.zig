// Native node:http wire-level HTTP/1.1 client (HttpWireClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const HttpAgentPool = _zls.HttpAgentPool;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpWireClientRes = _zls.HttpWireClientRes;
const RtHelpers = _zls.RtHelpers;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const HttpWireClient = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_head_line: usize = 64 * 1024;
    const max_replay_bytes: usize = 1024 * 1024;

    const ResMeta =
        struct {
            content_length: ?usize = null,
            chunked: bool = false,
            conn_close: bool = false,
            conn_keep: bool = false,
            is_http10: bool = false,
        };

    const BufReader = struct {
        r: *std.Io.Reader,
        sr: ?*std.Io.net.Stream.Reader = null,
        bytes_read: usize = 0,
        fn peek(self: *BufReader) ![]const u8 {
            return self.r.peekGreedy(1) catch |err| if (err == error.EndOfStream)
                error.EndOfStream
            else
                (if (self.sr) |s|
                    s.err
                else
                    null) orelse error.ConnectionResetByPeer;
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
                    if (out.items.len > 0 and out.items[out.items.len - 1] == '\r') {
                        out.items.len -= 1;
                    }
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
        while (it.next()) |part| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " \t"), token))
            return true;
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

    fn buildRequestHead(
        job: *const HttpClientRuntime.ClientJob,
        uri: std.Uri,
        def_port: u16,
        force_close: bool,
        body_len: usize,
        req_close: *bool,
    ) []u8 {
        var out: std.ArrayList(u8) = .empty;
        inline for (.{
            job.method,
            " ",
            if (uri.path.percent_encoded.len > 0) uri.path.percent_encoded else "/",
        }) |p| put(&out, p);
        if (uri.query) |q| inline for (.{ "?", q.percent_encoded }) |p| put(&out, p);
        put(&out, " HTTP/1.1\r\n");
        var f: [4]bool = .{ false, false, false, false };
        const keep = !force_close and job.agent.use_pool and job.agent.keep_alive;
        req_close.* = !keep;
        for (job.req_headers.items) |h| {
            inline for (.{
                "host",
                "connection",
                "content-length",
                "transfer-encoding",
            }, 0..) |nm, k| f[k] = f[k] or std.ascii.eqlIgnoreCase(h.name, nm);
            if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
                req_close.* = force_close or hasToken(h.value, "close");
            }
        }
        var nbuf: [32]u8 = undefined;

        if (!f[0]) {
            const v6 = std.mem.indexOfScalar(u8, job.host, ':') != null;
            inline for (.{ "Host: ", if (v6)
                "["
            else
                "", job.host, if (v6) "]" else "" }) |p| put(&out, p);
            if (job.port != def_port) {
                inline for (.{
                    ":",
                    std.fmt.bufPrint(&nbuf, "{d}", .{job.port}) catch unreachable,
                }) |p| put(&out, p);
            }
            put(&out, "\r\n");
        }

        if (!f[1] or force_close) put(
            &out,
            if (keep) "Connection: keep-alive\r\n" else "Connection: close\r\n",
        );
        for (job.req_headers.items) |h| if (!(force_close and std.ascii.eqlIgnoreCase(h.name, "connection")))
            inline for (.{
                h.name,
                ": ",
                h.value,
                "\r\n",
            }) |p| put(&out, p);
        if (!force_close and job.use_chunked) {
            if (!f[3]) put(&out, "Transfer-Encoding: chunked\r\n");
        } else if ((force_close or job.direct_end) and !f[2] and !f[3]) {
            if (body_len > 0 or (!force_close and (std.ascii.eqlIgnoreCase(job.method, "POST") or
                std.ascii.eqlIgnoreCase(job.method, "PUT") or
                std.ascii.eqlIgnoreCase(job.method, "PATCH"))))
            {
                inline for (.{
                    "Content-Length: ",
                    std.fmt.bufPrint(&nbuf, "{d}", .{body_len}) catch unreachable,
                    "\r\n",
                }) |p| put(&out, p);
            }
        }
        put(&out, "\r\n");

        return out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }

    fn retryFreshSocket(
        job: *HttpClientRuntime.ClientJob,
        stream: *std.Io.net.Stream,
        reused: *bool,
        head: []const u8,
        replay: []const u8,
    ) !void {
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

    fn writeSeg(
        job: *HttpClientRuntime.ClientJob,
        stream: *std.Io.net.Stream,
        reused: *bool,
        head: []const u8,
        replay: *std.ArrayList(u8),
        can_replay: *bool,
        vecs: [][]const u8,
    ) !void {
        if (reused.*) appendReplay(replay, can_replay, vecs);
        writeVec(stream.*, vecs) catch |err| if (reused.* and can_replay.* and !job.isAborted())
            try retryFreshSocket(
                job,
                stream,
                reused,
                head,
                replay.items,
            )
        else
            return err;
    }

    fn sendAndStream(
        job: *HttpClientRuntime.ClientJob,
        stream: *std.Io.net.Stream,
        reused: *bool,
        head: []const u8,
        replay: *std.ArrayList(u8),
        can_replay: *bool,
    ) !void {
        var hv = [1][]const u8{head};
        writeVec(stream.*, &hv) catch |err| if (reused.* and can_replay.* and !job.isAborted())
            try retryFreshSocket(
                job,
                stream,
                reused,
                head,
                &.{},
            )
        else
            return err;
        while (true) {
            job.stream_mutex.lockUncancelable(global_io);
            while (job.write_chunks.items.len == 0 and !job.write_ended and
                !job.aborted) job.stream_cond.waitUncancelable(
                global_io,
                &job.stream_mutex,
            );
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
                    var cv = [3][]const u8{ std.fmt.bufPrint(
                        &hbuf,
                        "{x}\r\n",
                        .{data.len},
                    ) catch unreachable, data, "\r\n" };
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

    const parseHdrLine = HttpWireClientRes.parseHdrLine;
    const parseResponseHead = HttpWireClientRes.parseResponseHead;
    const readResponseBody = HttpWireClientRes.readResponseBody;
    const executePlainHttp = HttpWireClientRes.executePlainHttp;
    const executeTls = HttpWireClientRes.executeTls;
    const executeStdHttps = HttpWireClientRes.executeStdHttps;
};
