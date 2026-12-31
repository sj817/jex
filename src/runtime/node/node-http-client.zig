// Native node:http client runtime: HttpClientReq, streaming/keep-alive worker bridge, header codecs, and request/get APIs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const HttpAgentPool = _zls.HttpAgentPool;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpObjPool = _zls.HttpObjPool;
const HttpWireClient = _zls.HttpWireClient;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const HttpAgentCfg = struct { use_pool: bool = true, keep_alive: bool = true, agent_id: u64 = 0, max_free_sockets: usize = 256, max_sockets: usize = std.math.maxInt(usize), fifo: bool = false };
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
        if (std.mem.indexOfScalar(*HttpClientReq, HttpClientRuntime.all_reqs.items, self)) |i| _ = HttpClientRuntime.all_reqs.swapRemove(i);
        NetEventList.clearAll(&self.listeners);
        inline for (.{ self.method, self.url, self.ca_pem, self.servername }) |s| RtHelpers.freeBytes(allocator, s);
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
            inline for (.{ self.method, self.url, self.host, self.ca_pem, self.servername, self.status_message, self.http_version, self.res_body, self.err_msg }) |s| RtHelpers.freeBytes(work_alloc, s);
            inline for (.{ &self.req_headers, &self.res_headers }) |h| NodeHttpClient.freePairs(work_alloc, h);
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
            while (queue.items.len == 0 and !shutting_down) pool_cond.waitUncancelable(global_io, &pool_mutex);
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
        if (worker_count < max_workers) if (std.Thread.spawn(.{}, workerLoop, .{})) |t| {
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
        job.err_code = if (err == error.ConnectionRefused) "ECONNREFUSED" else if (err == error.Timeout) "ETIMEDOUT" else if (err == error.UnknownHostName or err == error.NoAddressReturned or err == error.NameServerFailure) "ENOTFOUND" else if (err == error.HostUnreachable) "EHOSTUNREACH" else if (err == error.NetworkUnreachable or err == error.NetworkDown) "ENETUNREACH" else if (err == error.InvalidFormat or err == error.UnexpectedCharacter or err == error.InvalidPort or err == error.InvalidHostName or err == error.UriMissingHost) "ERR_INVALID_URL" else if (err == error.UnsupportedUriScheme) "ERR_INVALID_PROTOCOL" else "ECONNRESET";
        RtHelpers.freeBytes(work_alloc, job.err_msg);
        job.err_msg = std.fmt.allocPrint(work_alloc, "request failed: {s} ({s})", .{ job.err_code, @errorName(err) }) catch @panic("out of memory");
    }
    fn startJob(req_col: *Collection, direct_end: bool, is_write: bool, initial_bytes: []const u8) void {
        const req = req_col.data.http_client_req.?;
        const U = NodeHttpClient;
        const job = work_alloc.create(ClientJob) catch @panic("out of memory");
        const bodiless = std.ascii.eqlIgnoreCase(req.method, "GET") or std.ascii.eqlIgnoreCase(req.method, "HEAD");
        job.* = .{ .req_col = req_col.read().asCol(), .method = U.dupeBytes(work_alloc, req.method), .url = U.dupeBytes(work_alloc, req.url), .agent = req.agent, .use_chunked = U.hasHeaderName(req.headers.items, "transfer-encoding") or (!direct_end and !U.hasHeaderName(req.headers.items, "content-length") and (!bodiless or is_write)), .direct_end = direct_end, .initial_body_len = initial_bytes.len, .reject_unauth = req.reject_unauth, .ca_pem = U.dupeBytes(work_alloc, req.ca_pem), .servername = U.dupeBytes(work_alloc, req.servername), .write_ended = direct_end };
        for (req.headers.items) |h| job.req_headers.append(work_alloc, U.makePair(work_alloc, h.name, h.value)) catch @panic("out of memory");
        if (initial_bytes.len > 0) job.write_chunks.append(work_alloc, U.dupeBytes(work_alloc, initial_bytes)) catch @panic("out of memory");
        if (std.Uri.parse(req.url)) |uri| {
            var hbuf: [std.Io.net.HostName.max_len]u8 = undefined;
            if (if (uri.host) |hc| (hc.toRaw(&hbuf) catch null) else null) |raw_h| {
                const host = if (raw_h.len >= 2 and raw_h[0] == '[' and raw_h[raw_h.len - 1] == ']') raw_h[1 .. raw_h.len - 1] else raw_h;
                const is_https = std.ascii.eqlIgnoreCase(uri.scheme, "https");
                job.host = U.dupeBytes(work_alloc, host);
                job.port = uri.port orelse if (is_https) 443 else 80;
                if (!is_https and req.agent.use_pool and req.agent.keep_alive and req.agent.max_sockets == std.math.maxInt(usize)) if (HttpAgentPool.acquire(req.agent.agent_id, host, job.port, req.agent.fifo)) |pooled| {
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
        if (std.ascii.eqlIgnoreCase(uri.scheme, "http")) return HttpWireClient.executePlainHttp(job, uri);
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "https")) return setJobErr(job, error.UnsupportedUriScheme);
        const body = job.collectFullBody() catch |err| return setJobErr(job, err);
        defer RtHelpers.freeBytes(work_alloc, body);
        if (comptime feat.tls) if (!job.reject_unauth or job.ca_pem.len > 0) return HttpWireClient.executeTls(job, uri, body);
        HttpWireClient.executeStdHttps(job, uri, body);
    }
    fn deliverJob(job: *ClientJob) void {
        const req = job.req_col.data.http_client_req.?;
        req.reused_socket = job.reused_socket.load(.acquire);
        if (req.active_job == job) req.active_job = null;
        const req_v = V.makeCol(job.req_col);
        defer NetEventList.clearAll(&req.listeners);
        if (pending != null or req.destroyed) return;
        if (!job.ok) {
            const err_v = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(job.err_msg), str("code"), str(job.err_code) });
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
            if (pending != null) inc.clearListeners() else if (inc.hasFlowTrigger() and !inc.paused) NodeHttpAgent.flushIncoming(inc, res_v);
        }
        if (pending == null) _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], req_v, &.{});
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
            deliverJob(job);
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
            job.req_col.drop();
            job.freeWorkMemory();
        }
        jobs.deinit(allocator);
        while (all_reqs.items.len > 0) NetEventList.clearAll(&all_reqs.pop().?.listeners);
        all_reqs.deinit(allocator);
        jobs = .empty;
        all_reqs = .empty;
    }
};
pub const NodeHttpClient = struct {
    const eq = std.mem.eql;
    const TargetSpec = struct { protocol: []u8, hostname: []u8, port: []u8, path: []u8, method: []u8, reject_unauth: bool = true, ca_pem: []u8 = &.{}, servername: []u8 = &.{}, agent_mode: enum { default, disabled, custom } = .default, agent_obj: ?*Collection = null };
    const LowerKey = struct { low: []const u8, static: ?[]const u8 };
    const dupeBytes = RtHelpers.dupeBytes;
    const statusCodes = NodeHttpAgent.statusCodes;
    const methodsList = NodeHttpAgent.methodsList;
    const common_headers = std.StaticStringMapWithEql(void, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{ .{"host"}, .{"connection"}, .{"accept"}, .{"accept-encoding"}, .{"accept-language"}, .{"user-agent"}, .{"content-type"}, .{"content-length"}, .{"cookie"}, .{"authorization"}, .{"cache-control"}, .{"origin"}, .{"referer"}, .{"x-forwarded-for"}, .{"x-requested-with"}, .{"x-powered-by"}, .{"etag"}, .{"date"}, .{"vary"}, .{"keep-alive"}, .{"transfer-encoding"}, .{"sec-fetch-mode"}, .{"sec-fetch-site"}, .{"sec-fetch-dest"}, .{"if-none-match"}, .{"set-cookie"}, .{"location"}, .{"content-encoding"} });
    const static_raw_headers = std.StaticStringMap(void).initComptime(.{ .{"Host"}, .{"host"}, .{"Connection"}, .{"connection"}, .{"Content-Type"}, .{"content-type"}, .{"Content-Length"}, .{"content-length"}, .{"User-Agent"}, .{"user-agent"}, .{"Accept"}, .{"accept"}, .{"Accept-Encoding"}, .{"accept-encoding"}, .{"Authorization"}, .{"authorization"}, .{"Cookie"}, .{"cookie"}, .{"Cache-Control"}, .{"cache-control"}, .{"Keep-Alive"}, .{"keep-alive"}, .{"Transfer-Encoding"}, .{"transfer-encoding"}, .{"Set-Cookie"}, .{"set-cookie"}, .{"X-Powered-By"}, .{"x-powered-by"}, .{"ETag"}, .{"etag"}, .{"Vary"}, .{"vary"}, .{"Date"}, .{"date"} });
    const common_hdr_vals = std.StaticStringMap(void).initComptime(.{ .{"keep-alive"}, .{"close"}, .{"*/*"}, .{"application/json"}, .{"application/json; charset=utf-8"}, .{"text/plain"}, .{"text/plain; charset=utf-8"}, .{"text/html"}, .{"text/html; charset=utf-8"}, .{"gzip, deflate, br"}, .{"gzip, deflate"}, .{"gzip"}, .{"chunked"}, .{"no-cache"}, .{"Express"}, .{"Accept-Encoding"}, .{"jex-express"}, .{"jex-koa"}, .{"jex-hono"}, .{"jex-polka"}, .{"jex-fastify"}, .{"0"} });
    fn makePair(alloc: std.mem.Allocator, name: []const u8, val: []const u8) HttpHeaderPair {
        const sn = if (static_raw_headers.getIndex(name)) |i| static_raw_headers.keys()[i] else null;
        const sv = if (common_hdr_vals.getIndex(val)) |i| common_hdr_vals.keys()[i] else null;
        return .{ .name = sn orelse dupeBytes(alloc, name), .value = sv orelse dupeBytes(alloc, val), .name_owned = sn == null, .value_owned = sv == null };
    }
    fn makeHeaderVal(val: []const u8) V {
        return if (common_hdr_vals.getIndex(val)) |i| str(common_hdr_vals.keys()[i]) else String.copy(val);
    }
    fn hasHeaderName(items: []const HttpHeaderPair, name: []const u8) bool {
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return true;
        return false;
    }
    fn freePairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair)) void {
        resetPairs(alloc, list, 0);
    }
    fn resetPairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), max_cap: usize) void {
        for (list.items) |p| {
            if (p.name_owned) RtHelpers.freeConstBytes(alloc, p.name);
            if (p.value_owned) RtHelpers.freeConstBytes(alloc, p.value);
        }
        if (list.capacity <= max_cap) return list.clearRetainingCapacity();
        list.deinit(alloc);
        list.* = .empty;
    }
    fn lowerHeaderKey(name: []const u8, stack_low: *[128]u8, heap_low: *?[]u8) LowerKey {
        if (common_headers.getIndex(name)) |idx| return .{ .low = common_headers.keys()[idx], .static = common_headers.keys()[idx] };
        const dst = if (name.len <= stack_low.len) stack_low[0..name.len] else blk: {
            heap_low.* = allocator.alloc(u8, name.len) catch @panic("out of memory");
            break :blk heap_low.*.?;
        };
        for (name, 0..) |c, i| dst[i] = std.ascii.toLower(c);
        return .{ .low = dst, .static = null };
    }
    fn takeLowerKeyV(lk: LowerKey, heap_low: *?[]u8) V {
        if (lk.static) |sl| return str(sl);
        const hl = heap_low.* orelse return String.copy(lk.low);
        heap_low.* = null;
        return String.adopt(hl);
    }
    fn validateHeader(name: []const u8, value: []const u8) bool {
        var bad = name.len == 0;
        for (name) |c| bad = bad or c == ':' or c == '\r' or c == '\n' or c <= 0x20 or c >= 0x7F;
        if (bad) return !RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token").isUndef();
        for (value) |c| if (c == '\r' or c == '\n') return !RtHelpers.throwCodeError("TypeError", "ERR_INVALID_CHAR", "Invalid character in header content").isUndef();
        return true;
    }
    fn removeHeaderInList(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8) void {
        var i: usize = 0;
        while (i < list.items.len) {
            if (std.ascii.eqlIgnoreCase(list.items[i].name, name)) {
                const p = list.orderedRemove(i);
                if (p.name_owned) RtHelpers.freeConstBytes(alloc, p.name);
                if (p.value_owned) RtHelpers.freeConstBytes(alloc, p.value);
            } else i += 1;
        }
    }
    fn appendHeaderVal(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8, val: V) bool {
        if (val.isUndef() or val.isCol() or val.isCall()) return !RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value").isUndef();
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!validateHeader(name, txt)) return false;
        list.append(alloc, makePair(alloc, name, txt)) catch @panic("out of memory");
        return true;
    }
    fn setHeaderInList(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), name: []const u8, value: V) bool {
        if (!validateHeader(name, "")) return false;
        removeHeaderInList(alloc, list, name);
        if (value.isCol() and value.asCol().kind == .array) {
            for (value.asCol().items) |item| if (!appendHeaderVal(alloc, list, name, item)) return false;
            return true;
        }
        return appendHeaderVal(alloc, list, name, value);
    }
    fn getHeaderFromList(items: []const HttpHeaderPair, k: V) V {
        if (!k.isStr()) return .undef;
        var first: ?[]const u8 = null;
        var matches: std.ArrayList(V) = .empty;
        defer matches.deinit(allocator);
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, k.asStr().bytes)) {
            if (first == null) first = h.value else {
                if (matches.items.len == 0) matches.append(allocator, makeHeaderVal(first.?)) catch @panic("out of memory");
                matches.append(allocator, makeHeaderVal(h.value)) catch @panic("out of memory");
            }
        };
        return if (matches.items.len > 0) Collection.make(true, matches.items) else if (first) |m| makeHeaderVal(m) else .undef;
    }
    fn ownPairs(c: *Collection, pbuf: *[ShapeTable.max_dense_props * 2]V) []const V {
        if (!c.isDense()) return c.items;
        var kbuf: [ShapeTable.max_dense_props]V = undefined;
        const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
        for (0..n) |j| pbuf[j * 2 ..][0..2].* = .{ kbuf[j], c.items[j] };
        return pbuf[0 .. n * 2];
    }
    fn applyHeaderObject(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), hc: *Collection) bool {
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs = ownPairs(hc, &pbuf);
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        for (order) |pos| if (!pairs[pos + 1].isUndef() and !setHeaderInList(alloc, list, pairs[pos].asStr().bytes, pairs[pos + 1])) return false;
        return true;
    }
    fn buildHeadersMap(comptime distinct: bool, pairs: []const HttpHeaderPair) V {
        const obj = Collection.make(false, &.{});
        if (pairs.len > 0) obj.asCol().reserveItems(pairs.len * 2);
        for (pairs) |p| {
            var stack_low: [128]u8 = undefined;
            var heap_low: ?[]u8 = null;
            defer if (heap_low) |hl| allocator.free(hl);
            const lk = lowerHeaderKey(p.name, &stack_low, &heap_low);
            const val_v = if (!p.value_owned) str(p.value) else makeHeaderVal(p.value);
            if (comptime distinct) {
                if (obj.asCol().lookup(lk.low)) |slot| slot.asCol().pushItem(val_v) else obj.asCol().appendPair(takeLowerKeyV(lk, &heap_low), Collection.make(true, &.{val_v}));
            } else if (eq(u8, lk.low, "set-cookie")) {
                if (obj.asCol().lookup("set-cookie")) |slot| slot.asCol().pushItem(val_v) else obj.asCol().appendPair(str("set-cookie"), Collection.make(true, &.{val_v}));
            } else if (obj.asCol().lookup(lk.low)) |slot| {
                val_v.drop();
                slot.replace(String.adopt(std.mem.concat(allocator, u8, &.{ slot.asStr().bytes, if (eq(u8, lk.low, "cookie")) "; " else ", ", p.value }) catch @panic("out of memory")));
            } else obj.asCol().appendPair(takeLowerKeyV(lk, &heap_low), val_v);
        }
        return obj;
    }
    fn buildHeadersObj(pairs: []const HttpHeaderPair) V {
        return buildHeadersMap(false, pairs);
    }
    fn buildIncomingHeaders(comptime raw: bool, pairs: []const HttpHeaderPair, fallback_obj: V) V {
        if (!raw and pairs.len > 0) return buildHeadersMap(true, pairs);
        const out = Collection.make(raw, &.{});
        if (raw and pairs.len > 0) {
            out.asCol().allocItems(pairs.len * 2);
            for (pairs, 0..) |p, i| {
                out.asCol().items[i * 2] = if (!p.name_owned) str(p.name) else String.copy(p.name);
                out.asCol().items[i * 2 + 1] = if (!p.value_owned) str(p.value) else makeHeaderVal(p.value);
            }
            return out;
        }
        if (!fallback_obj.isCol() or fallback_obj.asCol().kind != .object) return out;
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const fb_pairs = ownPairs(fallback_obj.asCol(), &pbuf);
        const order = Objects.ownIndices(fb_pairs);
        defer allocator.free(order);
        for (order) |pos| {
            const vals: []const V = if (fb_pairs[pos + 1].isCol() and fb_pairs[pos + 1].asCol().kind == .array) fb_pairs[pos + 1].asCol().items else if (!fb_pairs[pos + 1].isUndef()) &.{fb_pairs[pos + 1]} else &.{};
            if (comptime raw) {
                for (vals) |it| {
                    out.asCol().pushItem(fb_pairs[pos].read());
                    out.asCol().pushItem(it.read());
                }
            } else if (vals.len > 0) {
                const copy = Collection.make(true, &.{});
                for (vals) |it| copy.asCol().pushItem(it.read());
                out.asCol().appendPair(fb_pairs[pos].read(), copy);
            }
        }
        return out;
    }
    fn applyOptions(spec: *TargetSpec, headers: *std.ArrayList(HttpHeaderPair), opts: *Collection) bool {
        const optStr = NodeHttpAgent.optStr;
        if (optStr(opts, "protocol")) |p| RtHelpers.adoptStr(&spec.protocol, if (p[p.len - 1] == ':') dupeBytes(allocator, p) else std.mem.concat(allocator, u8, &.{ p, ":" }) catch @panic("out of memory"));
        if (optStr(opts, "hostname")) |h| RtHelpers.replaceStr(&spec.hostname, h) else if (optStr(opts, "host")) |h| if (UrlBuiltin.splitHostPort(h)) |hp| {
            if (hp.host.len > 0) RtHelpers.replaceStr(&spec.hostname, hp.host);
            if (hp.port.len > 0) RtHelpers.replaceStr(&spec.port, hp.port);
        } else RtHelpers.replaceStr(&spec.hostname, h);
        if (opts.lookup("port")) |s| if (!s.*.isUndef() and !s.*.isNil()) {
            var pbuf: [64]u8 = undefined;
            if (Builtins.asText(s.*, &pbuf).len > 0) RtHelpers.replaceStr(&spec.port, Builtins.asText(s.*, &pbuf));
        };
        if (optStr(opts, "path")) |p| RtHelpers.adoptStr(&spec.path, if (p[0] == '/') dupeBytes(allocator, p) else std.mem.concat(allocator, u8, &.{ "/", p }) catch @panic("out of memory"));
        if (optStr(opts, "method")) |m| {
            const up = allocator.alloc(u8, m.len) catch @panic("out of memory");
            for (m, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            RtHelpers.adoptStr(&spec.method, up);
        }
        if (opts.lookup("headers")) |s| if (s.*.isCol() and s.asCol().kind == .object and !applyHeaderObject(allocator, headers, s.asCol())) return false;
        if (opts.lookup("rejectUnauthorized")) |s| spec.reject_unauth = if (s.*.isBool()) s.asBool() else spec.reject_unauth;
        if (optStr(opts, "servername")) |sn| RtHelpers.replaceStr(&spec.servername, sn);
        if (optStr(opts, "ca")) |ca| RtHelpers.replaceStr(&spec.ca_pem, ca) else if (opts.lookup("ca")) |s| if (BinaryViews.extractBytes(s.*)) |b| if (b.len > 0) RtHelpers.replaceStr(&spec.ca_pem, b);
        if (opts.lookup("agent")) |s| if ((s.*.isBool() and !s.asBool()) or s.*.isNil()) {
            spec.agent_mode = .disabled;
        } else if (s.*.isCol() and s.asCol().kind == .object) {
            spec.agent_mode = .custom;
            spec.agent_obj = s.asCol();
        };
        return true;
    }
    fn request(args: []const V, auto_end: bool) V {
        return requestWithProto(args, auto_end, "http:");
    }
    fn requestWithProto(args: []const V, auto_end: bool, default_proto: []const u8) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);
        var spec = TargetSpec{ .protocol = dupeBytes(allocator, default_proto), .hostname = dupeBytes(allocator, "localhost"), .port = &.{}, .path = dupeBytes(allocator, "/"), .method = dupeBytes(allocator, "GET") };
        defer inline for (.{ spec.protocol, spec.hostname, spec.port, spec.path, spec.method, spec.ca_pem, spec.servername }) |s| RtHelpers.freeBytes(allocator, s);
        var req_headers: std.ArrayList(HttpHeaderPair) = .empty;
        var adopted = false;
        defer if (!adopted) freePairs(allocator, &req_headers);
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        var opts_col: ?*Collection = if (a0.isCol() and a0.asCol().kind == .object) a0.asCol() else null;
        var cb: ?V = if (opts_col != null and a1.isCall()) a1 else null;
        if (opts_col == null) {
            if (!a0.isStr() and (!a0.isCol() or a0.asCol().kind != .url)) return Flow.throwError("TypeError", "Invalid arguments for http.request");
            const parsed = if (a0.isStr()) (UrlBuiltin.parseUrl(a0.asStr().bytes, null) orelse return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_URL", "Invalid URL")) else null;
            defer if (parsed) |p| p.deinit();
            const u = if (parsed) |p| p else a0.asCol().data.url.?;
            if (!eq(u8, u.protocol, "http:") and !eq(u8, u.protocol, "https:")) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
            RtHelpers.replaceStr(&spec.protocol, u.protocol);
            RtHelpers.replaceStr(&spec.hostname, u.hostname);
            RtHelpers.replaceStr(&spec.port, u.port);
            RtHelpers.adoptStr(&spec.path, std.mem.concat(allocator, u8, &.{ if (u.pathname.len > 0) u.pathname else "/", u.search }) catch @panic("out of memory"));
            if (a1.isCall()) cb = a1 else if (a1.isCol() and a1.asCol().kind == .object) {
                opts_col = a1.asCol();
                if (Builtins.arg(args, 2).isCall()) cb = args[2];
            }
        }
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
            HttpClientRuntime.startJob(req_v.asCol(), true, false, &.{});
        }
        return req_v;
    }
    fn isReqEnded(col: *const Collection) bool {
        return col.data.http_client_req.?.ended or col.data.http_client_req.?.destroyed;
    }
    fn emitReqEvent(col: *Collection, ev_name: []const u8, borrowed: []const V) bool {
        return if (NodeHttpAgent.eventIdx(.http_client_req, ev_name)) |idx| NodeHttpAgent.emitListWithReceiver(&col.data.http_client_req.?.listeners[idx], V.makeCol(col), borrowed) else false;
    }
    fn reqGetProperty(req: *const HttpClientReq, name: []const u8) V {
        if (eq(u8, name, "reusedSocket")) return boolean(if (req.active_job) |j| j.reused_socket.load(.acquire) else req.reused_socket);
        if (eq(u8, name, "headersSent")) return boolean(req.headers_sent);
        if (eq(u8, name, "writableEnded") or eq(u8, name, "finished") or eq(u8, name, "writableFinished")) return boolean(req.ended);
        if (eq(u8, name, "writable")) return boolean(!req.ended and !req.destroyed);
        if (eq(u8, name, "destroyed")) return boolean(req.destroyed);
        if (eq(u8, name, "method")) return String.copy(req.method);
        if (eq(u8, name, "socket") or eq(u8, name, "connection")) return NodeHttpAgent.getSharedSocket();
        inline for (.{ .{ "setHeader", 2 }, .{ "getHeader", 1 }, .{ "hasHeader", 1 }, .{ "removeHeader", 1 }, .{ "getHeaders", 0 }, .{ "flushHeaders", 0 }, .{ "write", 3 }, .{ "end", 3 }, .{ "destroy", 0 }, .{ "abort", 0 }, .{ "on", 2 }, .{ "once", 2 }, .{ "addListener", 2 }, .{ "off", 2 }, .{ "removeListener", 2 }, .{ "emit", 1 }, .{ "removeAllListeners", 1 } }) |spec| if (eq(u8, name, spec[0])) return NodeHttpAgent.typedMethodFn(.http_client_req, spec[0], spec[1]);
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
            HttpClientRuntime.startJob(base.asCol(), is_end, !is_end, buf.items);
        } else if (req.active_job) |job| job.pushChunk(buf.items, is_end);
        if (is_end) _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[2], base, &.{});
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        return if (is_end) base.read() else boolean(true);
    }
    fn reqMethod(comptime name: []const u8, base: V, args: []const V) V {
        const req = base.asCol().data.http_client_req.?;
        if (comptime eq(u8, name, "getHeader")) return getHeaderFromList(req.headers.items, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getHeaders")) return buildHeadersObj(req.headers.items);
        if (comptime eq(u8, name, "hasHeader")) return boolean(Builtins.arg(args, 0).isStr() and hasHeaderName(req.headers.items, args[0].asStr().bytes));
        if (comptime eq(u8, name, "removeHeader") or eq(u8, name, "setHeader")) {
            if (req.headers_sent) return RtHelpers.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot set headers after they are sent to the client");
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0).isStr()) removeHeaderInList(allocator, &req.headers, args[0].asStr().bytes);
                return .undef;
            }
            return if (!Builtins.arg(args, 0).isStr()) RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string") else if (setHeaderInList(allocator, &req.headers, args[0].asStr().bytes, Builtins.arg(args, 1))) base.read() else .undef;
        }
        if (comptime eq(u8, name, "flushHeaders")) {
            if (req.headers_sent or req.destroyed) return .undef;
            req.headers_sent = true;
            HttpClientRuntime.startJob(base.asCol(), false, false, &.{});
            return .undef;
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) return reqWriteOrEnd(comptime eq(u8, name, "end"), base, req, args);
        if (comptime eq(u8, name, "destroy") or eq(u8, name, "abort")) {
            if (req.destroyed) return base.read();
            req.destroyed = true;
            req.ended = true;
            if (req.active_job) |job| job.abort();
            _ = NodeHttpAgent.emitListWithReceiver(&req.listeners[3], base, &.{});
            NetEventList.clearAll(&req.listeners);
            return base.read();
        }
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener") or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) return Flow.throwError("TypeError", "ClientRequest.on requires event name and callback");
            if (NodeHttpAgent.eventIdx(.http_client_req, args[0].asStr().bytes)) |idx| if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener")) req.listeners[idx].remove(args[1]) else req.listeners[idx].add(args[1], comptime eq(u8, name, "once"));
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0].isUndef()) NetEventList.clearAll(&req.listeners) else if (args[0].isStr()) if (NodeHttpAgent.eventIdx(.http_client_req, args[0].asStr().bytes)) |idx| req.listeners[idx].clear();
            return base.read();
        }
        if (comptime eq(u8, name, "emit")) return boolean(Builtins.arg(args, 0).isStr() and emitReqEvent(base.asCol(), args[0].asStr().bytes, if (args.len > 1) args[1..] else &.{}));
        fail("unsupported http.ClientRequest method");
    }
};
