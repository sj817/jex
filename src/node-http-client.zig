// Native node:http client runtime: HttpClientReq, worker threads, shared header codecs, and request/get APIs.
const HttpClientReq = struct {
    method: []u8 = &.{},
    url: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: std.ArrayList(u8) = .empty,
    ended: bool = false,
    response_listeners: std.ArrayList(V) = .empty,
    error_listeners: std.ArrayList(V) = .empty,

    fn clearListeners(self: *HttpClientReq) void {
        NodeHttpClient.clearVLists(.{ &self.response_listeners, &self.error_listeners });
    }
    fn deinit(self: *HttpClientReq) void {
        if (std.mem.indexOfScalar(*HttpClientReq, HttpClientRuntime.all_reqs.items, self)) |i| _ = HttpClientRuntime.all_reqs.swapRemove(i);
        self.clearListeners();
        NodeHttpClient.freeBytes(allocator, self.method);
        NodeHttpClient.freeBytes(allocator, self.url);
        NodeHttpClient.freePairs(allocator, &self.headers);
        self.body.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpClientReq, target: *Collection) bool {
        return NodeHttpClient.reachesLists(.{ self.response_listeners.items, self.error_listeners.items }, target);
    }
};

const HttpClientRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const ClientJob = struct {
        req_col: *Collection,
        thread: ?std.Thread = null,
        done: std.atomic.Value(bool) = .init(false),
        method: []u8 = &.{},
        url: []u8 = &.{},
        req_headers: std.ArrayList(HttpHeaderPair) = .empty,
        req_body: []u8 = &.{},
        ok: bool = false,
        status_code: u16 = 0,
        status_message: []u8 = &.{},
        http_version: []u8 = &.{},
        res_headers: std.ArrayList(HttpHeaderPair) = .empty,
        res_body: []u8 = &.{},
        err_code: []const u8 = "ECONNREFUSED",
        err_msg: []u8 = &.{},

        fn freeWorkMemory(self: *ClientJob) void {
            const U = NodeHttpClient;
            inline for (.{ self.method, self.url, self.req_body, self.status_message, self.http_version, self.res_body, self.err_msg }) |s| U.freeBytes(work_alloc, s);
            U.freePairs(work_alloc, &self.req_headers);
            U.freePairs(work_alloc, &self.res_headers);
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
        NodeHttpClient.freeBytes(work_alloc, job.err_msg);
        job.err_msg = std.fmt.allocPrint(work_alloc, "request failed: {s} ({s})", .{ job.err_code, @errorName(err) }) catch @panic("out of memory");
    }
    fn dispatch(req_col: *Collection) void {
        const req = req_col.http_client_req.?;
        const U = NodeHttpClient;
        const job = work_alloc.create(ClientJob) catch @panic("out of memory");
        job.* = .{ .req_col = req_col.read().collection, .method = U.dupeBytes(work_alloc, req.method), .url = U.dupeBytes(work_alloc, req.url), .req_body = U.dupeBytes(work_alloc, req.body.items) };
        for (req.headers.items) |h| job.req_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        job.thread = std.Thread.spawn(.{}, clientWorker, .{job}) catch @panic("thread spawn failed");
        jobs.append(allocator, job) catch @panic("out of memory");
    }
    fn buildClientHeaders(job: *const ClientJob, method: std.http.Method, extra: *std.ArrayList(std.http.Header), cl_buf: *[24]u8) std.http.Client.Request.Headers {
        const std_map = .{ .{ "host", "host" }, .{ "authorization", "authorization" }, .{ "user-agent", "user_agent" }, .{ "connection", "connection" }, .{ "accept-encoding", "accept_encoding" }, .{ "content-type", "content_type" } };
        var hdrs: std.http.Client.Request.Headers = .{ .accept_encoding = .omit };
        var has_cl = false;
        for (job.req_headers.items) |h| {
            var handled = false;
            inline for (std_map) |hdr_pair| if (std.ascii.eqlIgnoreCase(h.name, hdr_pair[0])) {
                @field(hdrs, hdr_pair[1]) = .{ .override = h.value };
                handled = true;
            };
            if (!handled) {
                if (std.ascii.eqlIgnoreCase(h.name, "content-length")) {
                    has_cl = true;
                    if (!method.requestHasBody()) extra.append(work_alloc, .{ .name = h.name, .value = h.value }) catch @panic("out of memory");
                } else extra.append(work_alloc, .{ .name = h.name, .value = h.value }) catch @panic("out of memory");
            }
        }
        if (!method.requestHasBody() and job.req_body.len > 0 and !has_cl) {
            extra.append(work_alloc, .{ .name = "Content-Length", .value = std.fmt.bufPrint(cl_buf, "{d}", .{job.req_body.len}) catch unreachable }) catch @panic("out of memory");
        }
        return hdrs;
    }
    fn connectBracketedIp6(client: *std.http.Client, uri: std.Uri) !?*std.http.Client.Connection {
        const hc = uri.host orelse return null;
        var hbuf: [std.Io.net.HostName.max_len]u8 = undefined;
        const raw = hc.toRaw(&hbuf) catch return null;
        if (raw.len < 2 or raw[0] != '[' or raw[raw.len - 1] != ']') return null;
        const proto = std.http.Client.Protocol.fromUri(uri) orelse return error.UnsupportedUriScheme;
        return try client.connect(.{ .bytes = raw[1 .. raw.len - 1] }, uri.port orelse if (proto == .tls) @as(u16, 443) else 80, proto);
    }
    fn clientWorker(job: *ClientJob) void {
        defer job.done.store(true, .release);
        const U = NodeHttpClient;
        const uri = std.Uri.parse(job.url) catch |err| return setJobErr(job, err);
        const method = std.meta.stringToEnum(std.http.Method, job.method) orelse {
            job.err_code = "ERR_INVALID_ARG_VALUE";
            job.err_msg = U.dupeBytes(work_alloc, "Unsupported HTTP method");
            return;
        };
        var client: std.http.Client = .{ .allocator = work_alloc, .io = global_io };
        defer client.deinit();
        var extra: std.ArrayList(std.http.Header) = .empty;
        defer extra.deinit(work_alloc);
        var cl_buf: [24]u8 = undefined;
        const hdrs = buildClientHeaders(job, method, &extra, &cl_buf);
        const conn_opt = connectBracketedIp6(&client, uri) catch |err| return setJobErr(job, err);
        var http_req = client.request(method, uri, .{ .keep_alive = false, .redirect_behavior = .unhandled, .connection = conn_opt, .headers = hdrs, .extra_headers = extra.items }) catch |err| {
            if (conn_opt) |c| {
                c.closing = true;
                client.connection_pool.release(c, global_io);
            }
            return setJobErr(job, err);
        };
        defer http_req.deinit();
        if (method.requestHasBody()) {
            http_req.sendBodyComplete(job.req_body) catch |err| return setJobErr(job, err);
        } else if (job.req_body.len > 0) {
            http_req.sendBodilessUnflushed() catch |err| return setJobErr(job, err);
            http_req.connection.?.writer().writeAll(job.req_body) catch |err| return setJobErr(job, err);
            http_req.connection.?.flush() catch |err| return setJobErr(job, err);
        } else http_req.sendBodiless() catch |err| return setJobErr(job, err);
        var response = http_req.receiveHead(&.{}) catch |err| return setJobErr(job, err);
        job.status_code = @intFromEnum(response.head.status);
        job.status_message = U.dupeBytes(work_alloc, response.head.reason);
        job.http_version = U.dupeBytes(work_alloc, if (response.head.version == .@"HTTP/1.0") "1.0" else "1.1");
        var hit = response.head.iterateHeaders();
        while (hit.next()) |h| job.res_headers.append(work_alloc, .{ .name = U.dupeBytes(work_alloc, h.name), .value = U.dupeBytes(work_alloc, h.value) }) catch @panic("out of memory");
        const has_body = !(method == .HEAD or response.head.status.class() == .informational or response.head.status == .no_content or response.head.status == .not_modified);
        if (has_body) {
            var transfer_buf: [4096]u8 = undefined;
            job.res_body = response.reader(&transfer_buf).allocRemaining(work_alloc, .limited(max_body_bytes)) catch |err| return setJobErr(job, err);
        }
        job.ok = true;
    }
    fn deliverJob(job: *ClientJob) void {
        const U = NodeHttpClient;
        const req = job.req_col.http_client_req.?;
        var res_cbs = req.response_listeners;
        var err_cbs = req.error_listeners;
        req.response_listeners = .empty;
        req.error_listeners = .empty;
        defer U.dropList(&res_cbs);
        defer U.dropList(&err_cbs);
        if (pending != null) return;
        if (job.ok) {
            const inc = allocator.create(HttpIncoming) catch @panic("out of memory");
            inc.* = .{ .http_version = U.dupeBytes(allocator, job.http_version), .status_code = job.status_code, .status_message = U.dupeBytes(allocator, job.status_message), .headers_obj = U.buildHeadersObj(job.res_headers.items), .body = U.dupeBytes(allocator, job.res_body) };
            const res_v = Collection.makeHttpIncoming(inc);
            defer res_v.drop();
            U.callListeners(res_cbs.items, &.{res_v});
            if (pending == null) inc.flushStreamEvents() else inc.clearListeners();
        } else {
            const err_v = Collection.make(false, &.{ str("name"), str("Error"), str("message"), U.makeStr(job.err_msg), str("code"), str(job.err_code) });
            err_v.collection.is_error = true;
            if (err_cbs.items.len == 0) {
                pending = err_v;
                return;
            }
            defer err_v.drop();
            U.callListeners(err_cbs.items, &.{err_v});
        }
    }
    fn poll() bool {
        var finished: std.ArrayList(*ClientJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) {
            if (jobs.items[i].done.load(.acquire)) {
                finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory");
            } else {
                i += 1;
            }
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
        var pending_jobs = jobs;
        jobs = .empty;
        for (pending_jobs.items) |job| {
            if (job.thread) |t| t.join();
            job.req_col.http_client_req.?.clearListeners();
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
        fn deinit(self: *TargetSpec) void {
            inline for (.{ self.protocol, self.hostname, self.port, self.path, self.method }) |s| freeBytes(allocator, s);
        }
    };

    fn dropList(list: *std.ArrayList(V)) void {
        for (list.items) |v| v.drop();
        list.deinit(allocator);
        list.* = .empty;
    }
    fn clearVLists(lists: anytype) void {
        var saved: [lists.len]std.ArrayList(V) = undefined;
        inline for (lists, 0..) |ptr, i| {
            saved[i] = ptr.*;
            ptr.* = .empty;
        }
        for (&saved) |*l| dropList(l);
    }
    fn reachesLists(lists: anytype, target: *Collection) bool {
        inline for (lists) |items| for (items) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
    fn callListeners(cbs: []const V, borrowed: []const V) void {
        for (cbs) |cb| {
            if (pending != null) return;
            var owned: [2]V = undefined;
            for (borrowed, 0..) |v, i| owned[i] = v.read();
            cb.callable.call(owned[0..borrowed.len]).drop();
            if (pending == null) Microtasks.drainTick();
        }
    }
    fn parsePortOrThrow(v: V) ?u16 {
        if (v == .undef or v == .nil) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(n) or n < 0 or n > 65535) {
            _ = UrlParamsBuiltin.throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Invalid port");
            return null;
        }
        return @intFromFloat(@trunc(n));
    }
    fn parseListenArgs(args: []const V) ?struct { port: u16, host: []const u8, cb: ?V } {
        var port: u16 = 0;
        var host: []const u8 = "127.0.0.1";
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        if (a0 == .callable) {
            cb = a0;
        } else if (a0 == .collection and a0.collection.kind == .object) {
            if (a0.collection.lookup("port")) |ps| port = parsePortOrThrow(ps.*) orelse return null;
            if (a0.collection.lookup("host")) |hs| if (hs.* == .str and hs.str.bytes.len > 0) {
                host = hs.str.bytes;
            };
            if (Builtins.arg(args, 1) == .callable) cb = args[1];
        } else if (args.len > 0) {
            port = parsePortOrThrow(a0) orelse return null;
            for (args[1..]) |av| if (av == .callable and cb == null) {
                cb = av;
            } else if (av == .str and av.str.bytes.len > 0 and eq(u8, host, "127.0.0.1")) {
                host = av.str.bytes;
            };
        }
        return .{ .port = port, .host = host, .cb = cb };
    }
    fn dupeBytes(alloc: std.mem.Allocator, s: []const u8) []u8 {
        return if (s.len == 0) &.{} else alloc.dupe(u8, s) catch @panic("out of memory");
    }
    fn freeBytes(alloc: std.mem.Allocator, s: []u8) void {
        if (s.len > 0) alloc.free(s);
    }
    fn freePairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair)) void {
        for (list.items) |p| {
            freeBytes(alloc, p.name);
            freeBytes(alloc, p.value);
        }
        list.deinit(alloc);
    }
    fn makeStr(s: []const u8) V {
        return if (s.len == 0) str("") else String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }
    fn validateHeader(name: []const u8, value: []const u8) bool {
        var bad = name.len == 0;
        for (name) |c| bad = bad or c == ':' or c == '\r' or c == '\n' or c <= 0x20 or c >= 0x7F;
        if (bad) {
            _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token");
            return false;
        }
        for (value) |c| if (c == '\r' or c == '\n') {
            _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_CHAR", "Invalid character in header content");
            return false;
        };
        return true;
    }
    fn removeHeaderInList(list: *std.ArrayList(HttpHeaderPair), name: []const u8) void {
        var i: usize = 0;
        while (i < list.items.len) {
            if (std.ascii.eqlIgnoreCase(list.items[i].name, name)) {
                const rem = list.orderedRemove(i);
                freeBytes(allocator, rem.name);
                freeBytes(allocator, rem.value);
            } else i += 1;
        }
    }
    fn appendHeaderVal(list: *std.ArrayList(HttpHeaderPair), name: []const u8, val: V) bool {
        if (val == .undef or val == .collection or val == .callable) {
            _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value");
            return false;
        }
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!validateHeader(name, txt)) return false;
        list.append(allocator, .{ .name = dupeBytes(allocator, name), .value = dupeBytes(allocator, txt) }) catch @panic("out of memory");
        return true;
    }
    fn setHeaderInList(list: *std.ArrayList(HttpHeaderPair), name: []const u8, value: V) bool {
        if (!validateHeader(name, "")) return false;
        removeHeaderInList(list, name);
        if (value == .collection and value.collection.kind == .array) {
            for (value.collection.items) |item| if (!appendHeaderVal(list, name, item)) return false;
            return true;
        }
        return appendHeaderVal(list, name, value);
    }
    fn getHeaderFromList(items: []const HttpHeaderPair, k: V) V {
        if (k != .str) return .undef;
        var matches: std.ArrayList(V) = .empty;
        defer matches.deinit(allocator);
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, k.str.bytes)) matches.append(allocator, makeStr(h.value)) catch @panic("out of memory");
        return if (matches.items.len == 0) .undef else if (matches.items.len == 1) matches.items[0] else Collection.make(true, matches.items);
    }
    fn applyHeaderObject(list: *std.ArrayList(HttpHeaderPair), hc: *Collection) bool {
        const order = Objects.ownIndices(hc.items);
        defer allocator.free(order);
        for (order) |pos| if (hc.items[pos + 1] != .undef and !setHeaderInList(list, hc.items[pos].str.bytes, hc.items[pos + 1])) return false;
        return true;
    }
    fn appendChunk(body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        if (chunk == .undef or chunk == .nil) return true;
        if (chunk == .collection and chunk.collection.kind == .bytes) {
            body.appendSlice(allocator, chunk.collection.bytes.?.slice()) catch @panic("out of memory");
            return true;
        }
        if (chunk == .str) {
            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                _ = Flow.throwError("TypeError", "Unknown encoding");
                return false;
            };
            const bytes = BufferBuiltin.encodeString(chunk.str.bytes, enc);
            defer allocator.free(bytes);
            body.appendSlice(allocator, bytes) catch @panic("out of memory");
            return true;
        }
        _ = Flow.throwError("TypeError", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        return false;
    }
    fn parseWriteArgs(args: []const V, is_end: bool) struct { chunk: V, enc: V, cb: ?V } {
        const a0 = Builtins.arg(args, 0);
        if (is_end and a0 == .callable) return .{ .chunk = .undef, .enc = .undef, .cb = a0 };
        const a1 = Builtins.arg(args, 1);
        if (a1 == .callable) return .{ .chunk = a0, .enc = .undef, .cb = a1 };
        const a2 = Builtins.arg(args, 2);
        return .{ .chunk = a0, .enc = a1, .cb = if (a2 == .callable) a2 else null };
    }
    fn buildHeadersObj(pairs: []const HttpHeaderPair) V {
        const obj = Collection.make(false, &.{});
        for (pairs) |p| {
            const low = allocator.alloc(u8, p.name.len) catch @panic("out of memory");
            for (p.name, 0..) |c, i| low[i] = std.ascii.toLower(c);
            if (eq(u8, low, "set-cookie")) {
                allocator.free(low);
                if (obj.collection.lookup("set-cookie")) |slot| {
                    const arr = slot.collection;
                    arr.items = allocator.realloc(arr.items, arr.items.len + 1) catch @panic("out of memory");
                    arr.items[arr.items.len - 1] = makeStr(p.value);
                } else obj.collection.assignProp(str("set-cookie"), Collection.make(true, &.{makeStr(p.value)}));
            } else if (obj.collection.lookup(low)) |slot| {
                const sep: []const u8 = if (eq(u8, low, "cookie")) "; " else ", ";
                slot.replace(String.adopt(std.mem.concat(allocator, u8, &.{ slot.str.bytes, sep, p.value }) catch @panic("out of memory")));
                allocator.free(low);
            } else obj.collection.assignProp(String.adopt(low), makeStr(p.value));
        }
        return obj;
    }
    fn statusCodes() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (@typeInfo(std.http.Status).@"enum".fields) |f| {
            const code: u16 = @intCast(f.value);
            const digits: *const [3]u8 = comptime &.{
                @intCast('0' + (code / 100)),
                @intCast('0' + ((code / 10) % 10)),
                @intCast('0' + (code % 10)),
            };
            pack.add(str(digits));
            pack.add(str(NodeHttpServer.statusPhrase(code)));
        }
        return Collection.make(false, pack.values.items);
    }
    fn methodsList() V {
        const names = [_][]const u8{ "ACL", "BIND", "CHECKOUT", "CONNECT", "COPY", "DELETE", "GET", "HEAD", "LINK", "LOCK", "M-SEARCH", "MERGE", "MKACTIVITY", "MKCALENDAR", "MKCOL", "MOVE", "NOTIFY", "OPTIONS", "PATCH", "POST", "PROPFIND", "PROPPATCH", "PURGE", "PUT", "QUERY", "REBIND", "REPORT", "SEARCH", "SOURCE", "SUBSCRIBE", "TRACE", "UNBIND", "UNLINK", "UNLOCK", "UNSUBSCRIBE" };
        var items: [names.len]V = undefined;
        for (names, 0..) |m, i| items[i] = str(m);
        return Collection.make(true, &items);
    }
    fn adoptStr(slot: *[]u8, owned: []u8) void {
        freeBytes(allocator, slot.*);
        slot.* = owned;
    }
    fn replaceStr(slot: *[]u8, next: []const u8) void {
        adoptStr(slot, dupeBytes(allocator, next));
    }
    fn applyUrlToSpec(spec: *TargetSpec, u: *const UrlObject) bool {
        if (!eq(u8, u.protocol, "http:") and !eq(u8, u.protocol, "https:")) {
            _ = UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
            return false;
        }
        replaceStr(&spec.protocol, u.protocol);
        replaceStr(&spec.hostname, u.hostname);
        replaceStr(&spec.port, u.port);
        adoptStr(&spec.path, std.mem.concat(allocator, u8, &.{ if (u.pathname.len > 0) u.pathname else "/", u.search }) catch @panic("out of memory"));
        return true;
    }
    fn applyOptions(spec: *TargetSpec, headers: *std.ArrayList(HttpHeaderPair), opts: *Collection) bool {
        if (opts.lookup("protocol")) |s| if (s.* == .str and s.str.bytes.len > 0) adoptStr(&spec.protocol, if (s.str.bytes[s.str.bytes.len - 1] == ':') dupeBytes(allocator, s.str.bytes) else std.mem.concat(allocator, u8, &.{ s.str.bytes, ":" }) catch @panic("out of memory"));
        const hn = opts.lookup("hostname");
        if (hn != null and hn.?.* == .str and hn.?.*.str.bytes.len > 0) {
            replaceStr(&spec.hostname, hn.?.*.str.bytes);
        } else if (opts.lookup("host")) |s| if (s.* == .str and s.str.bytes.len > 0) {
            if (UrlBuiltin.splitHostPort(s.str.bytes)) |hp| {
                if (hp.host.len > 0) replaceStr(&spec.hostname, hp.host);
                if (hp.port.len > 0) replaceStr(&spec.port, hp.port);
            } else replaceStr(&spec.hostname, s.str.bytes);
        };
        if (opts.lookup("port")) |s| if (s.* != .undef and s.* != .nil) {
            var pbuf: [64]u8 = undefined;
            const ptxt = Builtins.asText(s.*, &pbuf);
            if (ptxt.len > 0) replaceStr(&spec.port, ptxt);
        };
        if (opts.lookup("path")) |s| if (s.* == .str and s.str.bytes.len > 0) adoptStr(&spec.path, if (s.str.bytes[0] == '/') dupeBytes(allocator, s.str.bytes) else std.mem.concat(allocator, u8, &.{ "/", s.str.bytes }) catch @panic("out of memory"));
        if (opts.lookup("method")) |s| if (s.* == .str and s.str.bytes.len > 0) {
            const up = allocator.alloc(u8, s.str.bytes.len) catch @panic("out of memory");
            for (s.str.bytes, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            adoptStr(&spec.method, up);
        };
        if (opts.lookup("headers")) |s| if (s.* == .collection and s.collection.kind == .object and !applyHeaderObject(headers, s.collection)) return false;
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
            const parsed = if (a0 == .str) (UrlBuiltin.parseUrl(a0.str.bytes, null) orelse return UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_URL", "Invalid URL")) else null;
            defer if (parsed) |p| p.deinit();
            if (!applyUrlToSpec(&spec, if (parsed) |p| p else a0.collection.url.?)) return .undef;
            if (a1 == .callable) cb = a1 else if (a1 == .collection and a1.collection.kind == .object) {
                opts_col = a1.collection;
                if (Builtins.arg(args, 2) == .callable) cb = args[2];
            }
        } else if (a0 == .collection and a0.collection.kind == .object) {
            opts_col = a0.collection;
            if (a1 == .callable) cb = a1;
        } else return Flow.throwError("TypeError", "Invalid arguments for http.request");
        if (opts_col) |oc| if (!applyOptions(&spec, &req_headers, oc)) return .undef;
        if (!eq(u8, spec.protocol, "http:") and !eq(u8, spec.protocol, "https:")) return UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
        const hp = if (std.mem.indexOfScalar(u8, spec.hostname, ':') != null and spec.hostname[0] != '[') std.mem.concat(allocator, u8, &.{ "[", spec.hostname, "]" }) catch @panic("out of memory") else dupeBytes(allocator, spec.hostname);
        defer freeBytes(allocator, hp);
        const full_url = std.mem.concat(allocator, u8, &.{ spec.protocol, "//", hp, if (spec.port.len > 0) ":" else "", spec.port, spec.path }) catch @panic("out of memory");
        const req = allocator.create(HttpClientReq) catch @panic("out of memory");
        req.* = .{ .method = dupeBytes(allocator, spec.method), .url = full_url, .headers = req_headers };
        adopted = true;
        HttpClientRuntime.all_reqs.append(allocator, req) catch @panic("out of memory");
        if (cb) |f| req.response_listeners.append(allocator, f.read()) catch @panic("out of memory");
        const req_v = Collection.makeHttpClientReq(req);
        if (auto_end) {
            req.ended = true;
            HttpClientRuntime.dispatch(req_v.collection);
        }
        return req_v;
    }
    fn reqGetProperty(req: *const HttpClientReq, name: []const u8) V {
        _ = req;
        if (eq(u8, name, "setHeader") or eq(u8, name, "write") or eq(u8, name, "end") or eq(u8, name, "on")) fail("http.ClientRequest methods require direct calls");
        return .undef;
    }
    fn reqMethod(comptime name: []const u8, base: V, args: []const V) V {
        const req = base.collection.http_client_req.?;
        if (comptime eq(u8, name, "setHeader")) {
            if (req.ended) return UrlParamsBuiltin.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot set headers after they are sent to the client");
            const k = Builtins.arg(args, 0);
            if (k != .str) return UrlParamsBuiltin.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string");
            return if (setHeaderInList(&req.headers, k.str.bytes, Builtins.arg(args, 1))) base.read() else .undef;
        }
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            const is_end = comptime eq(u8, name, "end");
            if (req.ended) return if (is_end) base.read() else UrlParamsBuiltin.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            const w = parseWriteArgs(args, is_end);
            if (!appendChunk(&req.body, w.chunk, w.enc)) return .undef;
            if (is_end) {
                req.ended = true;
                HttpClientRuntime.dispatch(base.collection);
            }
            if (w.cb) |cb| HttpServerRuntime.scheduleCallback(cb, null);
            return if (is_end) base.read() else boolean(true);
        }
        if (comptime eq(u8, name, "on")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "ClientRequest.on requires event name and callback");
            if (eq(u8, ev.str.bytes, "response")) req.response_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            if (eq(u8, ev.str.bytes, "error")) req.error_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            return base.read();
        }
        fail("unsupported http.ClientRequest method");
    }
};
