// Native node:http client runtime: HttpClientReq, streaming/keep-alive worker bridge, header codecs, and request/get APIs.
const HttpAgentCfg = struct { use_pool: bool = true, keep_alive: bool = true, agent_id: u64 = 0, max_free_sockets: usize = 256, max_sockets: usize = std.math.maxInt(usize), fifo: bool = false };

const HttpClientReq = struct {
    // 0=response, 1=error, 2=finish, 3=close, 4=pipe, 5=unpipe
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

    fn clearListeners(self: *HttpClientReq) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn deinit(self: *HttpClientReq) void {
        if (std.mem.indexOfScalar(*HttpClientReq, HttpClientRuntime.all_reqs.items, self)) |i| _ = HttpClientRuntime.all_reqs.swapRemove(i);
        self.clearListeners();
        inline for (.{ self.method, self.url, self.ca_pem, self.servername }) |s| RtHelpers.freeBytes(allocator, s);
        NodeHttpClient.freePairs(allocator, &self.headers);
        allocator.destroy(self);
    }
    fn reaches(_: *const HttpClientReq, _: *Collection) bool {
        return false;
    }
};

const HttpClientRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const ClientJob = struct {
        req_col: *Collection,
        thread: ?std.Thread = null,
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
                if (bytes.len > 0) self.write_chunks.append(work_alloc, NodeHttpClient.dupeBytes(work_alloc, bytes)) catch @panic("out of memory");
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
                while (self.write_chunks.items.len == 0 and !self.write_ended and !self.aborted) self.stream_cond.waitUncancelable(global_io, &self.stream_mutex);
                const ab = self.aborted;
                var batch = self.write_chunks;
                self.write_chunks = .empty;
                const ended = self.write_ended;
                self.stream_mutex.unlock(global_io);
                defer {
                    for (batch.items) |c| RtHelpers.freeBytes(work_alloc, c);
                    batch.deinit(work_alloc);
                }
                if (ab) return error.ConnectionResetByPeer;
                for (batch.items) |c| out.appendSlice(work_alloc, c) catch @panic("out of memory");
                if (ended) return out.toOwnedSlice(work_alloc) catch @panic("out of memory");
            }
        }
        fn freeWorkMemory(self: *ClientJob) void {
            if (self.pre_stream) |ps| HttpAgentPool.closeStreamQuiet(ps);
            for (self.write_chunks.items) |c| RtHelpers.freeBytes(work_alloc, c);
            self.write_chunks.deinit(work_alloc);
            inline for (.{ self.method, self.url, self.host, self.ca_pem, self.servername, self.status_message, self.http_version, self.res_body, self.err_msg }) |s| RtHelpers.freeBytes(work_alloc, s);
            NodeHttpClient.freePairs(work_alloc, &self.req_headers);
            NodeHttpClient.freePairs(work_alloc, &self.res_headers);
            work_alloc.destroy(self);
        }
    };

    var jobs: std.ArrayList(*ClientJob) = .empty;
    var all_reqs: std.ArrayList(*HttpClientReq) = .empty;

    fn hasActive() bool {
        return jobs.items.len > 0;
    }
    fn setJobErr(job: *ClientJob, err: anyerror) void {
        job.ok = false;
        job.err_code = switch (err) {
            error.ConnectionRefused => "ECONNREFUSED",
            error.ConnectionResetByPeer => "ECONNRESET",
            error.Timeout => "ETIMEDOUT",
            error.UnknownHostName, error.NoAddressReturned, error.NameServerFailure => "ENOTFOUND",
            error.HostUnreachable => "EHOSTUNREACH",
            error.NetworkUnreachable, error.NetworkDown => "ENETUNREACH",
            error.InvalidFormat, error.UnexpectedCharacter, error.InvalidPort, error.InvalidHostName, error.UriMissingHost => "ERR_INVALID_URL",
            error.UnsupportedUriScheme => "ERR_INVALID_PROTOCOL",
            else => "ECONNRESET",
        };
        RtHelpers.freeBytes(work_alloc, job.err_msg);
        job.err_msg = std.fmt.allocPrint(work_alloc, "request failed: {s} ({s})", .{ job.err_code, @errorName(err) }) catch @panic("out of memory");
    }
    fn startJob(req_col: *Collection, direct_end: bool, is_write: bool, initial_bytes: []const u8) void {
        const req = req_col.data.http_client_req.?;
        const U = NodeHttpClient;
        const job = work_alloc.create(ClientJob) catch @panic("out of memory");
        const has_cl = U.hasHeaderName(req.headers.items, "content-length");
        const has_te = U.hasHeaderName(req.headers.items, "transfer-encoding");
        const bodiless = std.ascii.eqlIgnoreCase(req.method, "GET") or std.ascii.eqlIgnoreCase(req.method, "HEAD");
        job.* = .{ .req_col = req_col.read().collection, .method = U.dupeBytes(work_alloc, req.method), .url = U.dupeBytes(work_alloc, req.url), .agent = req.agent, .use_chunked = has_te or (!direct_end and !has_cl and (!bodiless or is_write)), .direct_end = direct_end, .initial_body_len = initial_bytes.len, .reject_unauth = req.reject_unauth, .ca_pem = U.dupeBytes(work_alloc, req.ca_pem), .servername = U.dupeBytes(work_alloc, req.servername), .write_ended = direct_end };
        for (req.headers.items) |h| job.req_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        if (initial_bytes.len > 0) job.write_chunks.append(work_alloc, U.dupeBytes(work_alloc, initial_bytes)) catch @panic("out of memory");
        if (std.Uri.parse(req.url)) |uri| {
            var hbuf: [std.Io.net.HostName.max_len]u8 = undefined;
            if (if (uri.host) |hc| (hc.toRaw(&hbuf) catch null) else null) |raw_h| {
                const host = if (raw_h.len >= 2 and raw_h[0] == '[' and raw_h[raw_h.len - 1] == ']') raw_h[1 .. raw_h.len - 1] else raw_h;
                const is_https = std.ascii.eqlIgnoreCase(uri.scheme, "https");
                job.host = U.dupeBytes(work_alloc, host);
                job.port = uri.port orelse if (is_https) 443 else 80;
                if (!is_https and req.agent.use_pool and req.agent.keep_alive and req.agent.max_sockets == std.math.maxInt(usize)) {
                    if (HttpAgentPool.acquire(req.agent.agent_id, host, job.port, req.agent.fifo)) |pooled| {
                        job.pre_stream = pooled;
                        job.reused_socket.store(true, .release);
                        req.reused_socket = true;
                    }
                }
            }
        } else |_| {}
        req.active_job = job;
        job.thread = std.Thread.spawn(.{}, clientWorker, .{job}) catch @panic("thread spawn failed");
        jobs.append(allocator, job) catch @panic("out of memory");
    }
    fn clientWorker(job: *ClientJob) void {
        defer {
            job.done.store(true, .release);
            if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
        }
        const uri = std.Uri.parse(job.url) catch |err| return setJobErr(job, err);
        if (uri.host == null) return setJobErr(job, error.UriMissingHost);
        if (std.ascii.eqlIgnoreCase(uri.scheme, "http")) return HttpWireClient.executePlainHttp(job, uri);
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "https")) return setJobErr(job, error.UnsupportedUriScheme);
        const body = job.collectFullBody() catch |err| return setJobErr(job, err);
        defer RtHelpers.freeBytes(work_alloc, body);
        if (comptime feat.tls) if (!job.reject_unauth or job.ca_pem.len > 0) return HttpWireClient.executeTls(job, uri, body);
        HttpWireClient.executeStdHttps(job, uri, body);
    }
    fn deliverJob(job: *ClientJob) void {
        const U = NodeHttpClient;
        const req = job.req_col.data.http_client_req.?;
        req.reused_socket = job.reused_socket.load(.acquire);
        if (req.active_job == job) req.active_job = null;
        const req_v = V{ .collection = job.req_col };
        defer req.clearListeners();
        if (pending != null or req.destroyed) return;
        if (job.ok) {
            const inc = allocator.create(HttpIncoming) catch @panic("out of memory");
            inc.* = .{ .method_owned = false, .http_version = job.http_version, .http_ver_owned = true, .slices_on_work_alloc = true, .status_code = job.status_code, .status_message = job.status_message, .headers_obj = U.buildHeadersObj(job.res_headers.items), .body = job.res_body };
            job.http_version = &.{};
            job.status_message = &.{};
            job.res_body = &.{};
            const res_v = Collection.makeHttpIncoming(inc);
            defer res_v.drop();
            inc.in_dispatch = true;
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[0], req_v, &.{res_v});
            inc.in_dispatch = false;
            if (pending != null) inc.clearListeners() else if (inc.hasFlowTrigger() and !inc.paused) NodeHttpAgent.flushIncoming(inc, res_v);
            if (pending == null) _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], req_v, &.{});
        } else {
            const err_v = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(job.err_msg), str("code"), str(job.err_code) });
            err_v.collection.is_error = true;
            if (req.listeners[1].items.items.len == 0) {
                pending = err_v;
                return;
            }
            defer err_v.drop();
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[1], req_v, &.{err_v});
            if (pending == null) _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], req_v, &.{});
        }
    }
    fn poll() bool {
        HttpAgentPool.reapDead();
        var finished: std.ArrayList(*ClientJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) {
            if (jobs.items[i].done.load(.acquire)) finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory") else i += 1;
        }
        for (finished.items) |job| {
            if (job.thread) |t| t.join();
            deliverJob(job);
            job.req_col.drop();
            job.freeWorkMemory();
        }
        return finished.items.len > 0;
    }
    fn cleanup() void {
        HttpAgentPool.beginShutdown();
        var pending_jobs = jobs;
        jobs = .empty;
        for (pending_jobs.items) |job| job.abort();
        for (pending_jobs.items) |job| {
            if (job.thread) |t| t.join();
            if (job.req_col.data.http_client_req) |r| {
                r.active_job = null;
                r.clearListeners();
            }
            job.req_col.drop();
            job.freeWorkMemory();
        }
        pending_jobs.deinit(allocator);
        while (all_reqs.items.len > 0) all_reqs.pop().?.clearListeners();
        all_reqs.deinit(allocator);
        all_reqs = .empty;
    }
};

