// Native WHATWG Web Streams operations: reader/writer/controller ops, writable pump, transform
// hooks, pipeTo, pipeThrough, and tee.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const PromiseBuiltin = _zls.PromiseBuiltin;
const StreamBp = _zls.StreamBp;
const TeeState = _zls.TeeState;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamReader = _zls.WebStreamReader;
const WebStreamWriter = _zls.WebStreamWriter;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreamOps = struct {
    const acquireReader = WebStreamReader.acquireReader;
    const getClosedPromise = WebStreamReader.getClosedPromise;
    const acquireLock = WebStreamReader.acquireLock;
    const releaseLock = WebStreamReader.releaseLock;
    const cancelReadableInternal = WebStreamReader.cancelReadableInternal;
    const cancelDispatch = WebStreamReader.cancelDispatch;
    const byobRespondOp = WebStreamReader.byobRespondOp;
    const byobRead = WebStreamReader.byobRead;
    const readerReadWithView = WebStreamReader.readerReadWithView;
    const readerRead = WebStreamReader.readerRead;
    const finishCloseWritable = WebStreamWriter.finishCloseWritable;
    const errorWritable = WebStreamWriter.errorWritable;
    const writeStepOk = WebStreamWriter.writeStepOk;
    const writeStepErr = WebStreamWriter.writeStepErr;
    const finishWriteReq = WebStreamWriter.finishWriteReq;
    const pumpWritable = WebStreamWriter.pumpWritable;
    const enqueueWritable = WebStreamWriter.enqueueWritable;
    const abortWritableInternal = WebStreamWriter.abortWritableInternal;
    const closeDispatch = WebStreamWriter.closeDispatch;
    const abortDispatch = WebStreamWriter.abortDispatch;
    const writerWrite = WebStreamWriter.writerWrite;
    const ctrlEnqueue = WebStreamWriter.ctrlEnqueue;
    const ctrlTerminate = WebStreamWriter.ctrlTerminate;
    const ctrlError = WebStreamWriter.ctrlError;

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
        if (frame.env[1].isCall()) {
            return wrapTransformResult(
                rs_col,
                frame.env[1].asCall().call(&.{WebStreams.makeController(.t_ctrl, rs_col)}),
                true,
            );
        }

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
        if (err_opt) |e| {
            PromiseBuiltin.rejectPromise(out_p, e);
        } else {
            PromiseBuiltin.resolvePromise(out_p, .undef);
        }
    }

    fn pipeAfterErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        pipeFinish(frame.env[0].asCol(), if (frame.env.len > 1)
            frame.env[1].read()
        else
            null);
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

        if (st.items[
            if (abort_writer)
                @as(usize, 4)
            else
                5
        ].asBool()) {
            return pipeFinish(st, reason);
        }

        const p = if (abort_writer)
            abortDispatch(st.items[1].asCol(), reason)
        else
            cancelDispatch(st.items[0].asCol(), reason);
        defer p.drop();
        WebStreams.attach2(p.asCol(), pipeAfterErr, pipeAfterErr, &.{ V.makeCol(st), reason });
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
            WebStreams.attach2(cp.asCol(), pipeAfterErr, pipeCloseErr, &.{V.makeCol(st)});
            return .undef;
        }

        const wp = writerWrite(st.items[1].asCol(), res.asCol().lookup("value").?.*);
        defer wp.drop();
        WebStreams.attach2(wp.asCol(), pipeOnWriteOk, pipeOnErr, &.{ V.makeCol(st), boolean(false) });
        return .undef;
    }

    fn pipeStep(st: *Collection) void {
        if (st.items[6].asBool()) return;
        const dst = st.items[1].asCol().data.web_stream.?.owner.?.data.web_stream.?;
        if (dst.w_state == .errored) return pipeFailWith(st, dst.w_error.read(), false);
        if (dst.w_state == .closed or dst.w_closing) {
            return pipeFailWith(
                st,
                Flow.makeNamedError("TypeError", str("Cannot pipe to a closed WritableStream")),
                false,
            );
        }

        const rp = readerRead(st.items[0].asCol());
        defer rp.drop();
        WebStreams.attach2(rp.asCol(), pipeOnReadOk, pipeOnErr, &.{ V.makeCol(st), boolean(true) });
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
        const st = Collection.make(
            true,
            &.{ reader_v, writer_v, out_p.read(), boolean(NodeStream.optBool(
                opts,
                "preventClose",
                false,
            )), boolean(NodeStream.optBool(opts, "preventAbort", false)), boolean(NodeStream.optBool(
                opts,
                "preventCancel",
                false,
            )), boolean(false) },
        );
        defer st.drop();
        pipeStep(st.asCol());
        return out_p;
    }

    fn pipeTo(src_col: *Collection, args: []const V) V {
        if (src_col.data.web_stream.?.kind != .readable) fail("pipeTo requires ReadableStream");
        const dst = Builtins.arg(args, 0);
        if (!dst.isCol() or dst.asCol().kind != .web_stream or
            dst.asCol().data.web_stream.?.kind != .writable)
        {
            return WebStreams.rejectType("pipeTo destination must be a WritableStream");
        }

        return pipeToInternal(src_col, dst.asCol(), Builtins.arg(args, 1));
    }

    fn pipeThrough(src_col: *Collection, args: []const V) V {
        const src = src_col.data.web_stream.?;
        if (src.kind != .readable) fail("pipeThrough requires ReadableStream");
        const pair = Builtins.arg(args, 0);
        const is_xform = pair.isCol() and pair.asCol().kind == .web_stream and
            (pair.asCol().data.web_stream.?.kind == .transform or
                pair.asCol().data.web_stream.?.kind == .compression or
                pair.asCol().data.web_stream.?.kind == .decompression);
        if (!pair.isCol() or (pair.asCol().kind != .object and !is_xform)) {
            return Flow.throwError(
                "TypeError",
                "pipeThrough requires a { readable, writable } transform object",
            );
        }

        const r_v = Collection.getBorrowed(pair, str("readable"));
        const w_v = Collection.getBorrowed(pair, str("writable"));
        defer w_v.drop();
        if (!r_v.isCol() or r_v.asCol().kind != .web_stream or
            r_v.asCol().data.web_stream.?.kind != .readable or !w_v.isCol() or
            w_v.asCol().kind != .web_stream or w_v.asCol().data.web_stream.?.kind != .writable)
        {
            r_v.drop();
            return Flow.throwError("TypeError", "pipeThrough requires valid readable and writable streams");
        }

        if (src.r_locked or w_v.asCol().data.web_stream.?.w_locked) {
            r_v.drop();
            return Flow.throwError("TypeError", "Cannot pipeThrough locked stream");
        }

        const pipe_p = pipeToInternal(src_col, w_v.asCol(), Builtins.arg(args, 1));
        defer pipe_p.drop();
        PromiseBuiltin.attachReaction(
            pipe_p.asCol(),
            .{ .on_rejected = V.makeCall(
                .{ .code = WebStreams.resolveUndefFn, .arity = 1, .named = 0, .env = null },
            ) },
        );
        return r_v;
    }

    fn cloneChunk(v: V) V {
        if (v.isCol() and v.asCol().kind == .bytes) {
            const bv = v.asCol().data.bytes.?;
            return BufferBuiltin.makeFromRaw(
                allocator.dupe(u8, bv.slice()) catch @panic("out of memory"),
                bv.is_buffer,
            );
        }

        return v.read();
    }

    fn teeOnReadOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const b0 = frame.env[0];
        const b1 = frame.env[1];
        const t = (if (b0.isCol())
            b0.asCol().data.web_stream.?.tee
        else if (b1.isCol())
            b1.asCol().data.web_stream.?.tee
        else
            null) orelse return .undef;
        t.reading = false;
        if (res.asCol().lookup("done").?.*.truthy()) {
            inline for (.{
                b0,
                b1,
            }, 0..) |bv, idx| if (bv.isCol() and
                !t.canceled[idx]) WebStreams.requestCloseReadable(bv.asCol().data.web_stream.?);
            WebStreams.settleClosedSlot(&t.cancel_p, null);
            return .undef;
        }

        const val = res.asCol().lookup("value").?.*;
        inline for (.{ b0, b1 }, 0..) |bv, idx| if (bv.isCol() and !t.canceled[idx]) {
            const br = bv.asCol().data.web_stream.?;
            if (br.r_state == .readable and !br.r_close_requested) {
                WebStreams.enqueueChunk(br, if (idx == 0)
                    val.read()
                else
                    cloneChunk(val));
            }
        };
        if ((b0.isCol() and !t.canceled[0] and b0.asCol().data.web_stream.?.r_read_reqs.items.len > 0) or
            (b1.isCol() and !t.canceled[1] and b1.asCol().data.web_stream.?.r_read_reqs.items.len > 0))
        {
            teePull(t);
        }

        return .undef;
    }

    fn teeOnReadErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        const b0 = frame.env[0];
        const b1 = frame.env[1];
        const t = (if (b0.isCol())
            b0.asCol().data.web_stream.?.tee
        else if (b1.isCol())
            b1.asCol().data.web_stream.?.tee
        else
            null) orelse return .undef;
        t.reading = false;
        inline for (.{ b0, b1 }) |bv| if (bv.isCol()) WebStreams.errorReadable(
            bv.asCol().data.web_stream.?,
            reason,
        );
        return .undef;
    }

    fn teePull(t: *TeeState) void {
        if (t.reading) return;
        const rc = t.reader_col orelse return;
        t.reading = true;
        const b0: V = if (t.branch_col[0]) |c| V.makeCol(c) else .undef;
        const b1: V = if (t.branch_col[1]) |c| V.makeCol(c) else .undef;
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
