// Native WHATWG Web Streams core types, constructors, lifecycle, readable state machine, and property/method dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const WebStreamHelpers = _zls.WebStreamHelpers;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamOps = _zls.WebStreamOps;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebStreams = struct {
    const eq = WebStreamHelpers.eq;
    const StartRes = WebStreamHelpers.StartRes;
    const makeReadResult = WebStreamHelpers.makeReadResult;
    const resolvedRead = WebStreamHelpers.resolvedRead;
    const dropUndef = WebStreamHelpers.dropUndef;
    const callAsyncHook = WebStreamHelpers.callAsyncHook;
    const resolvedUndef = WebStreamHelpers.resolvedUndef;
    const rejectedPromise = WebStreamHelpers.rejectedPromise;
    const rejectType = WebStreamHelpers.rejectType;
    const rejectHandled = WebStreamHelpers.rejectHandled;
    const settleClosedSlot = WebStreamHelpers.settleClosedSlot;
    const viewMutSlice = WebStreamHelpers.viewMutSlice;
    const viewElemSize = WebStreamHelpers.viewElemSize;
    const makeSubView = WebStreamHelpers.makeSubView;
    const queueByteLen = WebStreamHelpers.queueByteLen;
    const drainBytesInto = WebStreamHelpers.drainBytesInto;
    const settleByobReqs = WebStreamHelpers.settleByobReqs;
    const makeByobReq = WebStreamHelpers.makeByobReq;
    const settleReadReqs = WebStreamHelpers.settleReadReqs;
    const dupEnv = WebStreamHelpers.dupEnv;
    const attach2 = WebStreamHelpers.attach2;
    const resolveUndefFn = WebStreamHelpers.resolveUndefFn;
    const wrapVoidPromise = WebStreamHelpers.wrapVoidPromise;

    fn makeController(kind: WebStreamObj.Kind, owner_col: *Collection) V {
        const ctrl = WebStreamObj.create(kind);
        ctrl.owner = owner_col.read().asCol();
        return Collection.makeWebStream(ctrl);
    }

    fn extractHooks(src: V, comptime keys: []const []const u8, err_msg: []const u8) ?[keys.len]V {
        var out: [keys.len]V = @splat(.undef);
        if (src.isUndef() or src.isNil()) return out;
        if (!src.isCol() or src.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", err_msg);
            return null;
        }

        inline for (keys, 0..) |k, i| {
            if (src.asCol().lookup(k)) |slot| {
                if (!slot.*.isUndef()) {
                    if (!slot.*.isCall()) {
                        _ = Flow.throwError("TypeError", "Stream callback must be a function");
                        return null;
                    }

                    out[i] = slot.*;
                }
            }
        }

        return out;
    }

    fn startOkFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        for (frame.env) |ev| {
            const col = ev.asCol();
            const ws = col.data.web_stream.?;
            if (ws.kind == .readable) {
                ws.r_started = true;
                callPullIfNeeded(col);
            } else {
                ws.w_started = true;
                WebStreamOps.pumpWritable(col);
            }
        }

        return .undef;
    }

    fn startErrFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        defer reason.drop();
        for (frame.env) |ev| {
            const ws = ev.asCol().data.web_stream.?;
            if (ws.kind == .readable) {
                errorReadable(ws, reason);
            } else {
                WebStreamOps.errorWritable(ws, reason);
            }
        }

        return .undef;
    }

    fn runStartHook(start_fn: V, ctrl_kind: WebStreamObj.Kind, owner: *Collection, env: []const V) StartRes {
        if (!start_fn.isCall()) return .sync_ok;
        const res = start_fn.asCall().call(&.{makeController(ctrl_kind, owner)});
        if (pending != null) {
            res.drop();
            return .threw;
        }

        if (res.isCol() and res.asCol().kind == .promise) {
            attach2(res.asCol(), startOkFn, startErrFn, env);
            res.drop();
            return .async_pending;
        }

        res.drop();
        return .sync_ok;
    }

    fn readableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        const hooks = extractHooks(src, &.{ "start", "pull", "cancel" }, "Underlying source must be an object") orelse return .undef;
        var is_bytes = false;
        var auto_alloc: usize = 0;
        if (src.isCol() and src.asCol().kind == .object) {
            if (src.asCol().lookup("type")) |sl| {
                if (!sl.*.isUndef()) {
                    if (sl.*.isStr() and eq(u8, sl.asStr().bytes, "bytes")) is_bytes = true else return Flow.throwError("RangeError", "Invalid ReadableStream type");
                }
            }

            if (is_bytes) {
                if (src.asCol().lookup("autoAllocateChunkSize")) |sl| {
                    if (!sl.*.isUndef()) {
                        if (!sl.*.isNum() or !std.math.isFinite(sl.asNum()) or sl.asNum() < 1.0 or @trunc(sl.asNum()) != sl.asNum()) return Flow.throwError("RangeError", "autoAllocateChunkSize must be a positive integer");
                        auto_alloc = @intFromFloat(@min(sl.asNum(), @as(f64, @floatFromInt(BufferBuiltin.max_bytes))));
                    }
                }
            }
        }

        const rs = WebStreamObj.create(.readable);
        rs.r_is_bytes = is_bytes;
        rs.r_auto_alloc = auto_alloc;
        const rs_v = Collection.makeWebStream(rs);
        if (!StreamBp.applyWebStrategy(rs, Builtins.arg(args, 1), false, if (is_bytes) 0.0 else 1.0, !is_bytes)) {
            return dropUndef(rs_v);
        }

        if (hooks[1].isCall()) rs.r_pull_fn = hooks[1].read();
        if (hooks[2].isCall()) rs.r_cancel_fn = hooks[2].read();
        const st = runStartHook(hooks[0], .r_ctrl, rs_v.asCol(), &.{rs_v});
        if (st == .threw) return dropUndef(rs_v);
        if (st == .async_pending) return rs_v;
        if (rs.r_pull_fn.isCall() and rs.r_state == .readable and !rs.r_close_requested and StreamBp.readableDesiredSizeNum(rs) > 0.0) {
            Microtasks.enqueue(.{ .callback = Callable.make(startOkFn, 0, 0, &.{rs_v.read()}) });
        } else rs.r_started = true;
        return rs_v;
    }

    fn writableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const hooks = extractHooks(Builtins.arg(args, 0), &.{ "start", "write", "close", "abort" }, "Underlying sink must be an object") orelse return .undef;
        const ws = WebStreamObj.create(.writable);
        const ws_v = Collection.makeWebStream(ws);
        if (!StreamBp.applyWebStrategy(ws, Builtins.arg(args, 1), true, 1.0, true)) {
            return dropUndef(ws_v);
        }

        if (hooks[1].isCall()) ws.w_write_fn = hooks[1].read();
        if (hooks[2].isCall()) ws.w_close_fn = hooks[2].read();
        if (hooks[3].isCall()) ws.w_abort_fn = hooks[3].read();
        const st = runStartHook(hooks[0], .w_ctrl, ws_v.asCol(), &.{ws_v});
        if (st == .threw) return dropUndef(ws_v);
        if (st == .sync_ok) ws.w_started = true;
        return ws_v;
    }

    fn transformNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const hooks = extractHooks(Builtins.arg(args, 0), &.{ "start", "transform", "flush" }, "Transformer must be an object") orelse return .undef;
        const rs = WebStreamObj.create(.readable);
        const rs_v = Collection.makeWebStream(rs);
        const ws = WebStreamObj.create(.writable);
        const ws_v = Collection.makeWebStream(ws);
        const ts = WebStreamObj.create(.transform);
        ts.t_readable = rs_v.asCol();
        ts.t_writable = ws_v.asCol();
        const ts_v = Collection.makeWebStream(ts);
        if (!StreamBp.applyWebStrategy(ws, Builtins.arg(args, 1), true, 1.0, true) or !StreamBp.applyWebStrategy(rs, Builtins.arg(args, 2), false, 0.0, true)) {
            return dropUndef(ts_v);
        }

        rs.t_is_transform = true;
        rs.t_backpressure = rs.r_hwm <= 0.0;
        WebStreamOps.attachTransformHooks(ws, rs_v.asCol(), hooks[1], hooks[2]);
        const st = runStartHook(hooks[0], .t_ctrl, rs_v.asCol(), &.{ rs_v, ws_v });
        if (st == .threw) return dropUndef(ts_v);
        if (st == .sync_ok) {
            rs.r_started = true;
            ws.w_started = true;
        }

        return ts_v;
    }

    fn fromBytes(bytes: []const u8) V {
        if (!use_arc) fail("Web Streams require ARC");
        const rs = WebStreamObj.create(.readable);
        rs.r_started = true;
        rs.r_close_requested = true;
        if (bytes.len > 0) {
            rs.r_queue.append(allocator, BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), false)) catch @panic("out of memory");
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
        if (rs.r_queue.items.len == 0) finishCloseReadable(rs, false) else if (rs.r_byob_reqs.items.len > 0) {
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

    fn guardMembers(name: []const u8, members: []const []const u8, msg: []const u8) V {
        for (members) |m| if (eq(u8, name, m)) fail(msg);
        return .undef;
    }

    fn getProperty(ws: *WebStreamObj, name: []const u8) V {
        return switch (ws.kind) {
            .readable => if (eq(u8, name, "locked")) boolean(ws.r_locked) else guardMembers(name, &.{ "getReader", "cancel", "pipeTo", "pipeThrough", "tee" }, "ReadableStream methods require direct calls"),
            .writable => if (eq(u8, name, "locked")) boolean(ws.w_locked) else guardMembers(name, &.{ "getWriter", "abort", "close" }, "WritableStream methods require direct calls"),
            .transform, .compression, .decompression => if (eq(u8, name, "readable")) ws.t_readable.?.read() else if (eq(u8, name, "writable")) ws.t_writable.?.read() else .undef,
            .reader => if (eq(u8, name, "closed")) WebStreamOps.getClosedPromise(ws, false) else guardMembers(name, &.{ "read", "cancel", "releaseLock" }, "ReadableStreamReader methods require direct calls"),
            .writer => if (eq(u8, name, "closed")) WebStreamOps.getClosedPromise(ws, true) else if (eq(u8, name, "ready")) StreamBp.writerReadyPromise(ws) else if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.writableDesiredSizeVal(o.data.web_stream.?) else Flow.throwError("TypeError", "Writer lock was released")) else guardMembers(name, &.{ "write", "close", "abort", "releaseLock" }, "WritableStreamDefaultWriter methods require direct calls"),
            .r_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.readableDesiredSizeVal(o.data.web_stream.?) else V.nil) else if (eq(u8, name, "byobRequest")) (if (ws.owner) |o| makeByobReq(o) else V.nil) else guardMembers(name, &.{ "enqueue", "close", "error" }, "ReadableStreamController methods require direct calls"),
            .t_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.readableDesiredSizeVal(o.data.web_stream.?) else V.nil) else guardMembers(name, &.{ "enqueue", "error", "terminate" }, "TransformStreamDefaultController methods require direct calls"),
            .w_ctrl => guardMembers(name, &.{"error"}, "WritableStreamDefaultController methods require direct calls"),
            .byob_req => if (eq(u8, name, "view")) (if (ws.byob_view.isUndef()) V.nil else ws.byob_view.read()) else guardMembers(name, &.{ "respond", "respondWithNewView" }, "ReadableStreamBYOBRequest methods require direct calls"),
        };
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const col = base.asCol();
        const ws = col.data.web_stream.?;
        if (comptime eq(u8, name, "getReader")) {
            return WebStreamOps.acquireReader(col, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "getWriter")) return WebStreamOps.acquireLock(col, true);
        if (comptime eq(u8, name, "pipeThrough")) return WebStreamOps.pipeThrough(col, args);
        if (comptime eq(u8, name, "pipeTo")) return WebStreamOps.pipeTo(col, args);
        if (comptime eq(u8, name, "tee")) return WebStreamOps.tee(col);
        if (comptime eq(u8, name, "read")) {
            return WebStreamOps.readerReadWithView(col, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "write")) {
            return WebStreamOps.writerWrite(col, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "enqueue")) {
            return WebStreamOps.ctrlEnqueue(ws, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "terminate")) return WebStreamOps.ctrlTerminate(ws);
        if (comptime eq(u8, name, "error")) {
            return WebStreamOps.ctrlError(ws, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "cancel")) {
            return WebStreamOps.cancelDispatch(col, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "close")) return WebStreamOps.closeDispatch(col);
        if (comptime eq(u8, name, "abort")) {
            return WebStreamOps.abortDispatch(col, Builtins.arg(args, 0));
        }

        if (comptime eq(u8, name, "releaseLock")) return WebStreamOps.releaseLock(ws);
        if (comptime eq(u8, name, "respond")) {
            return WebStreamOps.byobRespondOp(ws, Builtins.arg(args, 0), false);
        }

        if (comptime eq(u8, name, "respondWithNewView")) {
            return WebStreamOps.byobRespondOp(ws, Builtins.arg(args, 0), true);
        }

        fail("unsupported WebStream method");
    }
};
