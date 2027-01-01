// Native node:stream/consumers, node:diagnostics_channel, and node:async_hooks (AsyncLocalStorage).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AlsHooksMod = _zls.AlsHooksMod;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeEvents = _zls.NodeEvents;
const NodeStream = _zls.NodeStream;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeStreamConsumers = struct {
    const ConsumerKind = enum { text, json, buffer, array_buffer, blob, bytes };

    fn appendArr(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }

    fn pushChunkBytes(chunks_col: *Collection, chunk: V) bool {
        const raw: []const u8 = if (chunk.isStr())
            chunk.asStr().bytes
        else
            BinaryViews.extractBytes(chunk) orelse return false;
        if (raw.len == 0) return true;
        const copy = allocator.dupe(u8, raw) catch @panic("out of memory");
        appendArr(chunks_col, BufferBuiltin.makeFromRaw(copy, true));
        return true;
    }

    fn joinChunks(chunks_col: *Collection) []u8 {
        var total: usize = 0;
        for (chunks_col.items) |it| total += it.asCol().data.bytes.?.len;
        if (total == 0) return &.{};
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (chunks_col.items) |it| {
            const sl = it.asCol().data.bytes.?.slice();
            @memcpy(out[pos..][0..sl.len], sl);
            pos += sl.len;
        }
        return out;
    }

    fn finalizeBytes(p: *Collection, bytes: []const u8, comptime kind: ConsumerKind) void {
        switch (kind) {
            .text => PromiseBuiltin.resolvePromise(p, BufferBuiltin.decodeBytes(bytes, .utf8)),
            .buffer => {
                const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
                PromiseBuiltin.resolvePromise(p, BufferBuiltin.makeFromRaw(copy, true));
            },
            .bytes => {
                const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
                PromiseBuiltin.resolvePromise(p, BufferBuiltin.makeFromRaw(copy, false));
            },
            .array_buffer => {
                const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
                const ab = ArrayBufferObj.wrap(ByteStorage.adopt(copy));
                PromiseBuiltin.resolvePromise(p, Collection.makeArrayBuffer(ab));
            },
            .blob => {
                const b = allocator.create(BlobObj) catch @panic("out of memory");
                b.* = .{
                    .data = BlobObj.dupeBytes(bytes),
                    .mime = &.{},
                    .is_file = false,
                    .name = &.{},
                    .last_modified = 0,
                };
                PromiseBuiltin.resolvePromise(p, Collection.makeBlob(b));
            },
            .json => {
                const parsed = JsonBuiltin.parse(&.{BufferBuiltin.decodeBytes(bytes, .utf8)});
                if (pending != null) {
                    parsed.drop();
                    PromiseBuiltin.rejectPromise(p, Flow.caught());
                    return;
                }
                PromiseBuiltin.resolvePromise(p, parsed);
            },
        }
    }

    fn rejectInvalidType(p: *Collection, msg: []const u8) void {
        PromiseBuiltin.rejectPromise(p, NodeStream.makeCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg));
    }

    fn NodeCallbacks(comptime kind: ConsumerKind) type {
        return struct {
            fn settle(st: *Collection, err_opt: ?V) void {
                if (st.items[0].asBool()) {
                    if (err_opt) |e| e.drop();
                    return;
                }
                st.items[0] = boolean(true);
                const p_v = st.items[1];
                const chunks_v = st.items[2];
                st.items[1] = .undef;
                st.items[2] = .undef;
                defer p_v.drop();
                defer chunks_v.drop();
                if (err_opt) |e| return PromiseBuiltin.rejectPromise(p_v.asCol(), e);
                const joined = joinChunks(chunks_v.asCol());
                defer if (joined.len > 0) allocator.free(joined);
                finalizeBytes(p_v.asCol(), joined, kind);
            }

            fn onData(frame: Frame) V {
                defer frame.releaseExtra(1);
                const chunk = Builtins.arg(frame.args, 0);
                defer chunk.drop();
                const st = frame.env[0].asCol();
                if (!st.items[0].asBool() and !pushChunkBytes(st.items[2].asCol(), chunk)) {
                    const err = NodeStream.makeCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "Stream chunk must be a string or binary view",
                    );
                    settle(st, err);
                }
                return .undef;
            }

            fn onEnd(frame: Frame) V {
                defer Builtins.release(frame.args);
                settle(frame.env[0].asCol(), null);
                return .undef;
            }

            fn onErr(frame: Frame) V {
                defer frame.releaseExtra(1);
                settle(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
                return .undef;
            }
        };
    }

    fn consumeNode(stream_col: *Collection, p: *Collection, comptime kind: ConsumerKind) void {
        const s = stream_col.data.node_stream.?;
        if (!s.isReadable()) {
            return rejectInvalidType(p, "The \"stream\" argument must be a readable stream");
        }
        if (!s.errored.isUndef()) return PromiseBuiltin.rejectPromise(p, s.errored.read());
        if (s.readable_ended or s.destroyed) return finalizeBytes(p, &.{}, kind);
        const Cbs = NodeCallbacks(kind);
        const st = Collection.make(true, &.{ boolean(false), p.read(), Collection.make(true, &.{}) });

        defer st.drop();
        const on_data = Callable.make(Cbs.onData, 1, 0, &.{st.read()});
        const on_end = Callable.make(Cbs.onEnd, 0, 0, &.{st.read()});
        const on_err = Callable.make(Cbs.onErr, 1, 0, &.{st.read()});
        const on_close = Callable.make(Cbs.onEnd, 0, 0, &.{st.read()});
        defer {
            on_data.drop();
            on_end.drop();
            on_err.drop();
            on_close.drop();
        }
        s.addListener("end", on_end, true);
        s.addListener("error", on_err, true);
        s.addListener("close", on_close, true);
        s.addListener("data", on_data, false);
        s.flowing = true;
        s.paused = false;
        NodeStream.scheduleDrain(stream_col);
    }

    fn WebCallbacks(comptime kind: ConsumerKind) type {
        return struct {
            fn finish(st: *Collection, err_opt: ?V) void {
                if (st.items[1].isUndef()) {
                    if (err_opt) |e| e.drop();
                    return;
                }
                if (st.items[0].isCol()) {
                    _ = WebStreamOps.releaseLock(st.items[0].asCol().data.web_stream.?);
                }
                const p_v = st.items[1];
                const chunks_v = st.items[2];
                st.items[0].replace(.undef);
                st.items[1] = .undef;
                st.items[2] = .undef;
                defer p_v.drop();
                defer chunks_v.drop();
                if (err_opt) |e| return PromiseBuiltin.rejectPromise(p_v.asCol(), e);
                const joined = joinChunks(chunks_v.asCol());
                defer if (joined.len > 0) allocator.free(joined);
                finalizeBytes(p_v.asCol(), joined, kind);
            }

            fn step(st: *Collection) void {
                const read_p = WebStreamOps.readerRead(st.items[0].asCol());
                defer read_p.drop();
                WebStreams.attach2(read_p.asCol(), onReadOk, onReadErr, &.{V.makeCol(st)});
            }

            fn onReadOk(frame: Frame) V {
                defer frame.releaseExtra(1);
                const res = Builtins.arg(frame.args, 0);
                defer res.drop();
                const st = frame.env[0].asCol();
                if (st.items[1].isUndef()) return .undef;
                if (res.asCol().lookup("done").?.*.truthy()) {
                    finish(st, null);
                    return .undef;
                }
                if (!pushChunkBytes(st.items[2].asCol(), res.asCol().lookup("value").?.*)) {
                    const err = NodeStream.makeCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "Stream chunk must be a string or binary view",
                    );
                    finish(st, err);
                    return .undef;
                }
                step(st);
                return .undef;
            }

            fn onReadErr(frame: Frame) V {
                defer frame.releaseExtra(1);
                finish(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
                return .undef;
            }
        };
    }

    fn consumeWeb(stream_col: *Collection, p: *Collection, comptime kind: ConsumerKind) void {
        if (stream_col.data.web_stream.?.kind != .readable) {
            return rejectInvalidType(p, "The \"stream\" argument must be a ReadableStream");
        }
        const reader_v = WebStreamOps.acquireLock(stream_col, false);
        if (pending != null) {
            reader_v.drop();
            return PromiseBuiltin.rejectPromise(p, Flow.caught());
        }
        const st = Collection.make(true, &.{ reader_v, p.read(), Collection.make(true, &.{}) });
        defer st.drop();
        WebCallbacks(kind).step(st.asCol());
    }

    fn consume(args: []const V, comptime kind: ConsumerKind) V {
        if (!use_arc) fail("node:stream/consumers requires ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        const target = Builtins.arg(args, 0);
        if (target.isCol() and target.asCol().kind == .node_stream) {
            consumeNode(target.asCol(), p.asCol(), kind);
        } else if (target.isCol() and target.asCol().kind == .web_stream) {
            consumeWeb(target.asCol(), p.asCol(), kind);
        } else rejectInvalidType(p.asCol(), "The \"stream\" argument must be a Readable or ReadableStream");
        return p;
    }
};

