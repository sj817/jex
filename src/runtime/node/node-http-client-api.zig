// Native node:http client JS-facing APIs (NodeHttpClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HttpClientReq = _zls.HttpClientReq;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpHeaderPair = _zls.HttpHeaderPair;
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
// @jex-zls:end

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
        if (common_headers.getIndex(name)) |idx| {
            return .{ .low = common_headers.keys()[idx], .static = common_headers.keys()[idx] };
        }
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
        if (bad) {
            return !RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token").isUndef();
        }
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
        if (val.isUndef() or val.isCol() or val.isCall()) {
            return !RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value").isUndef();
        }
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
                if (matches.items.len == 0) {
                    matches.append(allocator, makeHeaderVal(first.?)) catch @panic("out of memory");
                }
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
            if (Builtins.asText(s.*, &pbuf).len > 0) {
                RtHelpers.replaceStr(&spec.port, Builtins.asText(s.*, &pbuf));
            }
        };

        if (optStr(opts, "path")) |p| RtHelpers.adoptStr(&spec.path, if (p[0] == '/') dupeBytes(allocator, p) else std.mem.concat(allocator, u8, &.{ "/", p }) catch @panic("out of memory"));
        if (optStr(opts, "method")) |m| {
            const up = allocator.alloc(u8, m.len) catch @panic("out of memory");
            for (m, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            RtHelpers.adoptStr(&spec.method, up);
        }
        if (opts.lookup("headers")) |s| {
            if (s.*.isCol() and s.asCol().kind == .object and !applyHeaderObject(allocator, headers, s.asCol())) {
                return false;
            }
        }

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
            if (!a0.isStr() and (!a0.isCol() or a0.asCol().kind != .url)) {
                return Flow.throwError("TypeError", "Invalid arguments for http.request");
            }
            const parsed = if (a0.isStr()) (UrlBuiltin.parseUrl(a0.asStr().bytes, null) orelse return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_URL", "Invalid URL")) else null;
            defer if (parsed) |p| p.deinit();
            const u = if (parsed) |p| p else a0.asCol().data.url.?;
            if (!eq(u8, u.protocol, "http:") and !eq(u8, u.protocol, "https:")) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
            }
            RtHelpers.replaceStr(&spec.protocol, u.protocol);
            RtHelpers.replaceStr(&spec.hostname, u.hostname);
            RtHelpers.replaceStr(&spec.port, u.port);
            RtHelpers.adoptStr(&spec.path, std.mem.concat(allocator, u8, &.{ if (u.pathname.len > 0) u.pathname else "/", u.search }) catch @panic("out of memory"));
            if (a1.isCall()) cb = a1 else if (a1.isCol() and a1.asCol().kind == .object) {
                opts_col = a1.asCol();
                if (Builtins.arg(args, 2).isCall()) cb = args[2];
            }
        }

        if (opts_col) |oc| {
            if (!applyOptions(&spec, &req_headers, oc)) {
                return .undef;
            }
        }
        if (!eq(u8, spec.protocol, "http:") and !eq(u8, spec.protocol, "https:")) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_PROTOCOL", "Protocol not supported");
        }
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
        if (eq(u8, name, "writableEnded") or eq(u8, name, "finished") or eq(u8, name, "writableFinished")) {
            return boolean(req.ended);
        }
        if (eq(u8, name, "writable")) return boolean(!req.ended and !req.destroyed);
        if (eq(u8, name, "destroyed")) return boolean(req.destroyed);
        if (eq(u8, name, "method")) return String.copy(req.method);
        if (eq(u8, name, "socket") or eq(u8, name, "connection")) {
            return NodeHttpAgent.getSharedSocket();
        }
        inline for (.{ .{ "setHeader", 2 }, .{ "getHeader", 1 }, .{ "hasHeader", 1 }, .{ "removeHeader", 1 }, .{ "getHeaders", 0 }, .{ "flushHeaders", 0 }, .{ "write", 3 }, .{ "end", 3 }, .{ "destroy", 0 }, .{ "abort", 0 }, .{ "on", 2 }, .{ "once", 2 }, .{ "addListener", 2 }, .{ "off", 2 }, .{ "removeListener", 2 }, .{ "emit", 1 }, .{ "removeAllListeners", 1 } }) |spec| if (eq(u8, name, spec[0])) return NodeHttpAgent.typedMethodFn(.http_client_req, spec[0], spec[1]);
        return .undef;
    }

    fn reqWriteOrEnd(comptime is_end: bool, base: V, req: *HttpClientReq, args: []const V) V {
        if (req.ended) {
            if (!is_end) {
                return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            }
            if (RtHelpers.parseWriteArgs(args, true).cb) |cb| {
                RtHelpers.scheduleCallback(cb, null);
            }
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
        if (comptime eq(u8, name, "getHeader")) {
            return getHeaderFromList(req.headers.items, Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "getHeaders")) return buildHeadersObj(req.headers.items);
        if (comptime eq(u8, name, "hasHeader")) {
            return boolean(Builtins.arg(args, 0).isStr() and hasHeaderName(req.headers.items, args[0].asStr().bytes));
        }

        if (comptime eq(u8, name, "removeHeader") or eq(u8, name, "setHeader")) {
            if (req.headers_sent) {
                return RtHelpers.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot set headers after they are sent to the client");
            }
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0).isStr()) {
                    removeHeaderInList(allocator, &req.headers, args[0].asStr().bytes);
                }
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
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            return reqWriteOrEnd(comptime eq(u8, name, "end"), base, req, args);
        }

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
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) {
                return Flow.throwError("TypeError", "ClientRequest.on requires event name and callback");
            }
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
