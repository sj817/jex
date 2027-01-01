// Native WHATWG Web Streams writer, writable pump, close/abort, and controller operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const PromiseBuiltin = _zls.PromiseBuiltin;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreamWriter = struct {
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

        if (is_close) {
            finishCloseWritable(ws);
        } else {
            StreamBp.subtractWritableSize(ws, done_sz);
        }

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
        if (req.is_close) {
            finishCloseWritable(ws);
        } else {
            StreamBp.subtractWritableSize(ws, req.size);
        }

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
            const res = if (req.is_close)
                fn_v.asCall().call(&.{})
            else
                fn_v.asCall().call(&.{ req.chunk, WebStreams.makeController(.w_ctrl, ws_col) });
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
                WebStreams.attach2(
                    res.asCol(),
                    writeStepOk,
                    writeStepErr,
                    &.{ V.makeCol(ws_col), V.makeCol(req.promise), boolean(req.is_close) },
                );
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
            .writable => if (ws.w_locked)
                WebStreams.rejectType("Cannot close a locked WritableStream")
            else
                enqueueWritable(col, .undef, true),
            .writer => enqueueWritable(
                ws.owner orelse return WebStreams.rejectType("Writer lock was released"),
                .undef,
                true,
            ),
            .r_ctrl => blk: {
                const owner = ws.owner orelse break :blk Flow.throwError(
                    "TypeError",
                    "Stream controller is detached",
                );
                const rs = owner.data.web_stream.?;
                if (rs.r_state != .readable or rs.r_close_requested) {
                    break :blk Flow.throwError("TypeError", "ReadableStream is already closed or errored");
                }

                WebStreams.requestCloseReadable(rs);
                break :blk .undef;
            },
            else => fail("unsupported WebStream close target"),
        };
    }

    fn abortDispatch(col: *Collection, reason: V) V {
        const ws = col.data.web_stream.?;
        if (ws.kind == .writable) {
            if (ws.w_locked) {
                return WebStreams.rejectType("Cannot abort a locked WritableStream");
            } else {
                return abortWritableInternal(col, reason);
            }
        }

        if (ws.kind == .writer) {
            return abortWritableInternal(
                ws.owner orelse return WebStreams.rejectType("Writer lock was released"),
                reason,
            );
        }

        fail("unsupported WebStream abort target");
    }

    fn writerWrite(writer_col: *Collection, chunk: V) V {
        const writer = writer_col.data.web_stream.?;
        if (writer.kind != .writer) fail("write requires WritableStreamDefaultWriter");
        return enqueueWritable(
            writer.owner orelse return WebStreams.rejectType("Writer lock was released"),
            chunk,
            false,
        );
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
        if (ctrl.kind == .r_ctrl or ctrl.kind == .t_ctrl) {
            WebStreams.errorReadable(owner.data.web_stream.?, reason);
        } else if (ctrl.kind == .w_ctrl) {
            errorWritable(owner.data.web_stream.?, reason);
        } else {
            fail("error requires stream controller");
        }

        return .undef;
    }
};
