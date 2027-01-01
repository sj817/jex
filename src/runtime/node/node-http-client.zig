// Native node:http client types and HttpClientRuntime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const HttpAgentPool = _zls.HttpAgentPool;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpObjPool = _zls.HttpObjPool;
const HttpWireClient = _zls.HttpWireClient;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const HttpAgentCfg =
    struct {
        use_pool: bool = true,
        keep_alive: bool = true,
        agent_id: u64 = 0,
        max_free_sockets: usize = 256,
        max_sockets: usize = std.math.maxInt(usize),
        fifo: bool = false,
    };

pub const HttpClientReq = struct {
    method: []u8 = &.{},
    url: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    reject_unauth: bool = true,
    ca_pem: []u8 = &.{},
    servername: []u8 = &.{},
    agent: HttpAgentCfg = .{},
    headers_sent: bool = false,
    ended: bool = false,
    destroyed: bool = false,
    reused_socket: bool = false,
    active_job: ?*HttpClientRuntime.ClientJob = null,
    listeners: [6]NetEventList = .{ .{}, .{}, .{}, .{}, .{}, .{} },
    fn deinit(self: *HttpClientReq) void {
        if (std.mem.indexOfScalar(*HttpClientReq, HttpClientRuntime.all_reqs.items, self)) |i| {
            _ = HttpClientRuntime.all_reqs.swapRemove(i);
        }
        NetEventList.clearAll(&self.listeners);
        inline for (.{
            self.method,
            self.url,
            self.ca_pem,
            self.servername,
        }) |s| RtHelpers.freeBytes(allocator, s);
        NodeHttpClient.freePairs(allocator, &self.headers);
        allocator.destroy(self);
    }

    fn reaches(_: *const HttpClientReq, _: *Collection) bool {
        return false;
    }
};