pub const DiagChannelObj = struct {
    name: []u8,
    subscribers: std.ArrayList(V) = .empty,

    fn create(name: []const u8) *DiagChannelObj {
        const ch = allocator.create(DiagChannelObj) catch @panic("out of memory");
        ch.* = .{ .name = RtHelpers.dupeBytes(allocator, name) };
        return ch;
    }

    fn clearSubscribers(self: *DiagChannelObj) void {
        var saved = self.subscribers;
        self.subscribers = .empty;
        RtHelpers.dropList(&saved);
    }

    fn deinit(self: *DiagChannelObj) void {
        self.clearSubscribers();
        RtHelpers.freeBytes(allocator, self.name);
        allocator.destroy(self);
    }

    fn reaches(self: *const DiagChannelObj, target: *Collection) bool {
        for (self.subscribers.items) |v| {
            if (v.storage()) |n| {
                if (n.reaches(target)) return true;
            }
        }
        return false;
    }
};

pub const DiagChannelRuntime = struct {
    var channels: std.ArrayList(*Collection) = .empty;

    fn find(name: []const u8) ?*Collection {
        for (channels.items) |col| if (std.mem.eql(u8, col.data.diag_channel.?.name, name)) return col;
        return null;
    }

    fn getOrCreate(name: []const u8) *Collection {
        if (find(name)) |existing| return existing;
        const v = Collection.makeDiagChannel(DiagChannelObj.create(name));
        channels.append(allocator, v.asCol()) catch @panic("out of memory");
        return v.asCol();
    }

    fn cleanup() void {
        var saved = channels;
        channels = .empty;
        for (saved.items) |col| {
            col.data.diag_channel.?.clearSubscribers();
            col.drop();
        }
        saved.deinit(allocator);
    }
};

