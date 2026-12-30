// Native node:http / node:https Agent, globalAgent, HTTP class helpers, and IncomingMessage / ServerResponse dispatch.
const NodeHttpAgent = struct {
    const eq = std.mem.eql;
    const IncomingKey = enum { method, url, httpVersion, httpVersionMajor, httpVersionMinor, headers, statusCode, statusMessage, readable, readableEnded, destroyed, false_val, socket, on, addListener, once, prependListener, prependOnceListener, off, removeListener, removeAllListeners, emit, listeners, listenerCount, pause, @"resume", destroy, unpipe, setEncoding, pipe };
    const incoming_keys = std.StaticStringMap(IncomingKey).initComptime(.{
        .{ "method", .method },         .{ "url", .url },                         .{ "httpVersion", .httpVersion },                 .{ "httpVersionMajor", .httpVersionMajor }, .{ "httpVersionMinor", .httpVersionMinor }, .{ "headers", .headers },
        .{ "statusCode", .statusCode }, .{ "statusMessage", .statusMessage },     .{ "readable", .readable },                       .{ "readableEnded", .readableEnded },       .{ "complete", .readableEnded },            .{ "destroyed", .destroyed },
        .{ "aborted", .false_val },     .{ "upgrade", .false_val },               .{ "socket", .socket },                           .{ "connection", .socket },                 .{ "on", .on },                             .{ "addListener", .addListener },
        .{ "once", .once },             .{ "prependListener", .prependListener }, .{ "prependOnceListener", .prependOnceListener }, .{ "off", .off },                           .{ "removeListener", .removeListener },     .{ "removeAllListeners", .removeAllListeners },
        .{ "emit", .emit },             .{ "listeners", .listeners },             .{ "listenerCount", .listenerCount },             .{ "pause", .pause },                       .{ "resume", .@"resume" },                  .{ "destroy", .destroy },
        .{ "unpipe", .unpipe },         .{ "setEncoding", .setEncoding },         .{ "pipe", .pipe },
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
    fn buildSharedSocket() V {
        const noop = V{ .callable = .{ .code = socketNoopSelf, .arity = 2, .named = 0, .env = null } };
        const d_fn = V{ .callable = .{ .code = destroyFn, .arity = 0, .named = 0, .env = null } };
        return Collection.make(false, &.{
            str("remoteAddress"), str("127.0.0.1"), str("remoteFamily"),   str("IPv4"),   str("encrypted"), boolean(false),
            str("readable"),      boolean(true),    str("writable"),       boolean(true), str("destroyed"), boolean(false),
            str("on"),            noop,             str("addListener"),    noop,          str("once"),      noop,
            str("off"),           noop,             str("removeListener"), noop,          str("destroy"),   d_fn,
        });
    }
    fn getSharedSocket() V {
        if (!use_arc) return buildSharedSocket();
        if (shared_socket == .undef) shared_socket = buildSharedSocket();
        return shared_socket.read();
    }
    fn getNameFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const opts_v = Builtins.arg(frame.args, 0);
        const obj: ?*Collection = if (opts_v == .collection and opts_v.collection.kind == .object) opts_v.collection else null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var host: []const u8 = "localhost";
        if (obj) |o| if (o.lookup("host")) |sl| if (sl.* == .str and sl.str.bytes.len > 0) {
            host = sl.str.bytes;
        };
        out.appendSlice(allocator, host) catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| if (o.lookup("port")) |sl| if (sl.truthy()) {
            var pbuf: [64]u8 = undefined;
            if (sl.* == .str) out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory") else if (sl.* == .num) out.appendSlice(allocator, Builtins.asText(sl.*, &pbuf)) catch @panic("out of memory");
        };
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| {
            if (o.lookup("localAddress")) |sl| if (sl.* == .str and sl.str.bytes.len > 0) out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory");
            if (o.lookup("family")) |sl| if (sl.* == .num) {
                if (sl.num == 4.0) out.appendSlice(allocator, ":4") catch @panic("out of memory") else if (sl.num == 6.0) out.appendSlice(allocator, ":6") catch @panic("out of memory");
            };
            if (o.lookup("socketPath")) |sl| if (sl.* == .str and sl.str.bytes.len > 0) {
                out.append(allocator, ':') catch @panic("out of memory");
                out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory");
            };
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    const AgentOpts = struct {
        is_https: bool,
        keep_alive: bool = false,
        keep_alive_msecs: f64 = 1000.0,
        max_sockets: f64 = std.math.inf(f64),
        max_total_sockets: f64 = std.math.inf(f64),
        max_free_sockets: f64 = 256.0,
        scheduling: []const u8 = "lifo",
        default_port: f64 = 80.0,
        custom_proto: ?[]const u8 = null,
    };

    fn buildAgent(o: AgentOpts) V {
        const proto_v = if (o.custom_proto) |p| RtHelpers.makeStr(p) else str(if (o.is_https) "https:" else "http:");
        return Collection.make(false, &.{
            str("\x00tag"),         str(if (o.is_https) "HttpsAgent" else "HttpAgent"),                           str("keepAlive"),      boolean(o.keep_alive),
            str("keepAliveMsecs"),  num(o.keep_alive_msecs),                                                      str("maxSockets"),     num(o.max_sockets),
            str("maxTotalSockets"), num(o.max_total_sockets),                                                     str("maxFreeSockets"), num(o.max_free_sockets),
            str("scheduling"),      str(o.scheduling),                                                            str("protocol"),       proto_v,
            str("defaultPort"),     num(o.default_port),                                                          str("sockets"),        Collection.make(false, &.{}),
            str("freeSockets"),     Collection.make(false, &.{}),                                                 str("requests"),       Collection.make(false, &.{}),
            str("destroy"),         .{ .callable = .{ .code = destroyFn, .arity = 0, .named = 0, .env = null } }, str("getName"),        .{ .callable = .{ .code = getNameFn, .arity = 1, .named = 0, .env = null } },
        });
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
        const opts_v = Builtins.arg(args, 0);
        if (opts_v == .collection and opts_v.collection.kind == .object) {
            const obj = opts_v.collection;
            if (obj.lookup("keepAlive")) |sl| if (sl.* != .undef) {
                o.keep_alive = sl.truthy();
            };
            o.keep_alive_msecs = readNumOpt(obj, "keepAliveMsecs", o.keep_alive_msecs, true);
            o.max_sockets = readNumOpt(obj, "maxSockets", o.max_sockets, true);
            o.max_total_sockets = readNumOpt(obj, "maxTotalSockets", o.max_total_sockets, false);
            o.max_free_sockets = readNumOpt(obj, "maxFreeSockets", o.max_free_sockets, true);
            if (obj.lookup("scheduling")) |sl| if (sl.* != .undef) {
                if (sl.* == .str and (eq(u8, sl.str.bytes, "fifo") or eq(u8, sl.str.bytes, "lifo"))) {
                    o.scheduling = if (eq(u8, sl.str.bytes, "fifo")) "fifo" else "lifo";
                } else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The property 'options.scheduling' must be one of 'fifo' or 'lifo'");
            };
            if (obj.lookup("defaultPort")) |sl| if (sl.* == .num and std.math.isFinite(sl.num)) {
                o.default_port = sl.num;
            };
            if (obj.lookup("protocol")) |sl| if (sl.* == .str and sl.str.bytes.len > 0) {
                o.custom_proto = sl.str.bytes;
            };
        }
        return buildAgent(o);
    }
    fn makeDefaultGlobalAgent(is_https: bool) V {
        return buildAgent(.{ .is_https = is_https, .keep_alive = true, .default_port = if (is_https) 443.0 else 80.0 });
    }
    fn globalAgent(is_https: bool) V {
        if (!use_arc) return makeDefaultGlobalAgent(is_https);
        const slot = if (is_https) &global_https_agent else &global_http_agent;
        if (slot.* == .undef) slot.* = makeDefaultGlobalAgent(is_https);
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
        if (eq(u8, tag, "HttpServer")) return c.kind == .http_server;
        if (eq(u8, tag, "HttpIncoming")) return c.kind == .http_incoming;
        if (eq(u8, tag, "HttpServerRes")) return c.kind == .http_server_res;
        if (eq(u8, tag, "HttpClientReq")) return c.kind == .http_client_req;
        if (c.kind != .object) return false;
        const t = c.lookup("\x00tag") orelse return false;
        if (t.* != .str) return false;
        if (eq(u8, tag, "HttpAgent")) return eq(u8, t.str.bytes, "HttpAgent") or eq(u8, t.str.bytes, "HttpsAgent");
        if (eq(u8, tag, "HttpsAgent")) return eq(u8, t.str.bytes, "HttpsAgent");
        if (eq(u8, tag, "HttpsServer")) return eq(u8, t.str.bytes, "HttpsServer");
        return false;
    }
    fn cleanup() void {
        HttpAgentPool.cleanup();
        inline for (.{ &global_http_agent, &global_https_agent, &shared_socket }) |slot| if (slot.* != .undef) {
            slot.drop();
            slot.* = .undef;
        };
    }
    fn incomingEventIdx(ev: []const u8) ?usize {
        inline for (.{ "data", "end", "close", "error", "aborted" }, 0..) |nm, i| if (eq(u8, ev, nm)) return i;
        return null;
    }
    fn resEventIdx(ev: []const u8) ?usize {
        inline for (.{ "finish", "close", "drain", "pipe", "error" }, 0..) |nm, i| if (eq(u8, ev, nm)) return i;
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
        const inc = frame.env[0].collection.data.http_incoming.?;
        inc.flush_scheduled = false;
        if (!inc.delivered and !inc.destroyed and !inc.paused) flushIncoming(inc, frame.env[0]);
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
        if (chunk == .collection and (chunk.collection.kind == .typed_array or chunk.collection.kind == .data_view)) {
            if (BinaryViews.extractBytes(chunk)) |bytes| {
                body.appendSlice(alloc, bytes) catch @panic("out of memory");
                return true;
            }
        }
        return RtHelpers.appendChunkAlloc(alloc, body, chunk, enc_arg);
    }
    fn emitResEvent(res_col: *Collection, ev_name: []const u8, borrowed_args: []const V) bool {
        const res = res_col.data.http_server_res.?;
        if (resEventIdx(ev_name)) |idx| {
            const ran = emitListWithReceiver(&res.listeners[idx], .{ .collection = res_col }, borrowed_args);
            if (!ran and idx == 4) {
                pending = if (borrowed_args.len > 0 and borrowed_args[0] != .undef) borrowed_args[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
            }
            return ran;
        }
        return false;
    }
    fn incomingMethodFn(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (frame.receiver != .collection or frame.receiver.collection.kind != .http_incoming) return Flow.throwError("TypeError", "Illegal invocation");
                return incomingMethod(name, frame.receiver, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn resMethodFn(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (frame.receiver != .collection or frame.receiver.collection.kind != .http_server_res) return Flow.throwError("TypeError", "Illegal invocation");
                return resMethod(name, frame.receiver, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn incomingGetProperty(inc: *HttpIncoming, name: []const u8) V {
        const key = incoming_keys.get(name) orelse return .undef;
        return switch (key) {
            .method => if (inc.status_code != null) .nil else if (!inc.method_owned) str(inc.method) else RtHelpers.makeStr(inc.method),
            .url => if (inc.status_code != null) str("") else blk: {
                if (inc.url_v == .undef) inc.url_v = RtHelpers.makeStr(inc.url);
                break :blk inc.url_v.read();
            },
            .httpVersion => if (!inc.http_ver_owned and inc.http_version.len > 0) str(inc.http_version) else if (inc.http_version.len == 0 or eq(u8, inc.http_version, "1.1")) str("1.1") else if (eq(u8, inc.http_version, "1.0")) str("1.0") else RtHelpers.makeStr(inc.http_version),
            .httpVersionMajor => num(1),
            .httpVersionMinor => num(if (eq(u8, inc.http_version, "1.0")) 0 else 1),
            .headers => inc.headers_obj.read(),
            .statusCode => if (inc.status_code) |c| num(@floatFromInt(c)) else .nil,
            .statusMessage => if (inc.status_message) |sm| RtHelpers.makeStr(sm) else .nil,
            .readable => boolean(!inc.delivered and !inc.destroyed),
            .readableEnded => boolean(inc.delivered),
            .destroyed => boolean(inc.destroyed),
            .false_val => boolean(false),
            .socket => getSharedSocket(),
            inline else => |tag| incomingMethodFn(@tagName(tag), switch (tag) {
                .pause, .@"resume", .destroy => 0,
                .removeAllListeners, .emit, .listeners, .listenerCount, .unpipe, .setEncoding => 1,
                else => 2,
            }),
        };
    }
    fn dispatchEventList(comptime name: []const u8, comptime is_res: bool, base: V, lists: *[5]NetEventList, args: []const V) V {
        const lookup = if (is_res) resEventIdx else incomingEventIdx;
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        if (comptime is_add or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Event listener requires event name and callback");
            if (lookup(ev.str.bytes)) |idx| {
                if (comptime is_add) {
                    const once_f = comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener");
                    const prep_f = comptime eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
                    if (comptime is_res) {
                        const res = base.collection.data.http_server_res.?;
                        if (!res.writable_finished or (idx != 0 and idx != 1)) lists[idx].addEntry(cb, once_f, prep_f);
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
            }
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0] == .undef) NetEventList.clearAll(lists) else if (args[0] == .str) {
                if (lookup(args[0].str.bytes)) |idx| lists[idx].clear();
            }
            return base.read();
        }
        if (comptime eq(u8, name, "listeners")) {
            const ev = Builtins.arg(args, 0);
            if (ev == .str) if (lookup(ev.str.bytes)) |idx| return lists[idx].toArray();
            return Collection.make(true, &.{});
        }
        if (comptime eq(u8, name, "listenerCount")) {
            const ev = Builtins.arg(args, 0);
            const flt = if (args.len > 1 and args[1] == .callable) args[1] else null;
            if (ev == .str) if (lookup(ev.str.bytes)) |idx| return Builtins.size(lists[idx].count(flt));
            return num(0);
        }
        if (comptime eq(u8, name, "emit")) {
            const ev = Builtins.arg(args, 0);
            if (ev == .str) {
                const rest = if (args.len > 1) args[1..] else &.{};
                if (comptime is_res) return boolean(emitResEvent(base.collection, ev.str.bytes, rest));
                if (lookup(ev.str.bytes)) |idx| {
                    const ran = emitListWithReceiver(&lists[idx], base, rest);
                    if (!ran and idx == 3) pending = if (rest.len > 0 and rest[0] != .undef) rest[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
                    return boolean(ran);
                }
            }
            return boolean(false);
        }
        fail(if (is_res) "unsupported http.ServerResponse method" else "unsupported http.IncomingMessage method");
    }
    fn incomingMethod(comptime name: []const u8, base: V, args: []const V) V {
        const inc = base.collection.data.http_incoming.?;
        if (comptime eq(u8, name, "unpipe")) return base.read();
        if (comptime eq(u8, name, "pause")) {
            inc.paused = true;
            return base.read();
        }
        if (comptime eq(u8, name, "resume")) {
            inc.paused = false;
            inc.resumed = true;
            if (!inc.delivered and !inc.destroyed and !inc.in_dispatch) scheduleIncomingFlush(inc, base);
            return base.read();
        }
        if (comptime eq(u8, name, "destroy")) {
            if (!inc.destroyed) {
                inc.destroyed = true;
                inc.delivered = true;
                _ = emitListWithReceiver(&inc.listeners[2], base, &.{});
                inc.clearListeners();
            }
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 0)) orelse return Flow.throwError("TypeError", "Unknown encoding");
            inc.encoding = enc;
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
        const key = res_keys.get(name) orelse return .undef;
        return switch (key) {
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
            inline else => |tag| resMethodFn(@tagName(tag), switch (tag) {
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
        const hdrs = resHeaders(res);
        const arr = Collection.make(true, &.{});
        if (hdrs.len > 0) {
            arr.collection.allocItems(hdrs.len);
            for (hdrs, 0..) |h, i| {
                if (NodeHttpClient.internHeaderName(h.name)) |sl| {
                    arr.collection.items[i] = str(sl);
                } else if (h.name.len <= 128) {
                    var buf: [128]u8 = undefined;
                    for (h.name, 0..) |c, j| buf[j] = std.ascii.toLower(c);
                    arr.collection.items[i] = String.copy(buf[0..h.name.len]);
                } else {
                    const low = allocator.alloc(u8, h.name.len) catch @panic("out of memory");
                    for (h.name, 0..) |c, j| low[j] = std.ascii.toLower(c);
                    arr.collection.items[i] = String.adopt(low);
                }
            }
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
            if (value == .str) if (NodeHttpServer.internStaticMethod(value.str.bytes)) |sm| {
                inc.method = sm;
                inc.method_owned = false;
                return true;
            };
            inc.method = RtHelpers.toWebStringAlloc(sa, value);
            inc.method_owned = true;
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
    fn writeChunk(res_col: *Collection, chunk: V, enc_arg: V) bool {
        const res = res_col.data.http_server_res.?;
        if (res.writable_ended or res.destroyed) return false;
        if (!appendBodyChunk(HttpServerRes.work_alloc, &res.body, chunk, enc_arg)) return false;
        res.headers_sent = true;
        return true;
    }
    fn finishRes(res: *HttpServerRes) void {
        const ex = res.exchange orelse return;
        res.exchange = null;
        res.finished_ex = ex;
        if (!ex.fast_wait) ex.mutex.lockUncancelable(global_io);
        ex.status_code = res.status_code;
        ex.status_message = res.status_message;
        res.status_message = &.{};
        ex.res_headers = res.headers;
        res.headers = .empty;
        ex.res_body = res.body.toOwnedSlice(HttpServerRes.work_alloc) catch @panic("out of memory");
        if (!ex.fast_wait) {
            ex.res_ready = true;
            ex.cond.signal(global_io);
            ex.mutex.unlock(global_io);
            return;
        }
        ex.signalFast(2);
    }
    fn endResponse(res_col: *Collection, chunk: V, enc_arg: V, cb: ?V) void {
        const res = res_col.data.http_server_res.?;
        if (res.writable_ended) {
            if (cb) |f| RtHelpers.scheduleCallback(f, null);
            return;
        }
        if (!appendBodyChunk(HttpServerRes.work_alloc, &res.body, chunk, enc_arg)) return;
        res.headers_sent = true;
        res.writable_ended = true;
        res.writable_finished = true;
        finishRes(res);
        const base: V = .{ .collection = res_col };
        _ = emitListWithReceiver(&res.listeners[0], base, &.{});
        if (cb) |f| RtHelpers.scheduleCallback(f, null);
        if (pending == null) _ = emitListWithReceiver(&res.listeners[1], base, &.{});
        res.clearListeners();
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
            if (comptime eq(u8, name, "setHeader")) {
                const k = Builtins.arg(args, 0);
                if (k != .str) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a string");
                return if (U.setHeaderInList(HttpServerRes.work_alloc, &res.headers, k.str.bytes, Builtins.arg(args, 1))) base.read() else .undef;
            }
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
            if (!writeChunk(base.collection, w.chunk, w.enc)) return .undef;
            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
            return boolean(true);
        }
        if (comptime eq(u8, name, "end")) {
            const w = RtHelpers.parseWriteArgs(args, true);
            endResponse(base.collection, w.chunk, w.enc, w.cb);
            return if (pending != null) .undef else base.read();
        }
        if (comptime eq(u8, name, "destroy")) {
            if (!res.destroyed) {
                res.destroyed = true;
                if (res.exchange) |ex| {
                    if (!res.writable_ended) ex.abort();
                    res.exchange = null;
                    ex.release();
                }
                _ = emitListWithReceiver(&res.listeners[1], base, &.{});
                res.clearListeners();
            }
            return base.read();
        }
        return dispatchEventList(name, true, base, &res.listeners, args);
    }
};
