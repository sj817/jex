// Native node:stream/consumers, node:diagnostics_channel, and node:async_hooks (AsyncLocalStorage).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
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
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamConsumers = struct {
    const ConsumerKind = enum { text, json, buffer, array_buffer, blob, bytes };

    fn appendArr(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }
    fn pushChunkBytes(chunks_col: *Collection, chunk: V) bool {
        const raw: []const u8 = if (chunk == .str) chunk.str.bytes else BinaryViews.extractBytes(chunk) orelse return false;
        if (raw.len == 0) return true;
        appendArr(chunks_col, BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true));
        return true;
    }
    fn joinChunks(chunks_col: *Collection) []u8 {
        var total: usize = 0;
        for (chunks_col.items) |it| total += it.collection.data.bytes.?.len;
        if (total == 0) return &.{};
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (chunks_col.items) |it| {
            const sl = it.collection.data.bytes.?.slice();
            @memcpy(out[pos..][0..sl.len], sl);
            pos += sl.len;
        }
        return out;
    }
    fn finalizeBytes(p: *Collection, bytes: []const u8, comptime kind: ConsumerKind) void {
        switch (kind) {
            .text => PromiseBuiltin.resolvePromise(p, BufferBuiltin.decodeBytes(bytes, .utf8)),
            .buffer => PromiseBuiltin.resolvePromise(p, BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), true)),
            .bytes => PromiseBuiltin.resolvePromise(p, BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), false)),
            .array_buffer => PromiseBuiltin.resolvePromise(p, Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(allocator.dupe(u8, bytes) catch @panic("out of memory"))))),
            .blob => {
                const b = allocator.create(BlobObj) catch @panic("out of memory");
                b.* = .{ .data = BlobObj.dupeBytes(bytes), .mime = &.{}, .is_file = false, .name = &.{}, .last_modified = 0 };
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
                if (st.items[0].boolean) {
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
                if (err_opt) |e| return PromiseBuiltin.rejectPromise(p_v.collection, e);
                const joined = joinChunks(chunks_v.collection);
                defer if (joined.len > 0) allocator.free(joined);
                finalizeBytes(p_v.collection, joined, kind);
            }
            fn onData(frame: Frame) V {
                defer frame.releaseExtra(1);
                const chunk = Builtins.arg(frame.args, 0);
                defer chunk.drop();
                const st = frame.env[0].collection;
                if (!st.items[0].boolean and !pushChunkBytes(st.items[2].collection, chunk)) {
                    settle(st, NodeStream.makeCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "Stream chunk must be a string or binary view"));
                }
                return .undef;
            }
            fn onEnd(frame: Frame) V {
                defer Builtins.release(frame.args);
                settle(frame.env[0].collection, null);
                return .undef;
            }
            fn onErr(frame: Frame) V {
                defer frame.releaseExtra(1);
                settle(frame.env[0].collection, Builtins.arg(frame.args, 0));
                return .undef;
            }
        };
    }

    fn consumeNode(stream_col: *Collection, p: *Collection, comptime kind: ConsumerKind) void {
        const s = stream_col.data.node_stream.?;
        if (!s.isReadable()) return rejectInvalidType(p, "The \"stream\" argument must be a readable stream");
        if (s.errored != .undef) return PromiseBuiltin.rejectPromise(p, s.errored.read());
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
                if (st.items[1] == .undef) {
                    if (err_opt) |e| e.drop();
                    return;
                }
                if (st.items[0] == .collection) _ = WebStreamOps.releaseLock(st.items[0].collection.data.web_stream.?);
                const p_v = st.items[1];
                const chunks_v = st.items[2];
                st.items[0].replace(.undef);
                st.items[1] = .undef;
                st.items[2] = .undef;
                defer p_v.drop();
                defer chunks_v.drop();
                if (err_opt) |e| return PromiseBuiltin.rejectPromise(p_v.collection, e);
                const joined = joinChunks(chunks_v.collection);
                defer if (joined.len > 0) allocator.free(joined);
                finalizeBytes(p_v.collection, joined, kind);
            }
            fn step(st: *Collection) void {
                const read_p = WebStreamOps.readerRead(st.items[0].collection);
                defer read_p.drop();
                WebStreams.attach2(read_p.collection, onReadOk, onReadErr, &.{.{ .collection = st }});
            }
            fn onReadOk(frame: Frame) V {
                defer frame.releaseExtra(1);
                const res = Builtins.arg(frame.args, 0);
                defer res.drop();
                const st = frame.env[0].collection;
                if (st.items[1] == .undef) return .undef;
                if (res.collection.lookup("done").?.*.truthy()) {
                    finish(st, null);
                    return .undef;
                }
                if (!pushChunkBytes(st.items[2].collection, res.collection.lookup("value").?.*)) {
                    finish(st, NodeStream.makeCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "Stream chunk must be a string or binary view"));
                    return .undef;
                }
                step(st);
                return .undef;
            }
            fn onReadErr(frame: Frame) V {
                defer frame.releaseExtra(1);
                finish(frame.env[0].collection, Builtins.arg(frame.args, 0));
                return .undef;
            }
        };
    }

    fn consumeWeb(stream_col: *Collection, p: *Collection, comptime kind: ConsumerKind) void {
        if (stream_col.data.web_stream.?.kind != .readable) return rejectInvalidType(p, "The \"stream\" argument must be a ReadableStream");
        const reader_v = WebStreamOps.acquireLock(stream_col, false);
        if (pending != null) {
            reader_v.drop();
            return PromiseBuiltin.rejectPromise(p, Flow.caught());
        }
        const st = Collection.make(true, &.{ reader_v, p.read(), Collection.make(true, &.{}) });
        defer st.drop();
        WebCallbacks(kind).step(st.collection);
    }
    fn consume(args: []const V, comptime kind: ConsumerKind) V {
        if (!use_arc) fail("node:stream/consumers requires ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        const target = Builtins.arg(args, 0);
        if (target == .collection and target.collection.kind == .node_stream) {
            consumeNode(target.collection, p.collection, kind);
        } else if (target == .collection and target.collection.kind == .web_stream) {
            consumeWeb(target.collection, p.collection, kind);
        } else rejectInvalidType(p.collection, "The \"stream\" argument must be a Readable or ReadableStream");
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
        for (self.subscribers.items) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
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
        channels.append(allocator, v.collection) catch @panic("out of memory");
        return v.collection;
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
        if (v != .str) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"channel\" argument must be of type string");
            return null;
        }
        return v.str.bytes;
    }
    fn requireSub(v: V) bool {
        if (v == .callable) return true;
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"subscription\" argument must be of type function");
        return false;
    }
    fn addSubscriber(col: *Collection, on_msg: V) V {
        if (!requireSub(on_msg)) return .undef;
        if (on_msg.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(col)) fail("cyclic reference");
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
        if (name_v != .str) return boolean(false);
        const col = DiagChannelRuntime.find(name_v.str.bytes) orelse return boolean(false);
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
        if (eq(u8, name, "subscribe") or eq(u8, name, "unsubscribe") or eq(u8, name, "publish")) fail("Channel methods require direct calls");
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "subscribe")) return addSubscriber(base.collection, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "unsubscribe")) {
            const on_msg = Builtins.arg(args, 0);
            if (!requireSub(on_msg)) return .undef;
            return removeSubscriber(base.collection, on_msg);
        }
        if (comptime eq(u8, name, "publish")) {
            const ch = base.collection.data.diag_channel.?;
            if (ch.subscribers.items.len == 0) return .undef;
            var snap: std.ArrayList(V) = .empty;
            defer RtHelpers.dropList(&snap);
            for (ch.subscribers.items) |sub| snap.append(allocator, sub.read()) catch @panic("out of memory");
            const msg = Builtins.arg(args, 0);
            const name_v = RtHelpers.makeStr(ch.name);
            defer name_v.drop();
            for (snap.items) |cb| {
                if (pending != null) break;
                NodeEvents.callBorrowed(cb.callable, &.{ msg, name_v }).drop();
            }
            return .undef;
        }
        fail("unsupported Channel method");
    }
};

