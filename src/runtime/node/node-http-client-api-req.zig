// Native node:http client JS-facing APIs (NodeHttpClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HttpClientReq = _zls.HttpClientReq;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpHeaderPair = _zls.HttpHeaderPair;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeHttpClientApiReq = struct {
    const eq = std.mem.eql;

    const dupeBytes = RtHelpers.dupeBytes;

    const statusCodes = NodeHttpAgent.statusCodes;

    const methodsList = NodeHttpAgent.methodsList;

    const freePairs = NodeHttpClient.freePairs;
    const buildHeadersObj = NodeHttpClient.buildHeadersObj;
    const applyOptions = NodeHttpClient.applyOptions;
    const hasHeaderName = NodeHttpClient.hasHeaderName;
    const removeHeaderInList = NodeHttpClient.removeHeaderInList;
    const setHeaderInList = NodeHttpClient.setHeaderInList;

    fn request(args: []const V, auto_end: bool) V {
        return requestWithProto(args, auto_end, "http:");
    }

    fn requestWithProto(args: []const V, auto_end: bool, default_proto: []const u8) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);

        var spec = NodeHttpClient.TargetSpec{ .protocol = dupeBytes(
            allocator,
            default_proto,
        ), .hostname = dupeBytes(
            allocator,
            "localhost",
        ), .port = &.{}, .path = dupeBytes(allocator, "/"), .method = dupeBytes(allocator, "GET") };
        defer inline for (.{
            spec.protocol,
            spec.hostname,
            spec.port,
            spec.path,
            spec.method,
            spec.ca_pem,
            spec.servername,
        }) |s| RtHelpers.freeBytes(allocator, s);

        var req_headers: std.ArrayList(HttpHeaderPair) = .empty;

        var adopted = false;
        defer if (!adopted) freePairs(allocator, &req_headers);

        const a0 = Builtins.arg(args, 0);

        const a1 = Builtins.arg(args, 1);

        var opts_col: ?*Collection = if (a0.isCol() and a0.asCol().kind == .object)
            a0.asCol()
        else
            null;

        var cb: ?V = if (opts_col != null and a1.isCall()) a1 else null;

        if (opts_col == null) {
            if (!a0.isStr() and (!a0.isCol() or a0.asCol().kind != .url)) {
                return Flow.throwError("TypeError", "Invalid arguments for http.request");
            }
            const parsed = if (a0.isStr())
                (UrlBuiltin.parseUrl(a0.asStr().bytes, null) orelse return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_URL",
                    "Invalid URL",
                ))
            else
                null;
            defer if (parsed) |p| p.deinit();

            const u = if (parsed) |p| p else a0.asCol().data.url.?;

            if (!eq(u8, u.protocol, "http:") and !eq(u8, u.protocol, "https:")) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_PROTOCOL",
                    "Protocol not supported",
                );
            }
            RtHelpers.replaceStr(&spec.protocol, u.protocol);
            RtHelpers.replaceStr(&spec.hostname, u.hostname);
            RtHelpers.replaceStr(&spec.port, u.port);
            RtHelpers.adoptStr(
                &spec.path,
                std.mem.concat(allocator, u8, &.{ if (u.pathname.len > 0)
                    u.pathname
                else
                    "/", u.search }) catch @panic("out of memory"),
            );

            if (a1.isCall())
                cb = a1
            else if (a1.isCol() and a1.asCol().kind == .object) {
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
        const hp = if_blk_2: {
            if (std.mem.indexOfScalar(u8, spec.hostname, ':') != null and spec.hostname[0] != '[') {
                break :if_blk_2 std.mem.concat(allocator, u8, &.{ "[", spec.hostname, "]" }) catch
                    @panic("out of memory");
            }
            break :if_blk_2 dupeBytes(allocator, spec.hostname);
        };

        defer RtHelpers.freeBytes(allocator, hp);

        const req = allocator.create(HttpClientReq) catch @panic("out of memory");
        const port_sep: []const u8 = if (spec.port.len > 0) ":" else "";
        const req_url = std.mem.concat(
            allocator,
            u8,
            &.{ spec.protocol, "//", hp, port_sep, spec.port, spec.path },
        ) catch @panic("out of memory");
        req.* = .{
            .method = dupeBytes(allocator, spec.method),
            .url = req_url,
            .headers = req_headers,
            .reject_unauth = spec.reject_unauth,
            .ca_pem = dupeBytes(allocator, spec.ca_pem),
            .servername = dupeBytes(allocator, spec.servername),
            .agent = NodeHttpAgent.resolveAgentCfg(
                spec.agent_mode == .disabled,
                eq(u8, spec.protocol, "https:"),
                spec.agent_obj,
            ),
        };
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
        if (NodeHttpAgent.eventIdx(.http_client_req, ev_name)) |idx| {
            return NodeHttpAgent.emitListWithReceiver(
                &col.data.http_client_req.?.listeners[idx],
                V.makeCol(col),
                borrowed,
            );
        }
        return false;
    }

    fn reqGetProperty(req: *const HttpClientReq, name: []const u8) V {
        if (eq(u8, name, "reusedSocket"))
            return boolean(if (req.active_job) |j|
                j.reused_socket.load(.acquire)
            else
                req.reused_socket);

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
        inline for (.{
            .{ "setHeader", 2 },          .{ "getHeader", 1 },    .{ "hasHeader", 1 },      .{ "removeHeader", 1 },
            .{ "getHeaders", 0 },         .{ "flushHeaders", 0 }, .{ "write", 3 },          .{ "end", 3 },
            .{ "destroy", 0 },            .{ "abort", 0 },        .{ "on", 2 },             .{ "once", 2 },
            .{ "addListener", 2 },        .{ "off", 2 },          .{ "removeListener", 2 }, .{ "emit", 1 },
            .{ "removeAllListeners", 1 },
        }) |spec| if (eq(u8, name, spec[0]))
            return NodeHttpAgent.typedMethodFn(
                .http_client_req,
                spec[0],
                spec[1],
            );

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
        if (req.destroyed) {
            if (is_end) {
                return base.read();
            } else {
                return RtHelpers.throwCodeError(
                    "Error",
                    "ERR_STREAM_DESTROYED",
                    "Cannot call write after a stream was destroyed",
                );
            }
        }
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

        if (is_end) {
            return base.read();
        }
        return boolean(true);
    }

    fn reqMethod(comptime name: []const u8, base: V, args: []const V) V {
        const req = base.asCol().data.http_client_req.?;

        if (comptime eq(u8, name, "getHeader")) {
            return NodeHttpClient.getHeaderFromList(req.headers.items, Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "getHeaders")) return buildHeadersObj(req.headers.items);

        if (comptime eq(u8, name, "hasHeader")) {
            return boolean(Builtins.arg(args, 0).isStr() and hasHeaderName(
                req.headers.items,
                args[0].asStr().bytes,
            ));
        }

        if (comptime eq(u8, name, "removeHeader") or eq(u8, name, "setHeader")) {
            if (req.headers_sent) {
                return RtHelpers.throwCodeError(
                    "Error",
                    "ERR_HTTP_HEADERS_SENT",
                    "Cannot set headers after they are sent to the client",
                );
            }
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0).isStr()) {
                    removeHeaderInList(allocator, &req.headers, args[0].asStr().bytes);
                }
                return .undef;
            }
            if (!Builtins.arg(args, 0).isStr()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_HTTP_TOKEN",
                    "Header name must be a string",
                );
            }
            if (setHeaderInList(allocator, &req.headers, args[0].asStr().bytes, Builtins.arg(args, 1))) {
                return base.read();
            }
            return .undef;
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

        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener") or
            eq(u8, name, "off") or eq(u8, name, "removeListener"))
        {
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) {
                return Flow.throwError("TypeError", "ClientRequest.on requires event name and callback");
            }
            if (NodeHttpAgent.eventIdx(.http_client_req, args[0].asStr().bytes)) |idx| {
                if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener"))
                    req.listeners[idx].remove(args[1])
                else
                    req.listeners[idx].add(args[1], comptime eq(u8, name, "once"));
            }
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0].isUndef())
                NetEventList.clearAll(&req.listeners)
            else if (args[0].isStr())
                if (NodeHttpAgent.eventIdx(.http_client_req, args[0].asStr().bytes)) |idx|
                    req.listeners[idx].clear();

            return base.read();
        }

        if (comptime eq(u8, name, "emit")) return boolean(Builtins.arg(args, 0).isStr() and emitReqEvent(
            base.asCol(),
            args[0].asStr().bytes,
            if (args.len > 1) args[1..] else &.{},
        ));
        fail("unsupported http.ClientRequest method");
    }
};
