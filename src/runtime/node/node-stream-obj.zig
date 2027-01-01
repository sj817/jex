// Native node:stream state object and read/pipe/destroy operations.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamOps = _zls.NodeStreamOps;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamObj = struct {
    const Role = enum {
        readable,
        writable,
        duplex,
        transform,
        passthrough,
    };

    const Listener = struct { ev: []u8, cb: V, once: bool };

    const WriteReq = struct {
        chunk: V,
        enc: BufferEncoding,
        cb: ?V,
        size: usize = 0,
    };

    role: Role,
    object_mode: bool = false,
    readable_object_mode: bool = false,
    writable_object_mode: bool = false,
    encoding: ?BufferEncoding = null,
    emit_close: bool = true,
    read_queue: std.ArrayList(V) = .empty,
    write_queue: std.ArrayList(WriteReq) = .empty,
    cork_queue: std.ArrayList(WriteReq) = .empty,
    corked: u32 = 0,
    readable_hwm: usize = 16384,
    writable_hwm: usize = 16384,
    in_flight_size: usize = 0,
    need_drain: bool = false,
    drain_scheduled: bool = false,
    pipe_paused: bool = false,
    pipe_drain_wait: usize = 0,
    read_hook: V = .undef,
    write_hook: V = .undef,
    writev_hook: V = .undef,
    final_hook: V = .undef,
    transform_hook: V = .undef,
    flush_hook: V = .undef,
    flowing: bool = false,
    paused: bool = false,
    push_eof: bool = false,
    readable_ended: bool = false,
    end_emitted: bool = false,
    in_read: bool = false,
    read_scheduled: bool = false,
    writable_ended: bool = false,
    writable_finished: bool = false,
    finish_emitted: bool = false,
    finalizing: bool = false,
    in_write_pump: bool = false,
    pending_writes: usize = 0,
    destroyed: bool = false,
    closed: bool = false,
    close_scheduled: bool = false,
    errored: V = .undef,
    pipe_dests: std.ArrayList(*Collection) = .empty,
    pipe_end_flags: std.ArrayList(bool) = .empty,
    listeners: std.ArrayList(Listener) = .empty,

    fn isReadable(self: *const NodeStreamObj) bool {
        return self.role != .writable;
    }

    fn isWritable(self: *const NodeStreamObj) bool {
        return self.role != .readable;
    }

    fn matchesRole(self: *const NodeStreamObj, target: Role) bool {
        return switch (target) {
            .readable => self.role != .writable,
            .writable => self.role != .readable,
            .duplex => self.role == .duplex or self.role == .transform or self.role == .passthrough,
            .transform => self.role == .transform or self.role == .passthrough,
            .passthrough => self.role == .passthrough,
        };
    }

    fn dropWriteReqs(list: *std.ArrayList(WriteReq)) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |req| {
            req.chunk.drop();
            if (req.cb) |cb| cb.drop();
        }
        saved.deinit(allocator);
    }

    fn reachesWriteReqs(reqs: []const WriteReq, target: *Collection) bool {
        for (reqs) |req| {
            if (req.chunk.storage()) |n| {
                if (n.reaches(target)) return true;
            }
            if (req.cb) |cb| {
                if (cb.storage()) |n| {
                    if (n.reaches(target)) return true;
                }
            }
        }
        return false;
    }

    fn dropPendingData(self: *NodeStreamObj) void {
        var saved_read = self.read_queue;
        var saved_pipes = self.pipe_dests;
        self.read_queue = .empty;
        self.pipe_dests = .empty;
        self.pipe_end_flags.deinit(allocator);
        self.pipe_end_flags = .empty;
        RtHelpers.dropList(&saved_read);
        dropWriteReqs(&self.write_queue);
        dropWriteReqs(&self.cork_queue);
        for (saved_pipes.items) |dest| dest.drop();
        saved_pipes.deinit(allocator);
    }

    fn dropListeners(list: *std.ArrayList(Listener)) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |item| {
            allocator.free(item.ev);
            item.cb.drop();
        }
        saved.deinit(allocator);
    }

    fn clearListenersAndHooks(self: *NodeStreamObj) void {
        const hooks =
            [_]V{
                self.read_hook,
                self.write_hook,
                self.writev_hook,
                self.final_hook,
                self.transform_hook,
                self.flush_hook,
            };
        inline for (.{
            &self.read_hook,
            &self.write_hook,
            &self.writev_hook,
            &self.final_hook,
            &self.transform_hook,
            &self.flush_hook,
        }) |p| p.* = .undef;
        self.dropPendingData();
        dropListeners(&self.listeners);
        for (hooks) |h| h.drop();
    }

    fn clearCallbacks(self: *NodeStreamObj) void {
        const err_v = self.errored;
        self.errored = .undef;
        self.clearListenersAndHooks();
        err_v.drop();
    }

    fn deinit(self: *NodeStreamObj) void {
        if (std.mem.indexOfScalar(*NodeStreamObj, StreamRuntime.all_streams.items, self)) |idx| {
            _ = StreamRuntime.all_streams.swapRemove(idx);
        }
        StreamBp.onStreamClosed(self);
        self.clearCallbacks();
        allocator.destroy(self);
    }

    fn reaches(self: *const NodeStreamObj, target: *Collection) bool {
        const singles =
            [_]V{
                self.errored,
                self.read_hook,
                self.write_hook,
                self.writev_hook,
                self.final_hook,
                self.transform_hook,
                self.flush_hook,
            };
        if (RtHelpers.reachesLists(.{ singles[0..], self.read_queue.items }, target)) {
            return true;
        }
        if (reachesWriteReqs(
            self.write_queue.items,
            target,
        ) or reachesWriteReqs(self.cork_queue.items, target)) {
            return true;
        }
        for (self.pipe_dests.items) |dest| {
            if (dest.kind != .http_server_res and dest.reaches(target)) return true;
        }
        for (self.listeners.items) |item| {
            if (item.cb.storage()) |n| {
                if (n.reaches(target)) return true;
            }
        }
        return false;
    }

    fn insertListener(self: *NodeStreamObj, ev_name: []const u8, cb: V, once: bool, prepend: bool) void {
        const item =
            Listener{
                .ev = allocator.dupe(u8, ev_name) catch @panic("out of memory"),
                .cb = cb.read(),
                .once = once,
            };
        if (prepend) {
            self.listeners.insert(allocator, 0, item) catch @panic("out of memory");
        } else {
            self.listeners.append(allocator, item) catch @panic("out of memory");
        }
    }

    fn addListener(self: *NodeStreamObj, ev_name: []const u8, cb: V, once: bool) void {
        self.insertListener(ev_name, cb, once, false);
    }

    fn dropListenerAt(self: *NodeStreamObj, idx: usize) void {
        const rem = self.listeners.orderedRemove(idx);
        allocator.free(rem.ev);
        rem.cb.drop();
    }

    fn removeListener(self: *NodeStreamObj, ev_name: []const u8, cb: V) void {
        var i = self.listeners.items.len;
        while (i > 0) {
            i -= 1;
            const item = self.listeners.items[i];
            if (std.mem.eql(u8, item.ev, ev_name) and V.same(item.cb, cb)) {
                return self.dropListenerAt(i);
            }
        }
    }

    fn removeAll(self: *NodeStreamObj, ev_opt: ?[]const u8) void {
        if (ev_opt) |ev_name| {
            var i: usize = 0;
            while (i < self.listeners.items.len) {
                if (std.mem.eql(u8, self.listeners.items[i].ev, ev_name)) {
                    self.dropListenerAt(i);
                } else {
                    i += 1;
                }
            }
            return;
        }
        dropListeners(&self.listeners);
    }

    fn hasListener(self: *const NodeStreamObj, ev_name: []const u8) bool {
        for (self.listeners.items) |item| {
            if (std.mem.eql(u8, item.ev, ev_name)) return true;
        }
        return false;
    }
};

