// Native node:http / node:https Agent, globalAgent, HttpIncoming, HttpServerRes, and dispatch.
const HttpIncoming = struct {
    const work_alloc = std.heap.smp_allocator;
    // 0=data, 1=end, 2=close, 3=error, 4=aborted
    method: []const u8 = &.{},
    url: []u8 = &.{},
    http_version: []const u8 = &.{},
    method_owned: bool = true,
    http_ver_owned: bool = true,
    slices_on_work_alloc: bool = false,
    status_code: ?u16 = null,
    status_message: ?[]u8 = null,
    url_v: V = .undef,
    headers_obj: V = .undef,
    raw_headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: []u8 = &.{},
    delivered: bool = false,
    destroyed: bool = false,
    paused: bool = false,
    resumed: bool = false,
    in_dispatch: bool = false,
    flush_scheduled: bool = false,
    encoding: ?BufferEncoding = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn sliceAlloc(self: *const HttpIncoming) std.mem.Allocator {
        return if (self.slices_on_work_alloc) work_alloc else allocator;
    }
    fn ensureHeaders(self: *HttpIncoming) V {
        if (self.headers_obj == .undef) self.headers_obj = NodeHttpClient.buildHeadersObj(self.raw_headers.items);
        return self.headers_obj;
    }
    fn clearListeners(self: *HttpIncoming) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn deinit(self: *HttpIncoming) void {
        self.clearListeners();
        const sa = self.sliceAlloc();
        if (self.method_owned) RtHelpers.freeConstBytes(sa, self.method);
        if (self.http_ver_owned) RtHelpers.freeConstBytes(sa, self.http_version);
        inline for (.{ self.url, self.body }) |s| RtHelpers.freeBytes(sa, s);
        if (self.status_message) |sm| RtHelpers.freeBytes(sa, sm);
        if (self.slices_on_work_alloc) ExchangePool.recycleHdrBuf(&self.raw_headers) else NodeHttpClient.freePairs(sa, &self.raw_headers);
        self.url_v.drop();
        self.headers_obj.drop();
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpIncoming, target: *Collection) bool {
        return (if (self.headers_obj.storage()) |n| n.reaches(target) else false) or NetEventList.reachesAll(&self.listeners, target);
    }
    fn hasFlowTrigger(self: *const HttpIncoming) bool {
        return self.resumed or self.listeners[0].items.items.len > 0 or self.listeners[1].items.items.len > 0;
    }
    fn flushStreamEvents(self: *HttpIncoming) void {
        if (self.hasFlowTrigger() and !self.paused) NodeHttpAgent.flushIncoming(self, .undef);
    }
};

const HttpServerRes = struct {
    // 0=finish, 1=close, 2=drain, 3=pipe, 4=error
    const work_alloc = std.heap.smp_allocator;
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: std.ArrayList(u8) = .empty,
    headers_sent: bool = false,
    writable_ended: bool = false,
    writable_finished: bool = false,
    destroyed: bool = false,
    exchange: ?*PendingExchange = null,
    finished_ex: ?*PendingExchange = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn deinit(self: *HttpServerRes) void {
        NetEventList.clearAll(&self.listeners);
        if (self.exchange) |ex| {
            if (!self.writable_ended) ex.abort();
            ex.release();
        }
        if (self.finished_ex) |ex| ex.release();
        RtHelpers.freeBytes(work_alloc, self.status_message);
        ExchangePool.recycleHdrBuf(&self.headers);
        self.body.deinit(work_alloc);
        allocator.destroy(self);
    }
};

