// Native node:http Agent construction, socket helpers, and incoming flush.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const ExchangePool = _zls.ExchangePool;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const HttpAgentCfg = _zls.HttpAgentCfg;
const HttpAgentPool = _zls.HttpAgentPool;
const HttpIncoming = _zls.HttpIncoming;
const HttpObjPool = _zls.HttpObjPool;
const NetEventList = _zls.NetEventList;
const NodeHttpAgentDispatch = _zls.NodeHttpAgentDispatch;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttpAgent = struct {
    const eq = std.mem.eql;

    const IncomingKey = enum { method, url, _hasBody, httpVersion, httpVersionMajor, httpVersionMinor, headers, rawHeaders, headersDistinct, statusCode, statusMessage, readable, readableEnded, destroyed, false_val, socket, on, addListener, once, prependListener, prependOnceListener, off, removeListener, removeAllListeners, emit, listeners, listenerCount, pause, @"resume", destroy, unpipe, setEncoding, pipe };
    const incoming_keys = std.StaticStringMap(IncomingKey).initComptime(.{
        .{ "method", .method },
        .{ "url", .url },
        .{ "_hasBody", ._hasBody },
        .{ "httpVersion", .httpVersion },
        .{ "httpVersionMajor", .httpVersionMajor },
        .{ "httpVersionMinor", .httpVersionMinor },
        .{ "headers", .headers },
        .{ "rawHeaders", .rawHeaders },
        .{ "headersDistinct", .headersDistinct },
        .{ "statusCode", .statusCode },
        .{ "statusMessage", .statusMessage },
        .{ "readable", .readable },
        .{ "readableEnded", .readableEnded },
        .{ "complete", .readableEnded },
        .{ "destroyed", .destroyed },
        .{ "aborted", .false_val },
        .{ "upgrade", .false_val },
        .{ "socket", .socket },
        .{ "connection", .socket },
        .{ "on", .on },
        .{ "addListener", .addListener },
        .{ "once", .once },
        .{ "prependListener", .prependListener },
        .{ "prependOnceListener", .prependOnceListener },
        .{ "off", .off },
        .{ "removeListener", .removeListener },
        .{ "removeAllListeners", .removeAllListeners },
        .{ "emit", .emit },
        .{ "listeners", .listeners },
        .{ "listenerCount", .listenerCount },
        .{ "pause", .pause },
        .{ "resume", .@"resume" },
        .{ "destroy", .destroy },
        .{ "unpipe", .unpipe },
        .{ "setEncoding", .setEncoding },
        .{ "pipe", .pipe },
    });

    const ResKey = enum { statusCode, statusMessage, headersSent, writableEnded, writableFinished, writable, destroyed, socket, write, end, setHeader, getHeader, hasHeader, removeHeader, getHeaders, getHeaderNames, writeHead, flushHeaders, on, addListener, once, prependListener, prependOnceListener, off, removeListener, removeAllListeners, emit, listeners, listenerCount, destroy };
    const res_keys = std.StaticStringMap(ResKey).initComptime(.{
        .{ "statusCode", .statusCode },
        .{ "statusMessage", .statusMessage },
        .{ "headersSent", .headersSent },
        .{ "writableEnded", .writableEnded },
        .{ "finished", .writableFinished },
        .{ "writableFinished", .writableFinished },
        .{ "writable", .writable },
        .{ "destroyed", .destroyed },
        .{ "socket", .socket },
        .{ "connection", .socket },
        .{ "write", .write },
        .{ "end", .end },
        .{ "setHeader", .setHeader },
        .{ "getHeader", .getHeader },
        .{ "hasHeader", .hasHeader },
        .{ "removeHeader", .removeHeader },
        .{ "getHeaders", .getHeaders },
        .{ "getHeaderNames", .getHeaderNames },
        .{ "writeHead", .writeHead },
        .{ "flushHeaders", .flushHeaders },
        .{ "on", .on },
        .{ "addListener", .addListener },
        .{ "once", .once },
        .{ "prependListener", .prependListener },
        .{ "prependOnceListener", .prependOnceListener },
        .{ "off", .off },
        .{ "removeListener", .removeListener },
        .{ "removeAllListeners", .removeAllListeners },
        .{ "emit", .emit },
        .{ "listeners", .listeners },
        .{ "listenerCount", .listenerCount },
        .{ "destroy", .destroy },
    });

    const AgentOpts = struct { is_https: bool, keep_alive: bool = false, keep_alive_msecs: f64 = 1000.0, max_sockets: f64 = std.math.inf(f64), max_total_sockets: f64 = std.math.inf(f64), max_free_sockets: f64 = 256.0, scheduling: []const u8 = "lifo", default_port: f64 = 80.0, custom_proto: ?[]const u8 = null };

    var global_http_agent: V = .undef;
    var global_https_agent: V = .undef;
    var shared_socket: V = .undef;

    fn destroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
            HttpAgentPool.destroyAgent(frame.receiver.asCol().id);
        }
        return .undef;
    }

    fn socketNoopSelf(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }

    fn getSharedSocket() V {
        if (!use_arc or shared_socket.isUndef()) {
            const noop = V.makeCall(.{ .code = socketNoopSelf, .arity = 2, .named = 0, .env = null });
            const d_fn = V.makeCall(.{ .code = destroyFn, .arity = 0, .named = 0, .env = null });
            const sock = Collection.make(false, &.{ str("remoteAddress"), str("127.0.0.1"), str("remoteFamily"), str("IPv4"), str("encrypted"), boolean(false), str("readable"), boolean(true), str("writable"), boolean(true), str("destroyed"), boolean(false), str("on"), noop, str("addListener"), noop, str("once"), noop, str("off"), noop, str("removeListener"), noop, str("destroy"), d_fn });
            if (!use_arc) return sock;
            shared_socket = sock;
        }
        return shared_socket.read();
    }

    fn optStr(opts: *Collection, key: []const u8) ?[]const u8 {
        const s = opts.lookup(key) orelse return null;
        return if (s.*.isStr() and s.asStr().bytes.len > 0) s.asStr().bytes else null;
    }

    fn getNameFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const a0 = Builtins.arg(frame.args, 0);
        const obj: ?*Collection = if (a0.isCol() and a0.asCol().kind == .object) a0.asCol() else null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, if (obj) |o| optStr(o, "host") orelse "localhost" else "localhost") catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| if (o.lookup("port")) |sl| if (sl.truthy() and (sl.*.isStr() or sl.*.isNum())) {
            var pbuf: [64]u8 = undefined;
            out.appendSlice(allocator, if (sl.*.isStr()) sl.asStr().bytes else Builtins.asText(sl.*, &pbuf)) catch @panic("out of memory");
        };
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| {
            if (optStr(o, "localAddress")) |la| {
                out.appendSlice(allocator, la) catch @panic("out of memory");
            }
            if (o.lookup("family")) |sl| if (sl.*.isNum() and (sl.asNum() == 4.0 or sl.asNum() == 6.0)) out.appendSlice(allocator, if (sl.asNum() == 4.0) ":4" else ":6") catch @panic("out of memory");
            if (optStr(o, "socketPath")) |sp| {
                out.append(allocator, ':') catch @panic("out of memory");
                out.appendSlice(allocator, sp) catch @panic("out of memory");
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn buildAgent(o: AgentOpts) V {
        const proto_v = if (o.custom_proto) |p| RtHelpers.makeStr(p) else str(if (o.is_https) "https:" else "http:");
        return Collection.make(false, &.{ str("\x00tag"), str(if (o.is_https) "HttpsAgent" else "HttpAgent"), str("keepAlive"), boolean(o.keep_alive), str("keepAliveMsecs"), num(o.keep_alive_msecs), str("maxSockets"), num(o.max_sockets), str("maxTotalSockets"), num(o.max_total_sockets), str("maxFreeSockets"), num(o.max_free_sockets), str("scheduling"), str(o.scheduling), str("protocol"), proto_v, str("defaultPort"), num(o.default_port), str("sockets"), Collection.make(false, &.{}), str("freeSockets"), Collection.make(false, &.{}), str("requests"), Collection.make(false, &.{}), str("destroy"), V.makeCall(.{ .code = destroyFn, .arity = 0, .named = 0, .env = null }), str("getName"), V.makeCall(.{ .code = getNameFn, .arity = 1, .named = 0, .env = null }) });
    }

    fn readNumOpt(obj: *Collection, key: []const u8, fallback: f64, ignore_zero: bool) f64 {
        const sl = obj.lookup(key) orelse return fallback;
        if (sl.*.isUndef() or sl.*.isNil()) return fallback;
        const n = NumberBuiltin.toNumber(sl.*);
        return if (std.math.isNan(n) or (ignore_zero and n == 0.0)) fallback else n;
    }

    fn newAgent(is_https: bool, args: []const V) V {
        defer Builtins.release(args);
        var o: AgentOpts = .{ .is_https = is_https, .default_port = if (is_https) 443.0 else 80.0 };
        const a0 = Builtins.arg(args, 0);
        if (a0.isCol() and a0.asCol().kind == .object) {
            const obj = a0.asCol();
            if (obj.lookup("keepAlive")) |sl| if (!sl.*.isUndef()) {
                o.keep_alive = sl.truthy();
            };
            o.keep_alive_msecs = readNumOpt(obj, "keepAliveMsecs", o.keep_alive_msecs, true);
            o.max_sockets = readNumOpt(obj, "maxSockets", o.max_sockets, true);
            o.max_total_sockets = readNumOpt(obj, "maxTotalSockets", o.max_total_sockets, false);
            o.max_free_sockets = readNumOpt(obj, "maxFreeSockets", o.max_free_sockets, true);
            if (obj.lookup("scheduling")) |sl| if (!sl.*.isUndef()) {
                if (sl.*.isStr() and (eq(u8, sl.asStr().bytes, "fifo") or eq(u8, sl.asStr().bytes, "lifo"))) o.scheduling = if (eq(u8, sl.asStr().bytes, "fifo")) "fifo" else "lifo" else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.scheduling' must be one of 'fifo' or 'lifo'");
            };
            if (obj.lookup("defaultPort")) |sl| if (sl.*.isNum() and std.math.isFinite(sl.asNum())) {
                o.default_port = sl.asNum();
            };
            o.custom_proto = optStr(obj, "protocol");
        }
        return buildAgent(o);
    }

    fn globalAgent(is_https: bool) V {
        const default_opts: AgentOpts = .{ .is_https = is_https, .keep_alive = true, .default_port = if (is_https) 443.0 else 80.0 };
        if (!use_arc) return buildAgent(default_opts);
        const slot = if (is_https) &global_https_agent else &global_http_agent;
        if (slot.*.isUndef()) slot.* = buildAgent(default_opts);
        return slot.read();
    }

    fn resolveAgentCfg(disabled: bool, is_https: bool, custom_obj: ?*Collection) HttpAgentCfg {
        if (disabled) return .{ .use_pool = false, .keep_alive = false, .agent_id = 0 };
        const ga_v: V = if (custom_obj != null) .undef else globalAgent(is_https);
        defer ga_v.drop();
        const obj = custom_obj orelse ga_v.asCol();
        var cfg: HttpAgentCfg = .{ .use_pool = true, .agent_id = obj.id, .keep_alive = if (obj.lookup("keepAlive")) |sl| sl.truthy() else false };
        if (obj.lookup("maxFreeSockets")) |sl| if (sl.*.isNum() and std.math.isFinite(sl.asNum()) and sl.asNum() >= 0.0) {
            cfg.max_free_sockets = @min(@as(usize, @intFromFloat(@trunc(sl.asNum()))), 1024);
        };
        if (obj.lookup("maxSockets")) |sl| if (sl.*.isNum() and std.math.isFinite(sl.asNum()) and sl.asNum() >= 1.0) {
            cfg.max_sockets = @intFromFloat(@trunc(sl.asNum()));
        };
        if (obj.lookup("scheduling")) |sl| {
            cfg.fifo = sl.*.isStr() and eq(u8, sl.asStr().bytes, "fifo");
        }
        return cfg;
    }

    fn isHttpClassInstance(tag: []const u8, val: V) bool {
        if (!val.isCol()) return false;
        const c = val.asCol();
        inline for (.{ .{ "HttpServer", Collection.Kind.http_server }, .{ "HttpIncoming", .http_incoming }, .{ "HttpServerRes", .http_server_res }, .{ "HttpClientReq", .http_client_req } }) |p| if (eq(u8, tag, p[0])) return c.kind == p[1];
        if (c.kind != .object) return false;
        const t = c.lookup("\x00tag") orelse return false;
        return t.*.isStr() and ((eq(u8, tag, "HttpAgent") and (eq(u8, t.asStr().bytes, "HttpAgent") or eq(u8, t.asStr().bytes, "HttpsAgent"))) or (eq(u8, tag, t.asStr().bytes) and (eq(u8, tag, "HttpsAgent") or eq(u8, tag, "HttpsServer"))));
    }

    fn cleanup() void {
        HttpObjPool.cleanup();
        ExchangePool.cleanup();
        HttpAgentPool.cleanup();
        inline for (.{ &global_http_agent, &global_https_agent, &shared_socket }) |slot| if (!slot.*.isUndef()) {
            slot.drop();
            slot.* = .undef;
        };
    }

    fn eventIdx(comptime kind: Collection.Kind, ev: []const u8) ?usize {
        const names = if (kind == .http_server_res) .{ "finish", "close", "drain", "pipe", "error" } else if (kind == .http_client_req) .{ "response", "error", "finish", "close", "pipe", "unpipe" } else .{ "data", "end", "close", "error", "aborted" };
        inline for (names, 0..) |nm, i| if (eq(u8, ev, nm)) return i;
        return null;
    }
    const emitListWithReceiver = NetEventList.emitWithReceiver;

    fn statusCodes() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (@typeInfo(std.http.Status).@"enum".fields) |f| {
            const c: u16 = @intCast(f.value);
            pack.add(str(comptime &.{ @intCast('0' + (c / 100)), @intCast('0' + ((c / 10) % 10)), @intCast('0' + (c % 10)) }));
            pack.add(str(NodeHttpServer.statusPhrase(c)));
        }
        return Collection.make(false, pack.values.items);
    }

    fn methodsList() V {
        const names = [_][]const u8{ "ACL", "BIND", "CHECKOUT", "CONNECT", "COPY", "DELETE", "GET", "HEAD", "LINK", "LOCK", "M-SEARCH", "MERGE", "MKACTIVITY", "MKCALENDAR", "MKCOL", "MOVE", "NOTIFY", "OPTIONS", "PATCH", "POST", "PROPFIND", "PROPPATCH", "PURGE", "PUT", "QUERY", "REBIND", "REPORT", "SEARCH", "SOURCE", "SUBSCRIBE", "TRACE", "UNBIND", "UNLINK", "UNLOCK", "UNSUBSCRIBE" };
        var items: [names.len]V = undefined;
        for (names, 0..) |m, i| items[i] = str(m);
        return Collection.make(true, &items);
    }

    fn flushIncomingThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0 or !frame.env[0].isCol() or frame.env[0].asCol().kind != .http_incoming) {
            return .undef;
        }
        frame.env[0].asCol().data.http_incoming.?.flush_scheduled = false;
        flushIncoming(frame.env[0].asCol().data.http_incoming.?, frame.env[0]);
        return .undef;
    }

    fn scheduleIncomingFlush(inc: *HttpIncoming, base: V) void {
        if (inc.flush_scheduled or inc.delivered or inc.destroyed or inc.paused) return;
        inc.flush_scheduled = true;
        const thunk = Callable.make(flushIncomingThunk, 0, 0, &.{base.read()});
        defer thunk.drop();
        RtHelpers.scheduleCallback(thunk, null);
    }

    fn emitIncomingBody(self: *HttpIncoming, receiver: V) void {
        if (self.body_emitted or self.delivered or self.destroyed or self.paused) return;
        if (self.body.len == 0 or self.listeners[0].items.items.len == 0) return;
        self.body_emitted = true;
        const chunk: V = if (self.encoding) |enc| BufferBuiltin.decodeBytes(self.body, enc) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, self.body) catch @panic("out of memory"), true);
        defer chunk.drop();
        _ = emitListWithReceiver(&self.listeners[0], receiver, &.{chunk});
    }

    fn emitIncomingEnd(self: *HttpIncoming, receiver: V) void {
        if (self.delivered or self.destroyed or self.paused) return;
        self.delivered = true;
        self.flush_scheduled = false;
        if (pending == null and self.listeners[1].items.items.len > 0) {
            _ = emitListWithReceiver(&self.listeners[1], receiver, &.{});
        }
        if (pending == null and self.listeners[2].items.items.len > 0) {
            _ = emitListWithReceiver(&self.listeners[2], receiver, &.{});
        }
        self.clearListeners();
    }

    fn flushIncoming(self: *HttpIncoming, receiver: V) void {
        if (self.delivered or self.destroyed or self.paused) return;
        self.delivered = true;
        self.flush_scheduled = false;
        if (!self.body_emitted and self.body.len > 0 and self.listeners[0].items.items.len > 0) {
            self.body_emitted = true;
            const chunk: V = if (self.encoding) |enc| BufferBuiltin.decodeBytes(self.body, enc) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, self.body) catch @panic("out of memory"), true);
            defer chunk.drop();
            _ = emitListWithReceiver(&self.listeners[0], receiver, &.{chunk});
        }
        if (pending == null and self.listeners[1].items.items.len > 0) {
            _ = emitListWithReceiver(&self.listeners[1], receiver, &.{});
        }
        if (pending == null and self.listeners[2].items.items.len > 0) {
            _ = emitListWithReceiver(&self.listeners[2], receiver, &.{});
        }
        self.clearListeners();
    }

    fn appendBodyChunk(alloc: std.mem.Allocator, body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        if (chunk.isCol() and (chunk.asCol().kind == .typed_array or chunk.asCol().kind == .data_view)) if (BinaryViews.extractBytes(chunk)) |bytes| {
            body.appendSlice(alloc, bytes) catch @panic("out of memory");
            return true;
        };
        return RtHelpers.appendChunkAlloc(alloc, body, chunk, enc_arg);
    }

    fn emitResEvent(res_col: *Collection, ev_name: []const u8, borrowed_args: []const V) bool {
        const idx = eventIdx(.http_server_res, ev_name) orelse return false;
        const ran = emitListWithReceiver(&res_col.data.http_server_res.?.listeners[idx], V.makeCol(res_col), borrowed_args);
        if (!ran and idx == 4) pending = if (borrowed_args.len > 0 and !borrowed_args[0].isUndef()) borrowed_args[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
        return ran;
    }

    fn typedMethodFn(comptime kind: Collection.Kind, comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (!frame.receiver.isCol() or frame.receiver.asCol().kind != kind) {
                    return Flow.throwError("TypeError", "Illegal invocation");
                }
                return if (kind == .http_server_res) resMethod(name, frame.receiver, frame.args) else if (kind == .http_client_req) NodeHttpClient.reqMethod(name, frame.receiver, frame.args) else incomingMethod(name, frame.receiver, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = arity, .named = 0, .env = null });
    }

    const incomingGetProperty = NodeHttpAgentDispatch.incomingGetProperty;
    const dispatchEventList = NodeHttpAgentDispatch.dispatchEventList;
    const incomingMethod = NodeHttpAgentDispatch.incomingMethod;
    const resGetProperty = NodeHttpAgentDispatch.resGetProperty;
    const resHeaders = NodeHttpAgentDispatch.resHeaders;
    const resHeaderNames = NodeHttpAgentDispatch.resHeaderNames;
    const incomingSetProperty = NodeHttpAgentDispatch.incomingSetProperty;
    const resSetProperty = NodeHttpAgentDispatch.resSetProperty;
    const endResponse = NodeHttpAgentDispatch.endResponse;
    const resMethod = NodeHttpAgentDispatch.resMethod;
};
