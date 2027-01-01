// Native node:http wire-level HTTP/1.1 client (HttpWireClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const HttpAgentPool = _zls.HttpAgentPool;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpWireClient = _zls.HttpWireClient;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
const TlsRuntime = _zls.TlsRuntime;
const TlsStream = _zls.TlsStream;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const HttpWireClientRes = struct {
    const work_alloc = std.heap.smp_allocator;

    const max_head_line: usize = 64 * 1024;

    const max_replay_bytes: usize = 1024 * 1024;

    const ResMeta = HttpWireClient.ResMeta;
    const BufReader = HttpWireClient.BufReader;
    const buildRequestHead = HttpWireClient.buildRequestHead;
    const hasToken = HttpWireClient.hasToken;
    const put = HttpWireClient.put;
    const sendAndStream = HttpWireClient.sendAndStream;
    const retryFreshSocket = HttpWireClient.retryFreshSocket;

    fn parseHdrLine(ln: []const u8, meta: *ResMeta, job: *HttpClientRuntime.ClientJob, save: bool) void {
        const col = std.mem.indexOfScalar(u8, ln, ':') orelse return;

        const k = std.mem.trim(u8, ln[0..col], " \t");

        const v = std.mem.trim(u8, ln[col + 1 ..], " \t");

        if (std.ascii.eqlIgnoreCase(k, "transfer-encoding") and hasToken(v, "chunked")) {
            meta.chunked = true;
        }
        if (std.ascii.eqlIgnoreCase(k, "content-length"))
            if (std.fmt.parseInt(usize, v, 10)) |cl| {
                meta.content_length = cl;
            } else |_| {};

        if (std.ascii.eqlIgnoreCase(k, "connection")) {
            meta.conn_close = meta.conn_close or hasToken(v, "close");
            meta.conn_keep = meta.conn_keep or hasToken(v, "keep-alive");
        }
        if (save) {
            job.res_headers.append(
                work_alloc,
                .{
                    .name = NodeHttpClient.dupeBytes(work_alloc, k),
                    .value = NodeHttpClient.dupeBytes(work_alloc, v),
                },
            ) catch @panic("out of memory");
        }
    }

    fn parseResponseHead(reader: *BufReader, job: *HttpClientRuntime.ClientJob) !ResMeta {
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(work_alloc);
        var total_head: usize = 0;

        while (true) {
            reader.readLine(
                &line,
                max_head_line,
            ) catch |err| return if (reader.bytes_read == 0)
                error.StaleSocket
            else
                err;

            if (line.items.len == 0) continue;
            if (line.items.len + 2 > max_head_line -| total_head) return error.InvalidFormat;
            total_head += line.items.len + 2;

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
                if (line.items.len + 2 > max_head_line -| total_head) return error.InvalidFormat;
                total_head += line.items.len + 2;
                parseHdrLine(line.items, &meta, job, code >= 200);
            }
            if (code >= 200) {
                RtHelpers.freeBytes(work_alloc, job.http_version);
                RtHelpers.freeBytes(work_alloc, job.status_message);
                job.http_version = NodeHttpClient.dupeBytes(work_alloc, if (is_10)
                    "1.0"
                else
                    "1.1");
                job.status_code = code;
                job.status_message = NodeHttpClient.dupeBytes(
                    work_alloc,
                    if (sp2 < rest.len)
                        std.mem.trimStart(u8, rest[sp2 + 1 ..], " ")
                    else
                        "",
                );

                return meta;
            }
        }
    }

    fn readResponseBody(reader: *BufReader, job: *HttpClientRuntime.ClientJob, meta: ResMeta) !bool {
        const limit = HttpClientRuntime.max_body_bytes;

        if (std.ascii.eqlIgnoreCase(job.method, "HEAD") or job.status_code == 204 or job.status_code == 304) {
            return true;
        }
        if (meta.content_length) |cl|
            if (!meta.chunked) {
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

                const sz = std.fmt.parseInt(
                    usize,
                    std.mem.trim(u8, std.mem.sliceTo(line.items, ';'), " \t"),
                    16,
                ) catch return error.InvalidFormat;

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
            const avail = reader.peek() catch |err| if (err == error.EndOfStream)
                break
            else
                return err;

            const take = @min(avail.len, limit - body.items.len);
            put(&body, avail[0..take]);
            reader.toss(take);
        }
        job.res_body = body.toOwnedSlice(work_alloc) catch @panic("out of memory");

        return false;
    }

    fn executePlainHttp(job: *HttpClientRuntime.ClientJob, uri: std.Uri) void {
        const ag = job.agent;

        if (ag.use_pool) {
            HttpAgentPool.acquireSlot(
                ag.agent_id,
                job.host,
                job.port,
                ag.max_sockets,
            ) catch |err| return HttpClientRuntime.setJobErr(job, err);
        }
        defer if (ag.use_pool) HttpAgentPool.releaseSlot(ag.agent_id, job.host, job.port, ag.max_sockets);

        var reused = false;

        var stream: std.Io.net.Stream = blk: {
            if (job.pre_stream) |ps| {
                job.pre_stream = null;
                reused = true;
                break :blk ps;
            }
            if (ag.use_pool and ag.keep_alive)
                if (HttpAgentPool.acquire(ag.agent_id, job.host, job.port, ag.fifo)) |p| {
                    reused = true;
                    break :blk p;
                };
            break :blk HttpAgentPool.connectTcp(job.host, job.port) catch |err|
                return HttpClientRuntime.setJobErr(job, err);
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
        sendAndStream(
            job,
            &stream,
            &reused,
            head,
            &replay,
            &can_replay,
        ) catch |err| return HttpClientRuntime.setJobErr(job, err);

        var rbuf: [16384]u8 = undefined;

        var sr = stream.reader(global_io, &rbuf);

        var reader: BufReader = .{ .r = &sr.interface, .sr = &sr };

        const meta = parseResponseHead(&reader, job) catch |err| blk: {
            if (err == error.StaleSocket and reused and can_replay and !job.isAborted()) {
                retryFreshSocket(
                    job,
                    &stream,
                    &reused,
                    head,
                    replay.items,
                ) catch |e2| return HttpClientRuntime.setJobErr(job, e2);
                sr = stream.reader(global_io, &rbuf);
                reader = .{ .r = &sr.interface, .sr = &sr };
                break :blk parseResponseHead(&reader, job) catch |e3|
                    return HttpClientRuntime.setJobErr(job, e3);
            }
            return HttpClientRuntime.setJobErr(job, err);
        };

        const clean =
            readResponseBody(&reader, job, meta) catch |err| return HttpClientRuntime.setJobErr(job, err);
        job.ok = true;

        if (ag.use_pool and ag.keep_alive and !req_close and !meta.conn_close and (!meta.is_http10 or
            meta.conn_keep) and clean and sr.interface.buffered().len == 0 and !job.isAborted())
        {
            job.setActiveStream(null);
            keep_stream = true;
            HttpAgentPool.release(ag.agent_id, job.host, job.port, stream, ag.max_free_sockets);
        }
    }

    fn executeTls(job: *HttpClientRuntime.ClientJob, uri: std.Uri, req_body: []const u8) void {
        if (comptime !feat.tls) unreachable else {
            const is_ip = (std.Io.net.IpAddress.parse(job.host, 0) catch null) != null;

            const tls = TlsStream.connect(
                job.host,
                job.port,
                if (job.servername.len > 0)
                    job.servername
                else if (is_ip) "" else job.host,
                job.reject_unauth,
                if (job.ca_pem.len > 0) job.ca_pem else null,
            ) catch |err| return HttpClientRuntime.setJobErr(job, err);
            defer tls.closeAndDeinit();
            job.setActiveStream(tls.tcp);
            defer job.setActiveStream(null);
            if (job.isAborted()) return HttpClientRuntime.setJobErr(job, error.ConnectionResetByPeer);

            var dummy = true;

            const head = buildRequestHead(job, uri, 443, true, req_body.len, &dummy);
            defer work_alloc.free(head);
            tls.writeAll(head) catch |err| return HttpClientRuntime.setJobErr(job, err);

            if (req_body.len > 0) {
                tls.writeAll(req_body) catch |err| return HttpClientRuntime.setJobErr(job, err);
            }
            var reader: BufReader = .{ .r = &tls.client.reader };

            const meta = parseResponseHead(&reader, job) catch |err|
                return HttpClientRuntime.setJobErr(job, err);
            _ = readResponseBody(&reader, job, meta) catch |err| return HttpClientRuntime.setJobErr(job, err);
            job.ok = true;
        }
    }

    fn shouldUseTlsStream(job: *const HttpClientRuntime.ClientJob) bool {
        if (comptime !feat.tls) return false;
        if (job.ca_pem.len > 0 or !job.reject_unauth or job.servername.len > 0) return true;
        const trimmed = if (job.host.len >= 2 and job.host[0] == 91 and
            job.host[job.host.len - 1] == 93)
            job.host[1 .. job.host.len - 1]
        else
            job.host;
        if (std.Io.net.IpAddress.parse(trimmed, 0)) |_| {
            return true;
        } else |_| {}
        var pbuf: [4096]u8 = undefined;
        if (TlsRuntime.readEnvCaPath("NODE_EXTRA_CA_CERTS", &pbuf)) |ep| {
            if (ep.len > 0) return true;
        }
        if (TlsRuntime.readEnvCaPath("SSL_CERT_FILE", &pbuf)) |ep| {
            if (ep.len > 0) return true;
        }
        return false;
    }

    fn executeStdHttps(job: *HttpClientRuntime.ClientJob, uri: std.Uri, req_body: []const u8) void {
        if (comptime feat.tls) {
            if (shouldUseTlsStream(job)) {
                return executeTls(job, uri, req_body);
            }
        }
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
            inline for (.{
                .{ "host", "host" },
                .{ "authorization", "authorization" },
                .{ "user-agent", "user_agent" },
                .{ "connection", "connection" },
                .{ "accept-encoding", "accept_encoding" },
                .{ "content-type", "content_type" },
            }) |p| if (std.ascii.eqlIgnoreCase(h.name, p[0])) {
                @field(hdrs, p[1]) = .{ .override = h.value };
                hit_std = true;
            };

            if (!hit_std) {
                const is_cl = std.ascii.eqlIgnoreCase(h.name, "content-length");
                has_cl = has_cl or is_cl;

                if (!is_cl or !method.requestHasBody()) {
                    extra.append(
                        work_alloc,
                        .{ .name = h.name, .value = h.value },
                    ) catch @panic("out of memory");
                }
            }
        }
        var cl_buf: [24]u8 = undefined;

        if (!method.requestHasBody() and req_body.len > 0 and !has_cl) {
            extra.append(
                work_alloc,
                .{
                    .name = "Content-Length",
                    .value = std.fmt.bufPrint(
                        &cl_buf,
                        "{d}",
                        .{req_body.len},
                    ) catch unreachable,
                },
            ) catch @panic("out of memory");
        }
        var http_req = client.request(
            method,
            uri,
            .{
                .keep_alive = false,
                .redirect_behavior = .unhandled,
                .headers = hdrs,
                .extra_headers = extra.items,
            },
        ) catch |err| return HttpClientRuntime.setJobErr(job, err);
        defer http_req.deinit();

        if (method.requestHasBody())
            http_req.sendBodyComplete(@constCast(req_body)) catch |err|
                return HttpClientRuntime.setJobErr(job, err)
        else if (req_body.len > 0) {
            http_req.sendBodilessUnflushed() catch |err| return HttpClientRuntime.setJobErr(job, err);
            http_req.connection.?.writer().writeAll(req_body) catch |err|
                return HttpClientRuntime.setJobErr(job, err);
            http_req.connection.?.flush() catch |err| return HttpClientRuntime.setJobErr(job, err);
        } else http_req.sendBodiless() catch |err| return HttpClientRuntime.setJobErr(job, err);

        var response = http_req.receiveHead(&.{}) catch |err| return HttpClientRuntime.setJobErr(job, err);
        job.status_code = @intFromEnum(response.head.status);
        job.status_message = U.dupeBytes(work_alloc, response.head.reason);
        job.http_version = U.dupeBytes(
            work_alloc,
            if (response.head.version == .@"HTTP/1.0") "1.0" else "1.1",
        );

        var hit = response.head.iterateHeaders();

        while (hit.next()) |h| job.res_headers.append(
            work_alloc,
            .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) },
        ) catch @panic("out of memory");

        if (!(method == .HEAD or response.head.status.class() == .informational or
            response.head.status == .no_content or response.head.status == .not_modified))
        {
            var tbuf: [4096]u8 = undefined;
            job.res_body = response.reader(&tbuf).allocRemaining(
                work_alloc,
                .limited(HttpClientRuntime.max_body_bytes),
            ) catch |err| return HttpClientRuntime.setJobErr(job, err);
        }
        job.ok = true;
    }
};