pub const NodeDiagChannel = struct {
    const eq = std.mem.eql;

    fn requireName(v: V) ?[]const u8 {
        if (!v.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"channel\" argument must be of type string",
            );
            return null;
        }
        return v.asStr().bytes;
    }

    fn requireSub(v: V) bool {
        if (v.isCall()) return true;
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"subscription\" argument must be of type function",
        );
        return false;
    }

    fn addSubscriber(col: *Collection, on_msg: V) V {
        if (!requireSub(on_msg)) return .undef;
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (on_msg.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(col)) fail("cyclic reference");
            }
        }
        col.data.diag_channel.?.subscribers.append(allocator, on_msg.read()) catch @panic("out of memory");
        return .undef;
    }

    fn removeSubscriber(col: *Collection, on_msg: V) V {
        const subs = &col.data.diag_channel.?.subscribers;
        for (subs.items, 0..) |item, i| if (V.same(item, on_msg)) {
            subs.orderedRemove(i).drop();
            return boolean(true);
        };
        return boolean(false);
    }

    fn channel(args: []const V) V {
        if (!use_arc) fail("node:diagnostics_channel requires ARC");
        defer Builtins.release(args);
        const name = requireName(Builtins.arg(args, 0)) orelse return .undef;
        return DiagChannelRuntime.getOrCreate(name).read();
    }

    fn hasSubscribers(args: []const V) V {
        if (!use_arc) fail("node:diagnostics_channel requires ARC");
        defer Builtins.release(args);
        const name_v = Builtins.arg(args, 0);
        if (!name_v.isStr()) return boolean(false);
        const col = DiagChannelRuntime.find(name_v.asStr().bytes) orelse return boolean(false);
        return boolean(col.data.diag_channel.?.subscribers.items.len > 0);
    }

    fn subscribe(args: []const V) V {
        if (!use_arc) fail("node:diagnostics_channel requires ARC");
        defer Builtins.release(args);
        const name = requireName(Builtins.arg(args, 0)) orelse return .undef;
        const on_msg = Builtins.arg(args, 1);
        if (!requireSub(on_msg)) return .undef;
        return addSubscriber(DiagChannelRuntime.getOrCreate(name), on_msg);
    }

    fn unsubscribe(args: []const V) V {
        if (!use_arc) fail("node:diagnostics_channel requires ARC");
        defer Builtins.release(args);
        const name = requireName(Builtins.arg(args, 0)) orelse return .undef;
        const on_msg = Builtins.arg(args, 1);
        if (!requireSub(on_msg)) return .undef;
        const col = DiagChannelRuntime.find(name) orelse return boolean(false);
        return removeSubscriber(col, on_msg);
    }

    fn getProperty(ch: *const DiagChannelObj, name: []const u8) V {
        if (eq(u8, name, "name")) return RtHelpers.makeStr(ch.name);
        if (eq(u8, name, "hasSubscribers")) return boolean(ch.subscribers.items.len > 0);
        if (eq(u8, name, "subscribe") or eq(u8, name, "unsubscribe") or eq(u8, name, "publish")) {
            fail("Channel methods require direct calls");
        }
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "subscribe")) {
            return addSubscriber(base.asCol(), Builtins.arg(args, 0));
        }
        if (comptime eq(u8, name, "unsubscribe")) {
            const on_msg = Builtins.arg(args, 0);
            if (!requireSub(on_msg)) return .undef;
            return removeSubscriber(base.asCol(), on_msg);
        }
        if (comptime eq(u8, name, "publish")) {
            const ch = base.asCol().data.diag_channel.?;
            if (ch.subscribers.items.len == 0) return .undef;
            var snap: std.ArrayList(V) = .empty;
            defer RtHelpers.dropList(&snap);
            for (ch.subscribers.items) |sub| snap.append(allocator, sub.read()) catch @panic("out of memory");
            const msg = Builtins.arg(args, 0);
            const name_v = RtHelpers.makeStr(ch.name);
            defer name_v.drop();
            for (snap.items) |cb| {
                if (pending != null) break;
                NodeEvents.callBorrowed(cb.asCall(), &.{ msg, name_v }).drop();
            }
            return .undef;
        }
        fail("unsupported Channel method");
    }
};

pub const AsyncCtxSnapshot = AlsHooksMod.AsyncCtxSnapshotImpl;
pub const AsyncLocalRuntime = AlsHooksMod.AsyncLocalRuntimeImpl;
pub const AsyncLocalObj = AlsHooksMod.AsyncLocalObjImpl;
pub const NodeAsyncHooks = AlsHooksMod.NodeAsyncHooksImpl;
