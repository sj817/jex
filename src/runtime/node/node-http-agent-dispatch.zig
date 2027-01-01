// Native node:http IncomingMessage and ServerResponse dispatch (NodeHttpAgentDispatch).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpIncoming = _zls.HttpIncoming;
const HttpServerRes = _zls.HttpServerRes;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeStreamOps = _zls.NodeStreamOps;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttpAgentDispatch = struct {
    const emitResEvent = NodeHttpAgent.emitResEvent;
    const typedMethodFn = NodeHttpAgent.typedMethodFn;
    const eventIdx = NodeHttpAgent.eventIdx;
    const getSharedSocket = NodeHttpAgent.getSharedSocket;
    const scheduleIncomingFlush = NodeHttpAgent.scheduleIncomingFlush;
    const emitListWithReceiver = NodeHttpAgent.emitListWithReceiver;
    const eq = std.mem.eql;
    const incoming_keys = NodeHttpAgent.incoming_keys;
    const res_keys = NodeHttpAgent.res_keys;
    pub fn incomingGetProperty(inc: *HttpIncoming, name: []const u8) V {
        return switch (incoming_keys.get(name) orelse return .undef) {
            .method => sw_blk: {
                if (inc.status_code != null) {
                    break :sw_blk .nil;
                }
                if (!inc.method_owned) {
                    break :sw_blk str(inc.method);
                }
                break :sw_blk RtHelpers.makeStr(inc.method);
            },
            .url => if (inc.status_code != null) str("") else blk: {
                if (inc.url_v.isUndef()) inc.url_v = RtHelpers.makeStr(inc.url);
                break :blk inc.url_v.read();
            },
            ._hasBody => boolean(inc.body.len > 0),
            .httpVersion => sw_blk: {
                if (!inc.http_ver_owned and inc.http_version.len > 0) {
                    break :sw_blk str(inc.http_version);
                }
                if (inc.http_version.len == 0 or eq(u8, inc.http_version, "1.1")) {
                    break :sw_blk str("1.1");
                }
                if (eq(u8, inc.http_version, "1.0")) {
                    break :sw_blk str("1.0");
                }
                break :sw_blk RtHelpers.makeStr(inc.http_version);
            },
            .httpVersionMajor => num(1),
            .httpVersionMinor => num(if (eq(u8, inc.http_version, "1.0")) 0 else 1),
            .headers => inc.ensureHeaders().read(),
            .rawHeaders => NodeHttpClient.buildIncomingHeaders(
                true,
                inc.raw_headers.items,
                inc.headers_obj,
            ),
            .headersDistinct => NodeHttpClient.buildIncomingHeaders(
                false,
                inc.raw_headers.items,
                inc.headers_obj,
            ),
            .statusCode => sw_blk: {
                if (inc.status_code) |c| {
                    break :sw_blk num(@floatFromInt(c));
                }
                break :sw_blk .nil;
            },
            .statusMessage => sw_blk: {
                if (inc.status_message) |sm| {
                    break :sw_blk RtHelpers.makeStr(sm);
                }
                break :sw_blk .nil;
            },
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

    pub fn dispatchEventList(
        comptime name: []const u8,
        comptime is_res: bool,
        base: V,
        lists: *[5]NetEventList,
        args: []const V,
    ) V {
        const is_add =
            comptime eq(u8, name, "on") or
            eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(
                u8,
                name,
                "prependOnceListener",
            );
        if (comptime is_add or eq(u8, name, "off") or eq(u8, name, "removeListener")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (!ev.isStr() or !cb.isCall()) {
                return Flow.throwError("TypeError", "Event listener requires event name and callback");
            }
            if (eventIdx(
                if (is_res) .http_server_res else .http_incoming,
                ev.asStr().bytes,
            )) |idx|
                if (comptime is_add) {
                    const once_f = comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener");
                    const prep_f = comptime eq(u8, name, "prependListener") or eq(
                        u8,
                        name,
                        "prependOnceListener",
                    );
                    if (comptime is_res) {
                        const rs = base.asCol().data.http_server_res.?;
                        if (!rs.writable_finished or (idx != 0 and idx != 1)) {
                            lists[idx].addEntry(cb, once_f, prep_f);
                        }
                    } else {
                        const inc = base.asCol().data.http_incoming.?;
                        if (!inc.delivered and !inc.destroyed) {
                            lists[idx].addEntry(cb, once_f, prep_f);
                            if (idx == 0) {
                                inc.paused = false;
                                inc.resumed = true;
                            }
                            if (idx == 0 and inc.in_dispatch and inc.body.len > 0 and !inc.body_emitted) {
                                NodeHttpAgent.emitIncomingBody(inc, base);
                            } else if (idx == 1 and inc.in_dispatch and inc.body_emitted and !inc.paused) {
                                NodeHttpAgent.emitIncomingEnd(inc, base);
                            } else if ((idx == 0 or idx == 1) and !inc.in_dispatch and !inc.paused) {
                                scheduleIncomingFlush(inc, base);
                            }
                        }
                    }
                } else lists[idx].remove(cb);
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0].isUndef())
                NetEventList.clearAll(lists)
            else if (args[0].isStr())
                if (eventIdx(
                    if (is_res) .http_server_res else .http_incoming,
                    args[0].asStr().bytes,
                )) |idx|
                    lists[idx].clear();
            return base.read();
        }
        if (comptime eq(u8, name, "listeners"))
            return if (Builtins.arg(args, 0).isStr())
                (if (eventIdx(
                    if (is_res) .http_server_res else .http_incoming,
                    args[0].asStr().bytes,
                )) |idx|
                    lists[idx].toArray()
                else
                    Collection.make(true, &.{}))
            else
                Collection.make(true, &.{});
        if (comptime eq(u8, name, "listenerCount")) {
            if (Builtins.arg(args, 0).isStr()) {
                return (if (eventIdx(
                    if (is_res) .http_server_res else .http_incoming,
                    args[0].asStr().bytes,
                )) |idx|
                    Builtins.size(lists[idx].count(if (args.len > 1 and args[1].isCall())
                        args[1]
                    else
                        null))
                else
                    num(0));
            } else {
                return num(0);
            }
        }
        if (comptime eq(u8, name, "emit")) {
            if (!Builtins.arg(args, 0).isStr()) return boolean(false);
            const rest = if (args.len > 1) args[1..] else &.{};
            if (comptime is_res) {
                return boolean(emitResEvent(base.asCol(), args[0].asStr().bytes, rest));
            }
            const idx = eventIdx(.http_incoming, args[0].asStr().bytes) orelse return boolean(false);
            const ran = if (lists[idx].items.items.len > 0) emitListWithReceiver(
                &lists[idx],
                base,
                rest,
            ) else false;
            if (!ran and idx == 3)
                pending = if (rest.len > 0 and !rest[0].isUndef())
                    rest[0].read()
                else
                    Flow.makeNamedError(
                        "Error",
                        str("Unhandled error"),
                    );
            return boolean(ran);
        }
        fail(if (is_res)
            "unsupported http.ServerResponse method"
        else
            "unsupported http.IncomingMessage method");
    }

    pub fn incomingMethod(comptime name: []const u8, base: V, args: []const V) V {
        const inc = base.asCol().data.http_incoming.?;
        if (comptime eq(u8, name, "unpipe")) return base.read();
        if (comptime eq(u8, name, "pause") or eq(u8, name, "resume")) {
            inc.paused = comptime eq(u8, name, "pause");
            if (comptime eq(u8, name, "resume")) {
                inc.resumed = true;
                if (!inc.delivered and !inc.destroyed and !inc.in_dispatch) {
                    scheduleIncomingFlush(inc, base);
                }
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
            inc.encoding = BufferBuiltin.parseEncoding(Builtins.arg(args, 0)) orelse return Flow.throwError(
                "TypeError",
                "Unknown encoding",
            );
            return base.read();
        }
        if (comptime eq(u8, name, "pipe")) {
            const dest = Builtins.arg(args, 0);
            if (comptime feat.streams)
                if (dest.isCol() and dest.asCol().kind == .node_stream and
                    !inc.delivered and !inc.destroyed)
                {
                    inc.delivered = true;
                    if (inc.body.len > 0) {
                        const chunk = BufferBuiltin.makeFromRaw(
                            allocator.dupe(u8, inc.body) catch @panic("out of memory"),
                            true,
                        );
                        defer chunk.drop();
                        _ = NodeStreamOps.writeChunk(dest.asCol(), chunk, .undef, null);
                    }
                    if (pending == null) NodeStreamOps.endOp(dest.asCol(), &.{}).drop();
                };
            return dest.read();
        }
        return dispatchEventList(name, false, base, &inc.listeners, args);
    }

    pub fn resGetProperty(res: *const HttpServerRes, name: []const u8) V {
        return switch (res_keys.get(name) orelse return .undef) {
            .statusCode => num(@floatFromInt(res.status_code)),
            .statusMessage => blk: {
                const sm = if (res.status_message.len > 0)
                    res.status_message
                else if (res.finished_ex) |ex| ex.status_message else &.{};
                break :blk if (sm.len > 0)
                    RtHelpers.makeStr(sm)
                else
                    str(NodeHttpServer.statusPhrase(res.status_code));
            },
            .headersSent => boolean(res.headers_sent),
            .writableEnded => boolean(res.writable_ended),
            .writableFinished => boolean(res.writable_finished),
            .writable => boolean(!res.writable_ended and !res.destroyed),
            .destroyed => boolean(res.destroyed),
            .socket => getSharedSocket(),
            inline else => |tag| typedMethodFn(.http_server_res, @tagName(tag), switch (tag) {
                .getHeaders, .getHeaderNames, .flushHeaders, .destroy => 0,
                .getHeader,
                .hasHeader,
                .removeHeader,
                .removeAllListeners,
                .emit,
                .listeners,
                .listenerCount,
                => 1,
                .write, .end, .writeHead => 3,
                else => 2,
            }),
        };
    }

    pub fn resHeaders(res: *const HttpServerRes) []const HttpHeaderPair {
        if (res.finished_ex) |ex| {
            return ex.res_headers.items;
        }
        return res.headers.items;
    }

    pub fn resHeaderNames(res: *const HttpServerRes) V {
        const arr = Collection.make(true, &.{});
        for (resHeaders(res)) |h| {
            var sb: [128]u8 = undefined;
            var hb: ?[]u8 = null;
            defer if (hb) |b| allocator.free(b);
            const lk = NodeHttpClient.lowerHeaderKey(h.name, &sb, &hb);
            for (arr.asCol().items) |it| {
                if (eq(u8, it.asStr().bytes, lk.low)) break;
            } else arr.asCol().pushItem(NodeHttpClient.takeLowerKeyV(lk, &hb));
        }
        return arr;
    }

    pub fn incomingSetProperty(inc: *HttpIncoming, name: []const u8, value: V) bool {
        if (eq(u8, name, "url")) {
            if (inc.url_owned) RtHelpers.freeConstBytes(inc.sliceAlloc(), inc.url);
            if (value.isStr()) {
                inc.url_v.replace(value.read());
                inc.url = inc.url_v.asStr().bytes;
                inc.url_owned = false;
            } else {
                inc.url = RtHelpers.toWebStringAlloc(inc.sliceAlloc(), value);
                inc.url_owned = true;
                inc.url_v.replace(.undef);
            }
            return true;
        }
        if (eq(u8, name, "method")) {
            const sa = inc.sliceAlloc();
            if (inc.method_owned) RtHelpers.freeConstBytes(sa, inc.method);
            const sm = if (value.isStr())
                NodeHttpServer.internStaticMethod(value.asStr().bytes)
            else
                null;
            inc.method = sm orelse RtHelpers.toWebStringAlloc(sa, value);
            inc.method_owned = sm == null;
            return true;
        }
        return false;
    }

    pub fn resSetProperty(res: *HttpServerRes, name: []const u8, value: V) bool {
        return res.setProp(name, value);
    }

    pub fn endResponse(res_col: *Collection, chunk: V, enc_arg: V, cb: ?V) void {
        const res = res_col.data.http_server_res.?;
        if (res.writable_ended) {
            if (cb) |f| RtHelpers.scheduleCallback(f, null);
            return;
        }
        if (!res.endBody(chunk, enc_arg)) return;
        const has_fin = res.listeners[0].items.items.len > 0;
        const has_cls = res.listeners[1].items.items.len > 0;
        const base: V = V.makeCol(res_col);

        if (has_fin) _ = emitListWithReceiver(&res.listeners[0], base, &.{});

        if (cb) |f| RtHelpers.scheduleCallback(f, null);

        if (has_cls and pending == null) {
            _ = emitListWithReceiver(&res.listeners[1], base, &.{});
        }
        if (has_fin or has_cls) NetEventList.clearAll(&res.listeners);
    }

    pub fn resMethod(comptime name: []const u8, base: V, args: []const V) V {
        const res = base.asCol().data.http_server_res.?;

        const U = NodeHttpClient;

        if (comptime eq(u8, name, "getHeader")) {
            return U.getHeaderFromList(resHeaders(res), Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "getHeaders")) return U.buildHeadersObj(resHeaders(res));

        if (comptime eq(u8, name, "getHeaderNames")) return resHeaderNames(res);

        if (comptime eq(u8, name, "hasHeader")) {
            return boolean(Builtins.arg(args, 0).isStr() and U.hasHeaderName(
                resHeaders(res),
                args[0].asStr().bytes,
            ));
        }

        if (comptime eq(u8, name, "flushHeaders")) {
            res.headers_sent = true;

            if (res.direct_conn) |conn| {
                if (!res.wire_head_flushed) {
                    res.writeDirectChunk(conn, &.{}, false);
                }
            }
            return .undef;
        }

        if (comptime eq(u8, name, "setHeader") or eq(u8, name, "removeHeader") or eq(u8, name, "writeHead")) {
            if (res.headers_sent) {
                return RtHelpers.throwCodeError(
                    "Error",
                    "ERR_HTTP_HEADERS_SENT",
                    "Cannot modify headers after they are sent to the client",
                );
            }
            if (comptime eq(u8, name, "removeHeader")) {
                if (Builtins.arg(args, 0).isStr()) {
                    U.removeHeaderInList(HttpServerRes.work_alloc, &res.headers, args[0].asStr().bytes);
                }
                return .undef;
            }
            if (comptime eq(u8, name, "setHeader")) {
                if (!Builtins.arg(args, 0).isStr()) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_HTTP_TOKEN",
                        "Header name must be a string",
                    );
                } else {
                    if (res.setResHeader(args[0].asStr().bytes, Builtins.arg(args, 1))) {
                        return base.read();
                    } else {
                        return .undef;
                    }
                }
            }
            const n = NumberBuiltin.toNumber(Builtins.arg(args, 0));

            if (!std.math.isFinite(n) or n < 100 or n > 999) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_HTTP_INVALID_STATUS_CODE",
                    "Invalid status code",
                );
            }
            res.status_code = @intFromFloat(@trunc(n));

            var hdr_arg = Builtins.arg(args, 1);

            if (hdr_arg.isStr()) {
                RtHelpers.freeBytes(HttpServerRes.work_alloc, res.status_message);
                res.status_message = RtHelpers.dupeBytes(HttpServerRes.work_alloc, hdr_arg.asStr().bytes);
                hdr_arg = Builtins.arg(args, 2);
            }
            if (hdr_arg.isCol() and hdr_arg.asCol().kind == .object and
                !res.applyResHeaderObject(hdr_arg.asCol()))
            {
                return .undef;
            }
            res.headers_sent = true;

            return base.read();
        }

        if (comptime eq(u8, name, "write")) {
            if (res.writable_ended) {
                return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            }
            const w = RtHelpers.parseWriteArgs(args, false);

            if (res.destroyed or !res.writeChunk(w.chunk, w.enc)) return .undef;

            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);

            return boolean(true);
        }

        if (comptime eq(u8, name, "end")) {
            const w = RtHelpers.parseWriteArgs(args, true);
            endResponse(base.asCol(), w.chunk, w.enc, w.cb);

            if (pending != null) {
                return .undef;
            }
            return base.read();
        }
        if (comptime eq(u8, name, "destroy")) {
            if (res.destroyed) return base.read();
            res.destroyed = true;
            res.closeHandles();

            if (res.listeners[1].items.items.len > 0) {
                _ = emitListWithReceiver(&res.listeners[1], base, &.{});
            }
            NetEventList.clearAll(&res.listeners);

            return base.read();
        }

        return dispatchEventList(name, true, base, &res.listeners, args);
    }
};
