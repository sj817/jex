// Fine-grained backpressure helpers for node:stream (Readable/Writable/pipe) and WHATWG Web Streams.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const NodeStreamExtra = _zls.NodeStreamExtra;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const RtHelpers = _zls.RtHelpers;
const StreamBpWeb = _zls.StreamBpWeb;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StreamBp = struct {
    const deinitWebBpState = StreamBpWeb.deinitWebBpState;
    const applyWebStrategy = StreamBpWeb.applyWebStrategy;
    const evalChunkSize = StreamBpWeb.evalChunkSize;
    const readableDesiredSizeNum = StreamBpWeb.readableDesiredSizeNum;
    const readableDesiredSizeVal = StreamBpWeb.readableDesiredSizeVal;
    const writableDesiredSizeNum = StreamBpWeb.writableDesiredSizeNum;
    const writableDesiredSizeVal = StreamBpWeb.writableDesiredSizeVal;
    const shouldPullReadable = StreamBpWeb.shouldPullReadable;
    const setTransformBackpressure = StreamBpWeb.setTransformBackpressure;
    const onReadableEnded = StreamBpWeb.onReadableEnded;
    const updateTransformBpAfterEnqueue = StreamBpWeb.updateTransformBpAfterEnqueue;
    const onReadableDrained = StreamBpWeb.onReadableDrained;
    const enqueueReadableChunk = StreamBpWeb.enqueueReadableChunk;
    const ctrlEnqueue = StreamBpWeb.ctrlEnqueue;
    const dequeueReadableChunk = StreamBpWeb.dequeueReadableChunk;
    const clearReadableQueueSizes = StreamBpWeb.clearReadableQueueSizes;
    const initWritableReady = StreamBpWeb.initWritableReady;
    const updateWritableBackpressure = StreamBpWeb.updateWritableBackpressure;
    const subtractWritableSize = StreamBpWeb.subtractWritableSize;
    const enqueueWritable = StreamBpWeb.enqueueWritable;
    const onWritableClosed = StreamBpWeb.onWritableClosed;
    const onWritableErrored = StreamBpWeb.onWritableErrored;
    const releaseWriterReady = StreamBpWeb.releaseWriterReady;
    const writerReadyPromise = StreamBpWeb.writerReadyPromise;
    const runTransformChunk = StreamBpWeb.runTransformChunk;
    const transformAfterBpFn = StreamBpWeb.transformAfterBpFn;
    const transformWrite = StreamBpWeb.transformWrite;

    const PipeWaiter =
        struct { id: u64, src_col: *Collection, src_obj: *NodeStreamObj, dest_obj: *NodeStreamObj };

    const HookSlot = struct {
        id: u64,
        col: *Collection,
        user_cb: V,
        is_xform: bool,
        is_fin: bool,
        size: usize,

        fn deinit(self: HookSlot) void {
            self.col.drop();
            self.user_cb.drop();
        }
    };

    var next_id: u64 = 1;
    var pipe_waiters: std.ArrayList(PipeWaiter) = .empty;
    var hook_slots: std.ArrayList(HookSlot) = .empty;

    fn registerHook(col: *Collection, user_cb: V, is_xform: bool, is_fin: bool, size: usize) u64 {
        const id = next_id;
        next_id += 1;
        hook_slots.append(
            allocator,
            .{
                .id = id,
                .col = col.read().asCol(),
                .user_cb = user_cb,
                .is_xform = is_xform,
                .is_fin = is_fin,
                .size = size,
            },
        ) catch @panic("out of memory");
        return id;
    }

    fn takeHook(id: u64) ?HookSlot {
        for (hook_slots.items, 0..) |sl, i| if (sl.id == id) return hook_slots.swapRemove(i);
        return null;
    }

    // ---- Node.js stream backpressure ----

    fn chunkSize(object_mode: bool, chunk: V) usize {
        if (object_mode) return 1;
        if (chunk.isCol() and chunk.asCol().kind == .bytes) {
            return chunk.asCol().data.bytes.?.len;
        }

        return if (chunk.isStr())
            chunk.asStr().bytes.len
        else
            0;
    }

    fn readableBufferedLen(s: *const NodeStreamObj) usize {
        if (s.readable_object_mode) return s.read_queue.items.len;
        var total: usize = 0;
        for (s.read_queue.items) |item| total += chunkSize(false, item);
        return total;
    }

    fn writableBufferedLen(s: *const NodeStreamObj) usize {
        var total: usize = s.in_flight_size;
        for (s.write_queue.items) |req| total += req.size;
        for (s.cork_queue.items) |req| total += req.size;
        return total;
    }

    fn parseNodeHwmVal(val: V, out: *usize) bool {
        if (val.isUndef()) return true;
        if (!val.isNum() or !std.math.isFinite(val.asNum()) or val.asNum() < 0.0) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid highWaterMark value");
            return false;
        }

        out.* = @intFromFloat(@trunc(@min(val.asNum(), 9007199254740991.0)));
        return true;
    }

    fn applyNodeHwmOptions(s: *NodeStreamObj, opt: V) bool {
        s.readable_hwm = if (s.readable_object_mode)
            NodeStreamExtra.default_hwm_obj
        else
            NodeStreamExtra.default_hwm_bytes;
        s.writable_hwm = if (s.writable_object_mode)
            NodeStreamExtra.default_hwm_obj
        else
            NodeStreamExtra.default_hwm_bytes;
        if (!opt.isCol() or opt.asCol().kind != .object) return true;
        const obj = opt.asCol();
        if (obj.lookup("highWaterMark")) |sl| {
            if (!sl.isUndef()) {
                var hwm: usize = 0;
                if (!parseNodeHwmVal(sl.*, &hwm)) return false;
                s.readable_hwm = hwm;
                s.writable_hwm = hwm;
            }
        }

        if (obj.lookup("readableHighWaterMark")) |sl| {
            if (!parseNodeHwmVal(sl.*, &s.readable_hwm)) return false;
        }

        if (obj.lookup("writableHighWaterMark")) |sl| {
            if (!parseNodeHwmVal(sl.*, &s.writable_hwm)) return false;
        }

        return true;
    }

    fn afterWritePump(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.destroyed or pending != null) return;
        if (s.writable_ended) {
            if (s.corked == 0 and s.cork_queue.items.len == 0 and s.pending_writes == 0 and
                s.write_queue.items.len == 0 and !s.finalizing)
            {
                s.finalizing = true;
                StreamRuntime.scheduleCol(.finalize_writable, col);
            }

            return;
        }

        if (s.need_drain and !s.drain_scheduled and s.pending_writes == 0 and
            s.write_queue.items.len == 0 and s.cork_queue.items.len == 0 and s.in_flight_size == 0)
        {
            s.drain_scheduled = true;
            StreamRuntime.scheduleCol(.emit_drain, col);
        }
    }

    fn emitWritableDrain(col: *Collection) void {
        const s = col.data.node_stream.?;
        s.drain_scheduled = false;
        if (s.destroyed or s.writable_ended or !s.need_drain) return;
        if (s.pending_writes != 0 or writableBufferedLen(s) != 0) return;
        s.need_drain = false;
        _ = NodeStream.emitInternal(col, "drain", &.{});
    }

    fn finishWriteChunk(col: *Collection) V {
        const s = col.data.node_stream.?;
        if (pending != null or s.destroyed) return boolean(false);
        const ok = writableBufferedLen(s) < s.writable_hwm;
        if (!ok and !s.writable_ended) {
            s.need_drain = true;
            afterWritePump(col);
        }

        return boolean(ok);
    }

    fn resumePipeSource(src_col: *Collection, src_obj: *NodeStreamObj) void {
        src_obj.pipe_drain_wait -|= 1;
        if (src_obj.pipe_drain_wait != 0 or !src_obj.pipe_paused) return;
        src_obj.pipe_paused = false;
        if (src_obj.destroyed or src_obj.readable_ended) return;
        if (src_obj.pipe_dests.items.len == 0 and !src_obj.hasListener("data")) {
            return;
        }

        src_obj.paused = false;
        src_obj.flowing = true;
        NodeStream.scheduleDrain(src_col);
    }

    fn pipeDrainWakeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const target_id: u64 = @intFromFloat(frame.env[0].asNum());
        for (pipe_waiters.items, 0..) |w, i| {
            if (w.id != target_id) continue;
            const removed = pipe_waiters.swapRemove(i);
            defer removed.src_col.drop();
            resumePipeSource(removed.src_col, removed.src_obj);
            return .undef;
        }

        return .undef;
    }

    fn pausePipeForDrain(src_col: *Collection, dest_col: *Collection) void {
        const src_obj = src_col.data.node_stream.?;
        const dest_obj = dest_col.data.node_stream.?;
        src_obj.pipe_paused = true;
        src_obj.paused = true;
        src_obj.flowing = false;
        for (pipe_waiters.items) |w| if (w.src_obj == src_obj and w.dest_obj == dest_obj) return;
        const id = next_id;
        next_id += 1;
        src_obj.pipe_drain_wait += 1;
        pipe_waiters.append(
            allocator,
            .{ .id = id, .src_col = src_col.read().asCol(), .src_obj = src_obj, .dest_obj = dest_obj },
        ) catch @panic("out of memory");
        const cb = Callable.make(pipeDrainWakeFn, 0, 0, &.{num(@floatFromInt(id))});
        defer cb.drop();
        dest_obj.addListener("drain", cb, true);
    }

    fn pipeWriteDest(src_col: *Collection, dest_col: *Collection, chunk: V) void {
        if (pending != null) return;
        if (dest_col.kind == .node_stream) {
            const ds = dest_col.data.node_stream.?;
            if (ds.destroyed or ds.writable_ended) return;
            const ok_v = NodeStreamOps.writeChunk(dest_col, chunk, .undef, null);
            const ok = ok_v.truthy();
            ok_v.drop();
            if (NodeStream.catchToDestroy(dest_col)) return;
            if (!ok and !ds.destroyed and !ds.writable_ended) {
                pausePipeForDrain(src_col, dest_col);
            }

            return;
        }

        NodeStreamIo.pipeWriteDest(src_col, dest_col, chunk);
    }

    fn cancelPipeWaiters(src_obj: *NodeStreamObj, dest_opt: ?*NodeStreamObj) void {
        var i: usize = 0;
        while (i < pipe_waiters.items.len) {
            const w = pipe_waiters.items[i];
            if (w.src_obj == src_obj and (dest_opt == null or w.dest_obj == dest_opt.?)) {
                const removed = pipe_waiters.swapRemove(i);
                removed.src_obj.pipe_drain_wait -|= 1;
                removed.src_col.drop();
            } else i += 1;
        }

        if (src_obj.pipe_drain_wait == 0 and src_obj.pipe_paused) {
            src_obj.pipe_paused = false;
        }
    }

    fn onStreamClosed(obj: *NodeStreamObj) void {
        var i: usize = 0;
        while (i < hook_slots.items.len) {
            if (hook_slots.items[i].col.data.node_stream == obj) {
                hook_slots.swapRemove(i).deinit();
            } else {
                i += 1;
            }
        }

        i = 0;
        while (i < pipe_waiters.items.len) {
            const w = pipe_waiters.items[i];
            if (w.src_obj == obj) {
                const removed = pipe_waiters.swapRemove(i);
                removed.src_obj.pipe_drain_wait -|= 1;
                removed.src_col.drop();
            } else if (w.dest_obj == obj) {
                const removed = pipe_waiters.swapRemove(i);
                resumePipeSource(removed.src_col, removed.src_obj);
                removed.src_col.drop();
            } else i += 1;
        }
    }

    fn cleanup() void {
        var slots = hook_slots;
        hook_slots = .empty;
        for (slots.items) |sl| sl.deinit();
        slots.deinit(allocator);
        var saved = pipe_waiters;
        pipe_waiters = .empty;
        for (saved.items) |w| w.src_col.drop();
        saved.deinit(allocator);
    }

    // ---- WHATWG Web Streams backpressure ----

};
