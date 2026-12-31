// Native WHATWG Web Streams operations: reader/writer/controller ops, writable pump, transform hooks, pipeTo, pipeThrough, and tee.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const NumberBuiltin = _zls.NumberBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const TeeState = _zls.TeeState;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreamOps = struct {
    fn acquireReader(col: *Collection, opt: V) V {
        const st = col.data.web_stream.?;
        if (st.kind != .readable) fail("getReader requires ReadableStream");
        var is_byob = false;
        if (!opt.isUndef() and !opt.isNil()) {
            if (!opt.isCol() or opt.asCol().kind != .object) return Flow.throwError("TypeError", "getReader options must be an object");
            if (opt.asCol().lookup("mode")) |sl| if (!sl.*.isUndef()) {
                if (sl.*.isStr() and std.mem.eql(u8, sl.asStr().bytes, "byob")) {
                    if (!st.r_is_bytes) return Flow.throwError("TypeError", "Cannot use a BYOB reader with a non-byte ReadableStream");
                    is_byob = true;
                } else return Flow.throwError("TypeError", "Invalid reader mode");
            };
        }
        const reader_v = acquireLock(col, false);
        if (pending == null) reader_v.asCol().data.web_stream.?.is_byob = is_byob;
        return reader_v;
    }
    fn getClosedPromise(handle: *WebStreamObj, comptime is_w: bool) V {
        const h_slot = if (comptime is_w) &handle.w_closed_p else &handle.r_closed_p;
        if (h_slot.*) |cp| return cp.read();
        const p = Collection.makePromise();
        if (handle.owner) |o| {
            const st = o.data.web_stream.?;
            const state = if (comptime is_w) st.w_state else st.r_state;
            const err_v = if (comptime is_w) st.w_error else st.r_error;
            const st_slot = if (comptime is_w) &st.w_closed_p else &st.r_closed_p;
            if (state == .closed) PromiseBuiltin.resolvePromise(p.asCol(), .undef) else if (state == .errored) WebStreams.rejectHandled(p.asCol(), err_v.read()) else {
                if (st_slot.*) |old| old.drop();
                st_slot.* = p.read().asCol();
            }
        } else {
            const state = if (comptime is_w) handle.w_state else handle.r_state;
            const err_v = if (comptime is_w) handle.w_error else handle.r_error;
            if (state == .closed) PromiseBuiltin.resolvePromise(p.asCol(), .undef) else if (state == .errored) WebStreams.rejectHandled(p.asCol(), err_v.read()) else WebStreams.rejectHandled(p.asCol(), Flow.makeNamedError("TypeError", str(if (comptime is_w) "Writer lock was released" else "Reader lock was released")));
        }
        h_slot.* = p.asCol();
        return p.asCol().read();
    }
    fn acquireLock(col: *Collection, is_writer: bool) V {
        const st = col.data.web_stream.?;
        const expected: WebStreamObj.Kind = if (is_writer) .writable else .readable;
        if (st.kind != expected) fail(if (is_writer) "getWriter requires WritableStream" else "getReader requires ReadableStream");
        const locked_ptr = if (is_writer) &st.w_locked else &st.r_locked;
        if (locked_ptr.*) return Flow.throwError("TypeError", if (is_writer) "WritableStream is locked to a writer" else "ReadableStream is locked to a reader");
        locked_ptr.* = true;
        const slot = if (is_writer) &st.w_closed_p else &st.r_closed_p;
        if (slot.*) |old| {
            slot.* = null;
            old.drop();
        }
        const handle = WebStreamObj.create(if (is_writer) .writer else .reader);
        handle.owner = col.read().asCol();
        if (is_writer) st.w_backpressure = !st.w_closing and st.w_state == .readable and StreamBp.writableDesiredSizeNum(st) <= 0.0;
        return Collection.makeWebStream(handle);
    }
    fn releaseLock(handle: *WebStreamObj) V {
        if (handle.kind != .reader and handle.kind != .writer) fail("unsupported WebStream releaseLock target");
        const owner_col = handle.owner orelse return .undef;
        const st = owner_col.data.web_stream.?;
        const is_w = handle.kind == .writer;
        const err = Flow.makeNamedError("TypeError", str(if (is_w) "Writer lock was released" else "Reader lock was released"));
        defer err.drop();
        if (is_w) {
            st.w_locked = false;
            handle.w_state = st.w_state;
            if (st.w_state == .errored) handle.w_error.replace(st.w_error.read());
            StreamBp.releaseWriterReady(handle, st, err);
        } else {
            st.r_locked = false;
            handle.r_state = st.r_state;
            if (st.r_state == .errored) handle.r_error.replace(st.r_error.read());
            WebStreams.settleReadReqs(&st.r_read_reqs, err);
            WebStreams.settleByobReqs(&st.r_byob_reqs, err, false);
        }
        const st_slot = if (is_w) &st.w_closed_p else &st.r_closed_p;
        if (st_slot.*) |cp| {
            st_slot.* = null;
            cp.drop();
        }
        if (if (is_w) handle.w_closed_p else handle.r_closed_p) |cp| if (cp.data.promise.?.status == .pending) WebStreams.rejectHandled(cp, err.read());
        handle.owner = null;
        owner_col.drop();
        return .undef;
    }
    fn cancelReadableInternal(rs_col: *Collection, reason: V) V {
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state == .closed) return WebStreams.resolvedUndef();
        if (rs.r_state == .errored) return WebStreams.rejectedPromise(rs.r_error.read());
        var saved_q = rs.r_queue;
        rs.r_queue = .empty;
        RtHelpers.dropList(&saved_q);
        StreamBp.clearReadableQueueSizes(rs);
        const cancel_fn = rs.r_cancel_fn;
        rs.r_cancel_fn = .undef;
        defer cancel_fn.drop();
        const tee_opt = rs.tee;
        const tee_idx = rs.tee_idx;
        if (rs.t_is_transform and !reason.isUndef()) rs.r_error.replace(reason.read());
        WebStreams.finishCloseReadable(rs, true);
        if (tee_opt) |t| return teeCancel(t, tee_idx, reason);
        return WebStreams.callAsyncHook(cancel_fn, reason);
    }
    fn cancelDispatch(col: *Collection, reason: V) V {
        const ws = col.data.web_stream.?;
        if (ws.kind == .readable) return if (ws.r_locked) WebStreams.rejectType("Cannot cancel a locked ReadableStream") else cancelReadableInternal(col, reason);
        if (ws.kind == .reader) return cancelReadableInternal(ws.owner orelse return WebStreams.rejectType("Reader lock was released"), reason);
        fail("unsupported WebStream cancel target");
    }
    fn byobRespondOp(ws: *WebStreamObj, arg: V, comptime with_new_view: bool) V {
        if (ws.kind != .byob_req) fail("BYOB respond requires ReadableStreamBYOBRequest");
        if (ws.byob_responded) return Flow.throwError("TypeError", "BYOB request has already been responded to");
        const rs_col = ws.owner orelse return Flow.throwError("TypeError", "BYOB request is detached");
        const rs = rs_col.data.web_stream.?;
        const n: usize = if (comptime with_new_view) (WebStreams.viewMutSlice(arg) orelse return Flow.throwError("TypeError", "view must be an ArrayBufferView")).len else blk: {
            const raw = NumberBuiltin.toNumber(arg);
            if (!std.math.isFinite(raw) or raw < 0.0 or @trunc(raw) != raw) return Flow.throwError("RangeError", "bytesWritten must be a non-negative integer");
            break :blk @intFromFloat(@min(raw, 9007199254740991.0));
        };
        if (rs.r_state == .closed and rs.r_byob_reqs.items.len == 0) {
            if (n != 0) return Flow.throwError("TypeError", "Cannot respond with non-zero bytes on a closed stream");
            ws.byob_responded = true;
            ws.byob_view.replace(.undef);
            return .undef;
        }
        if (rs.r_byob_reqs.items.len == 0 or ws.byob_promise != rs.r_byob_reqs.items[0].promise) return Flow.throwError("TypeError", "BYOB request is no longer active");
        const head = rs.r_byob_reqs.items[0];
        if (n == 0) {
            if (!rs.r_close_requested) return Flow.throwError("TypeError", "Response byteLength must be greater than 0");
        } else if (n > WebStreams.viewMutSlice(head.view).?.len or (!with_new_view and n % WebStreams.viewElemSize(head.view) != 0)) return Flow.throwError("RangeError", "Response byteLength is out of range or misaligned");
        const req = rs.r_byob_reqs.orderedRemove(0);
        ws.byob_responded = true;
        ws.byob_view.replace(.undef);
        const out_v = if (n == 0 and req.is_auto) V.undef else if (comptime with_new_view) arg.read() else WebStreams.makeSubView(req.view, n);
        PromiseBuiltin.resolvePromise(req.promise, WebStreams.makeReadResult(out_v, n == 0));
        req.view.drop();
        req.promise.drop();
        if (n == 0) WebStreams.finishCloseReadable(rs, false) else if (rs.r_byob_reqs.items.len > 0) WebStreams.callPullIfNeeded(rs_col);
        return .undef;
    }
    fn byobRead(reader: *WebStreamObj, view_arg: V) V {
        const rs_col = reader.owner orelse return WebStreams.rejectType("Reader lock was released");
        const dst = WebStreams.viewMutSlice(view_arg) orelse return WebStreams.rejectType("view must be an ArrayBufferView");
        if (dst.len == 0) return WebStreams.rejectType("view must have a non-zero byteLength");
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state == .errored) return WebStreams.rejectedPromise(rs.r_error.read());
        if (rs.r_queue.items.len > 0) {
            const es = WebStreams.viewElemSize(view_arg);
            const take = (@min(WebStreams.queueByteLen(rs), dst.len) / es) * es;
            if (take > 0) {
                _ = WebStreams.drainBytesInto(rs, dst[0..take]);
                if (rs.r_queue.items.len == 0 and rs.r_close_requested) WebStreams.finishCloseReadable(rs, false) else StreamBp.onReadableDrained(rs_col);
                return WebStreams.resolvedRead(WebStreams.makeSubView(view_arg, take), false);
            }
            if (rs.r_close_requested) {
                const err = Flow.makeNamedError("TypeError", str("Insufficient bytes to fill view"));
                defer err.drop();
                WebStreams.errorReadable(rs, err);
                return WebStreams.rejectedPromise(err.read());
            }
        }
        if (rs.r_state == .closed) return WebStreams.resolvedRead(WebStreams.makeSubView(view_arg, 0), true);
        const p = Collection.makePromise();
        rs.r_byob_reqs.append(allocator, .{ .view = view_arg.read(), .promise = p.read().asCol() }) catch @panic("out of memory");
        WebStreams.callPullIfNeeded(rs_col);
        return p;
    }
    fn readerReadWithView(reader_col: *Collection, view_arg: V) V {
        const reader = reader_col.data.web_stream.?;
        if (reader.kind != .reader) fail("read requires ReadableStreamReader");
        if (reader.is_byob) return byobRead(reader, view_arg);
        const rs_col = reader.owner orelse return WebStreams.rejectType("Reader lock was released");
        const rs = rs_col.data.web_stream.?;
        if (rs.r_queue.items.len > 0) return WebStreams.resolvedRead(StreamBp.dequeueReadableChunk(rs_col), false);
        if (rs.r_state == .closed) return WebStreams.resolvedRead(.undef, true);
        if (rs.r_state == .errored) return WebStreams.rejectedPromise(rs.r_error.read());
        const p = Collection.makePromise();
        if (rs.r_is_bytes and rs.r_auto_alloc > 0) {
            const auto_v = BufferBuiltin.uint8New(&.{num(@floatFromInt(rs.r_auto_alloc))});
            rs.r_byob_reqs.append(allocator, .{ .view = auto_v, .promise = p.read().asCol(), .is_auto = true }) catch @panic("out of memory");
        } else rs.r_read_reqs.append(allocator, p.read().asCol()) catch @panic("out of memory");
        WebStreams.callPullIfNeeded(rs_col);
        return p;
    }
    fn readerRead(reader_col: *Collection) V {
        return readerReadWithView(reader_col, .undef);
    }
    fn finishCloseWritable(ws: *WebStreamObj) void {
        if (ws.w_state != .readable) return;
        ws.w_state = .closed;
        ws.w_closing = false;
        StreamBp.onWritableClosed(ws);
        WebStreams.settleClosedSlot(&ws.w_closed_p, null);
        inline for (.{ &ws.w_write_fn, &ws.w_close_fn, &ws.w_abort_fn, &ws.w_size_fn }) |s| s.replace(.undef);
    }
    fn errorWritable(ws: *WebStreamObj, reason: V) void {
        if (ws.w_state != .readable) return;
        ws.w_state = .errored;
        ws.w_closing = false;
        ws.w_error.replace(reason.read());
        var saved_wq = ws.w_queue;
        ws.w_queue = .empty;
        for (saved_wq.items) |req| {
            req.chunk.drop();
            PromiseBuiltin.rejectPromise(req.promise, reason.read());
            req.promise.drop();
        }
        saved_wq.deinit(allocator);
        StreamBp.onWritableErrored(ws, reason);
        WebStreams.settleClosedSlot(&ws.w_closed_p, reason);
        inline for (.{ &ws.w_write_fn, &ws.w_close_fn, &ws.w_abort_fn, &ws.w_size_fn }) |s| s.replace(.undef);
    }
    fn writeStepOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ws_col = frame.env[0].asCol();
        const req_p = frame.env[1].asCol();
        const is_close = frame.env[2].asBool();
        const ws = ws_col.data.web_stream.?;
        const done_sz = ws.w_in_flight_size;
        ws.w_in_flight = false;
        ws.w_in_flight_size = 0.0;
        if (ws.w_state == .errored) {
            PromiseBuiltin.rejectPromise(req_p, ws.w_error.read());
            return .undef;
        }
        if (is_close) finishCloseWritable(ws) else StreamBp.subtractWritableSize(ws, done_sz);
        PromiseBuiltin.resolvePromise(req_p, .undef);
        if (!is_close) pumpWritable(ws_col);
        return .undef;
    }
    fn writeStepErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        const ws = frame.env[0].asCol().data.web_stream.?;
        ws.w_in_flight = false;
        ws.w_in_flight_size = 0.0;
        PromiseBuiltin.rejectPromise(frame.env[1].asCol(), reason.read());
        errorWritable(ws, reason);
        return .undef;
    }
    fn finishWriteReq(ws: *WebStreamObj, req: WebStreamObj.WriteReq) void {
        if (req.is_close) finishCloseWritable(ws) else StreamBp.subtractWritableSize(ws, req.size);
        PromiseBuiltin.resolvePromise(req.promise, .undef);
        req.promise.drop();
    }
    fn pumpWritable(ws_col: *Collection) void {
        const ws = ws_col.data.web_stream.?;
        while (!ws.w_in_flight and ws.w_started and ws.w_state == .readable and ws.w_queue.items.len > 0) {
            const req = ws.w_queue.orderedRemove(0);
            const hook = if (req.is_close) ws.w_close_fn else ws.w_write_fn;
            if (!hook.isCall()) {
                req.chunk.drop();
                finishWriteReq(ws, req);
                continue;
            }
            const fn_v = hook.read();
            defer fn_v.drop();
            const res = if (req.is_close) fn_v.asCall().call(&.{}) else fn_v.asCall().call(&.{ req.chunk, WebStreams.makeController(.w_ctrl, ws_col) });
            if (pending != null) {
                res.drop();
                const err = Flow.caught();
                defer err.drop();
                PromiseBuiltin.rejectPromise(req.promise, err.read());
                req.promise.drop();
                errorWritable(ws, err);
                return;
            }
            if (res.isCol() and res.asCol().kind == .promise) {
                ws.w_in_flight = true;
                ws.w_in_flight_size = req.size;
                WebStreams.attach2(res.asCol(), writeStepOk, writeStepErr, &.{ .{ .collection = ws_col }, .{ .collection = req.promise }, boolean(req.is_close) });
                res.drop();
                req.promise.drop();
                return;
            }
            res.drop();
            finishWriteReq(ws, req);
        }
    }
    fn enqueueWritable(ws_col: *Collection, chunk: V, is_close: bool) V {
        return StreamBp.enqueueWritable(ws_col, chunk, is_close);
    }
    fn abortWritableInternal(ws_col: *Collection, reason: V) V {
        const ws = ws_col.data.web_stream.?;
        if (ws.w_state == .closed) return WebStreams.resolvedUndef();
        if (ws.w_state == .errored) return WebStreams.rejectedPromise(ws.w_error.read());
        const abort_fn = ws.w_abort_fn;
        ws.w_abort_fn = .undef;
        defer abort_fn.drop();
        errorWritable(ws, reason);
        return WebStreams.callAsyncHook(abort_fn, reason);
    }
    fn closeDispatch(col: *Collection) V {
        const ws = col.data.web_stream.?;
        return switch (ws.kind) {
            .writable => if (ws.w_locked) WebStreams.rejectType("Cannot close a locked WritableStream") else enqueueWritable(col, .undef, true),
            .writer => enqueueWritable(ws.owner orelse return WebStreams.rejectType("Writer lock was released"), .undef, true),
            .r_ctrl => blk: {
                const owner = ws.owner orelse break :blk Flow.throwError("TypeError", "Stream controller is detached");
                const rs = owner.data.web_stream.?;
                if (rs.r_state != .readable or rs.r_close_requested) break :blk Flow.throwError("TypeError", "ReadableStream is already closed or errored");
                WebStreams.requestCloseReadable(rs);
                break :blk .undef;
            },
            else => fail("unsupported WebStream close target"),
        };
    }
    fn abortDispatch(col: *Collection, reason: V) V {
        const ws = col.data.web_stream.?;
        if (ws.kind == .writable) return if (ws.w_locked) WebStreams.rejectType("Cannot abort a locked WritableStream") else abortWritableInternal(col, reason);
        if (ws.kind == .writer) return abortWritableInternal(ws.owner orelse return WebStreams.rejectType("Writer lock was released"), reason);
        fail("unsupported WebStream abort target");
    }
    fn writerWrite(writer_col: *Collection, chunk: V) V {
        const writer = writer_col.data.web_stream.?;
        if (writer.kind != .writer) fail("write requires WritableStreamDefaultWriter");
        return enqueueWritable(writer.owner orelse return WebStreams.rejectType("Writer lock was released"), chunk, false);
    }
    fn ctrlEnqueue(ctrl: *WebStreamObj, chunk: V) V {
        return StreamBp.ctrlEnqueue(ctrl, chunk);
    }
    fn ctrlTerminate(ctrl: *WebStreamObj) V {
        if (ctrl.kind != .t_ctrl) fail("terminate requires TransformStreamDefaultController");
        if (ctrl.owner) |owner| WebStreams.requestCloseReadable(owner.data.web_stream.?);
        return .undef;
    }
    fn ctrlError(ctrl: *WebStreamObj, reason: V) V {
        const owner = ctrl.owner orelse return .undef;
        if (ctrl.kind == .r_ctrl or ctrl.kind == .t_ctrl) WebStreams.errorReadable(owner.data.web_stream.?, reason) else if (ctrl.kind == .w_ctrl) errorWritable(owner.data.web_stream.?, reason) else fail("error requires stream controller");
        return .undef;
    }
    fn transformErrTap(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        WebStreams.errorReadable(frame.env[0].asCol().data.web_stream.?, reason);
        pending = reason;
        return .undef;
    }
    fn transformFlushOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        WebStreams.requestCloseReadable(frame.env[0].asCol().data.web_stream.?);
        return .undef;
    }
    fn wrapTransformResult(rs_col: *Collection, res: V, is_flush: bool) V {
        const rs = rs_col.data.web_stream.?;
        if (pending != null) {
            res.drop();
            const err = Flow.caught();
            WebStreams.errorReadable(rs, err);
            pending = err;
            return .undef;
        }
        if (res.isCol() and res.asCol().kind == .promise) {
            defer res.drop();
            const on_r = Callable.make(transformErrTap, 1, 0, &.{rs_col.read()});
            defer on_r.drop();
            if (!is_flush) return PromiseBuiltin.thenMethod(res, &.{ .undef, on_r });
            const on_f = Callable.make(transformFlushOk, 1, 0, &.{rs_col.read()});
            defer on_f.drop();
            return PromiseBuiltin.thenMethod(res, &.{ on_f, on_r });
        }
        res.drop();
        if (is_flush) WebStreams.requestCloseReadable(rs);
        return .undef;
    }
    fn transformWriteFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        return StreamBp.transformWrite(frame.env[0].asCol(), frame.env[1], Builtins.arg(frame.args, 0));
    }
    fn transformFlushFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rs_col = frame.env[0].asCol();
        if (frame.env[1].isCall()) return wrapTransformResult(rs_col, frame.env[1].asCall().call(&.{WebStreams.makeController(.t_ctrl, rs_col)}), true);
        WebStreams.requestCloseReadable(rs_col.data.web_stream.?);
        return .undef;
    }
    fn transformAbortFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        WebStreams.errorReadable(frame.env[0].asCol().data.web_stream.?, reason);
        return .undef;
    }
    fn attachTransformHooks(ws: *WebStreamObj, rs_col: *Collection, xform_fn: V, flush_fn: V) void {
        ws.w_write_fn = Callable.make(transformWriteFn, 2, 0, &.{ rs_col.read(), xform_fn.read() });
        ws.w_close_fn = Callable.make(transformFlushFn, 0, 0, &.{ rs_col.read(), flush_fn.read() });
        ws.w_abort_fn = Callable.make(transformAbortFn, 1, 0, &.{rs_col.read()});
    }
    fn pipeFinish(st: *Collection, err_opt: ?V) void {
        if (st.items[6].asBool()) {
            if (err_opt) |e| e.drop();
            return;
        }
        st.items[6] = boolean(true);
        if (st.items[0].isCol()) _ = releaseLock(st.items[0].asCol().data.web_stream.?);
        if (st.items[1].isCol()) _ = releaseLock(st.items[1].asCol().data.web_stream.?);
        const out_p = st.items[2].read().asCol();
        defer out_p.drop();
        for (0..3) |i| st.items[i].replace(.undef);
        if (err_opt) |e| PromiseBuiltin.rejectPromise(out_p, e) else PromiseBuiltin.resolvePromise(out_p, .undef);
    }
    fn pipeAfterErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        pipeFinish(frame.env[0].asCol(), if (frame.env.len > 1) frame.env[1].read() else null);
        return .undef;
    }
    fn pipeCloseErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        pipeFinish(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn pipeFailWith(st: *Collection, reason: V, abort_writer: bool) void {
        if (st.items[6].asBool()) {
            reason.drop();
            return;
        }
        if (st.items[if (abort_writer) @as(usize, 4) else 5].asBool()) return pipeFinish(st, reason);
        const p = if (abort_writer) abortDispatch(st.items[1].asCol(), reason) else cancelDispatch(st.items[0].asCol(), reason);
        defer p.drop();
        WebStreams.attach2(p.asCol(), pipeAfterErr, pipeAfterErr, &.{ .{ .collection = st }, reason });
        reason.drop();
    }
    fn pipeOnWriteOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        pipeStep(frame.env[0].asCol());
        return .undef;
    }
    fn pipeOnErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        pipeFailWith(frame.env[0].asCol(), Builtins.arg(frame.args, 0), frame.env[1].asBool());
        return .undef;
    }
    fn pipeOnReadOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].asCol();
        if (st.items[6].asBool()) return .undef;
        if (res.asCol().lookup("done").?.*.truthy()) {
            if (st.items[3].asBool()) {
                pipeFinish(st, null);
                return .undef;
            }
            const cp = closeDispatch(st.items[1].asCol());
            defer cp.drop();
            WebStreams.attach2(cp.asCol(), pipeAfterErr, pipeCloseErr, &.{.{ .collection = st }});
            return .undef;
        }
        const wp = writerWrite(st.items[1].asCol(), res.asCol().lookup("value").?.*);
        defer wp.drop();
        WebStreams.attach2(wp.asCol(), pipeOnWriteOk, pipeOnErr, &.{ .{ .collection = st }, boolean(false) });
        return .undef;
    }
    fn pipeStep(st: *Collection) void {
        if (st.items[6].asBool()) return;
        const dst = st.items[1].asCol().data.web_stream.?.owner.?.data.web_stream.?;
        if (dst.w_state == .errored) return pipeFailWith(st, dst.w_error.read(), false);
        if (dst.w_state == .closed or dst.w_closing) return pipeFailWith(st, Flow.makeNamedError("TypeError", str("Cannot pipe to a closed WritableStream")), false);
        const rp = readerRead(st.items[0].asCol());
        defer rp.drop();
        WebStreams.attach2(rp.asCol(), pipeOnReadOk, pipeOnErr, &.{ .{ .collection = st }, boolean(true) });
    }
    fn pipeToInternal(src_col: *Collection, dst_col: *Collection, opts: V) V {
        const reader_v = acquireLock(src_col, false);
        if (pending != null) return WebStreams.rejectedPromise(Flow.caught());
        const writer_v = acquireLock(dst_col, true);
        if (pending != null) {
            _ = releaseLock(reader_v.asCol().data.web_stream.?);
            reader_v.drop();
            return WebStreams.rejectedPromise(Flow.caught());
        }
        const out_p = Collection.makePromise();
        const st = Collection.make(true, &.{ reader_v, writer_v, out_p.read(), boolean(NodeStream.optBool(opts, "preventClose", false)), boolean(NodeStream.optBool(opts, "preventAbort", false)), boolean(NodeStream.optBool(opts, "preventCancel", false)), boolean(false) });
        defer st.drop();
        pipeStep(st.asCol());
        return out_p;
    }
    fn pipeTo(src_col: *Collection, args: []const V) V {
        if (src_col.data.web_stream.?.kind != .readable) fail("pipeTo requires ReadableStream");
        const dst = Builtins.arg(args, 0);
        if (!dst.isCol() or dst.asCol().kind != .web_stream or dst.asCol().data.web_stream.?.kind != .writable) return WebStreams.rejectType("pipeTo destination must be a WritableStream");
        return pipeToInternal(src_col, dst.asCol(), Builtins.arg(args, 1));
    }
    fn pipeThrough(src_col: *Collection, args: []const V) V {
        const src = src_col.data.web_stream.?;
        if (src.kind != .readable) fail("pipeThrough requires ReadableStream");
        const pair = Builtins.arg(args, 0);
        const is_xform = pair.isCol() and pair.asCol().kind == .web_stream and (pair.asCol().data.web_stream.?.kind == .transform or pair.asCol().data.web_stream.?.kind == .compression or pair.asCol().data.web_stream.?.kind == .decompression);
        if (!pair.isCol() or (pair.asCol().kind != .object and !is_xform)) return Flow.throwError("TypeError", "pipeThrough requires a { readable, writable } transform object");
        const r_v = Collection.getBorrowed(pair, str("readable"));
        const w_v = Collection.getBorrowed(pair, str("writable"));
        defer w_v.drop();
        if (!r_v.isCol() or r_v.asCol().kind != .web_stream or r_v.asCol().data.web_stream.?.kind != .readable or !w_v.isCol() or w_v.asCol().kind != .web_stream or w_v.asCol().data.web_stream.?.kind != .writable) {
            r_v.drop();
            return Flow.throwError("TypeError", "pipeThrough requires valid readable and writable streams");
        }
        if (src.r_locked or w_v.asCol().data.web_stream.?.w_locked) {
            r_v.drop();
            return Flow.throwError("TypeError", "Cannot pipeThrough locked stream");
        }
        const pipe_p = pipeToInternal(src_col, w_v.asCol(), Builtins.arg(args, 1));
        defer pipe_p.drop();
        PromiseBuiltin.attachReaction(pipe_p.asCol(), .{ .on_rejected = .{ .callable = .{ .code = WebStreams.resolveUndefFn, .arity = 1, .named = 0, .env = null } } });
        return r_v;
    }
    fn cloneChunk(v: V) V {
        if (v.isCol() and v.asCol().kind == .bytes) {
            const bv = v.asCol().data.bytes.?;
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, bv.slice()) catch @panic("out of memory"), bv.is_buffer);
        }
        return v.read();
    }
    fn teeOnReadOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const b0 = frame.env[0];
        const b1 = frame.env[1];
        const t = (if (b0.isCol()) b0.asCol().data.web_stream.?.tee else if (b1.isCol()) b1.asCol().data.web_stream.?.tee else null) orelse return .undef;
        t.reading = false;
        if (res.asCol().lookup("done").?.*.truthy()) {
            inline for (.{ b0, b1 }, 0..) |bv, idx| if (bv.isCol() and !t.canceled[idx]) WebStreams.requestCloseReadable(bv.asCol().data.web_stream.?);
            WebStreams.settleClosedSlot(&t.cancel_p, null);
            return .undef;
        }
        const val = res.asCol().lookup("value").?.*;
        inline for (.{ b0, b1 }, 0..) |bv, idx| if (bv.isCol() and !t.canceled[idx]) {
            const br = bv.asCol().data.web_stream.?;
            if (br.r_state == .readable and !br.r_close_requested) WebStreams.enqueueChunk(br, if (idx == 0) val.read() else cloneChunk(val));
        };
        if ((b0.isCol() and !t.canceled[0] and b0.asCol().data.web_stream.?.r_read_reqs.items.len > 0) or (b1.isCol() and !t.canceled[1] and b1.asCol().data.web_stream.?.r_read_reqs.items.len > 0)) teePull(t);
        return .undef;
    }
    fn teeOnReadErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        const b0 = frame.env[0];
        const b1 = frame.env[1];
        const t = (if (b0.isCol()) b0.asCol().data.web_stream.?.tee else if (b1.isCol()) b1.asCol().data.web_stream.?.tee else null) orelse return .undef;
        t.reading = false;
        inline for (.{ b0, b1 }) |bv| if (bv.isCol()) WebStreams.errorReadable(bv.asCol().data.web_stream.?, reason);
        return .undef;
    }
    fn teePull(t: *TeeState) void {
        if (t.reading) return;
        const rc = t.reader_col orelse return;
        t.reading = true;
        const b0: V = if (t.branch_col[0]) |c| .{ .collection = c } else .undef;
        const b1: V = if (t.branch_col[1]) |c| .{ .collection = c } else .undef;
        const rp = readerRead(rc);
        defer rp.drop();
        WebStreams.attach2(rp.asCol(), teeOnReadOk, teeOnReadErr, &.{ b0, b1 });
    }
    fn teeCancel(t: *TeeState, idx: u1, reason: V) V {
        t.canceled[idx] = true;
        t.reasons[idx].replace(reason.read());
        if (t.cancel_p == null) t.cancel_p = Collection.makePromise().asCol();
        const ret = t.cancel_p.?.read();
        if (t.canceled[0] and t.canceled[1]) {
            if (t.reader_col) |rc| {
                const pair = Collection.make(true, &.{ t.reasons[0].read(), t.reasons[1].read() });
                defer pair.drop();
                PromiseBuiltin.resolvePromise(t.cancel_p.?, cancelDispatch(rc, pair));
            } else PromiseBuiltin.resolvePromise(t.cancel_p.?, .undef);
        }
        return ret;
    }
    fn tee(src_col: *Collection) V {
        if (src_col.data.web_stream.?.kind != .readable) fail("tee requires ReadableStream");
        const reader_v = acquireLock(src_col, false);
        if (pending != null) return .undef;
        const t = allocator.create(TeeState) catch @panic("out of memory");
        t.* = .{ .reader_col = reader_v.asCol() };
        var branches: [2]V = undefined;
        for (0..2) |i| {
            const b = WebStreamObj.create(.readable);
            b.r_started = true;
            b.tee = t;
            b.tee_idx = @intCast(i);
            branches[i] = Collection.makeWebStream(b);
            t.branch_col[i] = branches[i].asCol();
        }
        return Collection.make(true, &branches);
    }
};
