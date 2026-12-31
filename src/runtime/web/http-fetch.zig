// Native Fetch API Response object and threaded std.http.Client fetch() runtime.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const HeadersObject = _zls.HeadersObject;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RequestBuiltin = _zls.RequestBuiltin;
const RequestObject = _zls.RequestObject;
const ResponseObject = _zls.ResponseObject;
const String = _zls.String;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
const FetchHeader = struct { name: []u8, value: []u8 };

const FetchJob = struct {
    const work_alloc = std.heap.smp_allocator;

    // Main-thread ONLY handle; worker thread must never read or mutate this.
    promise_col: ?*Collection,
    signal_col: ?*Collection = null,

    url: []u8,
    method: []u8,
    redirect: []u8,
    req_headers: []FetchHeader,
    req_body: []u8,
    has_body: bool,

    done: bool = false,
    ok: bool = false,
    status: u16 = 0,
    status_text: []u8 = &.{},
    final_url: []u8 = &.{},
    redirected: bool = false,
    resp_headers: std.ArrayList(FetchHeader) = .empty,
    resp_body: []u8 = &.{},
    err_msg: []u8 = &.{},

    fn dupWork(s: []const u8) error{OutOfMemory}![]u8 {
        return if (s.len == 0) &.{} else try work_alloc.dupe(u8, s);
    }

    fn freeWork(s: []u8) void {
        if (s.len > 0) work_alloc.free(s);
    }

    fn createFromRequest(req: *const RequestObject, promise_col: *Collection) *FetchJob {
        const src_hdrs = req.headers_col.data.headers.?.entries.items;
        const req_headers: []FetchHeader = if (src_hdrs.len > 0)
            work_alloc.alloc(FetchHeader, src_hdrs.len) catch @panic("out of memory")
        else
            &.{};
        for (src_hdrs, 0..) |e, i| {
            req_headers[i] = .{
                .name = dupWork(e.name) catch @panic("out of memory"),
                .value = dupWork(e.value) catch @panic("out of memory"),
            };
        }

        const job = work_alloc.create(FetchJob) catch @panic("out of memory");
        job.* = .{
            .promise_col = promise_col,
            .url = dupWork(req.url) catch @panic("out of memory"),
            .method = dupWork(req.method) catch @panic("out of memory"),
            .redirect = dupWork(req.redirect) catch @panic("out of memory"),
            .req_headers = req_headers,
            .req_body = dupWork(req.body) catch @panic("out of memory"),
            .has_body = req.has_body,
        };
        return job;
    }

    fn deinitWork(self: *FetchJob) void {
        freeWork(self.url);
        freeWork(self.method);
        freeWork(self.redirect);
        for (self.req_headers) |h| {
            freeWork(h.name);
            freeWork(h.value);
        }

        if (self.req_headers.len > 0) work_alloc.free(self.req_headers);
        freeWork(self.req_body);
        freeWork(self.status_text);
        freeWork(self.final_url);
        for (self.resp_headers.items) |h| {
            freeWork(h.name);
            freeWork(h.value);
        }

        self.resp_headers.deinit(work_alloc);
        freeWork(self.resp_body);
        freeWork(self.err_msg);
        work_alloc.destroy(self);
    }
};