const NodeHttpAgent = struct {
    const eq = std.mem.eql;
    const IncomingKey = enum { method, url, httpVersion, httpVersionMajor, httpVersionMinor, headers, rawHeaders, headersDistinct, statusCode, statusMessage, readable, readableEnded, destroyed, false_val, socket, on, addListener, once, prependListener, prependOnceListener, off, removeListener, removeAllListeners, emit, listeners, listenerCount, pause, @"resume", destroy, unpipe, setEncoding, pipe };
    const incoming_keys = std.StaticStringMap(IncomingKey).initComptime(.{
        .{ "method", .method },                 .{ "url", .url },                               .{ "httpVersion", .httpVersion }, .{ "httpVersionMajor", .httpVersionMajor }, .{ "httpVersionMinor", .httpVersionMinor },       .{ "headers", .headers },
        .{ "rawHeaders", .rawHeaders },         .{ "headersDistinct", .headersDistinct },       .{ "statusCode", .statusCode },   .{ "statusMessage", .statusMessage },       .{ "readable", .readable },                       .{ "readableEnded", .readableEnded },
        .{ "complete", .readableEnded },        .{ "destroyed", .destroyed },                   .{ "aborted", .false_val },       .{ "upgrade", .false_val },                 .{ "socket", .socket },                           .{ "connection", .socket },
        .{ "on", .on },                         .{ "addListener", .addListener },               .{ "once", .once },               .{ "prependListener", .prependListener },   .{ "prependOnceListener", .prependOnceListener }, .{ "off", .off },
        .{ "removeListener", .removeListener }, .{ "removeAllListeners", .removeAllListeners }, .{ "emit", .emit },               .{ "listeners", .listeners },               .{ "listenerCount", .listenerCount },             .{ "pause", .pause },
        .{ "resume", .@"resume" },              .{ "destroy", .destroy },                       .{ "unpipe", .unpipe },           .{ "setEncoding", .setEncoding },           .{ "pipe", .pipe },
    });
    const ResKey = enum { statusCode, statusMessage, headersSent, writableEnded, writableFinished, writable, destroyed, socket, write, end, setHeader, getHeader, hasHeader, removeHeader, getHeaders, getHeaderNames, writeHead, flushHeaders, on, addListener, once, prependListener, prependOnceListener, off, removeListener, removeAllListeners, emit, listeners, listenerCount, destroy };
    const res_keys = std.StaticStringMap(ResKey).initComptime(.{
        .{ "statusCode", .statusCode },                   .{ "statusMessage", .statusMessage }, .{ "headersSent", .headersSent },       .{ "writableEnded", .writableEnded },           .{ "finished", .writableFinished }, .{ "writableFinished", .writableFinished },
        .{ "writable", .writable },                       .{ "destroyed", .destroyed },         .{ "socket", .socket },                 .{ "connection", .socket },                     .{ "write", .write },               .{ "end", .end },
        .{ "setHeader", .setHeader },                     .{ "getHeader", .getHeader },         .{ "hasHeader", .hasHeader },           .{ "removeHeader", .removeHeader },             .{ "getHeaders", .getHeaders },     .{ "getHeaderNames", .getHeaderNames },
        .{ "writeHead", .writeHead },                     .{ "flushHeaders", .flushHeaders },   .{ "on", .on },                         .{ "addListener", .addListener },               .{ "once", .once },                 .{ "prependListener", .prependListener },
        .{ "prependOnceListener", .prependOnceListener }, .{ "off", .off },                     .{ "removeListener", .removeListener }, .{ "removeAllListeners", .removeAllListeners }, .{ "emit", .emit },                 .{ "listeners", .listeners },
        .{ "listenerCount", .listenerCount },             .{ "destroy", .destroy },
    });
    const AgentOpts = struct { is_https: bool, keep_alive: bool = false, keep_alive_msecs: f64 = 1000.0, max_sockets: f64 = std.math.inf(f64), max_total_sockets: f64 = std.math.inf(f64), max_free_sockets: f64 = 256.0, scheduling: []const u8 = "lifo", default_port: f64 = 80.0, custom_proto: ?[]const u8 = null };

    var global_http_agent: V = .undef;
    var global_https_agent: V = .undef;
    var shared_socket: V = .undef;

    fn destroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver == .collection and frame.receiver.collection.kind == .object) HttpAgentPool.destroyAgent(frame.receiver.collection.id);
        return .undef;
    }
    fn socketNoopSelf(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }
    fn getSharedSocket() V {
        if (!use_arc or shared_socket == .undef) {
            const noop = V{ .callable = .{ .code = socketNoopSelf, .arity = 2, .named = 0, .env = null } };
            const d_fn = V{ .callable = .{ .code = destroyFn, .arity = 0, .named = 0, .env = null } };
            const sock = Collection.make(false, &.{ str("remoteAddress"), str("127.0.0.1"), str("remoteFamily"), str("IPv4"), str("encrypted"), boolean(false), str("readable"), boolean(true), str("writable"), boolean(true), str("destroyed"), boolean(false), str("on"), noop, str("addListener"), noop, str("once"), noop, str("off"), noop, str("removeListener"), noop, str("destroy"), d_fn });
            if (!use_arc) return sock;
            shared_socket = sock;
        }
        return shared_socket.read();
    }
    fn optStr(opts: *Collection, key: []const u8) ?[]const u8 {
        const s = opts.lookup(key) orelse return null;
        return if (s.* == .str and s.str.bytes.len > 0) s.str.bytes else null;
    }
    fn getNameFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const a0 = Builtins.arg(frame.args, 0);
        const obj: ?*Collection = if (a0 == .collection and a0.collection.kind == .object) a0.collection else null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, if (obj) |o| optStr(o, "host") orelse "localhost" else "localhost") catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| if (o.lookup("port")) |sl| if (sl.truthy() and (sl.* == .str or sl.* == .num)) {
            var pbuf: [64]u8 = undefined;
            out.appendSlice(allocator, if (sl.* == .str) sl.str.bytes else Builtins.asText(sl.*, &pbuf)) catch @panic("out of memory");
        };
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| {
            if (optStr(o, "localAddress")) |la| out.appendSlice(allocator, la) catch @panic("out of memory");
            if (o.lookup("family")) |sl| if (sl.* == .num and (sl.num == 4.0 or sl.num == 6.0)) out.appendSlice(allocator, if (sl.num == 4.0) ":4" else ":6") catch @panic("out of memory");
            if (optStr(o, "socketPath")) |sp| {
                out.append(allocator, ':') catch @panic("out of memory");
                out.appendSlice(allocator, sp) catch @panic("out of memory");
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn buildAgent(o: AgentOpts) V {
        const proto_v = if (o.custom_proto) |p| RtHelpers.makeStr(p) else str(if (o.is_https) "https:" else "http:");
        return Collection.make(false, &.{ str("\x00tag"), str(if (o.is_https) "HttpsAgent" else "HttpAgent"), str("keepAlive"), boolean(o.keep_alive), str("keepAliveMsecs"), num(o.keep_alive_msecs), str("maxSockets"), num(o.max_sockets), str("maxTotalSockets"), num(o.max_total_sockets), str("maxFreeSockets"), num(o.max_free_sockets), str("scheduling"), str(o.scheduling), str("protocol"), proto_v, str("defaultPort"), num(o.default_port), str("sockets"), Collection.make(false, &.{}), str("freeSockets"), Collection.make(false, &.{}), str("requests"), Collection.make(false, &.{}), str("destroy"), .{ .callable = .{ .code = destroyFn, .arity = 0, .named = 0, .env = null } }, str("getName"), .{ .callable = .{ .code = getNameFn, .arity = 1, .named = 0, .env = null } } });
    }
    fn readNumOpt(obj: *Collection, key: []const u8, fallback: f64, ignore_zero: bool) f64 {
        const sl = obj.lookup(key) orelse return fallback;
        if (sl.* == .undef or sl.* == .nil) return fallback;
        const n = NumberBuiltin.toNumber(sl.*);
        return if (std.math.isNan(n) or (ignore_zero and n == 0.0)) fallback else n;
    }
    fn newAgent(is_https: bool, args: []const V) V {
        defer Builtins.release(args);
        var o: AgentOpts = .{ .is_https = is_https, .default_port = if (is_https) 443.0 else 80.0 };
        const a0 = Builtins.arg(args, 0);
        if (a0 == .collection and a0.collection.kind == .object) {
            const obj = a0.collection;
            if (obj.lookup("keepAlive")) |sl| if (sl.* != .undef) {
                o.keep_alive = sl.truthy();
            };
            o.keep_alive_msecs = readNumOpt(obj, "keepAliveMsecs", o.keep_alive_msecs, true);
            o.max_sockets = readNumOpt(obj, "maxSockets", o.max_sockets, true);
            o.max_total_sockets = readNumOpt(obj, "maxTotalSockets", o.max_total_sockets, false);
            o.max_free_sockets = readNumOpt(obj, "maxFreeSockets", o.max_free_sockets, true);
            if (obj.lookup("scheduling")) |sl| if (sl.* != .undef) {
                if (sl.* == .str and (eq(u8, sl.str.bytes, "fifo") or eq(u8, sl.str.bytes, "lifo"))) o.scheduling = if (eq(u8, sl.str.bytes, "fifo")) "fifo" else "lifo" else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.scheduling' must be one of 'fifo' or 'lifo'");
            };
            if (obj.lookup("defaultPort")) |sl| if (sl.* == .num and std.math.isFinite(sl.num)) {
                o.default_port = sl.num;
            };
            o.custom_proto = optStr(obj, "protocol");
        }
        return buildAgent(o);
    }
    fn globalAgent(is_https: bool) V {
        const default_opts: AgentOpts = .{ .is_https = is_https, .keep_alive = true, .default_port = if (is_https) 443.0 else 80.0 };
        if (!use_arc) return buildAgent(default_opts);
        const slot = if (is_https) &global_https_agent else &global_http_agent;
        if (slot.* == .undef) slot.* = buildAgent(default_opts);
        return slot.read();
    }
    fn resolveAgentCfg(disabled: bool, is_https: bool, custom_obj: ?*Collection) HttpAgentCfg {
        if (disabled) return .{ .use_pool = false, .keep_alive = false, .agent_id = 0 };
        const ga_v: V = if (custom_obj != null) .undef else globalAgent(is_https);
        defer ga_v.drop();
        const obj = custom_obj orelse ga_v.collection;
        var cfg: HttpAgentCfg = .{ .use_pool = true, .agent_id = obj.id, .keep_alive = if (obj.lookup("keepAlive")) |sl| sl.truthy() else false };
        if (obj.lookup("maxFreeSockets")) |sl| if (sl.* == .num and std.math.isFinite(sl.num) and sl.num >= 0.0) {
            cfg.max_free_sockets = @min(@as(usize, @intFromFloat(@trunc(sl.num))), 1024);
        };
        if (obj.lookup("maxSockets")) |sl| if (sl.* == .num and std.math.isFinite(sl.num) and sl.num >= 1.0) {
            cfg.max_sockets = @intFromFloat(@trunc(sl.num));
        };
        if (obj.lookup("scheduling")) |sl| cfg.fifo = sl.* == .str and eq(u8, sl.str.bytes, "fifo");
        return cfg;
    }
    fn isHttpClassInstance(tag: []const u8, val: V) bool {
        if (val != .collection) return false;
        const c = val.collection;
        inline for (.{ .{ "HttpServer", Collection.Kind.http_server }, .{ "HttpIncoming", .http_incoming }, .{ "HttpServerRes", .http_server_res }, .{ "HttpClientReq", .http_client_req } }) |p| if (eq(u8, tag, p[0])) return c.kind == p[1];
        if (c.kind != .object) return false;
        const t = c.lookup("\x00tag") orelse return false;
        return t.* == .str and ((eq(u8, tag, "HttpAgent") and (eq(u8, t.str.bytes, "HttpAgent") or eq(u8, t.str.bytes, "HttpsAgent"))) or (eq(u8, tag, t.str.bytes) and (eq(u8, tag, "HttpsAgent") or eq(u8, tag, "HttpsServer"))));
    }
    fn cleanup() void {
        ExchangePool.cleanup();
        HttpAgentPool.cleanup();
        inline for (.{ &global_http_agent, &global_https_agent, &shared_socket }) |slot| if (slot.* != .undef) {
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
        if (frame.env.len == 0 or frame.env[0] != .collection or frame.env[0].collection.kind != .http_incoming) return .undef;
        frame.env[0].collection.data.http_incoming.?.flush_scheduled = false;
        flushIncoming(frame.env[0].collection.data.http_incoming.?, frame.env[0]);
        return .undef;
    }
    fn scheduleIncomingFlush(inc: *HttpIncoming, base: V) void {
        if (inc.flush_scheduled or inc.delivered or inc.destroyed or inc.paused) return;
        inc.flush_scheduled = true;
        const thunk = Callable.make(flushIncomingThunk, 0, 0, &.{base.read()});
        defer thunk.drop();
        RtHelpers.scheduleCallback(thunk, null);
    }
    fn flushIncoming(self: *HttpIncoming, receiver: V) void {
        if (self.delivered or self.destroyed or self.paused) return;
        self.delivered = true;
        self.flush_scheduled = false;
        if (self.body.len > 0 and self.listeners[0].items.items.len > 0) {
            const chunk: V = if (self.encoding) |enc| BufferBuiltin.decodeBytes(self.body, enc) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, self.body) catch @panic("out of memory"), true);
            defer chunk.drop();
            _ = emitListWithReceiver(&self.listeners[0], receiver, &.{chunk});
        }
        if (pending == null) _ = emitListWithReceiver(&self.listeners[1], receiver, &.{});
        if (pending == null) _ = emitListWithReceiver(&self.listeners[2], receiver, &.{});
        self.clearListeners();
    }
    fn appendBodyChunk(alloc: std.mem.Allocator, body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        if (chunk == .collection and (chunk.collection.kind == .typed_array or chunk.collection.kind == .data_view)) if (BinaryViews.extractBytes(chunk)) |bytes| {
            body.appendSlice(alloc, bytes) catch @panic("out of memory");
            return true;
        };
        return RtHelpers.appendChunkAlloc(alloc, body, chunk, enc_arg);
    }
    fn emitResEvent(res_col: *Collection, ev_name: []const u8, borrowed_args: []const V) bool {
        const idx = eventIdx(.http_server_res, ev_name) orelse return false;
        const ran = emitListWithReceiver(&res_col.data.http_server_res.?.listeners[idx], .{ .collection = res_col }, borrowed_args);
        if (!ran and idx == 4) pending = if (borrowed_args.len > 0 and borrowed_args[0] != .undef) borrowed_args[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
        return ran;
    }
    fn typedMethodFn(comptime kind: Collection.Kind, comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (frame.receiver != .collection or frame.receiver.collection.kind != kind) return Flow.throwError("TypeError", "Illegal invocation");
                return if (kind == .http_server_res) resMethod(name, frame.receiver, frame.args) else if (kind == .http_client_req) NodeHttpClient.reqMethod(name, frame.receiver, frame.args) else incomingMethod(name, frame.receiver, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn incomingGetProperty(inc: *HttpIncoming, name: []const u8) V {
        return switch (incoming_keys.get(name) orelse return .undef) {
            .method => if (inc.status_code != null) .nil else if (!inc.method_owned) str(inc.method) else RtHelpers.makeStr(inc.method),
            .url => if (inc.status_code != null) str("") else blk: {
                if (inc.url_v == .undef) inc.url_v = RtHelpers.makeStr(inc.url);
                break :blk inc.url_v.read();
            },
            .httpVersion => if (!inc.http_ver_owned and inc.http_version.len > 0) str(inc.http_version) else if (inc.http_version.len == 0 or eq(u8, inc.http_version, "1.1")) str("1.1") else if (eq(u8, inc.http_version, "1.0")) str("1.0") else RtHelpers.makeStr(inc.http_version),
            .httpVersionMajor => num(1),
            .httpVersionMinor => num(if (eq(u8, inc.http_version, "1.0")) 0 else 1),
            .headers => inc.ensureHeaders().read(),
            .rawHeaders => NodeHttpClient.buildIncomingHeaders(true, inc.raw_headers.items, inc.headers_obj),
            .headersDistinct => NodeHttpClient.buildIncomingHeaders(false, inc.raw_headers.items, inc.headers_obj),
            .statusCode => if (inc.status_code) |c| num(@floatFromInt(c)) else .nil,
            .statusMessage => if (inc.status_message) |sm| RtHelpers.makeStr(sm) else .nil,
            .readable => boolean(!inc.delivered and !inc.destroyed),
            .readableEnded => boolean(inc.delivered),
            .destroyed => boolean(inc.destroyed),
            .false_val => boolean(false),
            .socket => getSharedSocket(),
            inline else => |tag| typedMethodFn(.http_incoming, @tagName(tag), switch (tag) {
                .pause, .@"resume", .destroy => 0,
                .removeAllListeners, .emit, .listeners, .listenerCount, .unpipe, .setEncoding => 1,
                else => 2,
            }),
        };
    }
    fn dispatchEventList(comptime name: []const u8, comptime is_res: bool, base: V, lists: *[5]NetEventList, args: []const V) V {
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        if (comptime is_add or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Event listener requires event name and callback");
            if (eventIdx(if (is_res) .http_server_res else .http_incoming, ev.str.bytes)) |idx| if (comptime is_add) {
                const once_f = comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener");
                const prep_f = comptime eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
                if (comptime is_res) {
                    if (!base.collection.data.http_server_res.?.writable_finished or (idx != 0 and idx != 1)) lists[idx].addEntry(cb, once_f, prep_f);
                } else {
                    const inc = base.collection.data.http_incoming.?;
                    if (!inc.delivered and !inc.destroyed) {
                        lists[idx].addEntry(cb, once_f, prep_f);
                        if (idx == 0) {
                            inc.paused = false;
                            inc.resumed = true;
                        }
                        if ((idx == 0 or idx == 1) and !inc.in_dispatch and !inc.paused) scheduleIncomingFlush(inc, base);
                    }
                }
            } else lists[idx].remove(cb);
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0] == .undef) NetEventList.clearAll(lists) else if (args[0] == .str) if (eventIdx(if (is_res) .http_server_res else .http_incoming, args[0].str.bytes)) |idx| lists[idx].clear();
            return base.read();
        }
        if (comptime eq(u8, name, "listeners")) return if (Builtins.arg(args, 0) == .str) (if (eventIdx(if (is_res) .http_server_res else .http_incoming, args[0].str.bytes)) |idx| lists[idx].toArray() else Collection.make(true, &.{})) else Collection.make(true, &.{});
        if (comptime eq(u8, name, "listenerCount")) return if (Builtins.arg(args, 0) == .str) (if (eventIdx(if (is_res) .http_server_res else .http_incoming, args[0].str.bytes)) |idx| Builtins.size(lists[idx].count(if (args.len > 1 and args[1] == .callable) args[1] else null)) else num(0)) else num(0);
        if (comptime eq(u8, name, "emit")) {
            if (Builtins.arg(args, 0) != .str) return boolean(false);
            const rest = if (args.len > 1) args[1..] else &.{};
            if (comptime is_res) return boolean(emitResEvent(base.collection, args[0].str.bytes, rest));
            const idx = eventIdx(.http_incoming, args[0].str.bytes) orelse return boolean(false);
            const ran = emitListWithReceiver(&lists[idx], base, rest);
            if (!ran and idx == 3) pending = if (rest.len > 0 and rest[0] != .undef) rest[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
            return boolean(ran);
        }
        fail(if (is_res) "unsupported http.ServerResponse method" else "unsupported http.IncomingMessage method");
    }
    fn incomingMethod(comptime name: []const u8, base: V, args: []const V) V {
        const inc = base.collection.data.http_incoming.?;
        if (comptime eq(u8, name, "unpipe")) return base.read();
        if (comptime eq(u8, name, "pause") or eq(u8, name, "resume")) {
            inc.paused = comptime eq(u8, name, "pause");
            if (comptime eq(u8, name, "resume")) {
                inc.resumed = true;
                if (!inc.delivered and !inc.destroyed and !inc.in_dispatch) scheduleIncomingFlush(inc, base);
            }
            return base.read();
        }
        if (comptime eq(u8, name, "destroy")) {
            if (inc.destroyed) return base.read();
            inc.destroyed = true;
            inc.delivered = true;
            _ = emitListWithReceiver(&inc.listeners[2], base, &.{});
            inc.clearListeners();
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            inc.encoding = BufferBuiltin.parseEncoding(Builtins.arg(args, 0)) orelse return Flow.throwError("TypeError", "Unknown encoding");
            return base.read();
        }
        if (comptime eq(u8, name, "pipe")) {
            const dest = Builtins.arg(args, 0);
            if (comptime feat.streams) if (dest == .collection and dest.collection.kind == .node_stream and !inc.delivered and !inc.destroyed) {
                inc.delivered = true;
                if (inc.body.len > 0) {
                    const chunk = BufferBuiltin.makeFromRaw(allocator.dupe(u8, inc.body) catch @panic("out of memory"), true);
                    defer chunk.drop();
                    _ = NodeStreamOps.writeChunk(dest.collection, chunk, .undef, null);
                }
                if (pending == null) NodeStreamOps.endOp(dest.collection, &.{}).drop();
            };
            return dest.read();
        }
        return dispatchEventList(name, false, base, &inc.listeners, args);
    }
    fn resGetProperty(res: *const HttpServerRes, name: []const u8) V {
        return switch (res_keys.get(name) orelse return .undef) {
            .statusCode => num(@floatFromInt(res.status_code)),
            .statusMessage => blk: {
                const sm = if (res.status_message.len > 0) res.status_message else if (res.finished_ex) |ex| ex.status_message else &.{};
                break :blk if (sm.len > 0) RtHelpers.makeStr(sm) else str(NodeHttpServer.statusPhrase(res.status_code));
            },
            .headersSent => boolean(res.headers_sent),
            .writableEnded => boolean(res.writable_ended),
            .writableFinished => boolean(res.writable_finished),
            .writable => boolean(!res.writable_ended and !res.destroyed),
            .destroyed => boolean(res.destroyed),
            .socket => getSharedSocket(),
            inline else => |tag| typedMethodFn(.http_server_res, @tagName(tag), switch (tag) {
                .getHeaders, .getHeaderNames, .flushHeaders, .destroy => 0,
                .getHeader, .hasHeader, .removeHeader, .removeAllListeners, .emit, .listeners, .listenerCount => 1,
                .write, .end, .writeHead => 3,
                else => 2,
            }),
        };
    }
    fn resHeaders(res: *const HttpServerRes) []const HttpHeaderPair {
        return if (res.finished_ex) |ex| ex.res_headers.items else res.headers.items;
    }
    fn resHeaderNames(res: *const HttpServerRes) V {
        const arr = Collection.make(true, &.{});
        for (resHeaders(res)) |h| {
            var sb: [128]u8 = undefined;
            var hb: ?[]u8 = null;
            defer if (hb) |b| allocator.free(b);
            const lk = NodeHttpClient.lowerHeaderKey(h.name, &sb, &hb);
            for (arr.collection.items) |it| {
                if (eq(u8, it.str.bytes, lk.low)) break;
            } else arr.collection.pushItem(NodeHttpClient.takeLowerKeyV(lk, &hb));
        }
        return arr;
    }
    fn incomingSetProperty(inc: *HttpIncoming, name: []const u8, value: V) bool {
        if (eq(u8, name, "url")) {
            const sa = inc.sliceAlloc();
            RtHelpers.freeBytes(sa, inc.url);
            inc.url = RtHelpers.toWebStringAlloc(sa, value);
            inc.url_v.replace(.undef);
            return true;
        }
        if (eq(u8, name, "method")) {
            const sa = inc.sliceAlloc();
            if (inc.method_owned) RtHelpers.freeConstBytes(sa, inc.method);
            const sm = if (value == .str) NodeHttpServer.internStaticMethod(value.str.bytes) else null;
            inc.method = sm orelse RtHelpers.toWebStringAlloc(sa, value);
            inc.method_owned = sm == null;
            return true;
        }
        return false;
    }
    fn resSetProperty(res: *HttpServerRes, name: []const u8, value: V) bool {
        if (eq(u8, name, "statusCode")) {
            const n = NumberBuiltin.toNumber(value);
            if (!std.math.isFinite(n) or n < 100 or n > 999) _ = RtHelpers.throwCodeError("RangeError", "ERR_HTTP_INVALID_STATUS_CODE", "Invalid status code") else res.status_code = @intFromFloat(@trunc(n));
            return true;
        }
        if (eq(u8, name, "statusMessage")) {
            RtHelpers.freeBytes(HttpServerRes.work_alloc, res.status_message);
            res.status_message = RtHelpers.toWebStringAlloc(HttpServerRes.work_alloc, value);
            return true;
        }
        return false;
    }
    fn finishRes(res: *HttpServerRes) void {
        const ex = res.exchange orelse return;
        res.exchange = null;
        res.finished_ex = ex;
        if (!ex.fast_wait) ex.mutex.lockUncancelable(global_io);
        ex.status_code = res.status_code;
        ex.status_message = res.status_message;
        res.status_message = &.{};
        if (ex.res_headers.capacity > 0) NodeHttpClient.freePairs(HttpServerRes.work_alloc, &ex.res_headers);
        ex.res_headers = res.headers;
        res.headers = .empty;
        ex.res_body = res.body.toOwnedSlice(HttpServerRes.work_alloc) catch @panic("out of memory");
        if (ex.fast_wait) return ex.signalFast(2);
        ex.res_ready = true;
        ex.cond.signal(global_io);
        ex.mutex.unlock(global_io);
    }
    fn endResponse(res_col: *Collection, chunk: V, enc_arg: V, cb: ?V) void {
        const res = res_col.data.http_server_res.?;
        if (res.writable_ended) {
            if (cb) |f| RtHelpers.scheduleCallback(f, null);
            return;
        }
        if ((comptime feat.binary) and res.body.items.len == 0 and chunk == .str and enc_arg == .undef) {
            if (chunk.str.bytes.len > 0) {
                res.body.ensureTotalCapacityPrecise(HttpServerRes.work_alloc, chunk.str.bytes.len) catch @panic("out of memory");
                res.body.appendSliceAssumeCapacity(chunk.str.bytes);
            }
        } else if (!appendBodyChunk(HttpServerRes.work_alloc, &res.body, chunk, enc_arg)) return;
        res.headers_sent = true;
        res.writable_ended = true;
        res.writable_finished = true;
        finishRes(res);
        const base: V = .{ .collection = res_col };
        _ = emitListWithReceiver(&res.listeners[0], base, &.{});
        if (cb) |f| RtHelpers.scheduleCallback(f, null);
        if (pending == null) _ = emitListWithReceiver(&res.listeners[1], base, &.{});
        NetEventList.clearAll(&res.listeners);
    }
    fn resMethod(comptime name: []const u8, base: V, args: []const V) V {
        const res = base.collection.data.http_server_res.?;
        const U = NodeHttpClient;
        if (comptime eq(u8, name, "getHeader")) return U.getHeaderFromList(resHeaders(res), Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getHeaders")) return U.buildHeadersObj(resHeaders(res));
        if (comptime eq(u8, name, "getHeaderNames")) return resHeaderNames(res);
        if (comptime eq(u8, name, "hasHeader")) return boolean(Builtins.arg(args, 0) == .str and U.hasHeaderName(resHeaders(res), args[0].str.bytes));
        if (comptime eq(u8, name, "flushHeaders")) {
            res.headers_sent = true;
            return .undef;
        }
        if (comptime eq(u8, name, "setHeader") or eq(u8, name, "removeHeader") or eq(u8, name, "writeHead")) {
            if (res.headers_sent) return RtHelpers.throwCodeError("Error", "ERR_HTTP_HEADERS_SENT", "Cannot modify headers after they are sent to the client");
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0) == .str) U.removeHeaderInList(HttpServerRes.work_alloc, &res.headers, args[0].str.bytes);
                return .undef;
            }
            if (comptime eq(u8, name, "setHeader")) return if (Builtins.arg(args, 0) != .str) RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string") else if (U.setHeaderInList(HttpServerRes.work_alloc, &res.headers, args[0].str.bytes, Builtins.arg(args, 1))) base.read() else .undef;
            const n = NumberBuiltin.toNumber(Builtins.arg(args, 0));
            if (!std.math.isFinite(n) or n < 100 or n > 999) return RtHelpers.throwCodeError("RangeError", "ERR_HTTP_INVALID_STATUS_CODE", "Invalid status code");
            res.status_code = @intFromFloat(@trunc(n));
            var hdr_arg = Builtins.arg(args, 1);
            if (hdr_arg == .str) {
                RtHelpers.freeBytes(HttpServerRes.work_alloc, res.status_message);
                res.status_message = RtHelpers.dupeBytes(HttpServerRes.work_alloc, hdr_arg.str.bytes);
                hdr_arg = Builtins.arg(args, 2);
            }
            if (hdr_arg == .collection and hdr_arg.collection.kind == .object and !U.applyHeaderObject(HttpServerRes.work_alloc, &res.headers, hdr_arg.collection)) return .undef;
            res.headers_sent = true;
            return base.read();
        }
        if (comptime eq(u8, name, "write")) {
            if (res.writable_ended) return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            const w = RtHelpers.parseWriteArgs(args, false);
            if (res.destroyed or !appendBodyChunk(HttpServerRes.work_alloc, &res.body, w.chunk, w.enc)) return .undef;
            res.headers_sent = true;
            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
            return boolean(true);
        }
        if (comptime eq(u8, name, "end")) {
            const w = RtHelpers.parseWriteArgs(args, true);
            endResponse(base.collection, w.chunk, w.enc, w.cb);
            return if (pending != null) .undef else base.read();
        }
        if (comptime eq(u8, name, "destroy")) {
            if (res.destroyed) return base.read();
            res.destroyed = true;
            if (res.exchange) |ex| {
                if (!res.writable_ended) ex.abort();
                res.exchange = null;
                ex.release();
            }
            _ = emitListWithReceiver(&res.listeners[1], base, &.{});
            NetEventList.clearAll(&res.listeners);
            return base.read();
        }
        return dispatchEventList(name, true, base, &res.listeners, args);
    }
};