pub const NodeStreamRead = struct {
    const eq = std.mem.eql;
    const formatOutChunk = NodeStream.formatOutChunk;
    const toBufferChunk = NodeStream.toBufferChunk;
    const emitInternal = NodeStream.emitInternal;
    const makeCodeError = NodeStream.makeCodeError;
    const optBool = NodeStream.optBool;
    const encName = NodeStream.encName;
    const callHook = NodeStream.callHook;
    fn pushInternal(col: *Collection, chunk: V, enc_arg: V) V {
        const s = col.data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        if (s.destroyed) return boolean(false);
        if (chunk.isNil() or chunk.isUndef()) {
            s.push_eof = true;
            if (s.flowing and !s.paused and !s.pipe_paused and !s.end_emitted) {
                scheduleDrain(col);
            }
            return boolean(false);
        }
        if (s.push_eof) {
            return RtHelpers.throwCodeError("Error", "ERR_STREAM_PUSH_AFTER_EOF", "stream.push() after EOF");
        }
        if (s.readable_object_mode) {
            s.read_queue.append(allocator, chunk.read()) catch @panic("out of memory");
        } else {
            const conv = toBufferChunk(chunk, enc_arg) orelse return .undef;
            if (conv.val.asCol().data.bytes.?.len == 0) {
                conv.val.drop();
                return boolean(StreamBp.readableBufferedLen(s) < s.readable_hwm);
            }
            s.read_queue.append(allocator, conv.val) catch @panic("out of memory");
        }
        if (s.flowing and !s.paused and !s.pipe_paused) scheduleDrain(col);
        return boolean(StreamBp.readableBufferedLen(s) < s.readable_hwm);
    }

    fn readSizedBytes(s: *NodeStreamObj, want: usize) ?V {
        var total: usize = 0;
        for (s.read_queue.items) |item| if (item.isCol() and item.asCol().kind == .bytes) {
            total += item.asCol().data.bytes.?.len;
        };
        if (total == 0 or (total < want and !s.push_eof)) return null;
        const take = @min(want, total);
        const out = allocator.alloc(u8, take) catch @panic("out of memory");
        var copied: usize = 0;
        while (copied < take and s.read_queue.items.len > 0) {
            const slice = s.read_queue.items[0].asCol().data.bytes.?.slice();
            const need = take - copied;
            if (slice.len <= need) {
                @memcpy(out[copied..][0..slice.len], slice);
                copied += slice.len;
                s.read_queue.orderedRemove(0).drop();
            } else {
                @memcpy(out[copied..][0..need], slice[0..need]);
                copied += need;
                s.read_queue.items[0].replace(BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, slice[need..]) catch @panic("out of memory"),
                    true,
                ));
            }
        }
        return formatOutChunk(s, BufferBuiltin.makeFromRaw(out, true));
    }

    fn readOp(col: *Collection, args: []const V) V {
        const s = col.data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        if (s.destroyed) return .nil;
        if (s.read_queue.items.len == 0 and !s.push_eof and s.read_hook.isCall() and !s.in_read) {
            s.in_read = true;
            defer s.in_read = false;
            callHook(s.read_hook.asCall(), col, &.{Builtins.size(s.readable_hwm)}).drop();
            if (pending != null) return .undef;
        }
        const sz_arg = Builtins.arg(args, 0);
        if (!s.readable_object_mode) {
            if (!sz_arg.isUndef() and !sz_arg.isNil()) {
                const raw = NumberBuiltin.toNumber(sz_arg);
                if (!std.math.isFinite(raw) or raw < 0) {
                    return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Invalid read size");
                }
                const want: usize = @intFromFloat(@trunc(raw));
                if (want == 0) return .nil;
                if (readSizedBytes(s, want)) |res| return res;
            } else if (s.read_queue.items.len > 0) {
                var total: usize = 0;
                for (s.read_queue.items) |item| if (item.isCol() and item.asCol().kind == .bytes) {
                    total += item.asCol().data.bytes.?.len;
                };
                if (total > 0) {
                    if (readSizedBytes(s, total)) |res| return res;
                }
            }
        } else if (s.read_queue.items.len > 0) return formatOutChunk(s, s.read_queue.orderedRemove(0));
        if (s.read_queue.items.len == 0 and s.push_eof and !s.end_emitted) {
            StreamRuntime.scheduleCol(.end_readable, col);
        }
        return .nil;
    }

    fn pipeOp(base: V, args: []const V) V {
        const s = base.asCol().data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        const dest = Builtins.arg(args, 0);
        if (!NodeStreamIo.isPipeDest(dest)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"dest\" argument must be a writable stream",
            );
        }
        NodeStreamOps.pipeInternal(base.asCol(), dest.asCol(), optBool(Builtins.arg(args, 1), "end", true));
        if (pending != null) {
            return .undef;
        }
        return dest.read();
    }

    fn unpipeOp(base: V, args: []const V) V {
        const s = base.asCol().data.node_stream.?;
        const target = Builtins.arg(args, 0);
        if (target.isUndef()) {
            var saved = s.pipe_dests;
            s.pipe_dests = .empty;
            s.pipe_end_flags.deinit(allocator);
            s.pipe_end_flags = .empty;
            for (saved.items) |dest| {
                NodeStreamIo.pipeEmitDest(dest, "unpipe", base.asCol());
                dest.drop();
            }
            saved.deinit(allocator);
            StreamBp.cancelPipeWaiters(s, null);
        } else if (target.isCol()) {
            var i: usize = 0;
            while (i < s.pipe_dests.items.len) {
                if (s.pipe_dests.items[i].id == target.asCol().id) {
                    const dest = s.pipe_dests.orderedRemove(i);
                    if (i < s.pipe_end_flags.items.len) _ = s.pipe_end_flags.orderedRemove(i);
                    NodeStreamIo.pipeEmitDest(dest, "unpipe", base.asCol());
                    if (dest.kind == .node_stream) {
                        StreamBp.cancelPipeWaiters(s, dest.data.node_stream.?);
                    }
                    dest.drop();
                } else {
                    i += 1;
                }
            }
        }
        if (s.pipe_dests.items.len == 0 and !s.hasListener("data")) s.flowing = false;
        return base.read();
    }

    fn getProperty(s: *const NodeStreamObj, name: []const u8) V {
        if (eq(u8, name, "readable")) {
            return boolean(s.isReadable() and !s.destroyed and !s.readable_ended);
        }
        if (eq(u8, name, "readableEnded")) return boolean(s.readable_ended);
        if (eq(u8, name, "readableFlowing")) {
            if (s.flowing) return boolean(true);
            if (s.paused) return boolean(false);
            return .nil;
        }
        if (eq(u8, name, "readableObjectMode")) return boolean(s.readable_object_mode);
        if (eq(u8, name, "readableLength")) {
            return Builtins.size(StreamBp.readableBufferedLen(s));
        }
        if (eq(u8, name, "readableHighWaterMark")) return Builtins.size(s.readable_hwm);
        if (eq(u8, name, "writable")) {
            return boolean(s.isWritable() and !s.destroyed and !s.writable_ended);
        }
        if (eq(u8, name, "writableEnded")) return boolean(s.writable_ended);
        if (eq(u8, name, "writableFinished")) return boolean(s.writable_finished);
        if (eq(u8, name, "writableObjectMode")) return boolean(s.writable_object_mode);
        if (eq(u8, name, "writableCorked")) return num(@floatFromInt(s.corked));
        if (eq(u8, name, "writableLength")) {
            return Builtins.size(StreamBp.writableBufferedLen(s));
        }
        if (eq(u8, name, "writableHighWaterMark")) return Builtins.size(s.writable_hwm);
        if (eq(u8, name, "writableNeedDrain")) return boolean(s.need_drain);
        if (eq(u8, name, "destroyed")) return boolean(s.destroyed);
        if (eq(u8, name, "closed")) return boolean(s.closed);
        if (eq(u8, name, "errored")) {
            if (s.errored.isUndef()) return .nil;
            return s.errored.read();
        }
        if (NodeStreamIo.lookupMethodThunk(name)) |m| return m;
        return .undef;
    }

    fn scheduleDrain(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.read_scheduled or s.destroyed) return;
        s.read_scheduled = true;
        StreamRuntime.scheduleCol(.drain, col);
    }

    fn scheduleClose(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.closed or s.close_scheduled) return;
        s.close_scheduled = true;
        StreamRuntime.scheduleCol(.emit_close, col);
    }

    fn destroyInternal(col: *Collection, err: V) void {
        const s = col.data.node_stream.?;
        if (s.destroyed) return;
        s.destroyed = true;
        s.flowing = false;
        s.in_flight_size = 0;
        s.need_drain = false;
        s.drain_scheduled = false;
        s.pipe_paused = false;
        s.pipe_drain_wait = 0;
        StreamBp.onStreamClosed(s);
        s.dropPendingData();
        if (!err.isUndef() and !err.isNil()) {
            s.errored.replace(err.read());
            StreamRuntime.schedule(.{ .kind = .emit_error, .target = col.read(), .arg = err.read() });
        }
        scheduleClose(col);
    }

    fn catchToDestroy(col: *Collection) bool {
        if (pending == null) return false;
        const err = Flow.caught();
        defer err.drop();
        destroyInternal(col, err);
        return true;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        return NodeStreamOps.method(name, base, args);
    }
};
// @jex-rt:end
