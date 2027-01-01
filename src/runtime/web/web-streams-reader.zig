// Native WHATWG Web Streams reader, locking, cancel, and BYOB operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreamReader = struct {
    const teeCancel = WebStreamOps.teeCancel;
    const tee = WebStreamOps.tee;

    fn acquireReader(col: *Collection, opt: V) V {
        const st = col.data.web_stream.?;
        if (st.kind != .readable) fail("getReader requires ReadableStream");
        var is_byob = false;
        if (!opt.isUndef() and !opt.isNil()) {
            if (!opt.isCol() or opt.asCol().kind != .object) {
                return Flow.throwError("TypeError", "getReader options must be an object");
            }

            if (opt.asCol().lookup("mode")) |sl| {
                if (!sl.*.isUndef()) {
                    if (sl.*.isStr() and std.mem.eql(u8, sl.asStr().bytes, "byob")) {
                        if (!st.r_is_bytes) return Flow.throwError(
                            "TypeError",
                            "Cannot use a BYOB reader with a non-byte ReadableStream",
                        );
                        is_byob = true;
                    } else return Flow.throwError("TypeError", "Invalid reader mode");
                }
            }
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
            if (state == .closed)
                PromiseBuiltin.resolvePromise(p.asCol(), .undef)
            else if (state == .errored)
                WebStreams.rejectHandled(p.asCol(), err_v.read())
            else {
                if (st_slot.*) |old| old.drop();
                st_slot.* = p.read().asCol();
            }
        } else {
            const state = if (comptime is_w) handle.w_state else handle.r_state;
            const err_v = if (comptime is_w) handle.w_error else handle.r_error;
            if (state == .closed) {
                PromiseBuiltin.resolvePromise(p.asCol(), .undef);
            } else if (state == .errored) {
                WebStreams.rejectHandled(p.asCol(), err_v.read());
            } else {
                WebStreams.rejectHandled(p.asCol(), Flow.makeNamedError("TypeError", str(if (comptime is_w)
                    "Writer lock was released"
                else
                    "Reader lock was released")));
            }
        }

        h_slot.* = p.asCol();
        return p.asCol().read();
    }

    fn acquireLock(col: *Collection, is_writer: bool) V {
        const st = col.data.web_stream.?;
        const expected: WebStreamObj.Kind = if (is_writer) .writable else .readable;
        if (st.kind != expected) {
            fail(if (is_writer)
                "getWriter requires WritableStream"
            else
                "getReader requires ReadableStream");
        }

        const locked_ptr = if (is_writer) &st.w_locked else &st.r_locked;
        if (locked_ptr.*) {
            return Flow.throwError("TypeError", if (is_writer)
                "WritableStream is locked to a writer"
            else
                "ReadableStream is locked to a reader");
        }

        locked_ptr.* = true;
        const slot = if (is_writer) &st.w_closed_p else &st.r_closed_p;
        if (slot.*) |old| {
            slot.* = null;
            old.drop();
        }

        const handle = WebStreamObj.create(if (is_writer) .writer else .reader);
        handle.owner = col.read().asCol();
        if (is_writer) {
            st.w_backpressure = !st.w_closing and st.w_state == .readable and
                StreamBp.writableDesiredSizeNum(st) <= 0.0;
        }

        return Collection.makeWebStream(handle);
    }

    fn releaseLock(handle: *WebStreamObj) V {
        if (handle.kind != .reader and handle.kind != .writer) {
            fail("unsupported WebStream releaseLock target");
        }

        const owner_col = handle.owner orelse return .undef;
        const st = owner_col.data.web_stream.?;
        const is_w = handle.kind == .writer;
        const err = Flow.makeNamedError("TypeError", str(if (is_w)
            "Writer lock was released"
        else
            "Reader lock was released"));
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

        const closed_opt = if (is_w)
            handle.w_closed_p
        else
            handle.r_closed_p;
        if (closed_opt) |cp| {
            if (cp.data.promise.?.status == .pending) WebStreams.rejectHandled(cp, err.read());
        }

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
        if (rs.t_is_transform and !reason.isUndef()) {
            rs.r_error.replace(reason.read());
        }

        WebStreams.finishCloseReadable(rs, true);
        if (tee_opt) |t| return teeCancel(t, tee_idx, reason);
        return WebStreams.callAsyncHook(cancel_fn, reason);
    }

    fn cancelDispatch(col: *Collection, reason: V) V {
        const ws = col.data.web_stream.?;
        if (ws.kind == .readable) {
            if (ws.r_locked) {
                return WebStreams.rejectType("Cannot cancel a locked ReadableStream");
            } else {
                return cancelReadableInternal(col, reason);
            }
        }

        if (ws.kind == .reader) {
            return cancelReadableInternal(
                ws.owner orelse return WebStreams.rejectType("Reader lock was released"),
                reason,
            );
        }

        fail("unsupported WebStream cancel target");
    }

    fn byobRespondOp(ws: *WebStreamObj, arg: V, comptime with_new_view: bool) V {
        if (ws.kind != .byob_req) fail("BYOB respond requires ReadableStreamBYOBRequest");
        if (ws.byob_responded) {
            return Flow.throwError("TypeError", "BYOB request has already been responded to");
        }

        const rs_col = ws.owner orelse return Flow.throwError("TypeError", "BYOB request is detached");
        const rs = rs_col.data.web_stream.?;
        const n: usize = if (comptime with_new_view)
            (WebStreams.viewMutSlice(arg) orelse return Flow.throwError(
                "TypeError",
                "view must be an ArrayBufferView",
            )).len
        else blk: {
            const raw = NumberBuiltin.toNumber(arg);
            if (!std.math.isFinite(raw) or raw < 0.0 or @trunc(raw) != raw) {
                return Flow.throwError("RangeError", "bytesWritten must be a non-negative integer");
            }

            break :blk @intFromFloat(@min(raw, 9007199254740991.0));
        };
        if (rs.r_state == .closed and rs.r_byob_reqs.items.len == 0) {
            if (n != 0) {
                return Flow.throwError("TypeError", "Cannot respond with non-zero bytes on a closed stream");
            }

            ws.byob_responded = true;
            ws.byob_view.replace(.undef);
            return .undef;
        }

        if (rs.r_byob_reqs.items.len == 0 or ws.byob_promise != rs.r_byob_reqs.items[0].promise) {
            return Flow.throwError("TypeError", "BYOB request is no longer active");
        }

        const head = rs.r_byob_reqs.items[0];
        if (n == 0) {
            if (!rs.r_close_requested) {
                return Flow.throwError("TypeError", "Response byteLength must be greater than 0");
            }
        } else if (n > WebStreams.viewMutSlice(head.view).?.len or (!with_new_view and
            n % WebStreams.viewElemSize(head.view) != 0)) return Flow.throwError(
            "RangeError",
            "Response byteLength is out of range or misaligned",
        );
        const req = rs.r_byob_reqs.orderedRemove(0);
        ws.byob_responded = true;
        ws.byob_view.replace(.undef);
        const out_v = if (n == 0 and req.is_auto)
            V.undef
        else if (comptime with_new_view)
            arg.read()
        else
            WebStreams.makeSubView(req.view, n);
        PromiseBuiltin.resolvePromise(req.promise, WebStreams.makeReadResult(out_v, n == 0));
        req.view.drop();
        req.promise.drop();
        if (n == 0) {
            WebStreams.finishCloseReadable(rs, false);
        } else if (rs.r_byob_reqs.items.len > 0) WebStreams.callPullIfNeeded(rs_col);
        return .undef;
    }

    fn byobRead(reader: *WebStreamObj, view_arg: V) V {
        const rs_col = reader.owner orelse return WebStreams.rejectType("Reader lock was released");
        const dst = WebStreams.viewMutSlice(view_arg) orelse
            return WebStreams.rejectType("view must be an ArrayBufferView");
        if (dst.len == 0) return WebStreams.rejectType("view must have a non-zero byteLength");
        const rs = rs_col.data.web_stream.?;
        if (rs.r_state == .errored) return WebStreams.rejectedPromise(rs.r_error.read());
        if (rs.r_queue.items.len > 0) {
            const es = WebStreams.viewElemSize(view_arg);
            const take = (@min(WebStreams.queueByteLen(rs), dst.len) / es) * es;
            if (take > 0) {
                _ = WebStreams.drainBytesInto(rs, dst[0..take]);
                if (rs.r_queue.items.len == 0 and rs.r_close_requested) {
                    WebStreams.finishCloseReadable(rs, false);
                } else {
                    StreamBp.onReadableDrained(rs_col);
                }

                return WebStreams.resolvedRead(WebStreams.makeSubView(view_arg, take), false);
            }

            if (rs.r_close_requested) {
                const err = Flow.makeNamedError("TypeError", str("Insufficient bytes to fill view"));
                defer err.drop();
                WebStreams.errorReadable(rs, err);
                return WebStreams.rejectedPromise(err.read());
            }
        }

        if (rs.r_state == .closed) {
            return WebStreams.resolvedRead(WebStreams.makeSubView(view_arg, 0), true);
        }

        const p = Collection.makePromise();
        rs.r_byob_reqs.append(
            allocator,
            .{ .view = view_arg.read(), .promise = p.read().asCol() },
        ) catch @panic("out of memory");
        WebStreams.callPullIfNeeded(rs_col);
        return p;
    }

    fn readerReadWithView(reader_col: *Collection, view_arg: V) V {
        const reader = reader_col.data.web_stream.?;
        if (reader.kind != .reader) fail("read requires ReadableStreamReader");
        if (reader.is_byob) return byobRead(reader, view_arg);
        const rs_col = reader.owner orelse return WebStreams.rejectType("Reader lock was released");
        const rs = rs_col.data.web_stream.?;
        if (rs.r_queue.items.len > 0) {
            return WebStreams.resolvedRead(StreamBp.dequeueReadableChunk(rs_col), false);
        }

        if (rs.r_state == .closed) return WebStreams.resolvedRead(.undef, true);
        if (rs.r_state == .errored) return WebStreams.rejectedPromise(rs.r_error.read());
        const p = Collection.makePromise();
        if (rs.r_is_bytes and rs.r_auto_alloc > 0) {
            const auto_v = BufferBuiltin.uint8New(&.{num(@floatFromInt(rs.r_auto_alloc))});
            rs.r_byob_reqs.append(
                allocator,
                .{ .view = auto_v, .promise = p.read().asCol(), .is_auto = true },
            ) catch @panic("out of memory");
        } else rs.r_read_reqs.append(allocator, p.read().asCol()) catch @panic("out of memory");
        WebStreams.callPullIfNeeded(rs_col);
        return p;
    }

    fn readerRead(reader_col: *Collection) V {
        return readerReadWithView(reader_col, .undef);
    }
};