pub const FetchRuntime = struct {
    const work_alloc = std.heap.smp_allocator;

    const max_workers: usize = 4;
    var mutex: std.Io.Mutex = .init;
    var cond: std.Io.Condition = .init;
    var jobs: std.ArrayList(*FetchJob) = .empty;
    var queue: std.ArrayList(*FetchJob) = .empty;
    var workers: [max_workers]?std.Thread = [_]?std.Thread{null} ** max_workers;
    var worker_count: usize = 0;
    var shutting_down: bool = false;

    fn workerLoop() void {
        while (true) {
            mutex.lockUncancelable(global_io);
            while (queue.items.len == 0 and !shutting_down) cond.waitUncancelable(global_io, &mutex);
            if (queue.items.len == 0 and shutting_down) {
                return mutex.unlock(global_io);
            }

            const job = queue.orderedRemove(0);
            mutex.unlock(global_io);
            FetchBuiltin.runJob(job);
            mutex.lockUncancelable(global_io);
            job.done = true;
            mutex.unlock(global_io);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }
    }

    fn submit(job: *FetchJob) bool {
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        jobs.append(work_alloc, job) catch @panic("out of memory");
        queue.append(work_alloc, job) catch @panic("out of memory");
        if (worker_count < max_workers) {
            if (std.Thread.spawn(.{}, workerLoop, .{})) |th| {
                workers[worker_count] = th;
                worker_count += 1;
            } else |_| if (worker_count == 0) {
                _ = jobs.pop();
                _ = queue.pop();
                return false;
            }
        }

        cond.signal(global_io);
        return true;
    }

    fn hasActive() bool {
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        return jobs.items.len > 0;
    }

    fn settleJob(job: *FetchJob) void {
        const p_col = job.promise_col orelse return;
        job.promise_col = null;
        defer p_col.drop();
        if (job.signal_col) |sig| {
            if (sig.data.abort_signal.?.aborted) {
                PromiseBuiltin.rejectPromise(p_col, sig.data.abort_signal.?.reason.read());
                return;
            }
        }

        if (!job.ok) {
            const msg_v = if (job.err_msg.len == 0)
                str("fetch failed")
            else
                String.adopt(allocator.dupe(u8, job.err_msg) catch @panic("out of memory"));
            PromiseBuiltin.rejectPromise(p_col, Flow.makeNamedError("TypeError", msg_v));
            return;
        }

        const hdrs = HeadersObject.create();
        for (job.resp_headers.items) |h| _ = hdrs.appendChecked(h.name, h.value);
        const resp = allocator.create(ResponseObject) catch @panic("out of memory");
        resp.* = .{
            .status = job.status,
            .status_text = UrlObject.dupe(job.status_text),
            .url = UrlObject.dupe(job.final_url),
            .redirected = job.redirected,
            .is_error = false,
            .headers_col = Collection.makeHeaders(hdrs).asCol(),
            .body = UrlObject.dupe(job.resp_body),
        };
        PromiseBuiltin.resolvePromise(p_col, Collection.makeHttpResponse(resp));
    }

    fn poll() bool {
        var completed: std.ArrayList(*FetchJob) = .empty;
        defer completed.deinit(work_alloc);
        var did_abort = false;
        {
            mutex.lockUncancelable(global_io);
            defer mutex.unlock(global_io);
            var write: usize = 0;
            for (jobs.items) |job| {
                if (job.done) {
                    completed.append(work_alloc, job) catch @panic("out of memory");
                } else {
                    if (job.promise_col != null and job.signal_col != null and job.signal_col.?.data.abort_signal.?.aborted) {
                        const p = job.promise_col.?;
                        job.promise_col = null;
                        PromiseBuiltin.rejectPromise(p, job.signal_col.?.data.abort_signal.?.reason.read());
                        p.drop();
                        did_abort = true;
                    }

                    jobs.items[write] = job;
                    write += 1;
                }
            }

            jobs.items.len = write;
        }

        if (completed.items.len == 0) return did_abort;
        for (completed.items) |job| {
            settleJob(job);
            if (job.signal_col) |sig| sig.drop();
            job.deinitWork();
        }

        return true;
    }

    fn cleanup() void {
        var remaining: std.ArrayList(*FetchJob) = .empty;
        defer remaining.deinit(work_alloc);
        var joined: [max_workers]?std.Thread = undefined;
        var count: usize = 0;
        {
            mutex.lockUncancelable(global_io);
            defer mutex.unlock(global_io);
            shutting_down = true;
            queue.deinit(work_alloc);
            queue = .empty;
            remaining = jobs;
            jobs = .empty;
            joined = workers;
            count = worker_count;
            workers = [_]?std.Thread{null} ** max_workers;
            worker_count = 0;
            cond.broadcast(global_io);
        }

        for (joined[0..count]) |mt| if (mt) |th| th.join();
        mutex.lockUncancelable(global_io);
        shutting_down = false;
        mutex.unlock(global_io);
        for (remaining.items) |job| {
            if (job.promise_col) |p| p.drop();
            if (job.signal_col) |sig| sig.drop();
            job.deinitWork();
        }
    }
};

