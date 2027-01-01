// WHATWG Web Streams backpressure, desiredSize, and transform gating helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NumberBuiltin = _zls.NumberBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StreamBpWeb = struct {
    fn deinitWebBpState(ws: *WebStreamObj) void {
        ws.r_queue_sizes.deinit(allocator);
        ws.r_queue_sizes = .empty;
        ws.r_queue_size = 0.0;
        ws.w_queue_size = 0.0;
        ws.w_in_flight_size = 0.0;
    }

    fn applyWebStrategy(
        ws: *WebStreamObj,
        strategy: V,
        is_writable: bool,
        default_hwm: f64,
        allow_size: bool,
    ) bool {
        var hwm: f64 = default_hwm;
        var sz_fn: V = .undef;
        if (!strategy.isUndef() and !strategy.isNil()) {
            if (!strategy.isCol() or strategy.asCol().kind != .object) {
                _ = Flow.throwError("TypeError", "Queuing strategy must be an object");
                return false;
            }

            const obj = strategy.asCol();
            if (obj.lookup("size")) |sl| {
                if (!sl.isUndef()) {
                    if (!allow_size or !sl.isCall()) {
                        _ = Flow.throwError(if (!allow_size)
                            "RangeError"
                        else
                            "TypeError", if (!allow_size)
                            "A queuing strategy with a size property cannot be used with a byte stream"
                        else
                            "Queuing strategy size must be a function");
                        return false;
                    }

                    sz_fn = sl.read();
                }
            }

            if (obj.lookup("highWaterMark")) |sl| {
                if (!sl.isUndef()) {
                    hwm = NumberBuiltin.toNumber(sl.*);
                    if (std.math.isNan(hwm) or hwm < 0.0) {
                        sz_fn.drop();
                        _ = Flow.throwError("RangeError", "Invalid highWaterMark value");
                        return false;
                    }
                }
            }
        }

        if (is_writable) {
            ws.w_hwm = hwm;
            ws.w_size_fn = sz_fn;
            ws.w_backpressure = hwm <= 0.0;
        } else {
            ws.r_hwm = hwm;
            ws.r_size_fn = sz_fn;
        }

        return true;
    }

    fn evalChunkSize(size_fn: V, chunk: V) ?f64 {
        if (!size_fn.isCall()) return 1.0;
        const res = size_fn.asCall().call(&.{chunk.read()});
        if (pending != null) {
            res.drop();
            return null;
        }

        const sz = NumberBuiltin.toNumber(res);
        res.drop();
        if (std.math.isNan(sz) or std.math.isInf(sz) or sz < 0.0) {
            _ = Flow.throwError("RangeError", "Chunk size must be a non-negative finite number");
            return null;
        }

        return sz;
    }

    fn readableDesiredSizeNum(rs: *const WebStreamObj) f64 {
        return rs.r_hwm - (if (rs.r_is_bytes)
            @as(f64, @floatFromInt(WebStreams.queueByteLen(rs)))
        else
            rs.r_queue_size);
    }

    fn readableDesiredSizeVal(rs: *const WebStreamObj) V {
        if (rs.r_state == .errored) return V.nil;
        return if (rs.r_state == .closed)
            num(0)
        else
            num(readableDesiredSizeNum(rs));
    }

    fn writableDesiredSizeNum(ws: *const WebStreamObj) f64 {
        return ws.w_hwm - ws.w_queue_size;
    }

    fn writableDesiredSizeVal(ws: *const WebStreamObj) V {
        if (ws.w_state == .errored) return V.nil;
        return if (ws.w_state == .closed)
            num(0)
        else
            num(writableDesiredSizeNum(ws));
    }

    fn shouldPullReadable(rs: *const WebStreamObj) bool {
        if (!rs.r_started or rs.r_state != .readable or rs.r_close_requested) {
            return false;
        }

        if (rs.r_read_reqs.items.len > 0 or rs.r_byob_reqs.items.len > 0) {
            return true;
        }

        return readableDesiredSizeNum(rs) > 0.0;
    }

    fn setTransformBackpressure(rs: *WebStreamObj, bp: bool) void {
        if (rs.t_backpressure == bp) return;
        rs.t_backpressure = bp;
        if (rs.t_bp_change_p) |p| {
            rs.t_bp_change_p = null;
            PromiseBuiltin.resolvePromise(p, .undef);
            p.drop();
        }
    }

    fn onReadableEnded(rs: *WebStreamObj) void {
        setTransformBackpressure(rs, false);
        inline for (.{ &rs.r_pull_fn, &rs.r_cancel_fn, &rs.r_size_fn }) |slot| slot.replace(.undef);
    }

    fn updateTransformBpAfterEnqueue(rs: *WebStreamObj) void {
        if (rs.t_is_transform and readableDesiredSizeNum(rs) <= 0.0 and rs.r_read_reqs.items.len == 0) {
            setTransformBackpressure(rs, true);
        }
    }

    fn onReadableDrained(rs_col: *Collection) void {
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state != .readable or rs.r_close_requested) return;
        if (rs.t_is_transform) {
            if (rs.t_backpressure and (readableDesiredSizeNum(rs) > 0.0 or rs.r_read_reqs.items.len > 0)) {
                setTransformBackpressure(rs, false);
            }

            return;
        }

        WebStreams.callPullIfNeeded(rs_col);
    }

    fn enqueueReadableChunk(rs: *WebStreamObj, chunk: V, check_size: bool) bool {
        if (rs.r_read_reqs.items.len > 0) {
            const p = rs.r_read_reqs.orderedRemove(0);
            defer p.drop();
            PromiseBuiltin.resolvePromise(p, WebStreams.makeReadResult(chunk, false));
            updateTransformBpAfterEnqueue(rs);
            return true;
        }

        const sz: f64 = if (check_size) (evalChunkSize(rs.r_size_fn, chunk) orelse {
            chunk.drop();
            return false;
        }) else 1.0;
        rs.r_queue.append(allocator, chunk) catch @panic("out of memory");
        rs.r_queue_sizes.append(allocator, sz) catch @panic("out of memory");
        rs.r_queue_size += sz;
        updateTransformBpAfterEnqueue(rs);
        return true;
    }

    fn ctrlEnqueue(ctrl: *WebStreamObj, chunk: V) V {
        if (ctrl.kind != .r_ctrl and ctrl.kind != .t_ctrl) {
            fail("enqueue requires readable or transform controller");
        }

        const owner = ctrl.owner orelse return Flow.throwError("TypeError", "Stream controller is detached");
        const rs = owner.data.web_stream.?;
        if (rs.r_state != .readable or rs.r_close_requested) {
            return Flow.throwError("TypeError", "Cannot enqueue into a closed or errored ReadableStream");
        }

        if (rs.r_is_bytes) {
            const raw = WebStreams.viewMutSlice(chunk) orelse return Flow.throwError(
                "TypeError",
                "Byte stream chunks must be an ArrayBufferView",
            );
            if (raw.len == 0) {
                return Flow.throwError("TypeError", "Cannot enqueue an empty ArrayBufferView");
            }

            WebStreams.enqueueBytes(rs, raw);
            WebStreams.callPullIfNeeded(owner);
            return .undef;
        }

        if (!enqueueReadableChunk(rs, chunk.read(), true)) {
            const err = Flow.caught();
            WebStreams.errorReadable(rs, err);
            pending = err;
            return .undef;
        }

        WebStreams.callPullIfNeeded(owner);
        return .undef;
    }

    fn dequeueReadableChunk(rs_col: *Collection) V {
        const rs = rs_col.data.web_stream.?;
        const chunk = rs.r_queue.orderedRemove(0);
        if (!rs.r_is_bytes) {
            const sz: f64 = if (rs.r_queue_sizes.items.len > 0)
                rs.r_queue_sizes.orderedRemove(0)
            else
                1.0;
            rs.r_queue_size = if (rs.r_queue.items.len == 0)
                0.0
            else
                @max(0.0, rs.r_queue_size - sz);
        }

        if (rs.r_queue.items.len == 0 and rs.r_close_requested) {
            WebStreams.finishCloseReadable(rs, false);
        } else {
            onReadableDrained(rs_col);
        }

        return chunk;
    }

    fn clearReadableQueueSizes(rs: *WebStreamObj) void {
        rs.r_queue_sizes.clearRetainingCapacity();
        rs.r_queue_size = 0.0;
    }

    fn initWritableReady(ws: *WebStreamObj) void {
        if (ws.w_ready_p) |old| {
            ws.w_ready_p = null;
            old.drop();
        }

        if (ws.w_state == .errored) {
            const p = Collection.makePromise();
            WebStreams.rejectHandled(p.asCol(), ws.w_error.read());
            ws.w_ready_p = p.asCol();
            ws.w_backpressure = false;
            return;
        }

        if (ws.w_state == .closed or ws.w_closing) {
            ws.w_ready_p = WebStreams.resolvedUndef().asCol();
            ws.w_backpressure = false;
            return;
        }

        ws.w_backpressure = writableDesiredSizeNum(ws) <= 0.0;
        ws.w_ready_p = if (ws.w_backpressure)
            Collection.makePromise().asCol()
        else
            WebStreams.resolvedUndef().asCol();
    }

    fn updateWritableBackpressure(ws: *WebStreamObj) void {
        if (ws.w_state != .readable) return;
        const bp = !ws.w_closing and (writableDesiredSizeNum(ws) <= 0.0);
        if (bp == ws.w_backpressure) return;
        ws.w_backpressure = bp;
        const rp = ws.w_ready_p orelse return;
        if (bp) {
            rp.drop();
            ws.w_ready_p = Collection.makePromise().asCol();
        } else PromiseBuiltin.resolvePromise(rp, .undef);
    }

    fn subtractWritableSize(ws: *WebStreamObj, sz: f64) void {
        ws.w_queue_size = if (ws.w_queue.items.len == 0 and !ws.w_in_flight)
            0.0
        else
            @max(0.0, ws.w_queue_size - sz);
        updateWritableBackpressure(ws);
    }

    fn enqueueWritable(ws_col: *Collection, chunk: V, is_close: bool) V {
        const ws = ws_col.data.web_stream.?;
        if (ws.w_state == .errored) return WebStreams.rejectedPromise(ws.w_error.read());
        if (ws.w_state == .closed or ws.w_closing) {
            return WebStreams.rejectType(if (is_close)
                "WritableStream is already closed or closing"
            else
                "Cannot write to a closed or closing WritableStream");
        }

        var sz: f64 = 0.0;
        if (is_close) ws.w_closing = true else {
            sz = evalChunkSize(ws.w_size_fn, chunk) orelse {
                const err = Flow.caught();
                WebStreamOps.errorWritable(ws, err);
                return WebStreams.rejectedPromise(err);
            };
            ws.w_queue_size += sz;
        }

        const p = Collection.makePromise();
        ws.w_queue.append(allocator, .{ .chunk = if (is_close)
            .undef
        else
            chunk.read(), .promise = p.read().asCol(), .is_close = is_close, .size = sz }) catch
            @panic("out of memory");
        updateWritableBackpressure(ws);
        WebStreamOps.pumpWritable(ws_col);
        return p;
    }

    fn onWritableClosed(ws: *WebStreamObj) void {
        ws.w_backpressure = false;
        ws.w_queue_size = 0.0;
        ws.w_in_flight_size = 0.0;
        if (ws.w_ready_p) |rp| {
            if (rp.data.promise.?.status == .pending) PromiseBuiltin.resolvePromise(rp, .undef);
        }
    }

    fn onWritableErrored(ws: *WebStreamObj, reason: V) void {
        ws.w_backpressure = false;
        ws.w_queue_size = 0.0;
        ws.w_in_flight_size = 0.0;
        const rp = ws.w_ready_p orelse return;
        if (rp.data.promise.?.status == .pending) {
            return WebStreams.rejectHandled(rp, reason.read());
        }

        rp.drop();
        ws.w_ready_p = Collection.makePromise().asCol();
        WebStreams.rejectHandled(ws.w_ready_p.?, reason.read());
    }

    fn releaseWriterReady(writer: *WebStreamObj, ws: *WebStreamObj, err: V) void {
        if (writer.w_ready_p) |old| {
            writer.w_ready_p = null;
            old.drop();
        }

        if (ws.w_ready_p) |rp| {
            ws.w_ready_p = null;
            if (rp.data.promise.?.status == .pending) {
                WebStreams.rejectHandled(rp, err.read());
                writer.w_ready_p = rp;
                return;
            }

            rp.drop();
        }
    }

    fn writerReadyPromise(writer: *const WebStreamObj) V {
        if (writer.owner) |o| {
            const ws = o.data.web_stream.?;
            if (ws.w_ready_p == null) initWritableReady(ws);
            return ws.w_ready_p.?.read();
        }

        return if (writer.w_ready_p) |rp|
            rp.read()
        else
            WebStreams.rejectType("Writer lock was released");
    }

    fn runTransformChunk(rs_col: *Collection, xform_fn: V, chunk: V) V {
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state == .errored) {
            chunk.drop();
            return WebStreams.rejectedPromise(rs.r_error.read());
        }

        if (rs.r_state == .closed or rs.r_close_requested) {
            chunk.drop();
            return if (!rs.r_error.isUndef())
                WebStreams.rejectedPromise(rs.r_error.read())
            else
                WebStreams.rejectType("TransformStream readable side is closed");
        }

        if (!xform_fn.isCall()) {
            if (!enqueueReadableChunk(rs, chunk, true)) {
                const err = Flow.caught();
                WebStreams.errorReadable(rs, err);
                pending = err;
            }

            return .undef;
        }

        return WebStreamOps.wrapTransformResult(
            rs_col,
            xform_fn.asCall().call(&.{ chunk, WebStreams.makeController(.t_ctrl, rs_col) }),
            false,
        );
    }

    fn transformAfterBpFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return runTransformChunk(frame.env[0].asCol(), frame.env[1], frame.env[2].read());
    }

    fn transformWrite(rs_col: *Collection, xform_fn: V, chunk: V) V {
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state == .errored) {
            chunk.drop();
            return WebStreams.rejectedPromise(rs.r_error.read());
        }

        if (rs.t_is_transform and rs.t_backpressure) {
            if (rs.t_bp_change_p == null) rs.t_bp_change_p = Collection.makePromise().asCol();
            const wait_p = rs.t_bp_change_p.?.read();
            defer wait_p.drop();
            const on_go = Callable.make(
                transformAfterBpFn,
                1,
                0,
                &.{ rs_col.read(), xform_fn.read(), chunk },
            );
            defer on_go.drop();
            return PromiseBuiltin.thenMethod(wait_p, &.{on_go});
        }

        return runTransformChunk(rs_col, xform_fn, chunk);
    }
};
