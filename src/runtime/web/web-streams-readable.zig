// Native WHATWG ReadableStream enqueue/close/error/pull state machine helpers.
// Native WHATWG Web Streams core types, constructors, lifecycle, readable state machine, and
// property/method dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const fail = _zls.fail;
const str = _zls.str;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreamsReadable = struct {
    const makeController = WebStreams.makeController;
    const rejectType = WebStreams.rejectType;
    const rejectHandled = WebStreams.rejectHandled;
    const dropUndef = WebStreams.dropUndef;
    const settleReadReqs = WebStreams.settleReadReqs;
    const settleByobReqs = WebStreams.settleByobReqs;
    const resolveReadReqs = WebStreams.resolveReadReqs;
    const resolveByobReqs = WebStreams.resolveByobReqs;
    const settleClosedSlot = WebStreams.settleClosedSlot;
    const cancelByobReqs = WebStreams.cancelByobReqs;
    const resolveHandled = WebStreams.resolveHandled;
    const makeReadResult = WebStreams.makeReadResult;
    const viewMutSlice = WebStreams.viewMutSlice;
    const viewElemSize = WebStreams.viewElemSize;
    const makeByobResult = WebStreams.makeByobResult;
    const queueByteLen = WebStreams.queueByteLen;
    const takeQueueBytes = WebStreams.takeQueueBytes;
    const viewSubarray = WebStreams.viewSubarray;
    const drainBytesInto = WebStreams.drainBytesInto;
    const makeSubView = WebStreams.makeSubView;
    const attach2 = WebStreams.attach2;
    fn fromBytes(bytes: []const u8) V {
        if (!use_arc) fail("Web Streams require ARC");
        const rs = WebStreamObj.create(.readable);
        rs.r_started = true;
        rs.r_close_requested = true;
        if (bytes.len > 0) {
            rs.r_queue.append(
                allocator,
                BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), false),
            ) catch @panic("out of memory");
        } else rs.r_state = .closed;
        return Collection.makeWebStream(rs);
    }

    fn finishCloseReadable(rs: *WebStreamObj, is_cancel: bool) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .closed;
        rs.r_close_requested = true;
        settleReadReqs(&rs.r_read_reqs, null);
        settleByobReqs(&rs.r_byob_reqs, null, is_cancel);
        settleClosedSlot(&rs.r_closed_p, null);
        StreamBp.onReadableEnded(rs);
    }

    fn requestCloseReadable(rs: *WebStreamObj) void {
        if (rs.r_state != .readable or rs.r_close_requested) return;
        rs.r_close_requested = true;
        if (rs.r_queue.items.len == 0)
            finishCloseReadable(rs, false)
        else if (rs.r_byob_reqs.items.len > 0) {
            const err = Flow.makeNamedError("TypeError", str("Insufficient bytes to fill view"));
            defer err.drop();
            errorReadable(rs, err);
        }
    }

    fn errorReadable(rs: *WebStreamObj, reason: V) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .errored;
        rs.r_error.replace(reason.read());
        var saved_q = rs.r_queue;
        rs.r_queue = .empty;
        RtHelpers.dropList(&saved_q);
        StreamBp.clearReadableQueueSizes(rs);
        settleReadReqs(&rs.r_read_reqs, reason);
        settleByobReqs(&rs.r_byob_reqs, reason, false);
        settleClosedSlot(&rs.r_closed_p, reason);
        StreamBp.onReadableEnded(rs);
    }

    fn enqueueBytes(rs: *WebStreamObj, raw: []const u8) void {
        const owned = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), false);
        if (rs.r_byob_reqs.items.len == 0 and rs.r_queue.items.len == 0 and rs.r_read_reqs.items.len > 0) {
            const p = rs.r_read_reqs.orderedRemove(0);
            defer p.drop();
            return PromiseBuiltin.resolvePromise(p, makeReadResult(owned, false));
        }

        rs.r_queue.append(allocator, owned) catch @panic("out of memory");
        while (rs.r_byob_reqs.items.len > 0 and rs.r_queue.items.len > 0) {
            const head = rs.r_byob_reqs.items[0];
            const dst = viewMutSlice(head.view).?;
            const es = viewElemSize(head.view);
            const take = (@min(queueByteLen(rs), dst.len) / es) * es;
            if (take == 0) break;
            _ = rs.r_byob_reqs.orderedRemove(0);
            _ = drainBytesInto(rs, dst[0..take]);
            PromiseBuiltin.resolvePromise(head.promise, makeReadResult(makeSubView(head.view, take), false));
            head.view.drop();
            head.promise.drop();
        }
    }

    fn enqueueChunk(rs: *WebStreamObj, chunk: V) void {
        _ = StreamBp.enqueueReadableChunk(rs, chunk, false);
    }

    fn pullDoneOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rs_col = frame.env[0].asCol();
        const rs = rs_col.data.web_stream.?;
        rs.r_pulling = false;
        if (rs.r_pull_again) {
            rs.r_pull_again = false;
            callPullIfNeeded(rs_col);
        }

        return .undef;
    }

    fn pullDoneErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        const rs = frame.env[0].asCol().data.web_stream.?;
        rs.r_pulling = false;
        errorReadable(rs, reason);
        return .undef;
    }

    fn callPullIfNeeded(rs_col: *Collection) void {
        const rs = rs_col.data.web_stream.?;
        if (rs.tee) |t| return WebStreamOps.teePull(t);
        if (rs.t_is_transform) return StreamBp.onReadableDrained(rs_col);
        if (!rs.r_pull_fn.isCall() or !StreamBp.shouldPullReadable(rs)) return;
        if (rs.r_pulling) {
            rs.r_pull_again = true;
            return;
        }

        while (rs.r_pull_fn.isCall() and StreamBp.shouldPullReadable(rs)) {
            rs.r_pulling = true;
            const pull_fn = rs.r_pull_fn.read();
            defer pull_fn.drop();
            const res = pull_fn.asCall().call(&.{makeController(.r_ctrl, rs_col)});
            if (pending != null) {
                res.drop();
                const err = Flow.caught();
                defer err.drop();
                rs.r_pulling = false;
                errorReadable(rs, err);
                return;
            }

            if (res.isCol() and res.asCol().kind == .promise) {
                attach2(res.asCol(), pullDoneOk, pullDoneErr, &.{V.makeCol(rs_col)});
                res.drop();
                return;
            }

            res.drop();
            rs.r_pulling = false;
            if (!rs.r_pull_again) break;
            rs.r_pull_again = false;
        }
    }
};
