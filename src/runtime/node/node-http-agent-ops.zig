// Native node:http Agent construction, socket helpers, and incoming flush.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const HttpIncoming = _zls.HttpIncoming;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttpAgentOps = struct {
    const eq = std.mem.eql;
    const emitListWithReceiver = NetEventList.emitWithReceiver;

    fn statusCodes() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (@typeInfo(std.http.Status).@"enum".fields) |f| {
            const c: u16 = @intCast(f.value);
            pack.add(str(comptime &.{
                @intCast('0' + (c / 100)),
                @intCast('0' + ((c / 10) % 10)),
                @intCast('0' + (c % 10)),
            }));
            pack.add(str(NodeHttpServer.statusPhrase(c)));
        }
        return Collection.make(false, pack.values.items);
    }

    fn methodsList() V {
        const names =
            [_][]const u8{
                "ACL",    "BIND",    "CHECKOUT",    "CONNECT", "COPY",       "DELETE",     "GET",   "HEAD",
                "LINK",   "LOCK",    "M-SEARCH",    "MERGE",   "MKACTIVITY", "MKCALENDAR", "MKCOL", "MOVE",
                "NOTIFY", "OPTIONS", "PATCH",       "POST",    "PROPFIND",   "PROPPATCH",  "PURGE", "PUT",
                "QUERY",  "REBIND",  "REPORT",      "SEARCH",  "SOURCE",     "SUBSCRIBE",  "TRACE", "UNBIND",
                "UNLINK", "UNLOCK",  "UNSUBSCRIBE",
            };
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
        const chunk: V = if_blk_2: {
            if (self.encoding) |enc| {
                break :if_blk_2 BufferBuiltin.decodeBytes(self.body, enc);
            }
            break :if_blk_2 BufferBuiltin.makeFromRaw(
                allocator.dupe(u8, self.body) catch @panic("out of memory"),
                true,
            );
        };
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
            const chunk: V = if_blk_3: {
                if (self.encoding) |enc| {
                    break :if_blk_3 BufferBuiltin.decodeBytes(self.body, enc);
                }
                break :if_blk_3 BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, self.body) catch @panic("out of memory"),
                    true,
                );
            };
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
        if (chunk.isCol() and (chunk.asCol().kind == .typed_array or chunk.asCol().kind == .data_view))
            if (BinaryViews.extractBytes(chunk)) |bytes| {
                body.appendSlice(alloc, bytes) catch @panic("out of memory");
                return true;
            };
        return RtHelpers.appendChunkAlloc(alloc, body, chunk, enc_arg);
    }

    fn emitResEvent(res_col: *Collection, ev_name: []const u8, borrowed_args: []const V) bool {
        const idx = NodeHttpAgent.eventIdx(.http_server_res, ev_name) orelse return false;
        const ran = emitListWithReceiver(
            &res_col.data.http_server_res.?.listeners[idx],
            V.makeCol(res_col),
            borrowed_args,
        );
        if (!ran and idx == 4)
            pending = if (borrowed_args.len > 0 and
                !borrowed_args[0].isUndef()) borrowed_args[0].read() else Flow.makeNamedError(
                "Error",
                str("Unhandled error"),
            );
        return ran;
    }

    fn typedMethodFn(comptime kind: Collection.Kind, comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (!frame.receiver.isCol() or frame.receiver.asCol().kind != kind) {
                    return Flow.throwError("TypeError", "Illegal invocation");
                }
                if (kind == .http_server_res) {
                    return NodeHttpAgent.resMethod(name, frame.receiver, frame.args);
                }
                if (kind == .http_client_req) {
                    return NodeHttpClient.reqMethod(name, frame.receiver, frame.args);
                }
                return NodeHttpAgent.incomingMethod(name, frame.receiver, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = arity, .named = 0, .env = null });
    }
};