pub const HttpClientRuntime = struct {
    const work_alloc = std.heap.smp_allocator;

    const max_body_bytes: usize = 64 * 1024 * 1024;

    const ClientJob = struct {
        req_col: *Collection,
        done: std.atomic.Value(bool) = .init(false),
        reused_socket: std.atomic.Value(bool) = .init(false),
        method: []u8 = &.{},
        url: []u8 = &.{},
        host: []u8 = &.{},
        port: u16 = 80,
        agent: HttpAgentCfg = .{},
        use_chunked: bool = false,
        direct_end: bool = false,
        initial_body_len: usize = 0,
        pre_stream: ?std.Io.net.Stream = null,
        req_headers: std.ArrayList(HttpHeaderPair) = .empty,
        reject_unauth: bool = true,
        ca_pem: []u8 = &.{},
        servername: []u8 = &.{},
        stream_mutex: std.Io.Mutex = .init,
        stream_cond: std.Io.Condition = .init,
        write_chunks: std.ArrayList([]u8) = .empty,
        timeout_ms: u64 = 0,
        start_ns: i96 = 0,
        signal_col: ?*Collection = null,
        aborted_by_signal: std.atomic.Value(bool) = .init(false),
        timed_out: std.atomic.Value(bool) = .init(false),
        write_ended: bool = false,
        aborted: bool = false,
        active_stream: ?std.Io.net.Stream = null,
        ok: bool = false,
        status_code: u16 = 0,
        status_message: []u8 = &.{},
        http_version: []u8 = &.{},
        res_headers: std.ArrayList(HttpHeaderPair) = .empty,
        res_body: []u8 = &.{},
        err_code: []const u8 = "ECONNREFUSED",
        err_msg: []u8 = &.{},
        fn setActiveStream(self: *ClientJob, s: ?std.Io.net.Stream) void {
            self.stream_mutex.lockUncancelable(global_io);
            self.active_stream = s;
            self.stream_mutex.unlock(global_io);
        }

        fn isAborted(self: *ClientJob) bool {
            self.stream_mutex.lockUncancelable(global_io);
            defer self.stream_mutex.unlock(global_io);

            return self.aborted;
        }

        fn abort(self: *ClientJob) void {
            self.stream_mutex.lockUncancelable(global_io);
            self.aborted = true;

            if (self.active_stream) |s| s.shutdown(global_io, .both) catch {};
            self.stream_cond.broadcast(global_io);
            self.stream_mutex.unlock(global_io);
        }

        fn pushChunk(self: *ClientJob, bytes: []const u8, end_now: bool) void {
            self.stream_mutex.lockUncancelable(global_io);

            if (!self.aborted) {
                if (bytes.len > 0) {
                    self.write_chunks.append(
                        work_alloc,
                        NodeHttpClient.dupeBytes(work_alloc, bytes),
                    ) catch @panic("out of memory");
                }
                if (end_now) self.write_ended = true;
                self.stream_cond.signal(global_io);
            }
            self.stream_mutex.unlock(global_io);
        }

        fn collectFullBody(self: *ClientJob) ![]u8 {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(work_alloc);

            while (true) {
                self.stream_mutex.lockUncancelable(global_io);

                while (self.write_chunks.items.len == 0 and !self.write_ended and
                    !self.aborted) self.stream_cond.waitUncancelable(
                    global_io,
                    &self.stream_mutex,
                );

                const ab = self.aborted;

                var batch = self.write_chunks;
                self.write_chunks = .empty;

                const ended = self.write_ended;
                self.stream_mutex.unlock(global_io);

                for (batch.items) |c| {
                    if (!ab) out.appendSlice(work_alloc, c) catch @panic("out of memory");
                    RtHelpers.freeBytes(work_alloc, c);
                }
                batch.deinit(work_alloc);

                if (ab) return error.ConnectionResetByPeer;

                if (ended) return out.toOwnedSlice(work_alloc) catch @panic("out of memory");
            }
        }

        fn freeWorkMemory(self: *ClientJob) void {
            if (self.pre_stream) |ps| HttpAgentPool.closeStreamQuiet(ps);

            for (self.write_chunks.items) |c| RtHelpers.freeBytes(work_alloc, c);
            self.write_chunks.deinit(work_alloc);
            inline for (.{
                self.method,
                self.url,
                self.host,
                self.ca_pem,
                self.servername,
                self.status_message,
                self.http_version,
                self.res_body,
                self.err_msg,
            }) |s| RtHelpers.freeBytes(work_alloc, s);
            inline for (.{
                &self.req_headers,
                &self.res_headers,
            }) |h| NodeHttpClient.freePairs(work_alloc, h);
            work_alloc.destroy(self);
        }
    };

    const max_workers: usize = 4;
    var pool_mutex: std.Io.Mutex = .init;
    var pool_cond: std.Io.Condition = .init;
    var queue: std.ArrayList(*ClientJob) = .empty;
    var workers: [max_workers]?std.Thread = [_]?std.Thread{null} ** max_workers;
    var worker_count: usize = 0;
    var shutting_down: bool = false;
    var jobs: std.ArrayList(*ClientJob) = .empty;
    var all_reqs: std.ArrayList(*HttpClientReq) = .empty;

    fn workerLoop() void {
        while (true) {
            pool_mutex.lockUncancelable(global_io);

            while (queue.items.len == 0 and !shutting_down) pool_cond.waitUncancelable(
                global_io,
                &pool_mutex,
            );

            if (queue.items.len == 0 and shutting_down) return pool_mutex.unlock(global_io);

            const j = queue.orderedRemove(0);
            pool_mutex.unlock(global_io);
            clientWorker(j);
        }
    }

    fn enqueueJob(job: *ClientJob) void {
        pool_mutex.lockUncancelable(global_io);
        defer pool_mutex.unlock(global_io);
        queue.append(work_alloc, job) catch @panic("out of memory");

        if (worker_count < max_workers)
            if (std.Thread.spawn(.{}, workerLoop, .{})) |t| {
                workers[worker_count] = t;
                worker_count += 1;
            } else |_| if (worker_count == 0) @panic("thread spawn failed");
        pool_cond.signal(global_io);
    }

    fn hasActive() bool {
        return jobs.items.len > 0;
    }

    fn setJobErr(job: *ClientJob, err: anyerror) void {
        job.ok = false;
        const eff_err = if (job.timed_out.load(.acquire)) error.Timeout else err;
        job.err_code = switch (eff_err) {
            error.ConnectionRefused => "ECONNREFUSED",
            error.Timeout => "ETIMEDOUT",
            error.UnknownHostName,
            error.NoAddressReturned,
            error.NameServerFailure,
            => "ENOTFOUND",
            error.HostUnreachable => "EHOSTUNREACH",
            error.NetworkUnreachable,
            error.NetworkDown,
            => "ENETUNREACH",
            error.InvalidFormat,
            error.UnexpectedCharacter,
            error.InvalidPort,
            error.InvalidHostName,
            error.UriMissingHost,
            => "ERR_INVALID_URL",
            error.UnsupportedUriScheme => "ERR_INVALID_PROTOCOL",
            else => "ECONNRESET",
        };
        RtHelpers.freeBytes(work_alloc, job.err_msg);
        job.err_msg = std.fmt.allocPrint(
            work_alloc,
            "request failed: {s} ({s})",
            .{ job.err_code, @errorName(eff_err) },
        ) catch @panic("out of memory");
    }

    fn startJob(req_col: *Collection, direct_end: bool, is_write: bool, initial_bytes: []const u8) void {
        const req = req_col.data.http_client_req.?;
        const U = NodeHttpClient;
        const job = work_alloc.create(ClientJob) catch @panic("out of memory");

        const bodiless =
            std.ascii.eqlIgnoreCase(req.method, "GET") or std.ascii.eqlIgnoreCase(req.method, "HEAD");
        const use_chunked = U.hasHeaderName(req.headers.items, "transfer-encoding") or
            (!direct_end and !U.hasHeaderName(req.headers.items, "content-length") and
                (!bodiless or is_write));
        job.* = .{
            .req_col = req_col.read().asCol(),
            .method = U.dupeBytes(work_alloc, req.method),
            .url = U.dupeBytes(work_alloc, req.url),
            .agent = req.agent,
            .use_chunked = use_chunked,
            .direct_end = direct_end,
            .initial_body_len = initial_bytes.len,
            .reject_unauth = req.reject_unauth,
            .ca_pem = U.dupeBytes(work_alloc, req.ca_pem),
            .servername = U.dupeBytes(work_alloc, req.servername),
            .signal_col = U.last_signal_col,
            .timeout_ms = U.last_timeout_ms,
            .start_ns = if (U.last_timeout_ms > 0)
                std.Io.Clock.awake.now(global_io).nanoseconds
            else
                0,
            .write_ended = direct_end,
        };
        U.last_timeout_ms = 0;
        U.last_signal_col = null;
        if (job.signal_col) |sc| {
            if (sc.data.abort_signal.?.aborted) {
                job.aborted_by_signal.store(true, .release);
                job.abort();
            }
        }

        for (req.headers.items) |h| job.req_headers.append(
            work_alloc,
            U.makePair(work_alloc, h.name, h.value),
        ) catch @panic("out of memory");

        if (initial_bytes.len > 0) {
            job.write_chunks.append(
                work_alloc,
                U.dupeBytes(work_alloc, initial_bytes),
            ) catch @panic("out of memory");
        }

        if (std.Uri.parse(req.url)) |uri| {
            var hbuf: [std.Io.net.HostName.max_len]u8 = undefined;

            const opt_host = if (uri.host) |hc|
                (hc.toRaw(&hbuf) catch null)
            else
                null;

            if (opt_host) |raw_h| {
                const host = if (raw_h.len >= 2 and raw_h[0] == '[' and raw_h[raw_h.len - 1] == ']')
                    raw_h[1 .. raw_h.len - 1]
                else
                    raw_h;

                const is_https = std.ascii.eqlIgnoreCase(uri.scheme, "https");
                job.host = U.dupeBytes(work_alloc, host);
                job.port = uri.port orelse if (is_https) 443 else 80;

                if (!is_https and req.agent.use_pool and req.agent.keep_alive and
                    req.agent.max_sockets == std.math.maxInt(usize))
                    if (HttpAgentPool.acquire(req.agent.agent_id, host, job.port, req.agent.fifo)) |pooled| {
                        job.pre_stream = pooled;
                        job.reused_socket.store(true, .release);
                        req.reused_socket = true;
                    };
            }
        } else |_| {}
        req.active_job = job;
        jobs.append(allocator, job) catch @panic("out of memory");
        enqueueJob(job);
    }

    fn clientWorker(job: *ClientJob) void {
        defer {
            job.done.store(true, .release);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }
        const uri = std.Uri.parse(job.url) catch |err| return setJobErr(job, err);
        if (uri.host == null) return setJobErr(job, error.UriMissingHost);
        if (std.ascii.eqlIgnoreCase(uri.scheme, "http")) {
            return HttpWireClient.executePlainHttp(job, uri);
        }
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "https")) {
            return setJobErr(job, error.UnsupportedUriScheme);
        }
        const body = job.collectFullBody() catch |err| return setJobErr(job, err);
        defer RtHelpers.freeBytes(work_alloc, body);

        if (comptime feat.tls) {
            if (!job.reject_unauth or job.ca_pem.len > 0) {
                return HttpWireClient.executeTls(job, uri, body);
            }
        }
        HttpWireClient.executeStdHttps(job, uri, body);
    }

    fn deliverJob(job: *ClientJob) void {
        const req = job.req_col.data.http_client_req.?;
        req.reused_socket = job.reused_socket.load(.acquire);

        if (req.active_job == job) req.active_job = null;

        const req_v = V.makeCol(job.req_col);
        defer NetEventList.clearAll(&req.listeners);

        if (pending != null or req.destroyed) return;

        const sig_ab = job.aborted_by_signal.load(.acquire);
        if (!job.ok or sig_ab) {
            const ename = if (sig_ab) "AbortError" else "Error";
            const emsg = if (sig_ab)
                str("The operation was aborted")
            else
                RtHelpers.makeStr(job.err_msg);
            const ecode = if (sig_ab) "ABORT_ERR" else job.err_code;
            const err_v = Collection.make(false, &.{
                str("name"), str(ename), str("message"), emsg, str("code"), str(ecode),
            });
            err_v.asCol().is_error = true;

            if (req.listeners[1].items.items.len == 0) {
                pending = err_v;

                return;
            }
            defer err_v.drop();
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[1], req_v, &.{err_v});
        } else {
            const inc = HttpObjPool.acquireIncoming();
            inc.raw_headers.deinit(allocator);
            inc.method_owned = false;
            inc.url_owned = false;
            inc.http_version = job.http_version;
            inc.http_ver_owned = true;
            inc.slices_on_work_alloc = true;
            inc.status_code = job.status_code;
            inc.status_message = job.status_message;
            inc.raw_headers = job.res_headers;
            inc.body = job.res_body;
            job.http_version = &.{};
            job.status_message = &.{};
            job.res_headers = .empty;
            job.res_body = &.{};

            const res_v = Collection.makeHttpIncoming(inc);
            defer res_v.drop();
            inc.in_dispatch = true;
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[0], req_v, &.{res_v});
            inc.in_dispatch = false;

            if (pending != null) {
                inc.clearListeners();
            } else if (inc.hasFlowTrigger() and !inc.paused) {
                NodeHttpAgent.flushIncoming(inc, res_v);
            }
        }

        if (pending == null) {
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], req_v, &.{});
        }
    }

    fn poll() bool {
        HttpAgentPool.reapDead();

        var finished: std.ArrayList(*ClientJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        while (i < jobs.items.len) {
            const j = jobs.items[i];
            if (j.done.load(.acquire)) {
                finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory");
            } else {
                if (j.signal_col) |sc| {
                    if (sc.data.abort_signal.?.aborted and
                        !j.aborted_by_signal.swap(true, .acq_rel)) j.abort();
                }
                if (j.timeout_ms > 0 and now_ns - j.start_ns >= @as(i96, j.timeout_ms) * 1_000_000 and
                    !j.timed_out.swap(true, .acq_rel)) j.abort();
                i += 1;
            }
        }
        for (finished.items) |job| {
            deliverJob(job);
            if (job.signal_col) |sc| sc.drop();
            job.req_col.drop();
            job.freeWorkMemory();
        }
        return finished.items.len > 0;
    }

    fn cleanup() void {
        HttpAgentPool.beginShutdown();

        for (jobs.items) |job| job.abort();
        pool_mutex.lockUncancelable(global_io);
        shutting_down = true;
        queue.clearRetainingCapacity();
        pool_cond.broadcast(global_io);
        pool_mutex.unlock(global_io);

        for (workers[0..worker_count]) |mt| if (mt) |t| t.join();
        workers = [_]?std.Thread{null} ** max_workers;
        worker_count = 0;
        shutting_down = false;
        queue.deinit(work_alloc);
        queue = .empty;

        for (jobs.items) |job| {
            if (job.req_col.data.http_client_req) |r| {
                r.active_job = null;
                NetEventList.clearAll(&r.listeners);
            }
            if (job.signal_col) |sc| sc.drop();
            job.req_col.drop();
            job.freeWorkMemory();
        }
        if (NodeHttpClient.last_signal_col) |sc| {
            sc.drop();
            NodeHttpClient.last_signal_col = null;
        }
        jobs.deinit(allocator);

        while (all_reqs.items.len > 0) NetEventList.clearAll(&all_reqs.pop().?.listeners);
        all_reqs.deinit(allocator);
        jobs = .empty;
        all_reqs = .empty;
    }
};