pub const FetchBuiltin = struct {
    const work_alloc = std.heap.smp_allocator;
    const eq = std.mem.eql;
    const max_redirects: u16 = 20;

    fn parseMethod(name: []const u8) ?std.http.Method {
        if (eq(u8, name, "GET")) return .GET;
        if (eq(u8, name, "HEAD")) return .HEAD;
        if (eq(u8, name, "POST")) return .POST;
        if (eq(u8, name, "PUT")) return .PUT;
        if (eq(u8, name, "DELETE")) return .DELETE;
        if (eq(u8, name, "OPTIONS")) return .OPTIONS;
        if (eq(u8, name, "PATCH")) return .PATCH;
        return null;
    }

    fn parseRedirect(mode: []const u8) std.http.Client.Request.RedirectBehavior {
        if (eq(u8, mode, "manual")) return .unhandled;
        if (eq(u8, mode, "error")) return .not_allowed;
        return @enumFromInt(max_redirects);
    }

    fn buildRequestHeaders(
        req_headers: []const FetchHeader,
        has_content_length: bool,
        extra: *std.ArrayList(std.http.Header),
    ) !std.http.Client.Request.Headers {
        var std_headers: std.http.Client.Request.Headers = .{};
        for (req_headers) |h| {
            if (eq(u8, h.name, "content-type")) std_headers.content_type = .{ .override = h.value } else if (eq(u8, h.name, "host")) std_headers.host = .{ .override = h.value } else if (eq(u8, h.name, "user-agent")) std_headers.user_agent = .{ .override = h.value } else if (eq(u8, h.name, "authorization")) std_headers.authorization = .{ .override = h.value } else if (eq(u8, h.name, "connection")) std_headers.connection = .{ .override = h.value } else if (eq(u8, h.name, "accept-encoding")) std_headers.accept_encoding = .{ .override = h.value } else if (eq(u8, h.name, "transfer-encoding") or (has_content_length and eq(u8, h.name, "content-length"))) {
                continue;
            } else try extra.append(work_alloc, .{ .name = h.name, .value = h.value });
        }

        return std_headers;
    }

    fn formatFinalUrl(uri: *const std.Uri, orig_url: []const u8, did_redirect: bool) ![]u8 {
        if (!did_redirect) {
            const cut = std.mem.indexOfScalar(u8, orig_url, '#') orelse orig_url.len;
            return try FetchJob.dupWork(orig_url[0..cut]);
        }

        const default_port = uri.port != null and
            ((std.ascii.eqlIgnoreCase(uri.scheme, "http") and uri.port.? == 80) or
                (std.ascii.eqlIgnoreCase(uri.scheme, "https") and uri.port.? == 443));
        var out: std.Io.Writer.Allocating = .init(work_alloc);
        errdefer out.deinit();
        try uri.writeToStream(&out.writer, .{
            .scheme = true,
            .authentication = true,
            .authority = true,
            .path = true,
            .query = true,
            .fragment = false,
            .port = !default_port,
        });
        return try out.toOwnedSlice();
    }

    fn copyResponseHead(
        job: *FetchJob,
        req: *const std.http.Client.Request,
        head: *const std.http.Client.Response.Head,
        initial_redirect: std.http.Client.Request.RedirectBehavior,
    ) !void {
        job.status = @intFromEnum(head.status);
        job.status_text = try FetchJob.dupWork(head.reason);
        var hit = head.iterateHeaders();
        while (hit.next()) |hdr| {
            const k = try FetchJob.dupWork(hdr.name);
            errdefer FetchJob.freeWork(k);
            const v = try FetchJob.dupWork(hdr.value);
            errdefer FetchJob.freeWork(v);
            try job.resp_headers.append(work_alloc, .{ .name = k, .value = v });
        }

        const did_redirect = initial_redirect != .unhandled and
            initial_redirect != .not_allowed and
            @intFromEnum(req.redirect_behavior) < max_redirects;
        job.redirected = did_redirect;
        job.final_url = try formatFinalUrl(&req.uri, job.url, did_redirect);
    }

    fn readResponseBody(job: *FetchJob, resp: *std.http.Client.Response, encoding: std.http.ContentEncoding) !void {
        const decompress_buf: []u8 = switch (encoding) {
            .identity => &.{},
            .gzip, .deflate => try work_alloc.alloc(u8, std.compress.flate.max_window_len),
            .zstd => try work_alloc.alloc(u8, std.compress.zstd.default_window_len),
            .compress => return error.UnsupportedCompressionMethod,
        };
        defer if (decompress_buf.len > 0) work_alloc.free(decompress_buf);
        var transfer_buf: [4096]u8 = undefined;
        var decompress: std.http.Decompress = undefined;
        const body_reader = resp.readerDecompressing(&transfer_buf, &decompress, decompress_buf);
        var body_out: std.Io.Writer.Allocating = .init(work_alloc);
        defer body_out.deinit();
        _ = body_reader.streamRemaining(&body_out.writer) catch |err| switch (err) {
            error.ReadFailed => return resp.bodyErr() orelse error.ReadFailed,
            else => |e| return e,
        };
        job.resp_body = try body_out.toOwnedSlice();
    }

    fn performFetch(job: *FetchJob) !void {
        const uri = try std.Uri.parse(job.url);
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") and !std.ascii.eqlIgnoreCase(uri.scheme, "https")) {
            return error.UnsupportedUriScheme;
        }

        const method = parseMethod(job.method) orelse return error.UnsupportedHttpMethod;
        const sends_body = method.requestHasBody();
        if (!sends_body and job.req_body.len > 0) {
            return error.BodyNotSupportedForMethod;
        }

        var extra_headers: std.ArrayList(std.http.Header) = .empty;
        defer extra_headers.deinit(work_alloc);
        const std_headers = try buildRequestHeaders(job.req_headers, sends_body, &extra_headers);
        const redirect_behavior = parseRedirect(job.redirect);
        const redirect_buf: []u8 = if (redirect_behavior == .unhandled) &.{} else try work_alloc.alloc(u8, 16 * 1024);
        defer if (redirect_buf.len > 0) work_alloc.free(redirect_buf);

        var client: std.http.Client = .{ .allocator = work_alloc, .io = global_io };
        defer client.deinit();
        var req = try client.request(method, uri, .{
            .redirect_behavior = redirect_behavior,
            .headers = std_headers,
            .extra_headers = extra_headers.items,
            .keep_alive = false,
        });
        defer req.deinit();
        if (sends_body) {
            req.transfer_encoding = .{ .content_length = job.req_body.len };
            var body_w = try req.sendBodyUnflushed(&.{});
            if (job.req_body.len > 0) try body_w.writer.writeAll(job.req_body);
            try body_w.end();
            try req.connection.?.flush();
        } else try req.sendBodiless();

        var resp = try req.receiveHead(redirect_buf);
        const encoding = resp.head.content_encoding;
        try copyResponseHead(job, &req, &resp.head, redirect_behavior);
        const has_resp_body = req.method != .HEAD and job.status != 204 and job.status != 304 and
            (job.status < 100 or job.status >= 200);
        if (has_resp_body) {
            try readResponseBody(job, &resp, encoding);
        } else {
            req.reader.state = .closing;
        }

        job.ok = true;
    }

    fn runJob(job: *FetchJob) void {
        performFetch(job) catch |err| {
            job.ok = false;
            job.err_msg = std.fmt.allocPrint(work_alloc, "fetch failed: {s}", .{@errorName(err)}) catch &.{};
        };
    }

    fn fetch(args: []const V) V {
        if (!use_arc) fail("fetch requires ARC");
        defer Builtins.release(args);
        const promise_v = Collection.makePromise();
        if (args.len < 1) {
            PromiseBuiltin.rejectPromise(promise_v.asCol(), Flow.makeNamedError("TypeError", str("fetch requires at least 1 argument")));
            return promise_v;
        }

        const input = Builtins.arg(args, 0);
        const init_v = Builtins.arg(args, 1);
        var sig_col: ?*Collection = null;
        if (init_v.isCol() and init_v.asCol().kind == .object) {
            if (init_v.asCol().lookup("signal")) |s| {
                if (!s.*.isUndef() and !s.*.isNil()) {
                    if (!s.*.isCol() or s.*.asCol().kind != .abort_signal) {
                        PromiseBuiltin.rejectPromise(promise_v.asCol(), Flow.makeNamedError("TypeError", str("Expected signal to be an AbortSignal")));
                        return promise_v;
                    }

                    if (s.*.asCol().data.abort_signal.?.aborted) {
                        PromiseBuiltin.rejectPromise(promise_v.asCol(), s.*.asCol().data.abort_signal.?.reason.read());
                        return promise_v;
                    }

                    sig_col = s.*.asCol().read().asCol();
                }
            }
        }

        const req = RequestBuiltin.build(input, init_v) orelse {
            if (sig_col) |sc| sc.drop();
            PromiseBuiltin.rejectPromise(promise_v.asCol(), Flow.caught());
            return promise_v;
        };
        defer req.deinit();
        if (input.isCol() and input.asCol().kind == .http_request and input.asCol().data.http_request.?.has_body) {
            input.asCol().data.http_request.?.body_used = true;
        }

        const p_col = promise_v.asCol().read().asCol();
        const job = FetchJob.createFromRequest(req, p_col);
        job.signal_col = sig_col;
        if (!FetchRuntime.submit(job)) {
            if (sig_col) |sc| sc.drop();
            job.deinitWork();
            PromiseBuiltin.rejectPromise(p_col, Flow.makeNamedError("TypeError", str("fetch failed: unable to spawn worker thread")));
            p_col.drop();
            return promise_v;
        }
        return promise_v;
    }
};
// @jex-rt:end