pub const AsyncCtxSnapshot = struct {
    const Entry = struct { id: u64, val: V };

    refs: usize = 1,
    entries: []Entry,

    fn retain(self: *AsyncCtxSnapshot) *AsyncCtxSnapshot {
        self.refs += 1;
        return self;
    }
    fn release(self: *AsyncCtxSnapshot) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        for (self.entries) |rec| rec.val.drop();
        allocator.free(self.entries);
        allocator.destroy(self);
    }
    fn find(self: *const AsyncCtxSnapshot, id: u64) ?V {
        for (self.entries) |rec| if (rec.id == id) return rec.val;
        return null;
    }
    fn allocSnap(entries: []Entry) *AsyncCtxSnapshot {
        const snap = allocator.create(AsyncCtxSnapshot) catch @panic("out of memory");
        snap.* = .{ .entries = entries };
        return snap;
    }
    fn withEntry(base: ?*AsyncCtxSnapshot, id: u64, val: ?V) ?*AsyncCtxSnapshot {
        const old: []const Entry = if (base) |b| b.entries else &.{};
        var found_idx: ?usize = null;
        for (old, 0..) |rec, i| if (rec.id == id) {
            found_idx = i;
            break;
        };
        if (val == null) {
            if (found_idx == null) return if (base) |b| b.retain() else null;
            if (old.len <= 1) return null;
            const next_entries = allocator.alloc(Entry, old.len - 1) catch @panic("out of memory");
            var pos: usize = 0;
            for (old, 0..) |rec, i| if (i != found_idx.?) {
                next_entries[pos] = .{ .id = rec.id, .val = rec.val.read() };
                pos += 1;
            };
            return allocSnap(next_entries);
        }
        const next_entries = allocator.alloc(Entry, if (found_idx != null) old.len else old.len + 1) catch @panic("out of memory");
        for (old, 0..) |rec, i| {
            next_entries[i] = if (found_idx != null and i == found_idx.?) .{ .id = id, .val = val.?.read() } else .{ .id = rec.id, .val = rec.val.read() };
        }
        if (found_idx == null) next_entries[old.len] = .{ .id = id, .val = val.?.read() };
        return allocSnap(next_entries);
    }
};