const NodeHttpClient = struct {
    const eq = std.mem.eql;
    const TargetSpec = struct {
        protocol: []u8,
        hostname: []u8,
        port: []u8,
        path: []u8,
        method: []u8,
        reject_unauth: bool = true,
        ca_pem: []u8 = &.{},
        servername: []u8 = &.{},
        agent_mode: enum { default, disabled, custom } = .default,
        agent_obj: ?*Collection = null,
        fn deinit(self: *TargetSpec) void {
            inline for (.{ self.protocol, self.hostname, self.port, self.path, self.method, self.ca_pem, self.servername }) |s| RtHelpers.freeBytes(allocator, s);
        }
    };

    const dupeBytes = RtHelpers.dupeBytes;
    const statusCodes = NodeHttpAgent.statusCodes;
    const methodsList = NodeHttpAgent.methodsList;
    const common_headers = std.StaticStringMapWithEql(void, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
        .{"host"},             .{"connection"},     .{"accept"},         .{"accept-encoding"}, .{"accept-language"}, .{"user-agent"}, .{"content-type"},
        .{"content-length"},   .{"cookie"},         .{"authorization"},  .{"cache-control"},   .{"origin"},          .{"referer"},    .{"x-forwarded-for"},
        .{"x-requested-with"}, .{"x-powered-by"},   .{"etag"},           .{"date"},            .{"vary"},            .{"keep-alive"}, .{"transfer-encoding"},
        .{"sec-fetch-mode"},   .{"sec-fetch-site"}, .{"sec-fetch-dest"}, .{"if-none-match"},   .{"set-cookie"},      .{"location"},   .{"content-encoding"},
    });
    const common_hdr_vals = std.StaticStringMap(void).initComptime(.{
        .{"keep-alive"}, .{"close"},                    .{"*/*"},               .{"application/json"}, .{"application/json; charset=utf-8"}, .{"text/plain"}, .{"text/plain; charset=utf-8"},
        .{"text/html"},  .{"text/html; charset=utf-8"}, .{"gzip, deflate, br"}, .{"gzip, deflate"},    .{"gzip"},                            .{"chunked"},    .{"no-cache"},
        .{"Express"},    .{"Accept-Encoding"},
    });

    fn internHeaderName(name: []const u8) ?[]const u8 {
        return if (common_headers.getIndex(name)) |idx| common_headers.keys()[idx] else null;
    }
    fn makeHeaderVal(val: []const u8) V {
        return if (common_hdr_vals.getIndex(val)) |idx| str(common_hdr_vals.keys()[idx]) else String.copy(val);
    }
    fn hasHeaderName(items: []const HttpHeaderPair, name: []const u8) bool {
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return true;
        return false;
    }
    fn freePairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair)) void {
        for (list.items) |p| {
            RtHelpers.freeBytes(alloc, p.name);
            RtHelpers.freeBytes(alloc, p.value);
        }
        list.deinit(alloc);
    }
    fn validateHeader(name: []const u8, value: []const u8) bool {
        var bad = name.len == 0;
        for (name) |c| bad = bad or c == ':' or c == '\r' or c == '\n' or c <= 0x20 or c >= 0x7F;
        if (bad) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token");
            return false;
        }
        for (value) |c| if (c == '\r' or c == '\n') {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_CHAR", "Invalid character in header content");
            return false;
        };
        return true;
    }
    fn removeHeaderInList(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8) void {
        var i: usize = 0;
        while (i < list.items.len) {
            if (std.ascii.eqlIgnoreCase(list.items[i].name, name)) {
                const rem = list.orderedRemove(i);
                RtHelpers.freeBytes(alloc, rem.name);
                RtHelpers.freeBytes(alloc, rem.value);
            } else i += 1;
        }
    }
    fn appendHeaderVal(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8, val: V) bool {
        if (val == .undef or val == .collection or val == .callable) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value");
            return false;
        }
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!validateHeader(name, txt)) return false;
        list.append(alloc, .{ .name = dupeBytes(alloc, name), .value = dupeBytes(alloc, txt) }) catch @panic("out of memory");
        return true;
    }
    fn setHeaderInList(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8, value: V) bool {
        if (!validateHeader(name, "")) return false;
        removeHeaderInList(alloc, list, name);
        if (value == .collection and value.collection.kind == .array) {
            for (value.collection.items) |item| if (!appendHeaderVal(alloc, list, name, item)) return false;
            return true;
        }
        return appendHeaderVal(alloc, list, name, value);
    }
    fn getHeaderFromList(items: []const HttpHeaderPair, k: V) V {
        if (k != .str) return .undef;
        var first: ?[]const u8 = null;
        var matches: std.ArrayList(V) = .empty;
        defer matches.deinit(allocator);
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, k.str.bytes)) {
            if (first == null) first = h.value else {
                if (matches.items.len == 0) matches.append(allocator, makeHeaderVal(first.?)) catch @panic("out of memory");
                matches.append(allocator, makeHeaderVal(h.value)) catch @panic("out of memory");
            }
        };
        return if (matches.items.len > 0) Collection.make(true, matches.items) else if (first) |m| makeHeaderVal(m) else .undef;
    }
    fn applyHeaderObject(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), hc: *Collection) bool {
        const order = Objects.ownIndices(hc.items);
        defer allocator.free(order);
        for (order) |pos| if (hc.items[pos + 1] != .undef and !setHeaderInList(alloc, list, hc.items[pos].str.bytes, hc.items[pos + 1])) return false;
        return true;
    }
    fn buildHeadersObj(pairs: []const HttpHeaderPair) V {
        const obj = Collection.make(false, &.{});
        if (pairs.len > 0) obj.collection.reserveItems(pairs.len * 2);
        for (pairs) |p| {
            const static_low = internHeaderName(p.name);
            var stack_low: [128]u8 = undefined;
            var heap_low: ?[]u8 = null;
            defer if (heap_low) |hl| allocator.free(hl);
            const low: []const u8 = static_low orelse blk: {
                const dst = if (p.name.len <= stack_low.len) stack_low[0..p.name.len] else hblk: {
                    heap_low = allocator.alloc(u8, p.name.len) catch @panic("out of memory");
                    break :hblk heap_low.?;
                };
                for (p.name, 0..) |c, i| dst[i] = std.ascii.toLower(c);
                break :blk dst;
            };
            if (eq(u8, low, "set-cookie")) {
                if (obj.collection.lookup("set-cookie")) |slot| slot.collection.pushItem(makeHeaderVal(p.value)) else obj.collection.appendPair(str("set-cookie"), Collection.make(true, &.{makeHeaderVal(p.value)}));
            } else if (obj.collection.lookup(low)) |slot| {
                slot.replace(String.adopt(std.mem.concat(allocator, u8, &.{ slot.str.bytes, if (eq(u8, low, "cookie")) "; " else ", ", p.value }) catch @panic("out of memory")));
            } else {
                const key_v: V = if (static_low) |sl| str(sl) else if (heap_low) |hl| blk: {
                    heap_low = null;
                    break :blk String.adopt(hl);
                } else String.copy(low);
                obj.collection.appendPair(key_v, makeHeaderVal(p.value));
            }
        }
        return obj;
    }
    fn applyUrlToSpec(spec: *TargetSpec, u: *const UrlObject) bool {
        if (!eq(u8, u.protocol, "http:") and !eq(u8, u.protocol, "https:")) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
            return false;
        }
        RtHelpers.replaceStr(&spec.protocol, u.protocol);
        RtHelpers.replaceStr(&spec.hostname, u.hostname);
        RtHelpers.replaceStr(&spec.port, u.port);
        RtHelpers.adoptStr(&spec.path, std.mem.concat(allocator, u8, &.{ if (u.pathname.len > 0) u.pathname else "/", u.search }) catch @panic("out of memory"));
        return true;
    }
    fn applyOptions(spec: *TargetSpec, headers: *std.ArrayList(HttpHeaderPair), opts: *Collection) bool {
        if (opts.lookup("protocol")) |s| if (s.* == .str and s.str.bytes.len > 0) RtHelpers.adoptStr(&spec.protocol, if (s.str.bytes[s.str.bytes.len - 1] == ':') dupeBytes(allocator, s.str.bytes) else std.mem.concat(allocator, u8, &.{ s.str.bytes, ":" }) catch @panic("out of memory"));
        const hn = opts.lookup("hostname");
        if (hn != null and hn.?.* == .str and hn.?.*.str.bytes.len > 0) RtHelpers.replaceStr(&spec.hostname, hn.?.*.str.bytes) else if (opts.lookup("host")) |s| if (s.* == .str and s.str.bytes.len > 0) {
            if (UrlBuiltin.splitHostPort(s.str.bytes)) |hp| {
                if (hp.host.len > 0) RtHelpers.replaceStr(&spec.hostname, hp.host);
                if (hp.port.len > 0) RtHelpers.replaceStr(&spec.port, hp.port);
            } else RtHelpers.replaceStr(&spec.hostname, s.str.bytes);
        };
        if (opts.lookup("port")) |s| if (s.* != .undef and s.* != .nil) {
            var pbuf: [64]u8 = undefined;
            const ptxt = Builtins.asText(s.*, &pbuf);
            if (ptxt.len > 0) RtHelpers.replaceStr(&spec.port, ptxt);
        };
        if (opts.lookup("path")) |s| if (s.* == .str and s.str.bytes.len > 0) RtHelpers.adoptStr(&spec.path, if (s.str.bytes[0] == '/') dupeBytes(allocator, s.str.bytes) else std.mem.concat(allocator, u8, &.{ "/", s.str.bytes }) catch @panic("out of memory"));
        if (opts.lookup("method")) |s| if (s.* == .str and s.str.bytes.len > 0) {
            const up = allocator.alloc(u8, s.str.bytes.len) catch @panic("out of memory");
            for (s.str.bytes, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            RtHelpers.adoptStr(&spec.method, up);
        };
        if (opts.lookup("headers")) |s| if (s.* == .collection and s.collection.kind == .object and !applyHeaderObject(allocator, headers, s.collection)) return false;
        if (opts.lookup("rejectUnauthorized")) |s| if (s.* == .boolean) {
            spec.reject_unauth = s.boolean;
        };
        if (opts.lookup("servername")) |s| if (s.* == .str and s.str.bytes.len > 0) RtHelpers.replaceStr(&spec.servername, s.str.bytes);
        if (opts.lookup("ca")) |s| if (s.* == .str and s.str.bytes.len > 0) RtHelpers.replaceStr(&spec.ca_pem, s.str.bytes) else if (BinaryViews.extractBytes(s.*)) |b| if (b.len > 0) RtHelpers.replaceStr(&spec.ca_pem, b);
        if (opts.lookup("agent")) |s| {
            if ((s.* == .boolean and !s.boolean) or s.* == .nil) spec.agent_mode = .disabled else if (s.* == .collection and s.collection.kind == .object) {
                spec.agent_mode = .custom;
                spec.agent_obj = s.collection;
            }
        }
        return true;
    }
    fn request(args: []const V, auto_end: bool) V {
        return requestWithProto(args, auto_end, "http:");
    }
    fn requestWithProto(args: []const V, auto_end: bool, default_proto: []const u8) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);
        var spec = TargetSpec{ .protocol = dupeBytes(allocator, default_proto), .hostname = dupeBytes(allocator, "localhost"), .port = &.{}, .path = dupeBytes(allocator, "/"), .method = dupeBytes(allocator, "GET") };
        defer spec.deinit();
        var req_headers: std.ArrayList(HttpHeaderPair) = .empty;
        var adopted = false;
        defer if (!adopted) freePairs(allocator, &req_headers);
        var opts_col: ?*Collection = null;
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0 == .str or (a0 == .collection and a0.collection.kind == .url)) {
            const parsed = if (a0 == .str) (UrlBuiltin.parseUrl(a0.str.bytes, null) orelse return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_URL", "Invalid URL")) else null;
            defer if (parsed) |p| p.deinit();
            if (!applyUrlToSpec(&spec, if (parsed) |p| p else a0.collection.data.url.?)) return .undef;
            if (a1 == .callable) cb = a1 else if (a1 == .collection and a1.collection.kind == .object) {
                opts_col = a1.collection;
                if (Builtins.arg(args, 2) == .callable) cb = args[2];
            }
        } else if (a0 == .collection and a0.collection.kind == .object) {
            opts_col = a0.collection;
            if (a1 == .callable) cb = a1;
        } else return Flow.throwError("TypeError", "Invalid arguments for http.request");
        if (opts_col) |oc| if (!applyOptions(&spec, &req_headers, oc)) return .undef;
        if (!eq(u8, spec.protocol, "http:") and !eq(u8, spec.protocol, "https:")) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
        const hp = if (std.mem.indexOfScalar(u8, spec.hostname, ':') != null and spec.hostname[0] != '[') std.mem.concat(allocator, u8, &.{ "[", spec.hostname, "]" }) catch @panic("out of memory") else dupeBytes(allocator, spec.hostname);
        defer RtHelpers.freeBytes(allocator, hp);
        const req = allocator.create(HttpClientReq) catch @panic("out of memory");
        req.* = .{ .method = dupeBytes(allocator, spec.method), .url = std.mem.concat(allocator, u8, &.{ spec.protocol, "//", hp, if (spec.port.len > 0) ":" else "", spec.port, spec.path }) catch @panic("out of memory"), .headers = req_headers, .reject_unauth = spec.reject_unauth, .ca_pem = dupeBytes(allocator, spec.ca_pem), .servername = dupeBytes(allocator, spec.servername), .agent = NodeHttpAgent.resolveAgentCfg(spec.agent_mode == .disabled, eq(u8, spec.protocol, "https:"), spec.agent_obj) };
        adopted = true;
        HttpClientRuntime.all_reqs.append(allocator, req) catch @panic("out of memory");
        if (cb) |f| req.listeners[0].add(f, false);
        const req_v = Collection.makeHttpClientReq(req);
        if (auto_end) {
            req.headers_sent = true;
            req.ended = true;
            HttpClientRuntime.startJob(req_v.collection, true, false, &.{});
        }
        return req_v;
    }
    fn reqEventIdx(ev: []const u8) ?usize {
        inline for (.{ "response", "error", "finish", "close", "pipe", "unpipe" }, 0..) |nm, i| if (eq(u8, ev, nm)) return i;
        return null;
    }
    fn isReqEnded(col: *const Collection) bool {
        return col.data.http_client_req.?.ended or col.data.http_client_req.?.destroyed;
    }
    fn emitReqEvent(col: *Collection, ev_name: []const u8, borrowed: []const V) bool {
        return if (reqEventIdx(ev_name)) |idx| NodeHttpAgent.emitListWithReceiver(&col.data.http_client_req.?.listeners[idx], .{ .collection = col }, borrowed) else false;
    }
    fn reqMethodFn(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                return if (frame.receiver == .collection and frame.receiver.collection.kind == .http_client_req) reqMethod(name, frame.receiver, frame.args) else Flow.throwError("TypeError", "Illegal invocation");
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn reqGetProperty(req: *const HttpClientReq, name: []const u8) V {
        if (eq(u8, name, "reusedSocket")) return boolean(if (req.active_job) |j| j.reused_socket.load(.acquire) else req.reused_socket);
        if (eq(u8, name, "headersSent")) return boolean(req.headers_sent);
        if (eq(u8, name, "writableEnded") or eq(u8, name, "finished") or eq(u8, name, "writableFinished")) return boolean(req.ended);
        if (eq(u8, name, "writable")) return boolean(!req.ended and !req.destroyed);
        if (eq(u8, name, "destroyed")) return boolean(req.destroyed);
        if (eq(u8, name, "method")) return String.copy(req.method);
        if (eq(u8, name, "socket") or eq(u8, name, "connection")) return NodeHttpAgent.getSharedSocket();
        inline for (.{ .{ "setHeader", 2 }, .{ "getHeader", 1 }, .{ "hasHeader", 1 }, .{ "removeHeader", 1 }, .{ "getHeaders", 0 }, .{ "flushHeaders", 0 }, .{ "write", 3 }, .{ "end", 3 }, .{ "destroy", 0 }, .{ "abort", 0 }, .{ "on", 2 }, .{ "once", 2 }, .{ "addListener", 2 }, .{ "off", 2 }, .{ "removeListener", 2 }, .{ "emit", 1 }, .{ "removeAllListeners", 1 } }) |spec| if (eq(u8, name, spec[0])) return reqMethodFn(spec[0], spec[1]);
        return .undef;
    }
    fn reqWriteOrEnd(comptime is_end: bool, base: V, req: *HttpClientReq, args: []const V) V {
        if (req.ended) {
            if (!is_end) return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            if (RtHelpers.parseWriteArgs(args, true).cb) |cb| RtHelpers.scheduleCallback(cb, null);
            return base.read();
        }
        if (req.destroyed) return if (is_end) base.read() else RtHelpers.throwCodeError("Error", "ERR_STREAM_DESTROYED", "Cannot call write after a stream was destroyed");
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (!NodeHttpAgent.appendBodyChunk(allocator, &buf, w.chunk, w.enc)) return .undef;
        if (is_end) req.ended = true;
        if (!req.headers_sent) {
            req.headers_sent = true;
            HttpClientRuntime.startJob(base.collection, is_end, !is_end, buf.items);
        } else if (req.active_job) |job| job.pushChunk(buf.items, is_end);
        if (is_end) _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[2], base, &.{});
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        return if (is_end) base.read() else boolean(true);
    }
    fn reqMethod(comptime name: []const u8, base: V, args: []const V) V {
        const req = base.collection.data.http_client_req.?;
        if (comptime eq(u8, name, "getHeader")) return getHeaderFromList(req.headers.items, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getHeaders")) return buildHeadersObj(req.headers.items);
        if (comptime eq(u8, name, "hasHeader")) return boolean(Builtins.arg(args, 0) == .str and hasHeaderName(req.headers.items, args[0].str.bytes));
        if (comptime eq(u8, name, "removeHeader") or eq(u8, name, "setHeader")) {
            if (req.headers_sent) return RtHelpers.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot set headers after they are sent to the client");
            const k = Builtins.arg(args, 0);
            if (comptime eq(u8, name, "removeHeader")) {
                if (k == .str) removeHeaderInList(allocator, &req.headers, k.str.bytes);
                return .undef;
            }
            if (k != .str) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string");
            return if (setHeaderInList(allocator, &req.headers, k.str.bytes, Builtins.arg(args, 1))) base.read() else .undef;
        }
        if (comptime eq(u8, name, "flushHeaders")) {
            if (!req.headers_sent and !req.destroyed) {
                req.headers_sent = true;
                HttpClientRuntime.startJob(base.collection, false, false, &.{});
            }
            return .undef;
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) return reqWriteOrEnd(comptime eq(u8, name, "end"), base, req, args);
        if (comptime eq(u8, name, "destroy") or eq(u8, name, "abort")) {
            if (!req.destroyed) {
                req.destroyed = true;
                req.ended = true;
                if (req.active_job) |job| job.abort();
                _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], base, &.{});
                req.clearListeners();
            }
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "ClientRequest.on requires event name and callback");
            if (reqEventIdx(ev.str.bytes)) |idx| if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener")) req.listeners[idx].remove(cb) else req.listeners[idx].add(cb, comptime eq(u8, name, "once"));
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0] == .undef) req.clearListeners() else if (args[0] == .str) if (reqEventIdx(args[0].str.bytes)) |idx| req.listeners[idx].clear();
            return base.read();
        }
        if (comptime eq(u8, name, "emit")) return boolean(Builtins.arg(args, 0) == .str and emitReqEvent(base.collection, args[0].str.bytes, if (args.len > 1) args[1..] else &.{}));
        fail("unsupported http.ClientRequest method");
    }
};
