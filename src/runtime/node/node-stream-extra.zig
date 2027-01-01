// Extended native node:stream (addAbortSignal, compose, duplexPair, destroy, HWM) and node:readline ANSI
// helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const NodeStreamOps = _zls.NodeStreamOps;
const NodeStreamPair = _zls.NodeStreamPair;
const RtHelpers = _zls.RtHelpers;
const StreamPipeline = _zls.StreamPipeline;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamExtra = struct {
    var default_hwm_bytes: usize = 16384;
    var default_hwm_obj: usize = 16;

    fn getDefaultHighWaterMark(args: []const V) V {
        defer Builtins.release(args);

        const hwm: usize = if (Builtins.arg(args, 0).truthy())
            default_hwm_obj
        else
            default_hwm_bytes;
        return Builtins.size(hwm);
    }

    fn setDefaultHighWaterMark(args: []const V) V {
        defer Builtins.release(args);
        const obj_mode = Builtins.arg(args, 0).truthy();
        const val = Builtins.arg(args, 1);
        if (!val.isNum() or
            !std.math.isFinite(val.asNum()) or
            val.asNum() < 0.0 or
            @trunc(val.asNum()) != val.asNum())
        {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'value' must be a non-negative integer",
            );
        }
        const n: usize = @intFromFloat(@min(val.asNum(), 9007199254740991.0));
        if (obj_mode) default_hwm_obj = n else default_hwm_bytes = n;

        return .undef;
    }

    fn destroyStream(args: []const V) V {
        defer Builtins.release(args);
        const s = Builtins.arg(args, 0);
        if (s.isCol() and s.asCol().kind == .node_stream) {
            const ns = s.asCol().data.node_stream.?;
            const err_v = Builtins.arg(args, 1);
            if (!err_v.isUndef() and !err_v.isNil()) {
                NodeStream.destroyInternal(s.asCol(), err_v);
            } else {
                const rd_done = ns.role == .writable or ns.readable_ended;
                const wr_done = ns.role == .readable or ns.writable_finished;
                if (!ns.closed and !(rd_done and wr_done)) {
                    const abort_err =
                        NodeStream.makeCodeError("AbortError", "ABORT_ERR", "The operation was aborted");
                    defer abort_err.drop();
                    NodeStream.destroyInternal(s.asCol(), abort_err);
                } else {
                    NodeStream.destroyInternal(s.asCol(), .undef);
                }
            }
        }

        return s.read();
    }

    fn onAbortSignalFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const flag = frame.env[0].asCol();
        if (!flag.items[0].asBool()) return .undef;
        flag.items[0] = boolean(false);
        const sv = frame.env[1];
        if (!sv.isCol() or sv.asCol().kind != .node_stream) return .undef;
        var reason_v: ?V = null;
        const ev = Builtins.arg(frame.args, 0);
        if (ev.isCol() and ev.asCol().kind == .web_event) {
            const tgt = ev.asCol().data.web_event.?.target;
            if (tgt.isCol() and tgt.asCol().kind == .abort_signal) {
                const r = tgt.asCol().data.abort_signal.?.reason;
                if (!r.isUndef()) reason_v = r.read();
            }
        }
        const reason = reason_v orelse
            RtHelpers.makeDomError("AbortError", "The operation was aborted", 20);
        defer reason.drop();
        NodeStream.destroyInternal(sv.asCol(), reason);

        return .undef;
    }

    fn onAbortStreamCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const flag = frame.env[0].asCol();
        flag.items[0] = boolean(false);

        return .undef;
    }

    fn addAbortSignal(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const sig_v = Builtins.arg(args, 0);
        if (!sig_v.isCol() or sig_v.asCol().kind != .abort_signal) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"signal\" argument must be an instance of AbortSignal",
            );
        }
        const stream_v = Builtins.arg(args, 1);
        if (!stream_v.isCol() or stream_v.asCol().kind != .node_stream) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"stream\" argument must be a stream",
            );
        }
        const sig_col = sig_v.asCol();
        const sig = sig_col.data.abort_signal.?;
        const stream_col = stream_v.asCol();
        const ns = stream_col.data.node_stream.?;
        if (sig.aborted) {
            const reason = b132: {
                if (!sig.reason.isUndef()) break :b132 sig.reason.read();
                break :b132 RtHelpers.makeDomError("AbortError", "The operation was aborted", 20);
            };
            defer reason.drop();
            NodeStream.destroyInternal(stream_col, reason);

            return stream_v.read();
        }
        if (ns.closed or ns.destroyed) return stream_v.read();
        const flag = Collection.make(true, &.{boolean(true)});
        defer flag.drop();
        const on_abort = Callable.make(onAbortSignalFn, 1, 0, &.{ flag.read(), stream_v.read() });
        defer on_abort.drop();
        const on_close = Callable.make(onAbortStreamCloseFn, 0, 0, &.{flag.read()});
        defer on_close.drop();
        sig.addListener(sig_col, "abort", on_abort, true);
        ns.addListener("close", on_close, true);

        return stream_v.read();
    }

    fn composeWriteHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const cb = Builtins.arg(frame.args, 2);
        if (st.items[0].asBool() or st.items[1].isUndef()) {
            if (cb.isCall()) cb.asCall().call(&.{}).drop();

            return .undef;
        }
        const first_col = st.items[1].asCol();
        const chunk = Builtins.arg(frame.args, 0);
        const enc = Builtins.arg(frame.args, 1);
        _ = NodeStreamOps.writeChunk(
            first_col,
            chunk,
            enc,
            if (cb.isCall()) cb else null,
        );
        return .undef;
    }

    fn composeFinalHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const done_cb = Builtins.arg(frame.args, 0);
        if (st.items[0].asBool() or st.items[1].isUndef() or st.items[2].isUndef()) {
            if (done_cb.isCall()) done_cb.asCall().call(&.{}).drop();
            return .undef;
        }
        const first_col = st.items[1].asCol();
        const last_col = st.items[2].asCol();
        const first_s = first_col.data.node_stream.?;
        const last_s = last_col.data.node_stream.?;
        if (!first_s.destroyed and !first_s.writable_ended) {
            NodeStreamOps.endOp(first_col, &.{}).drop();
            if (pending != null) return .undef;
        }
        if (!done_cb.isCall()) return .undef;
        if (!last_s.isWritable() or last_s.finish_emitted or last_s.destroyed) {
            done_cb.asCall().call(&.{}).drop();
        } else {
            last_s.addListener("finish", done_cb, true);
        }
        return .undef;
    }

    fn composeDataFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool() or st.items[3].isUndef()) return .undef;
        const outer_col = st.items[3].asCol();
        if (outer_col.data.node_stream.?.destroyed) return .undef;
        _ = NodeStream.pushInternal(outer_col, Builtins.arg(frame.args, 0), .undef);
        _ = NodeStream.catchToDestroy(outer_col);
        return .undef;
    }

    fn composeEndFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool() or st.items[3].isUndef()) return .undef;
        const outer_col = st.items[3].asCol();
        const outer_s = outer_col.data.node_stream.?;
        if (outer_s.destroyed or outer_s.push_eof) return .undef;
        _ = NodeStream.pushInternal(outer_col, .nil, .undef);
        return .undef;
    }

    fn composeErrFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const outer_v = st.items[3];
        const inner_v = st.items[4];
        st.items[0] = boolean(true);
        st.items[1].replace(.undef);
        st.items[2].replace(.undef);
        st.items[3] = .undef;
        st.items[4] = .undef;
        defer outer_v.drop();
        defer inner_v.drop();
        if (inner_v.isCol() and inner_v.asCol().kind == .array) {
            for (inner_v.asCol().items) |sv| NodeStream.destroyInternal(sv.asCol(), .undef);
        }
        if (outer_v.isCol()) {
            const ev = Builtins.arg(frame.args, 0);
            const err = if (ev.isUndef() or ev.isNil()) Flow.makeNamedError(
                "Error",
                str("Stream error"),
            ) else ev.read();
            defer err.drop();
            NodeStream.destroyInternal(outer_v.asCol(), err);
        }
        return .undef;
    }

    fn composeOuterCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const outer_v = st.items[3];
        const inner_v = st.items[4];
        st.items[0] = boolean(true);
        st.items[1].replace(.undef);
        st.items[2].replace(.undef);
        st.items[3] = .undef;
        st.items[4] = .undef;
        defer outer_v.drop();
        defer inner_v.drop();
        if (outer_v.isCol() and outer_v.asCol().data.node_stream.?.destroyed) {
            if (inner_v.isCol() and inner_v.asCol().kind == .array) {
                for (inner_v.asCol().items) |sv| {
                    NodeStream.destroyInternal(sv.asCol(), .undef);
                }
            }
        }
        return .undef;
    }

    fn validateComposeList(list: []const V) bool {
        if (list.len == 0) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_MISSING_ARGS",
                "The \"streams\" argument must be specified",
            );
            return false;
        }
        for (list, 0..) |sv, idx| {
            if (!sv.isCol() or sv.asCol().kind != .node_stream) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "compose arguments must be streams",
                );
                return false;
            }
            const ns = sv.asCol().data.node_stream.?;
            if (idx + 1 < list.len and !ns.isReadable()) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "compose source stream must be readable",
                );
                return false;
            }
            if (idx > 0 and !ns.isWritable()) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "compose destination stream must be writable",
                );
                return false;
            }
        }
        return true;
    }

    fn wireComposeChain(list: []const V, outer: V) void {
        const first_col = list[0].asCol();
        const last_col = list[list.len - 1].asCol();
        const first_s = first_col.data.node_stream.?;
        const last_s = last_col.data.node_stream.?;
        const outer_s = outer.asCol().data.node_stream.?;
        const arr_buf = allocator.alloc(V, list.len) catch @panic("out of memory");
        defer allocator.free(arr_buf);
        for (list, 0..) |sv, idx| arr_buf[idx] = sv.read();
        const st = Collection.make(true, &.{
            boolean(false),
            list[0].read(),
            list[list.len - 1].read(),
            outer.read(),
            Collection.make(true, arr_buf),
        });
        defer st.drop();
        if (first_s.isWritable()) {
            outer_s.write_hook = Callable.make(composeWriteHook, 3, 0, &.{st.read()});
            outer_s.final_hook = Callable.make(composeFinalHook, 1, 0, &.{st.read()});
        }
        const on_close = Callable.make(composeOuterCloseFn, 0, 0, &.{st.read()});
        defer on_close.drop();
        outer_s.addListener("close", on_close, true);
        for (list) |sv| {
            const on_err = Callable.make(composeErrFn, 1, 0, &.{st.read()});
            defer on_err.drop();
            sv.asCol().data.node_stream.?.addListener("error", on_err, true);
        }
        if (last_s.isReadable()) {
            const on_data = Callable.make(composeDataFn, 1, 0, &.{st.read()});
            defer on_data.drop();
            const on_end = Callable.make(composeEndFn, 0, 0, &.{st.read()});
            defer on_end.drop();
            last_s.addListener("data", on_data, false);
            last_s.addListener("end", on_end, true);
            last_s.flowing = true;
            last_s.paused = false;
            if (!last_s.read_scheduled and !last_s.destroyed) {
                last_s.read_scheduled = true;
                StreamRuntime.scheduleCol(.drain, last_col);
            }
            if (last_s.readable_ended) {
                _ = NodeStream.pushInternal(outer.asCol(), .nil, .undef);
            }
        }
        var i: usize = 0;
        while (i + 1 < list.len) : (i += 1) {
            NodeStreamOps.pipeInternal(list[i].asCol(), list[i + 1].asCol(), true);
            if (pending != null) break;
        }
    }

    fn compose(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const list: []const V = if (args.len == 1 and args[0].isCol() and args[0].asCol().kind == .array)
            args[0].asCol().items
        else
            args;
        if (!validateComposeList(list)) return .undef;
        if (list.len == 1) return list[0].read();
        const outer = NodeStream.create(.duplex, &.{});
        const first_s = list[0].asCol().data.node_stream.?;
        const last_s = list[list.len - 1].asCol().data.node_stream.?;
        const outer_s = outer.asCol().data.node_stream.?;
        outer_s.writable_object_mode = first_s.writable_object_mode;
        outer_s.readable_object_mode = last_s.readable_object_mode;
        outer_s.object_mode = first_s.writable_object_mode and last_s.readable_object_mode;
        outer_s.writable_hwm = first_s.writable_hwm;
        outer_s.readable_hwm = last_s.readable_hwm;
        outer_s.encoding = last_s.encoding;
        if (!first_s.isWritable()) {
            outer_s.writable_ended = true;
            outer_s.writable_finished = true;
            outer_s.finish_emitted = true;
        }
        if (!last_s.isReadable()) {
            outer_s.readable_ended = true;
            outer_s.end_emitted = true;
            outer_s.push_eof = true;
        }
        for (list) |sv| {
            const ns = sv.asCol().data.node_stream.?;
            if (!ns.errored.isUndef() or ns.destroyed) {
                const err = StreamPipeline.prematureOrErr(ns);
                defer err.drop();
                for (list) |ov| NodeStream.destroyInternal(ov.asCol(), .undef);
                NodeStream.destroyInternal(outer.asCol(), err);
                return outer;
            }
        }
        wireComposeChain(list, outer);
        if (pending != null) {
            outer.drop();
            return .undef;
        }
        return outer;
    }

    const duplexPair = NodeStreamPair.duplexPair;
};