pub const AsyncLocalRuntime = struct {
    var current: ?*AsyncCtxSnapshot = null;
    var next_id: u64 = 1;

    fn capture() ?*AsyncCtxSnapshot {
        return if (current) |c| c.retain() else null;
    }
    fn dropSnap(s: ?*AsyncCtxSnapshot) void {
        if (s) |p| p.release();
    }
    fn enter(next: ?*AsyncCtxSnapshot) ?*AsyncCtxSnapshot {
        const prev = current;
        current = if (next) |n| n.retain() else null;
        return prev;
    }
    fn restore(prev: ?*AsyncCtxSnapshot) void {
        if (current) |c| c.release();
        current = prev;
    }
    fn cleanup() void {
        if (current) |c| c.release();
        current = null;
        AsyncHooksRuntime.cleanup();
    }
};

pub const AsyncLocalObj = struct {
    id: u64,
    disabled: bool = false,
    has_default: bool = false,
    default_val: V = .undef,
    name: []u8 = &.{},

    fn deinit(self: *AsyncLocalObj) void {
        self.default_val.drop();
        RtHelpers.freeBytes(allocator, self.name);
        allocator.destroy(self);
    }
};

pub const NodeAsyncHooks = struct {
    const eq = std.mem.eql;

    fn createAls(args: []const V) V {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        var has_default = false;
        var default_val: V = .undef;
        var als_name: []u8 = &.{};
        const opts_v = Builtins.arg(args, 0);
        if (opts_v != .undef) {
            if (opts_v != .collection or opts_v.collection.kind != .object) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            if (opts_v.collection.lookup("defaultValue")) |dv| {
                has_default = true;
                default_val = dv.read();
            }
            if (opts_v.collection.lookup("name")) |nv| if (nv.* != .undef) {
                als_name = RtHelpers.toWebString(nv.*);
            };
        }
        const obj = allocator.create(AsyncLocalObj) catch @panic("out of memory");
        const id = AsyncLocalRuntime.next_id;
        AsyncLocalRuntime.next_id += 1;
        obj.* = .{ .id = id, .has_default = has_default, .default_val = default_val, .name = als_name };
        return Collection.makeAsyncLocal(obj);
    }
    fn getProperty(als: *const AsyncLocalObj, name: []const u8) V {
        if (eq(u8, name, "name")) return RtHelpers.makeStr(als.name);
        for ([_][]const u8{ "run", "exit", "enterWith", "getStore", "disable" }) |m| if (eq(u8, name, m)) fail("AsyncLocalStorage methods require direct calls");
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const als = base.collection.data.async_local.?;
        if (comptime eq(u8, name, "getStore")) {
            if (als.disabled) return if (als.has_default) als.default_val.read() else .undef;
            if (AsyncLocalRuntime.current) |cur| {
                if (cur.find(als.id)) |val| return val.read();
            }
            return if (als.has_default) als.default_val.read() else .undef;
        }
        if (comptime eq(u8, name, "disable")) {
            als.disabled = true;
            if (AsyncLocalRuntime.current) |cur| AsyncLocalRuntime.restore(AsyncCtxSnapshot.withEntry(cur, als.id, null));
            return .undef;
        }
        if (comptime eq(u8, name, "enterWith")) {
            als.disabled = false;
            AsyncLocalRuntime.restore(AsyncCtxSnapshot.withEntry(AsyncLocalRuntime.current, als.id, Builtins.arg(args, 0)));
            return .undef;
        }
        if (comptime eq(u8, name, "run") or eq(u8, name, "exit")) {
            const is_run = comptime eq(u8, name, "run");
            const cb = Builtins.arg(args, if (is_run) 1 else 0);
            if (cb != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            if (is_run) als.disabled = false;
            const entry_val: ?V = if (is_run) Builtins.arg(args, 0) else if (als.has_default) .undef else null;
            const next = AsyncCtxSnapshot.withEntry(AsyncLocalRuntime.current, als.id, entry_val);
            const prev = AsyncLocalRuntime.enter(next);
            defer {
                AsyncLocalRuntime.restore(prev);
                AsyncLocalRuntime.dropSnap(next);
            }
            const start: usize = if (is_run) 2 else 1;
            return NodeEvents.callBorrowed(cb.callable, if (args.len > start) args[start..] else &.{});
        }
        fail("unsupported AsyncLocalStorage method");
    }
    fn capturePairsArray() V {
        const cur = AsyncLocalRuntime.current orelse return Collection.make(true, &.{});
        if (cur.entries.len == 0) return Collection.make(true, &.{});
        const items = allocator.alloc(V, cur.entries.len * 2) catch @panic("out of memory");
        defer allocator.free(items);
        for (cur.entries, 0..) |rec, i| {
            items[i * 2] = num(@floatFromInt(rec.id));
            items[i * 2 + 1] = rec.val.read();
        }
        return Collection.make(true, items);
    }
    fn buildSnapFromPairs(pairs: *Collection) ?*AsyncCtxSnapshot {
        const n = pairs.items.len / 2;
        if (n == 0) return null;
        const entries = allocator.alloc(AsyncCtxSnapshot.Entry, n) catch @panic("out of memory");
        for (0..n) |i| {
            entries[i] = .{ .id = @intFromFloat(pairs.items[i * 2].num), .val = pairs.items[i * 2 + 1].read() };
        }
        return AsyncCtxSnapshot.allocSnap(entries);
    }
    fn alsSnapshotRunner(frame: Frame) V {
        const fn_v = Builtins.arg(frame.args, 0);
        if (fn_v != .callable) {
            Builtins.release(frame.args);
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
        }
        defer fn_v.drop();
        const snap = buildSnapFromPairs(frame.env[0].collection);
        const prev = AsyncLocalRuntime.enter(snap);
        defer {
            AsyncLocalRuntime.restore(prev);
            AsyncLocalRuntime.dropSnap(snap);
        }
        return fn_v.callable.call(if (frame.args.len > 1) frame.args[1..] else &.{});
    }
    fn alsBoundRunner(frame: Frame) V {
        const snap = buildSnapFromPairs(frame.env[1].collection);
        const prev = AsyncLocalRuntime.enter(snap);
        defer {
            AsyncLocalRuntime.restore(prev);
            AsyncLocalRuntime.dropSnap(snap);
        }
        return frame.env[0].callable.callWithReceiver(frame.receiver, frame.args);
    }
    fn snapshot(args: []const V) V {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        return Callable.make(alsSnapshotRunner, 64, 0, &.{capturePairsArray()});
    }
    fn bind(args: []const V) V {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (fn_v != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
        return Callable.make(alsBoundRunner, 64, 0, &.{ fn_v.read(), capturePairsArray() });
    }
};
